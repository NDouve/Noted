// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:dart_mcp/stdio.dart';
import 'package:flutter_test/flutter_test.dart' show addTearDown, expect;
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/src/storage/exclusive_publish.dart' show folderIdentity;
import 'package:noted_mcp/noted_mcp.dart';

import 'ai_test.dart' show FakeNoted;
import 'closed_test.dart' show codeOf, readLog, token, writeStore;
import 'fixture.dart';

/// The project phrase of a bound binder in these tests.
const String phrase = 'quiet harbour 41';

const String idTrips = '3300000000000001';
const String idTaxes = '3300000000000002';
const String idWriterA = '3300000000000003';
const String idWriterB = '3300000000000004';
const String idSteward = '3300000000000005';

const String aiPage = 'd300000000000001'; // Open, in Trips: the AI box aiT
const String linkPage = 'd300000000000002'; // Open, in Trips: links into Taxes

/// The fixture's binders with the user's grants, saved names and codes, and the
/// server that reads them. Trips is Open with one Privileged and one Guarded
/// page; Taxes is Privileged; Bare is Guarded; Vault is locked. Scratch folders
/// only.
final class LocalBench {
  LocalBench() {
    addTearDown(() => root.deleteSync(recursive: true));
    final small = const Bounds(0, 0, 100, 40);
    void save(String binder, NotedPage p) => File('${folder(binder)}/${p.id}.canvas').writeAsStringSync(writePage(p));
    save('Trips', page(aiPage, 'Trip helper', nodes: [box('aiT', aiBoxTypeId, aiBoxData('heron from T'), small)]));
    save(
      'Trips',
      page(
        linkPage,
        'Trip links',
        nodes: [box('lnk', 'noted.note', richNote(linkedOff: Ids.privBinderPage, linkedOn: Ids.binderPage), small)],
      ),
    );
    final hidden = File('${folder('Trips')}/${Ids.binderGuarded}.canvas');
    final guarded = readPage(hidden.readAsStringSync());
    hidden.writeAsStringSync(
      writePage(guarded.insertNode(box('aiX', aiBoxTypeId, aiBoxData('heron guarded'), const Bounds(0, 100, 100, 40)))),
    );
    final taxes = File('${folder('Taxes')}/${Ids.privBinderPage}.canvas');
    final tax = readPage(taxes.readAsStringSync());
    taxes.writeAsStringSync(
      writePage(tax.insertNode(box('aiU', aiBoxTypeId, aiBoxData('heron of taxes'), const Bounds(0, 100, 100, 40)))),
    );
    codes();
    names({trips: idTrips, taxes_: idTaxes});
  }

  final Directory root = Directory(Directory.systemTemp.createTempSync('noted_mcp_grants').resolveSymbolicLinksSync());
  late final Directory data = writeFixture(root);
  late final Directory aliasDir = Directory('${root.path}/names')..createSync();
  late NotedMcpServer server;
  final String salt = newProjectSalt();
  int derived = 0, _revision = 0, _aside = 0;

  /// Called in a write while Noted is closed, with the number of its try: before
  /// it takes the running lock, and before it replaces the file.
  void Function(int attempt)? beforeHold, beforeReplace;

  /// Called at each step of a rollover while Noted is closed.
  void Function(String step)? rolloverStep;
  void Function(String step, ClosedWriter writer)? rolloverWriter;

  /// Every answer so far, for what must never be in one.
  final List<String> answers = [];

  String folder(String binder) {
    data;
    return '${root.path}${Platform.pathSeparator}$binder';
  }

  String idOf(String binder) => switch (binder) {
    'Vault' => '${(jsonDecode(File('${folder(binder)}/$binderFileName').readAsStringSync()) as Map)['id']}',
    _ => Binder.parse(File('${folder(binder)}/$binderFileName').readAsStringSync()).id,
  };

  /// The name setup gives the Reader code of a binder.
  String get trips => localReaderAlias('33000000000000a1');
  String get taxes_ => localReaderAlias('33000000000000a2');

  File get grantsFile => File('${aliasDir.path}/$localGrantsFileName');

  LocalGrantBinding binding(LocalGrantFallback fallback) {
    final own = newProjectSalt();
    return LocalGrantBinding(own, projectKeyHash(deriveProjectKey(phrase, salt, iterations: 1), own), fallback);
  }

  LocalGrant grant(String binder, {LocalGrantFallback? fallback, String? identity, bool file = false}) => LocalGrant(
    binderId: idOf(binder),
    folderId: folder(binder),
    identity: identity ?? folderIdentity(folder(binder))!,
    permission: file ? LocalGrantPermission.readAndFile : LocalGrantPermission.read,
    readerAlias: binder == 'Taxes' ? taxes_ : trips,
    binding: fallback == null ? null : binding(fallback),
  );

