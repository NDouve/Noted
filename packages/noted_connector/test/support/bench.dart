// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:noted_connector/src/authority.dart';
import 'package:noted_connector/src/client_metadata.dart';
import 'package:noted_connector/src/clients.dart';
import 'package:noted_connector/src/consent.dart';
import 'package:noted_connector/src/connector.dart';
import 'package:noted_connector/src/data_folder.dart';
import 'package:noted_connector/src/owner_sessions.dart';
import 'package:noted_connector/src/server.dart';
import 'package:noted_connector/src/local_storage.dart';
import 'package:noted_connector/src/onedrive.dart';
import 'package:noted_connector/src/storage.dart';
import 'package:noted_connector/src/store.dart';
import 'package:noted_connector/src/tokens.dart';
import 'package:noted_connector/src/web.dart';
import 'package:noted_core/noted_core_read.dart';

import '../../../noted_mcp/test/fixture.dart';
import '../../../noted_mcp/test/support/memory_inbox_store.dart';
import 'faulty_files.dart';
import 'site.dart';
import 'test_storage.dart';

export 'site.dart';

/// The pages of the binders a [Bench] starts with: `b1` Trips and `b2` Taxes.
const String lisbon = 'a000000000000001';
const String form = 'a000000000000002';

/// A page with one note box.
NotedPage note(String id, String title, String text, {String? ai}) =>
    page(id, title, ai: ai, nodes: [box('b${id.substring(1)}', 'noted.note', simpleNote(text), const Bounds(0, 0, 100, 40))]);

/// A connector on loopback over a folder of its own, with a clock, a name
/// service and metadata documents the test sets.
final class Bench extends Site {
  Bench._(this.temp, this.ownerKey, this._documents);

  /// With [onDrive] the binders are on OneDrive, which only a OneDriveStorage reads.
  static Future<Bench> start({ConnectorStorage Function(StoreFiles files, ConnectorStore store)? onDrive}) async {
    final temp = Directory.systemTemp.createTempSync('noted_connector_bench');
    final folder = DataFolder.open('${temp.path}/data', create: true);
    final key = ConnectorStore.create(StoreFiles(folder));
    folder.close();
    final documents = await HttpServer.bind('127.0.0.1', 0);
    final bench = Bench._(temp, key, documents)..onDrive = onDrive;
    documents.listen((r) async {
      bench.fetched.add('${r.headers.host}${r.uri}');
      await bench.serveDocument(r);
    });
    bench.putBinder('b1', 'Trips', pages: [note(lisbon, 'Lisbon', 'The tram is yellow.')]);
    bench.putBinder('b2', 'Taxes', pages: [note(form, 'Form 12', 'Due in March.')]);
    await bench.restart();
    return bench;
  }

  final Directory temp;
  @override
  String ownerKey;
  final HttpServer _documents;

  DateTime now = DateTime.utc(2026, 12, 24, 10);

  /// The metadata documents, by address.
  final Map<String, Object?> documents = {
    clientId: {
      'client_id': clientId,
      'client_name': 'Claude',
      'redirect_uris': [claudeCallback, 'http://localhost/callback', 'http://127.0.0.1/callback'],
      'token_endpoint_auth_method': 'none',
    },
  };
  final List<String> fetched = [];
  late Future<void> Function(HttpRequest r) serveDocument = (r) async {
    final document = documents['https://${r.headers.host}${r.uri}'];
    r.response.statusCode = document == null ? 404 : 200;
    if (document != null) r.response.write(document is String ? document : jsonEncode(document));
    await r.response.close();
  };

  /// What the name service answers.
  List<InternetAddress> addresses = [InternetAddress('93.184.216.34')];

  late DataFolder _folder;
  late FaultyFiles files;
  late ConnectorStore store;
  late Authority authority;
  late OwnerSessions sessions;
  late Connector server;
  final List<String> problems = [];
  final MemoryInboxStore inbox = MemoryInboxStore();
  late TestStorage storage;

