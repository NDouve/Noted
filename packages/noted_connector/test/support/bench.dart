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
import 'test_storage.dart';

/// The public address the servers under test have.
const String origin = 'https://noted.example.com';
const String resource = '$origin/mcp';

/// A client metadata address, as Claude Code's is.
const String clientId = 'https://client.example.com/oauth/metadata';

/// The pages of the binders a [Bench] starts with: `b1` Trips and `b2` Taxes.
const String lisbon = 'a000000000000001';
const String form = 'a000000000000002';

/// A page with one note box.
NotedPage note(String id, String title, String text, {String? ai}) =>
    page(id, title, ai: ai, nodes: [box('b${id.substring(1)}', 'noted.note', simpleNote(text), const Bounds(0, 0, 100, 40))]);

/// A connector on loopback over a folder of its own, with a clock, a name
/// service and metadata documents the test sets.
final class Bench {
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
    );
    authority = server.authority;
    sessions = server.sessions;
    _running = true;
  }

  bool _running = false;
  ConnectorServer? _other;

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

  final HttpClient _http = HttpClient()..autoUncompress = false;

  /// One request, sent as a proxy would pass it on. A header given as null is
  /// left out.
  Future<Answer> send(String method, String target, {Map<String, String?> headers = const {}, Object? body}) async {
    final r = await _http.openUrl(method, Uri.parse('http://127.0.0.1:${_other?.port ?? server.port}$target'));
    r.followRedirects = false;
    final all = <String, String?>{'host': Uri.parse(origin).authority, ...headers};
    all.forEach((k, v) => v == null ? r.headers.removeAll(k) : r.headers.set(k, v));
    if (body != null) {
      final bytes = body is List<int> ? body : utf8.encode(body as String);
      r.contentLength = bytes.length;
      r.add(bytes);
    }
    final response = await r.close();
    final bytes = await response.expand((b) => b).toList();
    final h = <String, List<String>>{};
    response.headers.forEach((k, v) => h[k] = v);
    return Answer(response.statusCode, h, utf8.decode(bytes));
  }

  Future<Answer> postForm(String target, Map<String, String> fields, {Map<String, String?> headers = const {}}) => send(
    'POST',
    target,
    headers: {'content-type': 'application/x-www-form-urlencoded', ...headers},
    body: Uri(queryParameters: fields).query,
  );

  Future<Answer> postJson(String target, Object? json, {Map<String, String?> headers = const {}}) =>
      send('POST', target, headers: {'content-type': 'application/json', ...headers}, body: jsonEncode(json));
}

/// What came back.
final class Answer {
  Answer(this.status, this.headers, this.body);

  final int status;
  final Map<String, List<String>> headers;
  final String body;

  String? header(String name) => headers[name]?.join(', ');
  Map<String, Object?> get json => jsonDecode(body) as Map<String, Object?>;

  /// The value of the first hidden field [name] of a page.
  String field(String name) => RegExp('name="$name" value="([^"]*)"').firstMatch(body)![1]!;
}

/// A browser: it keeps cookies and sends the headers browsers send.
final class Browser {
  Browser(this.bench);

  final Bench bench;
  final Map<String, String> cookies = {};

  Map<String, String?> get _cookie => {
    if (cookies.isNotEmpty) 'cookie': [for (final c in cookies.entries) '${c.key}=${c.value}'].join('; '),
  };

  Answer _keep(Answer a) {
    for (final line in a.headers['set-cookie'] ?? const <String>[]) {
      final first = line.split(';').first;
      cookies[first.substring(0, first.indexOf('='))] = first.substring(first.indexOf('=') + 1);
    }
    return a;
  }

  Future<Answer> get(String target) async => _keep(await bench.send('GET', target, headers: _cookie));

  Future<Answer> post(String target, Map<String, String> fields, {Map<String, String?> headers = const {}}) async =>
      _keep(await bench.postForm(target, fields, headers: {..._cookie, 'origin': origin, ...headers}));
}

/// The owner at the setup page, signed in.
final class Owner {
  Owner(this.bench) : browser = Browser(bench);

  final Bench bench;
  final Browser browser;

  Future<void> signIn() async {
    final page = await browser.get('/setup');
    final a = await browser.post('/setup', {'csrf': page.field('csrf'), 'action': 'login', 'owner_key': bench.ownerKey});
    if (a.status != 303) throw StateError('${a.status}');
  }

  Future<Answer> page() => browser.get('/setup');