  /// Of the set last published.
  String get revision => '$_revision'.padLeft(43, 'r');

  /// Publishes [grants] as the whole set, with a new revision.
  void choose(List<LocalGrant> grants) => grantsFile.writeAsStringSync(
    LocalGrants(revision: (++_revision, revision).$2, salt: salt, grants: grants).write(),
  );

  /// The saved codes: the two Reader codes, and [more]. [boxes] as the store has them.
  void codes({List<AiCode>? readers, List<AiCode> more = const [], Map<String, Object?> boxes = const {}}) => writeStore(data, [
    ...readers ??
        [
          codeOf(idTrips, AiCodeTarget.binder(idOf('Trips'))),
          codeOf(idTaxes, AiCodeTarget.binder(idOf('Taxes'))),
        ],
    ...more,
  ], boxes);

  /// Saves [names] (name to code id), and nothing else.
  void names(Map<String, String> names) => File('${aliasDir.path}/$aiAliasFileName').writeAsStringSync(
    jsonEncode({
      'format': 1,
      'aliases': {
        for (final e in names.entries) e.key: {'code': token(e.value), 'created': '2026-01-01T00:00:00Z'},
      },
    }),
  );

  /// Puts a steward on [pageId] of [binder] with the Organize code [code],
  /// approved here, also for writes while Noted is closed.
  void steward(String binder, String pageId, String code) {
    final entry = StewardCode.entry(
      id: code,
      label: 'Steward',
      hash: aiKeyHash(token(code).split('_').last),
      created: DateTime.utc(2026),
      binder: idOf(binder),
      box: 'stw',
    );
    final f = File('${folder(binder)}/$pageId.canvas');
    f.writeAsStringSync(
      writePage(
        readPage(f.readAsStringSync()).insertNode(
          BoxRecord.create(
            id: 'stw',
            typeId: stewardBoxTypeId,
            dataVersion: 1,
            bounds: const Bounds(0, 200, 300, 100),
            data: RawJson.encode(StewardBoxData.empty().withClosedWrites(true).withCode(entry).json),
            snapshotText: '',
            rev: 'r-stw',
          ),
        ),
      ),
    );
    final store = File('${data.path}/ai-access.json');
    final m = jsonDecode(store.readAsStringSync()) as Map<String, Object?>;
    m['stewardApprovals'] = [
      {
        'code': code,
        'binder': idOf(binder),
        'box': 'stw',
        'approved': '2026-01-02T00:00:00.000Z',
        'grantedUnder': {'closedWrites': true},
        'autoCommitConfirmed': <Object?>[],
        'levelsConfirmed': <Object?>[],
      },
    ];
    store.writeAsStringSync(jsonEncode(m));
  }

  /// Takes [binder] out of the folders Noted lists, as if it had never been there.
  void unlist(String binder) => _binders((l) => l.where((p) => !p.endsWith(binder)).toList());

  void list(String path) => _binders((l) => [...l, path]);

  /// Puts another folder with the same files where [binder]'s folder is, as a
  /// sync might. The one that was there is kept beside it.
  void replaceFolder(String binder) {
    final path = folder(binder);
    final aside = Directory(path).renameSync('$path aside ${++_aside}');
    Directory(path).createSync();
    for (final f in aside.listSync().whereType<File>()) {
      f.copySync('$path${Platform.pathSeparator}${f.uri.pathSegments.last}');
    }
  }

  /// Lists [path] as a folder of pages, beside what else it is listed as.
  void listAlone(String path) {
    final f = File('${data.path}/binders.json');
    final m = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
    m['standaloneFolders'] = [...?(m['standaloneFolders'] as List?), path];
    f.writeAsStringSync(jsonEncode(m));
  }
  void _binders(List<String> Function(List<String> l) change) {
    final f = File('${data.path}/binders.json');
    final m = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
    m['binders'] = change((m['binders']! as List).cast<String>());
    f.writeAsStringSync(jsonEncode(m));
  }

  /// The next call goes to a new server over the same files, as after a restart.
  void restart() => _connection = null;

  Future<ServerConnection>? _connection;

  Future<ServerConnection> connect() => _connection ??= () async {
    final toServer = StreamController<List<int>>();
    final toClient = StreamController<List<int>>();
    server = NotedMcpServer(
      stdioChannel(input: toServer.stream, output: toClient.sink),
      dataDir: data,
      aliasDir: aliasDir,
      toolboxForTest: NotedToolbox(
        data,
        session: 's',
        greetingTimeout: const Duration(milliseconds: 500),
        responseTimeout: const Duration(seconds: 2),
        beforeClosedHold: (n) async => beforeHold?.call(n),
        beforeClosedReplace: (n) async => beforeReplace?.call(n),
        closedRolloverSeam: (step, writer) async {
          rolloverStep?.call(step);
          rolloverWriter?.call(step, writer);
        },
      ),
      deriveKey: (phrase, salt) async {
        derived++;
        return deriveProjectKey(phrase, salt, iterations: 1);
      },
    );
    final client = MCPClient(Implementation(name: 'test client', version: '0.0.1'));
    final connection = client.connectServer(stdioChannel(input: toClient.stream, output: toServer.sink));
    await connection.initialize(
      InitializeRequest(
        protocolVersion: ProtocolVersion.latestSupported,
        capabilities: client.capabilities,
        clientInfo: client.implementation,
      ),
    );
    connection.notifyInitialized();
    addTearDown(() async {
      await toServer.close();
      await toClient.close();
    });
    return connection;
  }();

