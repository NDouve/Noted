// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:noted_connector/src/access_log.dart';
import 'package:noted_connector/src/onedrive.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart' show InboxReceipt;

import '../../../noted_sync/test/fake_graph.dart';
import 'bench.dart';
import 'fake_microsoft.dart';

export '../../../noted_sync/test/fake_graph.dart' show WriteStep;
export 'bench.dart';
export 'fake_microsoft.dart';

/// A [Bench] that files to OneDrive: the binder Trips in `Noted/Trips`, chosen by an
/// owner who allowed its inbox, and an AI that is connected.
final class DriveBench {
  DriveBench._(this.microsoft);

  static const String inbox = 'Noted/Trips/$inboxFileName';

  static Future<DriveBench> start({bool isFilingOn = true, bool isPersonal = true, Uint8List? holding, bool adopted = false}) async {
    final d = DriveBench._(await FakeMicrosoft.start())..isFilingOn = isFilingOn;
    d.graph.driveType = isPersonal ? 'personal' : 'business';
    final trips = jsonDecode(Binder.create(id: 'b1', title: 'Trips', color: binderPalette.first).withAiAccess(AiAccess.open).write()) as Map<String, Object?>;
    if (adopted) {
      trips['inboxState'] = {
        'format': 1,
        'identified': {'at': '2026-12-01T00:00:00Z', 'by': 'adopted'},
      };
    }
    d.graph
      ..addFile('Noted/Trips/$binderFileName', utf8.encode(jsonEncode(trips)))
      ..addFile('Noted/Trips/$lisbon.canvas', utf8.encode(writePage(note(lisbon, 'Lisbon', 'The tram is yellow.'))));
    if (holding != null) d.graph.addFile(inbox, holding);
    d.bench = await Bench.start(
      onDrive: (files, store) => driveOn(
        d.microsoft,
        files: files,
        store: store,
        isFilingOn: d.isFilingOn,
        filingFor: d.filingFor,
        clock: d.clock,
        filingTimeout: d.filingTimeout,
      ),
    );
    d.owner = Owner(d.bench);
    await d.owner.signIn();
    await d.press('storage', {'kind': 'onedrive'});
    await d.signIn();
    await d.press('folder', {'item': d.folder});
    await d.press('default', {'binder': 'b1', 'permission': 'readAndFile'});
    d.ai = await d.connect();
    return d;
  }

  final FakeMicrosoft microsoft;
  final TestClock clock = TestClock();
  bool isFilingOn = true;

  /// The mark of the only account it files for after the next [restart].
  String? filingFor;
  Duration? filingTimeout;
  late final Bench bench;
  late Owner owner;
  late final Client ai;

  FakeGraph get graph => microsoft.graph;
  OneDriveStorage get drive => bench.used as OneDriveStorage;

  /// The id of the binder's folder on OneDrive.
  String get folder => graph.idOf('Noted/Trips');

  Future<void> press(String action, [Map<String, String> fields = const {}]) async {
    final a = await owner.act(action, fields);
    if (a.status != 303) throw StateError('$action: ${a.status} ${a.body}');
  }

  Future<void> signIn() async {
    await press('microsoft-start');
    microsoft.approve();
    await clock.poll(drive.signIn);
    if (!drive.signIn.isSignedIn) throw StateError('${drive.signIn.problem}');
  }

  /// Another AI of the same owner.
  Future<Client> connect() async {
    final c = Client(bench);
    await c.connect(owner.browser);
    return c;
  }

  /// Files [text]: what the AI is told, and why.
  Future<(String, String?)> file(String text, String id, {Client? by}) async {
    final (status, data) = await (by ?? ai).call('file_to_inbox', {'text': text, 'entry_id': id});
    return (status, data as String?);
  }

  /// Moves a file to another folder of the drive, which the old one's delta tells as
  /// a deletion.
  void move(String path, String folder) {
    final item = graph.lookup(path)!;
    graph
      ..logRaw({
        'id': item.id,
        'parentReference': {'id': item.parent},
        'deleted': <String, Object?>{},
      })
      ..move(path, folder);
  }

  void put(List<int> bytes) => graph.replaceFile(inbox, bytes);

  Uint8List? get bytes => switch (graph.lookup(inbox)) {
    final item? => Uint8List.fromList(item.bytes),
    null => null,
  };

  /// The entries Noted shows for the inbox as it is on OneDrive.
  List<InboxEntry> get entries => InboxFile.parse(bytes!, adopted: true).entries;
  List<String> get texts => [for (final e in entries) e.body.trim()];

  InboxReceipt? receipt(String id, {Client? of}) => bench.store.state.filings[(of ?? ai).connectionId]?[id];

  /// What the access log says of each filing, in order.
  List<String> get logged => [
    for (final line in File('${bench.dataPath}/${AccessLog.fileName}').readAsLinesSync())
      if (jsonDecode(line) case {'tool': 'file_to_inbox', 'outcome': final String outcome}) outcome,
  ];

  /// Starts the server anew on the same data folder, with its disk as good as new.
  Future<void> restart() async {
    await bench.restart();
    owner = Owner(bench);
    await owner.signIn();
  }

  /// Ends everything. The fake server fails here when anything but an `Inbox.md`
  /// was written.
  Future<void> close() async {
    await bench.dispose();
    await microsoft.close();
  }
}

/// An inbox with an entry of the user's for each of [texts], as Noted reads it.
Uint8List inboxWith(List<String> texts) => Uint8List.fromList([
  ...inboxNewFileBytes(),
  for (final (i, text) in texts.indexed) ...utf8.encode('\n## 2026-12-0${i + 1}T08:00:00Z · Phone\n$text\n'),
]);

/// [bytes] with one more entry after them.
Uint8List withEntry(List<int> bytes, String text) =>
    Uint8List.fromList([...bytes, ...utf8.encode('\n## 2026-12-09T08:00:00Z · Phone\n$text\n')]);

/// The file of an open binder without pages of its own.
List<int> binderFile(String id, String title) =>
    utf8.encode(Binder.create(id: id, title: title, color: binderPalette.first).withAiAccess(AiAccess.open).write());