  /// Sends the form of [action] as the page now has it, with [changes].
  Future<Answer> act(String action, [Map<String, String> fields = const {}, Map<String, String> changes = const {}]) async {
    final p = await page();
    return browser.post('/setup', {'csrf': p.field('csrf'), 'revision': p.field('revision'), 'action': action, ...fields, ...changes});
  }
}

/// An AI's side of the protocol.
final class Client {
  Client(this.bench, {this.id = clientId, this.redirect = claudeCallback});

  final Bench bench;
  final String id;
  final String redirect;
  final String verifier = newToken();
  String? access;
  String? refresh;

  Map<String, String> get request => {
    'response_type': 'code',
    'client_id': id,
    'redirect_uri': redirect,
    'resource': resource,
    'state': 'state-1',
    'code_challenge': challengeOf(verifier),
    'code_challenge_method': 'S256',
  };

  String target([Map<String, String?> changes = const {}]) {
    final q = <String, String>{...request};
    changes.forEach((k, v) => v == null ? q.remove(k) : q[k] = v);
    return '/authorize?${Uri(queryParameters: q).query}';
  }

  /// The owner opens the request in [browser], signs in if asked, and presses
  /// [action]. Returns where the browser is sent.
  Future<Uri> consent(Browser browser, {String action = 'allow'}) async {
    var page = await browser.get(target());
    if (page.body.contains('name="owner_key"')) {
      page = await browser.post('/authorize', {
        'transaction': page.field('transaction'),
        'csrf': page.field('csrf'),
        'action': 'sign_in',
        'owner_key': bench.ownerKey,
      });
    }
    final sent = await browser.post('/authorize', {
      'transaction': page.field('transaction'),
      'csrf': page.field('csrf'),
      'revision': page.field('revision'),
      'action': action,
    });
    if (sent.status != 303) throw StateError('${sent.status} ${sent.body}');
    return Uri.parse(sent.header('location')!);
  }

  Future<Answer> exchange(String code, {Map<String, String> changes = const {}, Set<String> without = const {}}) async => _keep(
    await bench.postForm(
      '/token',
      {
        'grant_type': 'authorization_code',
        'client_id': id,
        'resource': resource,
        'code': code,
        'redirect_uri': redirect,
        'code_verifier': verifier,
        ...changes,
      }..removeWhere((k, _) => without.contains(k)),
    ),
  );

  Future<Answer> renew({String? token, Map<String, String> changes = const {}}) async => _keep(
    await bench.postForm('/token', {
      'grant_type': 'refresh_token',
      'client_id': id,
      'resource': resource,
      'refresh_token': token ?? refresh!,
      ...changes,
    }),
  );

  Answer _keep(Answer a) {
    if (a.status == 200) {
      access = a.json['access_token']! as String;
      refresh = a.json['refresh_token']! as String;
    }
    return a;
  }

  /// Consent and exchange.
  Future<void> connect(Browser browser) async {
    final to = await consent(browser);
    final got = await exchange(to.queryParameters['code']!);
    if (got.status != 200) throw StateError('${got.status} ${got.body}');
  }

  /// One JSON-RPC message with this client's token, as Claude sends it.
  Future<Answer> send(Map<String, Object?> message, {Map<String, String?> headers = const {}}) => bench.postJson(
    '/mcp',
    {'jsonrpc': '2.0', ...message},
    headers: {
      'authorization': 'Bearer $access',
      'accept': 'application/json, text/event-stream',
      'mcp-protocol-version': '2025-11-25',
      ...headers,
    },
  );

  /// Calls a tool: its status and data.
  Future<(String, Object?)> call(String tool, [Map<String, Object?> arguments = const {}]) async {
    final a = await send({
      'id': 7,
      'method': 'tools/call',
      'params': {'name': tool, 'arguments': arguments},
    });
    if (a.status != 200) return ('${a.status}', null);
    return toolAnswer(a);
  }

  /// The id of this client's connection.
  String get connectionId => bench.store.state.connections.values.singleWhere((c) => c.access.containsKey(hashOf(access!))).id;
}

/// The status and data in the answer of a tool call.
(String, Object?) toolAnswer(Answer a) {
  final content = (a.json['result']! as Map<String, Object?>)['content']! as List<Object?>;
  final text = jsonDecode((content.single! as Map<String, Object?>)['text']! as String) as Map<String, Object?>;
  return (text['status']! as String, text['data']);
}