  Future<({String text, bool error})> call(String tool, [Map<String, Object?> args = const {}]) async {
    final r = await (await connect()).callTool(CallToolRequest(name: tool, arguments: args));
    final text = r.content.whereType<TextContent>().map((c) => c.text).join('\n');
    answers.add(text);
    return (text: text, error: r.isError == true);
  }

  Future<Set<String>> listed([Map<String, Object?> args = const {}]) async {
    final r = await call('list_pages', args);
    return {for (final p in (jsonDecode(r.text) as Map)['pages'] as List) (p as Map)['id'] as String};
  }

  Future<FakeNoted> run(
    FutureOr<String?> Function(AiLinkRequest) answer, {
    List<String> features = const [aiLinkFeatureAlias, aiLinkFeatureGrants],
  }) async {
    final f = await FakeNoted.start(data, features: features);
    f.answer = answer;
    addTearDown(() async {
      await f.close();
      final file = File('${data.path}/$aiLinkFileName');
      if (file.existsSync()) file.deleteSync();
    });
    return f;
  }

  List<AiMcpLogEntry> get log => readLog(data);

  String get rawLog {
    final f = File('${data.path}/$aiMcpLogFileName');
    return f.existsSync() ? f.readAsStringSync() : '';
  }

  String fileOf(String binder, String id) => File('${folder(binder)}/$id.canvas').readAsStringSync();

  /// Every tool aimed at one binder: its [page], [box] and AI box [aiBox].
  /// [auth] is added to each call.
  Future<Map<String, ({String text, bool error})>> everyTool({
    required String page,
    required String box,
    required String aiBox,
    String word = 'zebra',
    String binder = 'Trips',
    Map<String, Object?> auth = const {},
  }) async {
    final calls = [
      ('list_pages', <String, Object?>{}),
      ('read_page', {'page_id': page}),
      ('read_page', {'page_id': linkPage}),
      ('read_box', {'box_id': box}),
      ('read_box', {'box_id': aiBox, 'page_id': page}),
      ('search', {'query': word}),
      ('search', {'query': 'heron'}),
      ('list_binder', <String, Object?>{}),
      ('describe_code', <String, Object?>{}),
      ('merge_requests', <String, Object?>{}),
      ('propose_merge', {'request_id': 'r1', 'content': 'x'}),
      ('write_box', {'box_id': aiBox, 'mode': 'append', 'content': 'x'}),
      ('steward_info', <String, Object?>{}),
      ('read_inbox', <String, Object?>{}),
      ('create_box', {'page_id': page, 'content': 'x'}),
      ('create_page', {'title': 'x', 'parent_id': page}),
      ('add_inbox_entry', {'text': 'x', 'type': 'question'}),
      ('update_inbox_entry', {'entry_id': 'e1', 'status': 'filed', 'page_id': page, 'box_id': box}),
      ('request_delete', {'page_id': page, 'box_id': box, 'reason': 'x'}),
      ('rename_page', {'page_id': page, 'title': 'x'}),
      ('set_page_layout', {'page_id': page, 'layout': 'managed'}),
      ('move_page', {'page_id': page}),
      ('edit_box', {'page_id': page, 'box_id': box, 'content': 'x', 'mode': 'append'}),
      ('move_box', {'page_id': page, 'box_id': box, 'x': '1', 'y': '1'}),
      ('rollover_box', {'page_id': page, 'box_id': box, 'reason': 'x', 'archive_page': page}),
      ('file_to_inbox', {'entry_id': 'every-1', 'text': 'x', 'binder': binder}),
      (
        'request_writer_code',
        {'page_id': page, 'box_id': aiBox, 'alias': 'x', 'label': 'x', 'permission': 'append', 'closed_writes': false},
      ),
    ];
    final tools = (await (await connect()).listTools()).tools;
    expect({for (final (tool, _) in calls) tool}, {for (final t in tools) t.name}, reason: 'every tool is called');
    // The keys name no binder: tests look for its name in all of this.
    return {for (final (tool, args) in calls) '$tool ${{...args}..remove('binder')}': await call(tool, {...args, ...auth})};
  }
}