  ConnectorStorage Function(StoreFiles files, ConnectorStore store)? onDrive;

  /// What the server was given.
  late ConnectorStorage used;

  /// Runs the server over the folders alone, as the executable does.
  bool shipped = false;

  /// How long the server waits for a request's body.
  Duration bodyTime = maxBodyTime;

  /// What `--change-requests` switched on; null as without the option.
  ChangeSwitch? changes;

  /// Works out project keys: quickly, where production takes a second.
  Future<Uint8List> Function(String phrase, String salt) derive = quickKey;

  static Future<Uint8List> quickKey(String phrase, String salt) async => deriveProjectKey(phrase, salt, iterations: 1);

  String get dataPath => '${temp.path}/data';
  String get root => '${temp.path}/binders';

  Directory binderFolder(String name) => Directory('$root/$name');

  List<File> binderFiles() => Directory(root).listSync(recursive: true).whereType<File>().toList();

  /// Writes a binder folder, with an inbox to file to.
  void putBinder(String id, String title, {String? folder, AiAccess access = AiAccess.open, List<NotedPage> pages = const []}) {
    final at = Directory('$root/${folder ?? title}')..createSync(recursive: true);
    final binder = Binder.create(id: id, title: title, color: binderPalette.first).withAiAccess(access);
    File('${at.path}/$binderFileName').writeAsStringSync(binder.write());
    for (final p in pages) {
      File('${at.path}/${p.id}.canvas').writeAsStringSync(writePage(p));
    }
    final folderId = '$id/${folder ?? title}';
    if (!inbox.files.containsKey(folderId)) inbox.put(folderId, inboxNewFileBytes());
  }

  /// Stops the server and starts another on the same folder.
  Future<void> restart() async {
    if (_running) await stop();
    _folder = DataFolder.open(dataPath);
    files = FaultyFiles(_folder);
    store = ConnectorStore.open(files);
    final metadata = ClientMetadata(
      lookUp: (host) async => addresses,
      dial: (address, port, host) => Socket.connect('127.0.0.1', _documents.port),
    );
    storage = TestStorage(LocalStorage(root), inbox);
    used = onDrive?.call(files, store) ?? (shipped ? LocalStorage(root) : storage);
    if (used case final OneDriveStorage drive) await drive.start();
    server = await Connector.start(
      files: files,
      store: store,
      storage: used,
      origin: origin,
      problem: problems.add,
      metadata: metadata,
      derive: (phrase, salt) => derive(phrase, salt),
      clock: () => now,
      bodyTime: bodyTime,
      changes: changes,
    );
    authority = server.authority;
    sessions = server.sessions;
    _running = true;
  }

  bool _running = false;
  ConnectorServer? _other;

  @override
  int get port => _other?.port ?? server.port;

  /// Sends the next requests to a server of the same store whose `/mcp` is [mcp].
  Future<void> answerMcpWith(Handler mcp) async {
    Reply none(WebRequest r) => Reply(404);
    _other = await ConnectorServer.start(
      store: store,
      authority: authority,
      consent: ConsentPages(store, authority, sessions, () async => FoundBinders.none, canFile: () => true),
      mcp: mcp,
      setup: (show: none, answer: none),
      problem: problems.add,
    );
  }

  Future<void> stop({Duration grace = const Duration(seconds: 5)}) async {
    if (!_running) return;
    _running = false;
    await _other?.close();
    _other = null;
    await server.close(grace: grace);
    _folder.close();
  }

  Future<void> dispose() async {
    await stop();
    await _documents.close(force: true);
    temp.deleteSync(recursive: true);
  }
}

extension OwnConnection on Client {
  /// The id of this client's connection.
  String get connectionId => (bench as Bench).store.state.connections.values.singleWhere((c) => c.access.containsKey(hashOf(access!))).id;
}
