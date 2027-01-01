// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:dart_mcp/stdio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugPublishAsAndroid, nonLinkPublisher;
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show readLog, token;
import 'fixture.dart';
import 'running_lock.dart';

// The steward's closed writes against the other actors on the same files
// (design 2026-12-06-lane-steward, "Every actor on the same files" and
// "Races"; 0239, 0241): a sync client's file at the new page's name (the file
// arriving between the check and the publish is in closed_writer_create_test),
// Noted starting during a hold, and a second server
// process writing the same page.

const _id = '3200000000000001';
const _key = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ';

void main() {
  late Directory root;
  late Directory data;
  late String trips;
  late String binderId;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_steward_races');
    data = writeFixture(root);
    trips = '${root.path}/Trips';
    binderId = Binder.parse(File('$trips/$binderFileName').readAsStringSync()).id;
  });
  tearDown(() => root.deleteSync(recursive: true));

  String pagePath(String id) => '$trips/$id.canvas';

  // The steward box and the inbox on the binder's Open page, one code, closed
  // writes on and approved here under that.
  void install() {
    final data0 = StewardBoxData.empty().withClosedWrites(true).withCode(
      StewardCode.entry(
        id: _id,
        label: 'Steward',
        hash: aiKeyHash(_key),
        created: DateTime.utc(2026, 1, 1),
        binder: binderId,
        box: 'stw',
      ),
    );
    final steward = BoxRecord.create(
      id: 'stw',
      typeId: stewardBoxTypeId,
      dataVersion: 1,
      bounds: const Bounds(0, 200, 300, 100),
      data: RawJson.encode(data0.json),
      snapshotText: '',
      rev: 'r-stw',
    );
    final inbox = BoxRecord.create(
      id: 'inb',
      typeId: stewardInboxTypeId,
      dataVersion: 1,
      bounds: const Bounds(320, 200, 300, 100),
      data: RawJson.encode(StewardInboxData.empty().json),
      snapshotText: '',
      rev: 'r-inb',
    );
    final page = readPage(File(pagePath(Ids.binderPage)).readAsStringSync());
    File(pagePath(Ids.binderPage)).writeAsStringSync(writePage(page.insertNode(steward).insertNode(inbox)));
  }

  void approve() {
    File('${data.path}/ai-access.json').writeAsStringSync(
      jsonEncode({
        'format': 1,
        'codes': <Object?>[],
        'stewardApprovals': [
          {
            'code': _id,
            'binder': binderId,
            'box': 'stw',
            'approved': '2026-01-02T00:00:00.000Z',
            'grantedUnder': {'closedWrites': true},
            'autoCommitConfirmed': <Object?>[],
          },
        ],
      }),
    );
  }

  setUp(() {
    install();
    approve();
  });

  Map<String, Object?> json(ToolOutput o) => jsonDecode(o.text) as Map<String, Object?>;

  List<String> strays() => [
    for (final f in Directory(trips).listSync())
      if (f.path.endsWith('.tmp') || f.path.contains('-NOTED-MCP-')) f.path,
  ];

  // The owned note boxes of the page [id] by their text.
  List<String> ownedTexts(String id) => [
    for (final n in readPage(File(pagePath(id)).readAsStringSync()).nodes)
      if (n is BoxRecord && n.typeId == 'noted.note' && n.snapshotText.isNotEmpty) n.snapshotText,
  ];

  group('create collision', () {
    const taken = 'c0c0c0c0c0c0c0c0';
    const free = 'd0d0d0d0d0d0d0d0';

    // create_page, whose new ids come from [ids] (the last one repeats).
    Future<AiLinkResponse> createPage(List<String> ids) async {
      var next = 0;
      final a = ClosedAccess(data, app: 'Test App', newPageIdForTest: () => ids[next < ids.length - 1 ? next++ : next]);
      return (await a.steward(token(_id), 'create_page', {'title': 'Fresh'})).response!;
    }

    test('a file already at the new page\'s name stays as it was; the page is made under another id', () async {
      File('$trips/$taken.canvas').writeAsStringSync('theirs, written by a sync client');
      final r = await createPage([taken, free]);
      expect(r, isA<AiLinkStewardDone>(), reason: '$r');
      expect((r as AiLinkStewardDone).result['page'], free);
      expect(File('$trips/$taken.canvas').readAsStringSync(), 'theirs, written by a sync client');
      expect(readPage(File(pagePath(free)).readAsStringSync()).meta.title, 'Fresh');
      expect(strays(), isEmpty);
    });

    for (final throws in [true, false]) {
      test('a new page whose publish lands and then ${throws ? 'fails' : 'finds it there'} is made once', () async {
        addTearDown(() {
          debugPublishAsAndroid = null;
          nonLinkPublisher = null;
        });
        debugPublishAsAndroid = true;
        nonLinkPublisher = (from, to, hook, {bool retainLink = false}) {
          hook?.call();
          File(from).renameSync(to);
          return throws ? throw const FileSystemException('lost', null, OSError('', 64)) : false;
        };
        final r = await createPage([taken, free]);
        if (throws) {
          expect(linkErrorOutput(r as AiLinkError).text, aiPublicationUnsureText);
        } else {
          expect(r, isA<AiLinkStewardDone>(), reason: '$r');
          expect((r as AiLinkStewardDone).result['page'], taken);
        }
        expect(readPage(File(pagePath(taken)).readAsStringSync()).meta.title, 'Fresh');
        expect(File(pagePath(free)).existsSync(), isFalse, reason: 'no second page');
        expect(strays(), isEmpty);
      });
    }

    test('a name taken at the retry too is refused busy: nothing is overwritten and no file is left over', () async {
      File('$trips/$taken.canvas').writeAsStringSync('theirs, written by a sync client');
      final before = Directory(trips).listSync().length;
      final r = await createPage([taken]);
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).code, AiLinkCode.busy);
      expect(File('$trips/$taken.canvas').readAsStringSync(), 'theirs, written by a sync client');
      expect(Directory(trips).listSync().length, before);
    });
  });

  // The publish of a page fails after the last check: the answer says that nothing
  // was changed only when that is certain.
  group('a failed publish', () {
    // A code that says the system refused the file, and one that says nothing.
    final refused = Platform.isWindows ? 5 : 13;
    const unknown = 64;

    // Every publish of a new page text [installs] it or not, then fails with [code].
    void failWith(int code, {required bool installs}) {
      debugPublishAsAndroid = true;
      nonLinkPublisher = (from, to, hook, {retainLink = false}) {
        hook?.call();
        final ours = from.endsWith('.tmp') && to.endsWith('.canvas');
        if (ours && !installs) throw FileSystemException('refused', to, OSError('', code));
        if (File(to).existsSync()) return false;
        File(from).renameSync(to);
        if (ours) throw FileSystemException('late', to, OSError('', code));
        return true;
      };
    }

    tearDown(() {
      debugPublishAsAndroid = null;
      nonLinkPublisher = null;
    });

    const id = 'c0c0c0c0c0c0c0c0';
    Future<AiLinkError> failed(String op) async {
      final a = ClosedAccess(data, app: 'Test App', newPageIdForTest: () => id);
      final args = op == 'create_page' ? {'title': 'Fresh'} : {'page_id': Ids.binderPriv, 'content': 'one write'};
      final r = (await a.steward(token(_id), op, args)).response;
      expect(r, isA<AiLinkError>(), reason: '$r');
      return r! as AiLinkError;
    }

    bool landed(String op) => op == 'create_page' ? File(pagePath(id)).existsSync() : ownedTexts(Ids.binderPriv).contains('one write');

    for (final op in ['create_page', 'create_box']) {
      for (final code in [refused, unknown]) {
        test('$op: the page is installed, then the publish fails (${code == refused ? 'refused' : 'unknown'}): it may have been saved', () async {
          failWith(code, installs: true);
          final e = await failed(op);
          expect(landed(op), isTrue);
          expect(linkErrorOutput(e).text, aiPublicationUnsureText);
        });
      }

      test('$op: an error that does not say whether the page was installed: it may have been saved', () async {
        failWith(unknown, installs: false);
        final e = await failed(op);
        expect(landed(op), isFalse);
        expect(linkErrorOutput(e).text, aiPublicationUnsureText);
      });

      test('$op: the system refuses the page: nothing was changed', () async {
        final before = File(pagePath(Ids.binderPriv)).readAsStringSync();
        failWith(refused, installs: false);
        final e = await failed(op);
        expect(landed(op), isFalse);
        expect(File(pagePath(Ids.binderPriv)).readAsStringSync(), before);
        expect(e.code, AiLinkCode.saveFailed);
        expect(linkErrorOutput(e).text, contains('Nothing was changed'));
      });
    }
  });

  group('Noted starting during a hold', () {
    test('the app waits for the lock until the write has landed: one write, and the file is what the app then sees', () async {
      // The lock helper compiled and tried once, so each try below is quick.
      await (await RunningLock.hold(data)).release();
      Future<RunningLock>? starting;
      bool? appGotLockDuringHold;
      final toolbox = NotedToolbox(
        data,
        session: 's',
        app: 'Test App',
        greetingTimeout: const Duration(milliseconds: 500),
        responseTimeout: const Duration(seconds: 5),
        closedHoldLimit: const Duration(seconds: 60),
        beforeClosedReplace: (_) async {
          // Noted starting: it tries for the exclusive lock, again and again
          // (its waiting screen), from another process.
          starting ??= () async {
            while (true) {
              try {
                return await RunningLock.hold(data);
              } on Object {
                await Future<void>.delayed(const Duration(milliseconds: 50));
              }
            }
          }();
          var got = false;
          unawaited(starting!.then((_) => got = true));
          await Future<void>.delayed(const Duration(milliseconds: 3000));
          appGotLockDuringHold = got;
        },
      );
      final out = await toolbox.steward('create_box', code: token(_id), args: {'page_id': Ids.binderPriv, 'content': 'one write'});
      expect(out.isError, isFalse, reason: out.text);
      expect(appGotLockDuringHold, isFalse, reason: 'the running lock is refused while the write is paused');
      final after = File(pagePath(Ids.binderPriv)).readAsBytesSync();
      final app = await starting!.timeout(const Duration(seconds: 30));
      expect(app, isNotNull, reason: 'the app gets the lock once the hold is gone');
      expect(File(pagePath(Ids.binderPriv)).readAsBytesSync(), after, reason: 'the file is as the write left it when the app starts');
      expect(ownedTexts(Ids.binderPriv).where((t) => t == 'one write'), hasLength(1), reason: 'not lost, not doubled');
      expect(readLog(data).where((e) => e.op == 'steward_create_box'), hasLength(1));
      expect(strays(), isEmpty);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('two server processes', () {
    test('a second process writes the same page while the first waits to publish: both boxes land, neither overwrites the other', () async {
      final process = await Process.start('dart', ['run', 'bin/noted_mcp.dart', '--data-dir', data.path, '--alias-dir', '${data.path}/no-aliases'], runInShell: true);
      // Started through the shell: on Windows kill() would end only cmd.exe, so end
      // the whole tree there.
      addTearDown(() {
        if (Platform.isWindows) {
          Process.runSync('taskkill', ['/PID', '${process.pid}', '/T', '/F']);
        } else {
          process.kill();
        }
      });
      final client = MCPClient(Implementation(name: 'test client', version: '0.0.1'));
      final server = client.connectServer(stdioChannel(input: process.stdout, output: process.stdin));
      await server
          .initialize(
            InitializeRequest(
              protocolVersion: ProtocolVersion.latestSupported,
              capabilities: client.capabilities,
              clientInfo: client.implementation,
            ),
          )
          .timeout(const Duration(seconds: 90));
      server.notifyInitialized();

      CallToolResult? other;
      final first = NotedToolbox(
        data,
        session: 's',
        app: 'Test App',
        greetingTimeout: const Duration(milliseconds: 500),
        responseTimeout: const Duration(seconds: 5),
        closedHoldLimit: const Duration(seconds: 60),
        beforeClosedReplace: (attempt) async {
          if (attempt != 0) return;
          // The first has read the page and holds the lock (shared); the other
          // process takes its own shared hold and publishes first.
          other = await server.callTool(
            CallToolRequest(
              name: 'create_box',
              arguments: {'code': token(_id), 'page_id': Ids.binderPriv, 'content': 'from the other process'},
            ),
          );
        },
      );
      final mine = await first.steward('create_box', code: token(_id), args: {'page_id': Ids.binderPriv, 'content': 'from this process'});
      await server.shutdown();
      expect((other!.content.single as TextContent).text, isNot(contains('"error"')));
      expect(other!.isError, isNot(true), reason: (other!.content.single as TextContent).text);
      expect(mine.isError, isFalse, reason: mine.text);
      expect(json(mine)['box'], isNotNull);
      expect(ownedTexts(Ids.binderPriv), containsAll(['from the other process', 'from this process']));
      expect(ownedTexts(Ids.binderPriv).where((t) => t.startsWith('from ')), hasLength(2));
      expect(strays(), isEmpty);
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}
