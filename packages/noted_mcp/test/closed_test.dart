// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart' show conflictCopyOriginalNames, sweepAsideFiles;
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessAbi, debugResetDataless;
import 'package:noted_core/src/storage/drop_verified.dart' show noStampsHere, verifiedSuffix;
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugFileIdError, debugPublishAsAndroid, nonLinkPublisher, publicationStamp, publishExclusive;
import 'package:noted_mcp/noted_mcp.dart';

import 'ai_test.dart' show FakeNoted;
import 'fixture.dart';
import 'running_lock.dart';

// Code-based reads and writes while Noted is not running: the server checks
// the code against the saved ai-access.json, logs every request, and writes an
// AI box straight into its page file only when the box allows it.

const _key = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'; // 43 characters
String token(String id) => 'noted_${id}_$_key';

const idWriter = '3000000000000001';
const idReader = '3000000000000002';
const idPageCode = '3000000000000003';
const idBinderCode = '3000000000000004';
const idGuardedBox = '3000000000000005';

const approveText = 'Approve this code in Noted first. Open Noted: it will ask you.';

AiCode codeOf(
  String id,
  AiCodeTarget target, {
  String role = 'reader',
  bool approved = true,
  DateTime? expires,
  String label = 'Test chat',
  DateTime? revoked,
}) => AiCode(
  revoked: revoked,
  id: id,
  target: target,
  roleName: role,
  label: label,
  hash: aiKeyHash(_key),
  created: DateTime.utc(2026, 1, 1),
  approved: approved ? DateTime.utc(2026, 1, 2) : null,
  expires: expires,
);

void writeStore(Directory data, List<AiCode> codes, [Map<String, Object?> boxes = const {}]) {
  File('${data.path}/ai-access.json').writeAsStringSync(
    jsonEncode({
      'format': 1,
      'codes': [for (final c in codes) c.toJson()],
      'boxes': boxes,
    }),
  );
}

List<AiMcpLogEntry> readLog(Directory data) {
  final f = File('${data.path}/$aiMcpLogFileName');
  return f.existsSync() ? parseAiMcpLog(f.readAsStringSync()) : [];
}

/// The access log as one no line can be written to: a folder has its name.
void blockLog(Directory data) {
  final f = File('${data.path}/$aiMcpLogFileName');
  if (f.existsSync()) f.deleteSync();
  Directory(f.path).createSync();
}

/// How the answer starts when Noted can't be told to ask: never "it will ask you".
const askLater = 'Noted is busy';

/// The dropped aside as the writer sees it: its synchronous read runs [onRead],
/// then fails as a lock does; the rest is forwarded.
class _HeldFile implements File {
  _HeldFile(this._f, this.onRead);

  final File _f;
  final void Function() onRead;

  @override
  String get path => _f.path;

  @override
  Future<FileStat> stat() => _f.stat();

  @override
  Future<Uint8List> readAsBytes() => _f.readAsBytes();

  @override
  Uint8List readAsBytesSync() {
    onRead();
    throw const FileSystemException('injected hold');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

/// The page file as the writer sees it: the system refuses its move aside.
class DeniedFile extends _HeldFile {
  DeniedFile(File f, this.code) : super(f, () {});

  final int code;
  static int renames = 0;

  @override
  File get absolute => _f.absolute;

  @override
  Future<String> resolveSymbolicLinks() => _f.resolveSymbolicLinks();

  @override
  String resolveSymbolicLinksSync() => _f.resolveSymbolicLinksSync();

  @override
  Directory get parent => _f.parent;

  @override
  FileStat statSync() => _f.statSync();

  @override
  Uint8List readAsBytesSync() => _f.readAsBytesSync();

  @override
  Future<File> rename(String newPath) async {
    renames++;
    throw FileSystemException('denied', path, OSError('', code));
  }
}

/// A page file another program holds: each synchronous read fails while [fail]
/// says so.
class _BusyPage extends _HeldFile {
  _BusyPage(File f, this.fail) : super(f, () {});

  final bool Function() fail;

  @override
  FileStat statSync() => _f.statSync();

  @override
  Uint8List readAsBytesSync() => fail() ? super.readAsBytesSync() : _f.readAsBytesSync();
}

void main() {
  late Directory root;
  late Directory data;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_closed');
    data = writeFixture(root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  NotedToolbox toolbox({
    String? app = 'Test App 1.2',
    Future<void> Function(int attempt)? beforeReplace,
    Future<void> Function(int attempt)? beforeRead,
  }) => NotedToolbox(
    data,
    session: 's',
    app: app,
    greetingTimeout: const Duration(milliseconds: 500),
    responseTimeout: const Duration(seconds: 5),
    beforeClosedReplace: beforeReplace,
    beforeClosedRead: beforeRead,
  );

  String aiOpenPath() => '${data.path}/pages/${Ids.aiOpen}.canvas';

  // The page file text with box [id]'s record cut out: what a write must leave
  // exactly as it was.
  String outside(String text, String id) {
    final nodes = JsonSpanReader.objectEntrySpans(text).firstWhere((e) => e.$1 == 'nodes');
    final array = text.substring(nodes.$2, nodes.$3);
    for (final (s, e) in JsonSpanReader.arrayItemSpans(array)) {
      if (array.substring(s, e).contains('"id":"$id"')) {
        return text.replaceRange(nodes.$2 + s, nodes.$2 + e, '');
      }
    }
    fail('box $id not in the file');
  }

  BoxRecord boxIn(String path, String id) =>
      readPage(File(path).readAsStringSync()).node(id)! as BoxRecord;

  AiCode writer({String box = 'aiA', String page = Ids.aiOpen, bool approved = true, DateTime? expires}) =>
      codeOf(idWriter, AiCodeTarget.box(box, page: page), role: 'writer', approved: approved, expires: expires);

  Map<String, Object?> allowClosed([String permission = 'append', String box = 'aiA']) => {
    box: {'closedWrites': true, 'writerPermission': permission},
  };

  Future<void> expectNothingChanged(String path, String before) async {
    expect(File(path).readAsStringSync(), before);
    final stray = [
      for (final f in File(path).parent.listSync())
        if (f.path.endsWith('.tmp')) f.path,
    ];
    expect(stray, isEmpty);
  }

  group('closed reads', () {
    test('a Reader box code reads that box only, with nothing about its page, and the read is logged', () async {
      writeStore(data, [codeOf(idReader, const AiCodeTarget.box('aiG', page: Ids.aiGuarded))]);
      final out = await toolbox().readBox('aiG', code: token(idReader));
      expect(out.isError, isFalse);
      expect(out.text, startsWith('**ai** · box `aiG`'));
      expect(out.text, contains('okapi guarded box'));
      expect(out.text, contains('<ai-written>'));
      expect(out.text, isNot(contains('Guarded AI')));
      expect(out.text, isNot(contains(Ids.aiGuarded)));
      expect(out.text, isNot(contains(secret)));
      final log = readLog(data);
      expect(log, hasLength(1));
      expect(log.single.result, 'ok');
      expect(log.single.op, 'read_box');
      expect(log.single.code, idReader);
      expect(log.single.target.kind, AiCodeTargetKind.box);
      expect(log.single.target.id, 'aiG');
      expect(log.single.target.page, Ids.aiGuarded);
      expect(log.single.app, 'Test App 1.2');
      expect(log.single.label, 'Test chat');
    });

    test('a box code finds the box when it moved to another page, and is refused for other boxes and tools', () async {
      writeStore(data, [codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.public))]);
      final t = toolbox();
      expect((await t.readBox('aiA', code: token(idReader))).text, contains('okapi from A'));
      expect((await t.readBox('aiB', code: token(idReader))).text, startsWith('No such box'));
      for (final out in [
        await t.listPages(code: token(idReader)),
        await t.readPage(Ids.aiOpen, code: token(idReader)),
        await t.search('okapi', code: token(idReader)),
      ]) {
        expect(out.isError, isTrue);
        expect(out.text, contains('box code'));
        expect(out.text, isNot(contains('Open AI')));
      }
      expect([for (final e in readLog(data)) e.result], ['ok', 'wrong_role', 'wrong_role', 'wrong_role'], reason: 'another box id is no_box and not logged');
    });

    test('a search that is refused for its query asks for no grant, so nothing is logged', () async {
      writeStore(data, [codeOf(idPageCode, const AiCodeTarget.page(Ids.priv))]);
      final t = toolbox();
      expect((await t.search('giraffe', code: token(idPageCode))).isError, isFalse);
      expect([for (final e in readLog(data)) (e.op, e.result)], [('search', 'ok')]);
      for (final (query, text) in refusedSearches) {
        expect(await t.search(query, code: token(idPageCode)), (text: text, isError: true));
        expect(readLog(data), hasLength(1), reason: text);
      }
    });

    test('a read_box that is refused for its range asks for no grant, so nothing is logged', () async {
      writeStore(data, [codeOf(idPageCode, const AiCodeTarget.page(Ids.priv))]);
      final t = toolbox();
      for (final range in refusedRanges) {
        // Whether the box is there, and has ranges, isn't looked at.
        for (final id in ['n8', 'nowhere']) {
          expect(await t.readBox(id, range: range, code: token(idPageCode)), (text: refusedRangeText, isError: true), reason: range);
          expect(await t.readBox(id, range: range), (text: refusedRangeText, isError: true), reason: range);
        }
      }
      expect(readLog(data), isEmpty);
      // One of the right form needs the box.
      expect(await t.readBox('n8', range: 'Budget!A1', code: token(idPageCode)), (text: noRangesText, isError: true));
      expect(readLog(data), hasLength(1));
    });

    test('a box in a locked binder is reachable by its box code', () async {
      writeStore(data, [codeOf(idReader, const AiCodeTarget.box('aiV', page: Ids.aiLocked))]);
      expect((await toolbox().readBox('aiV', code: token(idReader))).text, contains('okapi vault box'));
    });

    test('a page code reads the Privileged pages it covers, minus Guarded ones; Open pages stay readable', () async {
      writeStore(data, [codeOf(idPageCode, const AiCodeTarget.page(Ids.priv))]);
      final t = toolbox();
      final list = await t.listPages(code: token(idPageCode));
      final ids = {for (final p in (jsonDecode(list.text)['pages'] as List).cast<Map<String, Object?>>()) p['id']};
      expect(ids, {...openIds, Ids.priv, Ids.privChild, Ids.privLoose});
      expect((await t.readPage(Ids.priv, code: token(idPageCode))).text, contains('giraffe privileged text'));
      expect((await t.readPage(Ids.privTight, code: token(idPageCode))).text, noSuchPage(Ids.privTight));
      expect((await t.readPage(Ids.privBinderPage, code: token(idPageCode))).text, noSuchPage(Ids.privBinderPage));
      expect((await t.readPage(Ids.priv)).text, noSuchPage(Ids.priv), reason: 'no code, no Privileged page');
      expect((await t.readBox('n8', code: token(idPageCode))).text, contains('giraffe'));
      final hits = jsonDecode((await t.search('giraffe', code: token(idPageCode))).text)['results'] as List;
      expect(hits.map((r) => (r as Map)['id']), [Ids.priv]);
      expect(readLog(data).every((e) => e.result == 'ok' && e.code == idPageCode), isTrue);
      expect({for (final e in readLog(data)) e.op}, {'list_pages', 'read_page', 'read_box', 'search'});
    });

    test('a binder code reads the binder\'s Privileged pages, not another binder or a locked one', () async {
      final taxes = Binder.parse(File('${root.path}/Taxes/$binderFileName').readAsStringSync());
      writeStore(data, [codeOf(idBinderCode, AiCodeTarget.binder(taxes.id))]);
      final t = toolbox();
      expect((await t.readPage(Ids.privBinderPage, code: token(idBinderCode))).text, contains('zebra taxes'));
      expect((await t.readPage(Ids.priv, code: token(idBinderCode))).text, noSuchPage(Ids.priv));
      expect((await t.readPage(Ids.locked, code: token(idBinderCode))).text, noSuchPage(Ids.locked));
      // A code for the locked binder reads nothing of it.
      final vault = jsonDecode(File('${root.path}/Vault/$binderFileName').readAsStringSync()) as Map<String, Object?>;
      writeStore(data, [codeOf(idBinderCode, AiCodeTarget.binder('${vault['id']}'))]);
      expect((await t.readPage(Ids.locked, code: token(idBinderCode))).text, noSuchPage(Ids.locked));
      expect((await t.readPage(Ids.aiLocked, code: token(idBinderCode))).text, noSuchPage(Ids.aiLocked));
    });

    test('an unapproved code is refused with the approval message and a pending_approval entry', () async {
      writeStore(data, [
        codeOf(idPageCode, const AiCodeTarget.page(Ids.priv), approved: false),
        codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.aiOpen), approved: false),
      ]);
      final t = toolbox();
      for (final out in [
        await t.readPage(Ids.priv, code: token(idPageCode)),
        await t.listPages(code: token(idPageCode)),
        await t.readBox('aiA', code: token(idReader)),
      ]) {
        expect(out.isError, isTrue);
        expect(out.text, approveText);
        expect(out.text, isNot(contains('giraffe')));
      }
      final log = readLog(data);
      expect(log, hasLength(3));
      expect(log.every((e) => e.isPendingApproval), isTrue);
      expect([for (final e in log) e.code], [idPageCode, idPageCode, idReader]);
    });

    test('an unapproved code whose request cannot be recorded is busy, not told that Noted will ask', () async {
      writeStore(data, [
        codeOf(idPageCode, const AiCodeTarget.page(Ids.priv), approved: false),
        codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.aiOpen), approved: false),
      ]);
      blockLog(data);
      final t = toolbox();
      for (final out in [
        await t.readPage(Ids.priv, code: token(idPageCode)),
        await t.listPages(code: token(idPageCode)),
        await t.readBox('aiA', code: token(idReader)),
      ]) {
        expect(out.isError, isTrue);
        expect(out.text, startsWith(askLater));
      }
    });

    test('an expired code is refused and logged; a revoked, wrong or malformed one is bad_code and not logged', () async {
      writeStore(data, [
        codeOf(idPageCode, const AiCodeTarget.page(Ids.priv), expires: DateTime.utc(2020, 1, 1)),
        codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.aiOpen)),
      ]);
      final t = toolbox();
      final expired = await t.readPage(Ids.priv, code: token(idPageCode));
      expect(expired.text, contains('expired'));
      expect(readLog(data).single.result, 'expired');
      final before = File('${data.path}/$aiMcpLogFileName').readAsStringSync();
      // Not in the store (revoked), a wrong key, and a malformed code.
      for (final c in [token('3999999999999999'), 'noted_${idReader}_${'Z' * 43}', 'noted_junk']) {
        final out = await t.readBox('aiA', code: c);
        expect(out.isError, isTrue);
        expect(out.text, startsWith('The code or alias is not valid'));
        expect(out.text, isNot(contains(c)));
      }
      expect(File('${data.path}/$aiMcpLogFileName').readAsStringSync(), before);
    });

    test('a revoked code that is still in the file is bad_code for reads and writes, and not logged', () async {
      writeStore(
        data,
        [
          codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.aiOpen), revoked: DateTime.utc(2026, 2, 1)),
          codeOf(idPageCode, const AiCodeTarget.page(Ids.priv), revoked: DateTime.utc(2026, 2, 1)),
        ],
        allowClosed(),
      );
      final t = toolbox();
      final box = await t.readBox('aiA', code: token(idReader));
      expect(box.isError, isTrue);
      expect(box.text, startsWith('The code or alias is not valid'));
      final page = await t.readPage(Ids.priv, code: token(idPageCode));
      expect(page.isError, isTrue);
      expect(page.text, startsWith('The code or alias is not valid'));
      expect(File('${data.path}/$aiMcpLogFileName').existsSync(), isFalse);
    });

    test('a store that cannot be read accepts no code and says so', () async {
      File('${data.path}/ai-access.json').writeAsStringSync('{"format": 99');
      final out = await toolbox().readBox('aiA', code: token(idReader));
      expect(out.isError, isTrue);
      expect(out.text, "Noted can't read its codes. Open Noted to fix it.");
    });

    test('a link that greets without the lock is still Noted running: the app decides, nothing is read closed', () async {
      writeStore(data, [codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.aiOpen), approved: false)]);
      final f = await FakeNoted.start(data, holdLock: false);
      addTearDown(() async {
        await f.close();
        File('${data.path}/$aiLinkFileName').deleteSync();
      });
      f.answer = (_) => AiLinkResponse.granted(const AiLinkBoxGrant(box: 'aiA', page: Ids.aiOpen)).encode();
      final out = await toolbox().readBox('aiA', code: token(idReader));
      expect(out.isError, isFalse, reason: 'the unapproved store was not consulted');
      expect(f.requests, hasLength(1), reason: 'the greeting probe sent no code; only the real request did');
      expect(readLog(data), isEmpty);
    });

    test('a role this build does not know grants nothing', () async {
      writeStore(data, [codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.aiOpen), role: 'organize')]);
      final out = await toolbox().readBox('aiA', code: token(idReader));
      expect(out.isError, isTrue);
      expect(readLog(data).single.result, 'wrong_role');
    });

    test('the log holds the code id, never the key, and a clean app name on one line', () async {
      writeStore(data, [codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.aiOpen), label: 'Line\none')]);
      await toolbox(app: 'Evil\nApp\r\n${'x' * 500}').readBox('aiA', code: token(idReader));
      final text = File('${data.path}/$aiMcpLogFileName').readAsStringSync();
      expect(text, isNot(contains(_key)));
      expect(text.trimRight().split('\n'), hasLength(1));
      final e = readLog(data).single;
      expect(e.app, isNot(contains('\n')));
      expect(e.app.length, lessThanOrEqualTo(aiLinkMaxAppLength));
      expect(e.label, isNot(contains('\n')));
    });

    test('log lines are appended: what was there stays byte for byte', () async {
      writeStore(data, [codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.aiOpen))]);
      final log = File('${data.path}/$aiMcpLogFileName');
      const old = '{"not":"an entry"}\nhalf a li\n';
      log.writeAsStringSync(old);
      final t = toolbox();
      await t.readBox('aiA', code: token(idReader));
      final one = log.readAsStringSync();
      expect(one.startsWith(old), isTrue);
      await t.readBox('aiA', code: token(idReader));
      final two = log.readAsStringSync();
      expect(two.startsWith(one), isTrue);
      expect(two.length, greaterThan(one.length));
    });

    test('with Noted running a code read goes to the app, not the saved store', () async {
      writeStore(data, [codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.aiOpen), approved: false)]);
      final f = await FakeNoted.start(data);
      addTearDown(() async {
        await f.close();
        File('${data.path}/$aiLinkFileName').deleteSync();
      });
      f.answer = (_) => AiLinkResponse.granted(const AiLinkBoxGrant(box: 'aiA', page: Ids.aiOpen)).encode();
      final out = await toolbox().readBox('aiA', code: token(idReader));
      expect(out.isError, isFalse, reason: 'the app decides: the unapproved store is not consulted');
      expect(f.requests, hasLength(1));
      expect(readLog(data), isEmpty, reason: 'the app logs it');
    });

    test('a stale link file and a lock file nobody holds count as closed', () async {
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = s.port;
      await s.close();
      File('${data.path}/$aiLinkFileName').writeAsStringSync(jsonEncode({'format': 2, 'port': port, 'pid': 1, 'secret': aiLinkBase64(List.filled(32, 1))}));
      File('${data.path}/$aiRunningLockFileName').writeAsStringSync('');
      writeStore(data, [codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.aiOpen))]);
      expect((await toolbox().readBox('aiA', code: token(idReader))).text, contains('okapi from A'));
      expect(File('${data.path}/$aiRunningLockFileName').readAsStringSync(), '', reason: 'the probe never writes it');
    });

    test('with the lock held and the link down, reads and writes answer busy and nothing is written', () async {
      writeStore(data, [
        codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.aiOpen)),
        writer(),
      ], allowClosed());
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      final lock = await RunningLock.hold(data); // no link file at all
      addTearDown(lock.release);
      final t = toolbox();
      for (final out in [
        await t.readBox('aiA', code: token(idReader)),
        await t.listPages(code: token(idReader)),
        await t.writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'x'),
      ]) {
        expect(out.isError, isTrue);
        expect(out.text, notedBusyText);
      }
      await expectNothingChanged(path, before);
      expect(readLog(data), isEmpty);
      expect((await t.readPage(Ids.public)).isError, isFalse, reason: 'Open pages need no code');
    });

    test('a refusing listener while the lock is held is busy too', () async {
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = s.port;
      await s.close();
      File('${data.path}/$aiLinkFileName').writeAsStringSync(jsonEncode({'format': 2, 'port': port, 'pid': 1, 'secret': aiLinkBase64(List.filled(32, 1))}));
      writeStore(data, [writer()], allowClosed());
      final before = File(aiOpenPath()).readAsStringSync();
      final lock = await RunningLock.hold(data);
      addTearDown(lock.release);
      final out = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'x');
      expect(out.text, notedBusyText);
      expect(File(aiOpenPath()).readAsStringSync(), before);
    });
  });

  group('closed writes', () {
    // Area-2 2026-12-21, R-4.
    for (final (what, field) in [
      ('nodes', '"nodes":[]'),
      ('nodes, escaped', r'"n\u006fdes":[]'),
      ('a second, newer header', '"noted":{"format":99,"pageId":"p"}'),
    ]) {
      test('a page file with a field twice ($what) takes no write and stays as it is', () async {
        writeStore(data, [writer()], allowClosed());
        final path = aiOpenPath();
        final text = File(path).readAsStringSync().trimRight();
        final twice = '${text.substring(0, text.length - 1)},$field}';
        File(path).writeAsStringSync(twice);
        for (final mode in ['append', 'replace']) {
          final out = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: mode, content: 'lost');
          expect(out.isError, isTrue, reason: mode);
          await expectNothingChanged(path, twice);
        }
      });
    }

    test('append goes into the page file: only the box changes, rev and baseRev move, the log records it', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      final old = boxIn(path, 'aiA');
      final out = await toolbox().writeBox(
        boxId: 'aiA',
        code: token(idWriter),
        mode: 'append',
        content: 'Hello **there**',
      );
      expect(out.isError, isFalse, reason: out.text);
      expect(out.text, matches(RegExp(r'^Written to box aiA\. revision: [0-9a-f]{16}$')));
      final after = File(path).readAsStringSync();
      expect(after, isNot(before));
      expect(outside(after, 'aiA'), outside(before, 'aiA'), reason: 'every other byte is as it was');
      final box = boxIn(path, 'aiA');
      expect(box.rev, isNotNull);
      expect(box.rev, isNot(old.rev));
      expect(box.baseRev, old.rev);
      expect(box.dataVersion, 1);
      expect(box.snapshotText, contains('okapi from A'));
      expect(box.snapshotText, contains('Hello **there**'));
      expect(box.bounds, old.bounds);
      // The new text reads back, marked as AI-written.
      final read = await toolbox().readBox('aiA');
      expect(read.text, contains('okapi from A'));
      expect(read.text, contains('Hello'));
      expect(read.text, contains('<ai-written>'));
      final log = readLog(data);
      expect(log.single.op, 'write_box');
      expect(log.single.result, 'ok');
      expect(log.single.code, idWriter);
      expect(log.single.target.id, 'aiA');
      expect(log.single.target.page, Ids.aiOpen);
      await expectNothingChanged(path, after);
    });

    test('a write that takes a Size-limit box over its limit says rollover_due (task 8)', () async {
      writeStore(data, [writer(box: 'aiB')], allowClosed('append', 'aiB'));
      final path = aiOpenPath();
      final p = readPage(File(path).readAsStringSync());
      final b = p.node('aiB')! as BoxRecord;
      final d = (b.data!.decode()! as Map).cast<String, Object?>();
      final s = Map<String, Object?>.from((d['settings'] ?? <String, Object?>{'v': 1}) as Map)..['rollover'] = {'mode': 'size', 'limitKb': 1};
      File(path).writeAsStringSync(
        writePage(p.replaceNode(b.withContent(data: RawJson.encode({...d, 'settings': s}), dataVersion: b.dataVersion, snapshotText: b.snapshotText, newRev: 'sz'))),
      );
      final small = await toolbox().writeBox(boxId: 'aiB', code: token(idWriter), mode: 'append', content: 'x');
      expect(small.isError, isFalse, reason: small.text);
      expect(small.text, isNot(contains('rollover_due')));
      final big = await toolbox().writeBox(boxId: 'aiB', code: token(idWriter), mode: 'append', content: 'y' * 2000);
      expect(big.isError, isFalse, reason: big.text);
      expect(big.text, contains('rollover_due'));
    });

    // Discovery 2026-12-22, R-9: readPage takes one mark, as in the app.
    test('a page with two byte order marks: not read, not served, not written, there from the start or put there under the hold', () async {
      writeStore(data, [writer(box: 'aiB')], allowClosed('append', 'aiB'));
      final path = aiOpenPath();
      final plain = File(path).readAsBytesSync();
      const mark = [0xEF, 0xBB, 0xBF];
      final two = [...mark, ...mark, ...plain];
      expect(NotedLibrary.pageIdOf([...mark, ...plain]), Ids.aiOpen);
      expect(NotedLibrary.pageIdOf(two), isNull);

      // Under the hold: read by the write itself, after the library allowed it.
      final late = await toolbox(beforeRead: (_) async => File(path).writeAsBytesSync(two))
          .writeBox(boxId: 'aiB', code: token(idWriter), mode: 'append', content: 'more');
      expect(late.isError, isTrue);
      expect(File(path).readAsBytesSync(), two);

      expect((await NotedLibrary.load(data)).page(Ids.aiOpen), isNull);
      final out = await toolbox().writeBox(boxId: 'aiB', code: token(idWriter), mode: 'append', content: 'more');
      expect(out.isError, isTrue);
      expect(File(path).readAsBytesSync(), two);
    });

    test('the owner and the box\'s other pages are kept; a page with a BOM keeps it', () async {
      writeStore(data, [writer(box: 'aiB')], allowClosed('append', 'aiB'));
      final path = aiOpenPath();
      final bytes = [0xEF, 0xBB, 0xBF, ...File(path).readAsBytesSync()];
      File(path).writeAsBytesSync(bytes);
      final out = await toolbox().writeBox(boxId: 'aiB', code: token(idWriter), mode: 'append', content: 'more');
      expect(out.isError, isFalse, reason: out.text);
      final after = File(path).readAsBytesSync();
      expect(after.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
      expect(after.sublist(3, 6), isNot([0xEF, 0xBB, 0xBF]));
      final data0 = boxIn(path, 'aiB').data!.decode() as Map;
      expect(data0['owner'], '9999999999999999');
      expect(boxIn(path, 'aiA').rev, 'r', reason: 'the other box is untouched');
    });

    test('append mode with a Writer permission of append refuses replace_ai and replace', () async {
      writeStore(data, [writer()], allowClosed('append'));
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      for (final mode in ['replace_ai', 'replace']) {
        final out = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: mode, content: 'x');
        expect(out.isError, isTrue);
        expect(out.text, contains("Writer permission doesn't allow that"));
      }
      await expectNothingChanged(path, before);
      expect([for (final e in readLog(data)) e.result], ['not_permitted', 'not_permitted']);
    });

    test('an unknown or missing permission is append', () async {
      writeStore(data, [writer()], {
        'aiA': {'closedWrites': true, 'writerPermission': 'admin'},
      });
      final out = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: 'replace_ai', content: 'x');
      expect(out.isError, isTrue);
      expect(out.text, contains('Writer permission'));
    });

    test('edit permission allows replace_ai (the user\'s text stays) and refuses replace', () async {
      writeStore(data, [writer()], allowClosed('edit'));
      final path = aiOpenPath();
      // A user block next to the AI block.
      final user = {
        'type': 'paragraph',
        'data': {
          'delta': [
            {'insert': 'my own words'},
          ],
        },
      };
      final p = readPage(File(path).readAsStringSync());
      final a = p.node('aiA')! as BoxRecord;
      final doc = a.data!.decode() as Map<String, Object?>;
      final kids = [...((doc['document']! as Map)['children']! as List), user];
      final seeded = a.withContent(
        data: RawJson.encode({
          ...doc,
          'document': {...(doc['document']! as Map).cast<String, Object?>(), 'children': kids},
        }),
        dataVersion: 1,
        snapshotText: '',
        newRev: 'seeded',
      );
      File(path).writeAsStringSync(writePage(p.replaceNode(seeded)));
      final ok = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: 'replace_ai', content: 'fresh news');
      expect(ok.isError, isFalse, reason: ok.text);
      final text = (await toolbox().readBox('aiA')).text;
      expect(text, contains('my own words'));
      expect(text, contains('fresh news'));
      expect(text, isNot(contains('okapi from A')), reason: 'the earlier AI text was replaced');
      final refused = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: 'replace', content: 'x');
      expect(refused.isError, isTrue);
      expect(refused.text, contains('Writer permission'));
    });

    // Area-data-integrity-3 2026-12-21, R-5: a user block as another tool may
    // write it. Decoding and encoding it changes its escapes, spacing and numbers.
    for (final mode in ['replace_ai', 'append']) {
      test('$mode keeps a user block\'s stored bytes', () async {
        const user =
            r'{ "type": "paragraph", "data": {"delta": [{"insert":"\u0041 my \u00e9 words"}], "n": 12345678901234567890, "f": 1E2} }';
        writeStore(data, [writer()], allowClosed('edit'));
        final path = aiOpenPath();
        final p = readPage(File(path).readAsStringSync());
        final a = p.node('aiA')! as BoxRecord;
        final obj = RawObject.parse(a.data!.text);
        final document = RawObject.parse(obj['document']!.text);
        final kids = [user, for (final k in JsonSpanReader.readArray(document['children']!.text)) k.text];
        final seeded = a.withContent(
          data: obj.set('document', document.set('children', RawJson.trusted('[${kids.join(',')}]')).toRaw()).toRaw(),
          dataVersion: 1,
          snapshotText: '',
          newRev: 'seeded',
        );
        File(path).writeAsStringSync(writePage(p.replaceNode(seeded)));
        expect(File(path).readAsStringSync(), contains(user));
        final out = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: mode, content: 'fresh news');
        expect(out.isError, isFalse, reason: out.text);
        expect(File(path).readAsStringSync(), contains('fresh news'));
        expect(File(path).readAsStringSync(), contains(user));
      });
    }

    test('full permission allows replace, and empty content empties the box', () async {
      writeStore(data, [writer()], allowClosed('full'));
      final path = aiOpenPath();
      final r = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: 'replace', content: 'only this');
      expect(r.isError, isFalse, reason: r.text);
      var text = (await toolbox().readBox('aiA')).text;
      expect(text, contains('only this'));
      expect(text, isNot(contains('okapi from A')));
      final e = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: 'replace', content: '');
      expect(e.isError, isFalse, reason: e.text);
      text = (await toolbox().readBox('aiA')).text;
      expect(text, isNot(contains('only this')));
      expect(boxIn(path, 'aiA').snapshotText, isNot(contains('only this')));
      expect(readPage(File(path).readAsStringSync()).node('aiA'), isA<BoxRecord>());
    });

    test('a box without closedWrites is refused (the closed-app message), by default and when off', () async {
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      for (final boxes in <Map<String, Object?>>[
        const {},
        {
          'aiA': {'closedWrites': false},
        },
        {
          'aiA': {'writerPermission': 'full'},
        },
      ]) {
        writeStore(data, [writer()], boxes);
        final out = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'x');
        expect(out.isError, isTrue);
        expect(out.text, equals(closedWritesOffText));
      }
      await expectNothingChanged(path, before);
      expect(readLog(data).map((e) => e.result), everyElement('not_writable'));
    });

    test('ask before each write turns closed writes off, whatever the switch says', () async {
      writeStore(data, [writer()], {
        'aiA': {'closedWrites': true, 'askBeforeWrite': true, 'writerPermission': 'full'},
      });
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      final out = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'x');
      expect(out.isError, isTrue);
      expect(out.text, equals(closedWritesOffText));
      await expectNothingChanged(path, before);
    });

    test('an unapproved Writer code is refused and logged pending; an expired one is refused', () async {
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      writeStore(data, [writer(approved: false)], allowClosed());
      final a = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'x');
      expect(a.text, approveText);
      expect(readLog(data).single.isPendingApproval, isTrue);
      writeStore(data, [writer(expires: DateTime.utc(2020, 1, 1))], allowClosed());
      final b = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'x');
      expect(b.text, contains('expired'));
      await expectNothingChanged(path, before);
    });

    test('a Reader code, a code for another box and a missing box write nothing', () async {
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      writeStore(data, [
        codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.aiOpen)),
        writer(box: 'aiB'),
      ], {...allowClosed(), ...allowClosed('append', 'aiB')});
      final t = toolbox();
      final r = await t.writeBox(boxId: 'aiA', code: token(idReader), mode: 'append', content: 'x');
      expect(r.text, contains('does not allow that'));
      final other = await t.writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'x');
      expect(other.text, contains('No such box'));
      writeStore(data, [writer(box: 'gone')], allowClosed('append', 'gone'));
      final gone = await t.writeBox(boxId: 'gone', code: token(idWriter), mode: 'append', content: 'x');
      expect(gone.text, contains('No such box'));
      await expectNothingChanged(path, before);
    });

    test('a box type the page disallows, a conflicted box and a locked binder refuse; nothing changes', () async {
      final blocked = page(
        'f000000000000010',
        'No AI boxes',
        ai: 'open',
        nodes: [box('aiT', aiBoxTypeId, aiBoxData('old'), const Bounds(0, 0, 100, 40))],
      );
      final noAi = blocked.withMeta(blocked.meta.withBoxType(aiBoxTypeId, false));
      final conflicted = page(
        'f000000000000011',
        'Conflicted',
        ai: 'open',
        nodes: [
          (box('aiC', aiBoxTypeId, aiBoxData('old'), const Bounds(0, 0, 100, 40)))
              .withConflict(BoxConflict.deleted(at: 1)),
        ],
      );
      File('${data.path}/pages/${noAi.id}.canvas').writeAsStringSync(writePage(noAi));
      File('${data.path}/pages/${conflicted.id}.canvas').writeAsStringSync(writePage(conflicted));
      writeStore(
        data,
        [writer(box: 'aiT', page: noAi.id)],
        {...allowClosed('full', 'aiT'), ...allowClosed('full', 'aiC'), ...allowClosed('full', 'aiV')},
      );
      final t = toolbox();
      final before = {
        for (final p in [noAi.id, conflicted.id]) p: File('${data.path}/pages/$p.canvas').readAsStringSync(),
      };
      final vaultPath = '${root.path}/Vault/${Ids.aiLocked}.canvas';
      final vaultBefore = File(vaultPath).readAsStringSync();

      final type = await t.writeBox(boxId: 'aiT', code: token(idWriter), mode: 'append', content: 'x');
      expect(type.text, contains('does not take writes'));

      writeStore(
        data,
        [writer(box: 'aiC', page: conflicted.id)],
        allowClosed('full', 'aiC'),
      );
      final conflict = await t.writeBox(boxId: 'aiC', code: token(idWriter), mode: 'append', content: 'x');
      expect(conflict.text, contains('sync conflict'));

      writeStore(data, [writer(box: 'aiV', page: Ids.aiLocked)], allowClosed('full', 'aiV'));
      final locked = await t.writeBox(boxId: 'aiV', code: token(idWriter), mode: 'append', content: 'x');
      expect(locked.text, contains('cannot be edited'));

      for (final p in before.keys) {
        expect(File('${data.path}/pages/$p.canvas').readAsStringSync(), before[p]);
      }
      expect(File(vaultPath).readAsStringSync(), vaultBefore);
      expect([for (final e in readLog(data)) e.result], ['not_writable', 'conflict', 'locked']);
    });

    test('a note box is not written even by a Writer code that names it', () async {
      writeStore(data, [writer(box: 'note1')], allowClosed('full', 'note1'));
      final before = File(aiOpenPath()).readAsStringSync();
      final out = await toolbox().writeBox(boxId: 'note1', code: token(idWriter), mode: 'append', content: 'x');
      expect(out.isError, isTrue);
      expect(File(aiOpenPath()).readAsStringSync(), before);
    });

    test('a page file that changed between reading and renaming is read again, once', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      var calls = 0;
      final out = await toolbox(
        beforeReplace: (attempt) async {
          calls++;
          // Another process saves the page (the same content, trailing newline).
          if (attempt == 0) File(path).writeAsStringSync('${File(path).readAsStringSync()}\n');
        },
      ).writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'after the change');
      expect(out.isError, isFalse, reason: out.text);
      expect(calls, 2);
      final text = File(path).readAsStringSync();
      expect(text, contains('after the change'));
      expect(text.trimRight().endsWith('}'), isTrue);
      expect(readLog(data).single.result, 'ok');
    });

    test('a page file that keeps changing is busy: nothing of ours is written and no temp file is left', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      var last = '';
      final out = await toolbox(
        beforeReplace: (attempt) async {
          last = '${File(path).readAsStringSync()}\n';
          File(path).writeAsStringSync(last);
        },
      ).writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'never lands');
      expect(out.isError, isTrue);
      expect(out.text, contains('busy'));
      await expectNothingChanged(path, last);
      expect(last, isNot(contains('never lands')));
      expect(readLog(data).single.result, 'busy');
    });

    test('with Noted running a write goes to the app and the page file is not touched', () async {
      writeStore(data, [writer()], allowClosed());
      final f = await FakeNoted.start(data);
      addTearDown(() async {
        await f.close();
        File('${data.path}/$aiLinkFileName').deleteSync();
      });
      f.answer = (_) => const AiLinkResponse.written(box: 'aiA').encode();
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      final out = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: 'replace_ai', content: 'x');
      expect(out.text, 'Written to box aiA.');
      final req = f.requests.single as AiLinkWriteBox;
      expect(req.mode, AiLinkMode.replaceAi);
      expect(File(path).readAsStringSync(), before);
      expect(readLog(data), isEmpty);
    });

    test('parallel closed writes to one page are serialized: every one lands, none is lost', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final results = await Future.wait([
        for (var i = 0; i < 6; i++)
          toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'parallel-$i'),
      ]);
      expect(results.every((r) => !r.isError), isTrue, reason: results.map((r) => r.text).join('|'));
      final text = (await toolbox().readBox('aiA')).text;
      for (var i = 0; i < 6; i++) {
        expect(text, contains('parallel-$i'));
      }
      expect([for (final e in readLog(data)) e.result], everyElement('ok'));
      expect(readLog(data), hasLength(6));
      await expectNothingChanged(path, File(path).readAsStringSync());
    });

    test('the checks run again before the retry: a box that became conflicted is not written', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final out = await toolbox(
        beforeReplace: (attempt) async {
          if (attempt != 0) return;
          final p = readPage(File(path).readAsStringSync());
          final b = p.node('aiA')! as BoxRecord;
          File(path).writeAsStringSync(writePage(p.replaceNode(b.withConflict(BoxConflict.deleted(at: 1)))));
        },
      ).writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'must not land');
      expect(out.isError, isTrue);
      expect(out.text, contains('sync conflict'));
      expect(File(path).readAsStringSync(), isNot(contains('must not land')));
      expect(readLog(data).single.result, 'conflict');
    });

    // Area 2, R-6: a recorded version this build can't read holds the write.
    for (final late in [false, true]) {
      test('a box with an unreadable recorded version${late ? ', there before the retry,' : ''} is not written (area 2 R-6)', () async {
        writeStore(data, [writer()], allowClosed());
        final path = aiOpenPath();
        if (!late) recordNewerVersion(path, 'aiA');
        final out = await toolbox(
          beforeReplace: (attempt) async {
            if (late && attempt == 0) recordNewerVersion(path, 'aiA');
          },
        ).writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'must not land');
        expect(out.isError, isTrue);
        expect(out.text, contains("another version that can't be read here"));
        expect(out.text, isNot(contains('sync conflict')));
        expect(File(path).readAsStringSync(), allOf(isNot(contains('must not land')), contains(newerRecord)));
        expect(readLog(data).single.result, 'conflict');
      });
    }

    test('a page that disallows AI boxes between the library load and the byte read is not written', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      String? after;
      final out = await toolbox(
        beforeRead: (attempt) async {
          if (attempt != 0) return;
          final p = readPage(File(path).readAsStringSync());
          File(path).writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType(aiBoxTypeId, false))));
          after = File(path).readAsStringSync();
        },
      ).writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'must not land');
      expect(out.isError, isTrue);
      expect(out.text, contains('does not take writes'));
      expect(after, isNotNull);
      await expectNothingChanged(path, after!);
      expect(File(path).readAsStringSync(), isNot(contains('must not land')));
      expect(readLog(data).single.result, 'not_writable');
    });

    for (final (what, last) in [
      ('the server can not read', '{"type":"paragraph","data":{"delta":{"insert":"recover me"}}}'),
      // R-3 of 2026-12-23.
      ('with a formula in an empty insert', '{"type":"paragraph","data":{"delta":[{"insert":"","attributes":{"formula":"x+1"}}]}}'),
    ]) {
    test('a last paragraph $what stays through append and replace_ai (area 2 R-2)', () async {
      writeStore(data, [writer()], allowClosed('full'));
      final path = aiOpenPath();
      for (final mode in ['append', 'replace_ai']) {
        final p = readPage(File(path).readAsStringSync());
        final b = p.node('aiA')! as BoxRecord;
        File(path).writeAsStringSync(
          writePage(p.replaceNode(b.withContent(
            data: RawJson.trusted('{"document":{"type":"page","children":[$last]}}'),
            dataVersion: 1,
            snapshotText: 'recover me',
            newRev: 'r-$mode',
          ))),
        );
        final out = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: mode, content: 'added');
        expect(out.isError, isFalse, reason: out.text);
        final after = File(path).readAsStringSync();
        expect(after, contains(last), reason: mode);
        expect(after, contains('added'), reason: mode);
      }
    });
    }

    final para = {
      'type': 'paragraph',
      'data': {
        'delta': [
          {'insert': 'recover me'},
        ],
      },
    };
    for (final (shape, damaged) in <(String, Map<String, Object?>)>[
      ('children is not a list', {'document': {'type': 'page', 'children': para}}),
      ('document is not an object', {'document': [para]}),
    ]) {
    test('an append to a box whose $shape is refused and the file is unchanged (R-3)', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final p = readPage(File(path).readAsStringSync());
      final b = p.node('aiA')! as BoxRecord;
      File(path).writeAsStringSync(
        writePage(p.replaceNode(b.withContent(data: RawJson.encode(damaged), dataVersion: 1, snapshotText: 'recover me', newRev: 'r-damaged'))),
      );
      final before = File(path).readAsStringSync();
      final out = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'must not land');
      expect(out.isError, isTrue);
      await expectNothingChanged(path, before);
      expect(File(path).readAsStringSync(), contains('recover me'));
      expect(readLog(data).single.result, 'not_writable');
    });
    }

    test('a page moved under a parent that disallows AI boxes between the load and the read is looked at again and refused', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final parent = page('f000000000000040', 'No AI parent', ai: 'open');
      final noAi = parent.withMeta(parent.meta.withBoxType(aiBoxTypeId, false));
      File('${data.path}/pages/${noAi.id}.canvas').writeAsStringSync(writePage(noAi));
      String? after;
      final out = await toolbox(
        beforeRead: (attempt) async {
          if (attempt != 0) return;
          final p = readPage(File(path).readAsStringSync());
          File(path).writeAsStringSync(writePage(p.withMeta(p.meta.withParent(noAi.id))));
          after = File(path).readAsStringSync();
        },
      ).writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'must not land');
      // The first try sees the new parent and starts over; the second try's
      // chain includes the parent, which refuses.
      expect(out.isError, isTrue);
      expect(out.text, contains('does not take writes'));
      await expectNothingChanged(path, after!);
      expect(File(path).readAsStringSync(), isNot(contains('must not land')));
      expect(readLog(data).single.result, 'not_writable');
    });

    test('a file that now holds another page is not written: no such box', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final other = page(
        'f000000000000041',
        'Other',
        ai: 'open',
        nodes: [box('aiA', aiBoxTypeId, aiBoxData('old'), const Bounds(0, 0, 100, 40))],
      );
      String? after;
      final out = await toolbox(
        beforeRead: (attempt) async {
          File(path).writeAsStringSync(writePage(other));
          after = File(path).readAsStringSync();
        },
      ).writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'must not land');
      expect(out.isError, isTrue);
      expect(out.text, contains('No such box'));
      await expectNothingChanged(path, after!);
      expect(readLog(data).single.result, 'no_box');
    });

    test('a code revoked before the retry is not honoured', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final out = await toolbox(
        beforeReplace: (attempt) async {
          if (attempt != 0) return;
          writeStore(data, const [], allowClosed());
          File(path).writeAsStringSync('${File(path).readAsStringSync()}\n');
        },
      ).writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: 'must not land');
      expect(out.isError, isTrue);
      expect(File(path).readAsStringSync(), isNot(contains('must not land')));
    });

    test('page trees span all standalone folders: a subpage in another folder inherits the parent\'s disallowed type', () async {
      final other = Directory('${root.path}/Second')..createSync();
      final parent = page('f000000000000020', 'Parent', ai: 'privileged');
      final noAi = parent.withMeta(parent.meta.withBoxType(aiBoxTypeId, false));
      final child = page(
        'f000000000000021',
        'Child',
        parent: parent.id,
        nodes: [box('aiK', aiBoxTypeId, aiBoxData('kid'), const Bounds(0, 0, 100, 40))],
      );
      File('${data.path}/pages/${noAi.id}.canvas').writeAsStringSync(writePage(noAi));
      File('${other.path}/${child.id}.canvas').writeAsStringSync(writePage(child));
      File('${data.path}/binders.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'binders': [
            '${root.path}/Trips',
            '${root.path}/Taxes',
            '${root.path}/Bare',
            '${root.path}/Vault',
          ],
          'standaloneFolders': [other.path],
        }),
      );
      final before = File('${other.path}/${child.id}.canvas').readAsStringSync();
      writeStore(
        data,
        [writer(box: 'aiK', page: child.id), codeOf(idPageCode, AiCodeTarget.page(parent.id))],
        allowClosed('full', 'aiK'),
      );
      final out = await toolbox().writeBox(boxId: 'aiK', code: token(idWriter), mode: 'append', content: 'x');
      expect(out.isError, isTrue);
      expect(out.text, contains('does not take writes'));
      expect(File('${other.path}/${child.id}.canvas').readAsStringSync(), before);
      // The page code reaches the subpage in the other folder.
      expect((await toolbox().readPage(child.id, code: token(idPageCode))).text, contains('kid'));
      expect((await toolbox().readPage(parent.id, code: token(idPageCode))).isError, isFalse);
    });

    test('write_box takes append, replace_ai and replace, and nothing else', () async {
      final out = await toolbox().writeBox(boxId: 'aiA', code: token(idWriter), mode: 'delete', content: 'x');
      expect(out.isError, isTrue);
      expect(out.text, contains('replace_ai'));
      final modes = NotedMcpServer.writeBoxTool.inputSchema;
      expect(jsonEncode(modes), contains('replace_ai'));
      expect(jsonEncode(modes), contains('Full'));
    });
  });

  test('R-2: an append whose page is put back during the cleanup is busy, keeps the old bytes and stays started', () async {
    writeStore(data, [writer()], allowClosed());
    final path = aiOpenPath();
    final before = File(path).readAsStringSync();
    final access = ClosedAccess(data, app: 'Test App')
      ..beforeAsideDelete = (_) async => File(path).writeAsStringSync(before);
    final r = await access.write(
      token: token(idWriter),
      boxId: 'aiA',
      mode: AiLinkMode.append,
      content: 'wombat entry',
      entryId: 'e1',
    );
    expect(r.response, isA<AiLinkError>().having((e) => e.code, 'code', AiLinkCode.busy));
    expect(File(path).readAsStringSync(), before, reason: 'the rival is untouched');
    final kept = [
      for (final f in File(path).parent.listSync())
        if (f.path.contains('${Ids.aiOpen}-NOTED-MCP-') && f.path.endsWith(verifiedSuffix)) File(f.path).readAsStringSync(),
    ];
    expect(kept, [before], reason: 'the old bytes stay beside the page');
    final log = File('${data.path}/$aiMcpLogFileName');
    final rows = parseAiEntryRows(log.readAsStringSync()).where((e) => e.entry == 'e1');
    expect([for (final e in rows) e.state], [AiEntryState.started], reason: 'never counted as landed');
  });

  test('an append whose page Noted has moved for a moment is tried again and lands once', () async {
    writeStore(data, [writer()], allowClosed());
    final path = aiOpenPath();
    final save = _MovedForAMoment(path);
    final r = await IOOverrides.runWithIOOverrides(
      () => ClosedAccess(data, app: 'Test App').write(
        token: token(idWriter),
        boxId: 'aiA',
        mode: AiLinkMode.append,
        content: 'wombat entry',
        entryId: 'e1',
      ),
      save,
    );
    expect((save.moved, save.back), (true, true));
    expect(r.response, isA<AiLinkWritten>());
    final box = readPage(File(path).readAsStringSync()).node('aiA')! as BoxRecord;
    expect('wombat entry'.allMatches(box.snapshotText), hasLength(1));
    expect(
      [
        for (final e in parseAiEntryRows(File('${data.path}/$aiMcpLogFileName').readAsStringSync()))
          if (e.entry == 'e1') e.state,
      ],
      [AiEntryState.started, AiEntryState.voided, AiEntryState.started, AiEntryState.landed],
    );
  });

  // Verification 2, R-2 (VR-2): the drop's final reads all fail; the page is put
  // back to its version before the append during the fourth.
  test('VR-2: all four final reads of the aside fail, the page replaced during the fourth: busy, never landed, and the retry applies', () async {
    writeStore(data, [writer()], allowClosed());
    final path = aiOpenPath();
    final before = File(path).readAsStringSync();
    Future<ClosedWriteResult> append() => ClosedAccess(data, app: 'Test App').write(
      token: token(idWriter),
      boxId: 'aiA',
      mode: AiLinkMode.append,
      content: 'wombat entry',
      entryId: 'e1',
    );
    List<AiEntryState> states() => [
      for (final e in parseAiEntryRows(File('${data.path}/$aiMcpLogFileName').readAsStringSync()))
        if (e.entry == 'e1') e.state,
    ];
    var reads = 0;
    final r = await IOOverrides.runZoned(
      append,
      createFile: (p) {
        final f = Zone.root.run(() => File(p));
        if (!p.endsWith(verifiedSuffix)) return f;
        return _HeldFile(f, () {
          if (++reads == 4) Zone.root.run(() => File(path).writeAsStringSync(before));
        });
      },
    );
    expect(reads, 4);
    expect(r.response, isA<AiLinkError>().having((e) => e.code, 'code', AiLinkCode.busy).having((e) => e.message, 'message', aiPublicationUnsureText));
    expect(File(path).readAsStringSync(), before, reason: 'the page was put back');
    final kept = [
      for (final f in File(path).parent.listSync())
        if (f.path.endsWith(verifiedSuffix)) File(f.path).readAsStringSync(),
    ];
    expect(kept, [before], reason: 'the old bytes stay beside the page');
    expect(states(), [AiEntryState.started], reason: 'never counted as landed');

    final again = await append();
    expect(again.response, isNot(isA<AiLinkError>()));
    final box = readPage(File(path).readAsStringSync()).node('aiA')! as BoxRecord;
    expect('wombat entry'.allMatches(box.snapshotText), hasLength(1));
    expect(states().last, AiEntryState.landed);
  });

  // The page's volume answers "no file ids" (87) or fails (5), and the page is
  // left as published or changed during the cleanup.
  for (final (name, error, rival, lands) in <(String, int, bool, bool)>[
    ('no file stamps, the page as published: saved, no conflict copy', 87, false, true),
    ('no file stamps, other bytes at the page: busy, never landed', 87, true, false),
    ('the identity in doubt, the page as published: busy, never landed', 5, false, false),
  ]) {
    test(name, () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      // In doubt from the start, nothing is begun (closed_writer_folder_test).
      if (error == 87) debugFileIdError = error;
      addTearDown(() => debugFileIdError = null);
      final access = ClosedAccess(data, app: 'Test App');
      if (error != 87) access.beforeAsideDelete = (_) async => debugFileIdError = error;
      if (rival) access.beforeAsideDelete = (_) async => File(path).writeAsStringSync('$before ');
      final r = await access.write(
        token: token(idWriter),
        boxId: 'aiA',
        mode: AiLinkMode.append,
        content: 'wombat entry',
        entryId: 'e1',
      );
      final kept = [
        for (final f in File(path).parent.listSync())
          if (f.path.contains('${Ids.aiOpen}-NOTED-MCP-')) File(f.path).readAsStringSync(),
      ];
      final rows = parseAiEntryRows(File('${data.path}/$aiMcpLogFileName').readAsStringSync()).where((e) => e.entry == 'e1');
      final saved = readLog(data).where((l) => l.op != aiEntryLogOp && l.result == aiMcpResultOk);
      if (lands) {
        expect(r.response, isNot(isA<AiLinkError>()));
        expect(File(path).readAsStringSync(), contains('wombat entry'));
        expect(kept, isEmpty);
        expect([for (final e in rows) e.state], [AiEntryState.started, AiEntryState.landed]);
        expect(saved, hasLength(1));
      } else {
        expect(r.response, isA<AiLinkError>().having((e) => e.code, 'code', AiLinkCode.busy));
        expect(kept, [before], reason: 'the old bytes stay beside the page');
        expect([for (final e in rows) e.state], [AiEntryState.started]);
        expect(saved, isEmpty);
      }
    });
  }

  // Discovery R-7: a publication that can't be confirmed may have landed. The
  // answer says so, nothing counts it as landed, and nothing retries it.
  for (final entry in [null, 'e7']) {
    test('R-7: the page unreadable during the cleanup (${entry == null ? 'no entry_id' : 'with entry_id'}): busy, "may have been saved", no landed row', () async {
      writeStore(data, [writer()], allowClosed());
      final path = aiOpenPath();
      final before = File(path).readAsStringSync();
      var replaces = 0;
      final access = ClosedAccess(data, app: 'Test App')
        ..beforeAsideDelete = (_) async {
          replaces++;
          File(path).deleteSync();
          Directory(path).createSync();
        };
      final r = await access.write(
        token: token(idWriter),
        boxId: 'aiA',
        mode: AiLinkMode.append,
        content: 'wombat entry',
        entryId: entry,
      );
      final e = r.response;
      expect(e, isA<AiLinkError>().having((e) => e.code, 'code', AiLinkCode.busy).having((e) => e.message, 'message', aiPublicationUnsureText));
      // The public text, through the exact-message allowlist.
      expect(linkErrorOutput(e! as AiLinkError).text, 'The change may have been saved. Read the box before retrying.');
      expect(replaces, 1, reason: 'never retried');
      final kept = [
        for (final f in File(path).parent.listSync())
          if (f.path.contains('${Ids.aiOpen}-NOTED-MCP-') && f.path.endsWith(verifiedSuffix)) File(f.path).readAsStringSync(),
      ];
      expect(kept, [before], reason: 'the old bytes stay beside the page');
      expect(readLog(data).where((l) => l.op != aiEntryLogOp && l.result == aiMcpResultOk), isEmpty, reason: 'not logged as written');
      final log = File('${data.path}/$aiMcpLogFileName');
      final rows = log.existsSync() ? parseAiEntryRows(log.readAsStringSync()) : <AiEntryRow>[];
      expect(rows.where((e) => e.state == AiEntryState.landed), isEmpty, reason: 'no landed row');
      if (entry != null) expect([for (final e in rows.where((e) => e.entry == entry)) e.state], [AiEntryState.started]);
    });
  }

  test('R-7: busy keeps its exact-message allowlist: an unlisted text gets the generic one', () {
    expect(linkErrorOutput(AiLinkError(AiLinkCode.busy, aiPublicationUnsureText)).text, aiPublicationUnsureText);
    expect(linkErrorOutput(AiLinkError(AiLinkCode.saveFailed, aiPublicationUnsureText)).text, aiPublicationUnsureText);
    expect(linkErrorOutput(AiLinkError(AiLinkCode.busy, 'The change may have been saved.')).text, startsWith('Noted is busy'));
  });

  group('the narrow writer', () {
    late Directory folder;
    late ClosedWriter w;

    setUp(() {
      folder = Directory('${root.path}/Writer')..createSync();
      w = ClosedWriter(dataDir: data, folders: [folder.path]);
    });

    test('replaces a page file in a listed folder atomically and leaves no temp file', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      expect(await w.replacePage(f.path, expected: utf8.encode('old'), text: utf8.encode('new')), PageReplace.done);
      expect(f.readAsStringSync(), 'new');
      expect(folder.listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last), ['p.canvas']);
    });

    List<String> names() => folder.listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last).toList()..sort();

    test('a sync replacement between the final comparison and publishing is not destroyed; the old bytes are kept as a conflict copy', () async {
      final f = File('${folder.path}/3f2a-b1.canvas')..writeAsStringSync('old');
      w.beforePublish = () async => f.writeAsStringSync('from sync');
      expect(await w.replacePage(f.path, expected: utf8.encode('old'), text: utf8.encode('new')), PageReplace.busy);
      expect(f.readAsStringSync(), 'from sync');
      final copies = names().where((n) => n != '3f2a-b1.canvas').toList();
      expect(copies, hasLength(1));
      expect(File('${folder.path}/${copies.single}').readAsStringSync(), 'old');
      // noted_core's scanner reads the kept copy as a copy of the page.
      expect(conflictCopyOriginalNames(copies.single), contains('3f2a-b1.canvas'));
    });

    test('a page changed after the first look is put back as it was', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      // Changed between the first comparison and the move aside.
      w.beforeAside = () async => f.writeAsStringSync('edited');
      expect(await w.replacePage(f.path, expected: utf8.encode('old'), text: utf8.encode('new')), PageReplace.changed);
      expect(f.readAsStringSync(), 'edited');
      expect(names(), ['p.canvas']);
    });

    test('a page that Noted has moved for a moment is changed, not refused: nothing was written', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      Future<PageReplace> replace() => w.replacePage(f.path, expected: utf8.encode('old'), text: utf8.encode('new'));
      // Moved after the first look, right before the move aside.
      w.beforeAside = () async => f.renameSync('${folder.path}/p.moved');
      expect(await replace(), PageReplace.changed);
      expect(names(), ['p.moved'], reason: 'nothing of the write is left');
      // Moved when the server moves it, and back right after.
      w.beforeAside = null;
      File('${folder.path}/p.moved').renameSync(f.path);
      final r = await w.replacePage(
        f.path,
        expected: utf8.encode('old'),
        text: utf8.encode('new'),
        mayCommit: () => throw PathNotFoundException(f.path, const OSError('', 2)),
      );
      expect(r, PageReplace.changed);
      expect(names(), ['p.canvas']);
      expect(f.readAsStringSync(), 'old');
      // Tried again, the write lands.
      expect(await replace(), PageReplace.done);
      expect(f.readAsStringSync(), 'new');
    });

    group('a page held by another process (a sharing violation)', () {
      late File f;
      FileSystemException busy([int code = 32]) => FileSystemException('busy', f.path, OSError('', code));

      setUp(() {
        f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
        w.sharingRetryDelays = List.filled(4, Duration.zero);
        w.sharingAsWindows = true;
      });

      test('two violations at the move aside, then the page is replaced', () async {
        var tries = 0;
        final r = await w.replacePage(
          f.path,
          expected: utf8.encode('old'),
          text: utf8.encode('new'),
          mayCommit: () => ++tries > 2 || (throw busy()),
        );
        expect(r, PageReplace.done);
        expect(tries, 3);
        expect(f.readAsStringSync(), 'new');
        expect(names(), ['p.canvas']);
      });

      for (final (code, certain) in [(5, true), (64, false)]) {
        test('the move aside fails with the error $code: refused at once, the commit ${certain ? 'taken back' : 'left standing'}', () async {
          var tries = 0, takenBack = 0;
          final r = await IOOverrides.runZoned(
            () => w.replacePage(
              f.path,
              expected: utf8.encode('old'),
              text: utf8.encode('new'),
              mayCommit: () => ++tries > 0,
              abandonCommit: () => takenBack++,
            ),
            createFile: (p) {
              final real = Zone.root.run(() => File(p));
              return p == f.path ? DeniedFile(real, code) : real;
            },
          );
          expect(r, PageReplace.refused);
          expect(tries, 1);
          expect(takenBack, certain ? 1 : 0);
          expect(f.readAsStringSync(), 'old');
          expect(names(), ['p.canvas']);
        });
      }

      test('a violation on every try: five tries, then refused, the page untouched', () async {
        var tries = 0, takenBack = 0;
        final r = await w.replacePage(
          f.path,
          expected: utf8.encode('old'),
          text: utf8.encode('new'),
          mayCommit: () {
            tries++;
            throw busy();
          },
          abandonCommit: () => takenBack++,
        );
        expect(r, PageReplace.refused);
        expect(tries, 5);
        expect(f.readAsStringSync(), 'old');
        expect(names(), ['p.canvas']);
        expect(takenBack, 5, reason: 'nothing was written: the last yes is taken back too');
      });

      test('a hold that ended during the wait: busy, the page untouched', () async {
        var tries = 0;
        final r = await w.replacePage(
          f.path,
          expected: utf8.encode('old'),
          text: utf8.encode('new'),
          mayCommit: () {
            if (++tries == 1) throw busy();
            return false;
          },
        );
        expect(r, PageReplace.busy);
        expect(tries, 2);
        expect(f.readAsStringSync(), 'old');
        expect(names(), ['p.canvas']);
      });

      test('a page that is no longer up during the wait: busy, the page untouched', () async {
        var tries = 0;
        var alive = true;
        final r = await w.replacePage(
          f.path,
          expected: utf8.encode('old'),
          text: utf8.encode('new'),
          alive: () => alive,
          mayCommit: () {
            tries++;
            alive = false;
            throw busy();
          },
        );
        expect(r, PageReplace.busy);
        expect(tries, 1);
        expect(f.readAsStringSync(), 'old');
      });

      test('the page changed during the wait: changed, the new bytes kept', () async {
        final r = await w.replacePage(
          f.path,
          expected: utf8.encode('old'),
          text: utf8.encode('new'),
          mayCommit: () {
            f.writeAsStringSync('from sync');
            throw busy();
          },
        );
        expect(r, PageReplace.changed);
        expect(f.readAsStringSync(), 'from sync');
        expect(names(), ['p.canvas']);
      });

      // A regression guard (it passes without the change).
      test('errno 5 is not retried', () async {
        var tries = 0;
        final r = await w.replacePage(
          f.path,
          expected: utf8.encode('old'),
          text: utf8.encode('new'),
          mayCommit: () {
            tries++;
            throw busy(5);
          },
        );
        expect(r, PageReplace.refused);
        expect(tries, 1);
        expect(f.readAsStringSync(), 'old');
      });

      test('a real holder (Windows): the page is held for 300 ms, then replaced', () async {
        w.sharingRetryDelays = const [Duration(milliseconds: 100), Duration(milliseconds: 200), Duration(milliseconds: 400), Duration(milliseconds: 800)];
        w.sharingAsWindows = null;
        final raf = f.openSync();
        final timer = Timer(const Duration(milliseconds: 300), raf.closeSync);
        addTearDown(() {
          timer.cancel();
          try {
            raf.closeSync();
          } on FileSystemException {
            // Already closed.
          }
        });
        expect(await w.replacePage(f.path, expected: utf8.encode('old'), text: utf8.encode('new')), PageReplace.done);
        expect(f.readAsStringSync(), 'new');
      }, skip: !Platform.isWindows);
    });

    // The real publisher, after [before] ran: a sync writer landing at the path.
    Future<bool> publishAfter(void Function(String target) before, File tmp, String target) {
      before(target);
      return publishExclusive(tmp, target);
    }

    final old = utf8.encode('old');
    final fresh = utf8.encode('new');

    // A writer whose publisher is [fake] for the page's path. The temporary
    // names (the exclusivity probe) always go to the real publisher.
    ClosedWriter writerWith(Future<bool> Function(File tmp, String target) fake) => ClosedWriter(
      dataDir: data,
      folders: [folder.path],
      publish: (tmp, target) => target.endsWith('.tmp') ? publishExclusive(tmp, target) : fake(tmp, target),
    );

    test('a volume that cannot publish exclusively: refused, page untouched, no stray page or temporary file', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      final broken = ClosedWriter(
        dataDir: data,
        folders: [folder.path],
        publish: (tmp, target) => throw const FileSystemException('no hard links on this volume'),
      );
      for (var i = 0; i < 2; i++) {
        expect(await broken.replacePage(f.path, expected: old, text: fresh), PageReplace.refused);
        expect(f.readAsStringSync(), 'old');
        expect(names(), ['p.canvas']);
      }
    });

    test('a sync replacement while the new text is being published is never truncated or overwritten', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      w = writerWith((tmp, target) => publishAfter((t) => File(t).writeAsStringSync('from sync'), tmp, target));
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.busy);
      expect(f.readAsStringSync(), 'from sync');
      final kept = names().where((n) => n != 'p.canvas').toList();
      expect(kept, hasLength(1), reason: 'only the aside is left: no temporary file');
      expect(File('${folder.path}/${kept.single}').readAsStringSync(), 'old');
      expect(conflictCopyOriginalNames(kept.single), contains('p.canvas'));
    });

    test('a sync replacement before the move aside: the page is not touched, nothing is left over', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      w.beforeAside = () async => f.writeAsStringSync('from sync');
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.changed);
      expect(f.readAsStringSync(), 'from sync');
      expect(names(), ['p.canvas']);
    });

    test('the put back finds something at the page path: it stays, and the aside is kept (busy)', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      w = writerWith((tmp, target) => publishAfter((t) => File(t).writeAsStringSync('from sync'), tmp, target));
      w.beforeAside = () async => f.writeAsStringSync('edited');
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.busy);
      expect(f.readAsStringSync(), 'from sync');
      final kept = names().where((n) => n != 'p.canvas').toList();
      expect(kept, hasLength(1));
      expect(File('${folder.path}/${kept.single}').readAsStringSync(), 'edited');
    });

    test('publishing that throws puts the page back, removes the temporary file and refuses', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      var first = true;
      w = writerWith((tmp, target) {
        if (first) {
          first = false;
          throw const FileSystemException('no hard links here');
        }
        return publishExclusive(tmp, target);
      });
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.refused);
      expect(f.readAsStringSync(), 'old');
      expect(names(), ['p.canvas']);
    });

    // A publish that landed and lost its answer (a network folder): it throws,
    // or the page it finds at the name is its own.
    for (final throws in [true, false]) {
      final how = throws ? 'throws' : 'finds its own page there';
      test('a publish that lands and then $how: ${throws ? 'in doubt, the old page kept' : 'done, one page and nothing left over'}', () async {
        final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
        w = writerWith((tmp, target) async {
          tmp.copySync(target);
          return throws ? throw const FileSystemException('lost', null, OSError('', 64)) : false;
        });
        expect(await w.replacePage(f.path, expected: old, text: fresh), throws ? PageReplace.unconfirmed : PageReplace.done);
        expect(f.readAsStringSync(), 'new');
        final kept = names().where((n) => n != 'p.canvas').toList();
        expect([for (final n in kept) File('${folder.path}/$n').readAsStringSync()], throws ? ['old'] : isEmpty);
      });

      for (final real in [false, true]) {
        test('a publish that lands, is replaced and then $how${real ? ' (the real publisher)' : ''}: in doubt, never "busy" or "refused"', () async {
          final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
          bool lost(String from, String target) {
            File(from).renameSync(target);
            File('$target.theirs')
              ..writeAsStringSync('new and theirs')
              ..renameSync(target);
            return throws ? throw const FileSystemException('lost', null, OSError('', 64)) : false;
          }

          if (real) {
            debugPublishAsAndroid = true;
            nonLinkPublisher = (from, to, hook, {bool retainLink = false}) {
              hook?.call();
              if (!to.endsWith('.tmp')) return lost(from, to);
              File(from).renameSync(to);
              return true;
            };
            addTearDown(() {
              debugPublishAsAndroid = null;
              nonLinkPublisher = null;
            });
            w = ClosedWriter(dataDir: data, folders: [folder.path]);
          } else {
            w = writerWith((tmp, target) async => lost(tmp.path, target));
          }
          expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.unconfirmed);
          expect(f.readAsStringSync(), 'new and theirs');
          final kept = names().where((n) => n != 'p.canvas').toList();
          expect([for (final n in kept) File('${folder.path}/$n').readAsStringSync()], ['old']);
        });
      }

      test('a publish that lands and then $how, and cannot be read: in doubt, the old page kept', () async {
        final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
        var landed = false;
        w = writerWith((tmp, target) async {
          tmp.copySync(target);
          landed = true;
          return throws ? throw const FileSystemException('lost', null, OSError('', 64)) : false;
        });
        final r = await IOOverrides.runZoned(
          () => w.replacePage(f.path, expected: old, text: fresh),
          createFile: (path) {
            final real = Zone.root.run(() => File(path));
            return landed && path == f.path ? _BusyPage(real, () => true) : real;
          },
        );
        expect(r, PageReplace.unconfirmed);
        expect(f.readAsStringSync(), 'new');
        final kept = names().where((n) => n != 'p.canvas').toList();
        expect([for (final n in kept) File('${folder.path}/$n').readAsStringSync()], ['old']);
      });
    }

    test('publishing that throws with the put back impossible keeps the aside and the other file', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      var first = true;
      w = writerWith((tmp, target) {
        if (first) {
          first = false;
          File(target).writeAsStringSync('from sync');
          throw const FileSystemException('failed');
        }
        return publishExclusive(tmp, target);
      });
      // Nothing says that the new text wasn't there before the other file.
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.unconfirmed);
      expect(f.readAsStringSync(), 'from sync');
      final kept = names().where((n) => n != 'p.canvas').toList();
      expect(kept, hasLength(1), reason: 'the temporary file is removed');
      expect(File('${folder.path}/${kept.single}').readAsStringSync(), 'old');
    });

    test('an aside that cannot be deleted after publishing still answers done, and stays', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      late String asidePath;
      w.beforeAsideDelete = (aside) async {
        // A non-empty folder at the aside's name: deleting it as a file throws.
        asidePath = aside.path;
        aside.deleteSync();
        Directory(asidePath).createSync();
        File('$asidePath/x').writeAsStringSync('x');
      };
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.done);
      expect(f.readAsStringSync(), 'new');
      expect(FileSystemEntity.typeSync(asidePath), isNot(FileSystemEntityType.notFound));
      expect(names(), hasLength(2), reason: 'the page and the aside only');
    });

    for (final (times, answer) in [(1, PageReplace.done), (1000, PageReplace.unconfirmed)]) {
      test('a new page held by another program for $times read(s): ${answer.name}', () async {
        final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
        var left = 0, failed = 0;
        w.beforeFinalCheck = (_) async => left = times;
        final r = await IOOverrides.runZoned(
          () => w.replacePage(f.path, expected: old, text: fresh),
          createFile: (path) {
            final real = Zone.root.run(() => File(path));
            if (left == 0 || path != f.path) return real;
            return _BusyPage(real, () {
              failed++;
              return left-- > 0;
            });
          },
        );
        expect(r, answer);
        expect(failed, answer == PageReplace.done ? 1 : 5);
        expect(f.readAsStringSync(), 'new');
        expect(names(), hasLength(answer == PageReplace.done ? 1 : 2));
      });
    }

    // The aside is dropped only if, under a fresh name, it still holds the old bytes.
    List<String> verified() => names().where((n) => n.endsWith('.cas-verified')).toList();
    String verifiedText(String name) => File('${folder.path}/$name').readAsStringSync();

    test('bytes written into the aside in place after publishing are kept, not deleted', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      w.beforeAsideDelete = (aside) async => aside.writeAsStringSync('other');
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.done);
      expect(f.readAsStringSync(), 'new');
      expect(names(), hasLength(2));
      expect(verified(), hasLength(1));
      expect(verifiedText(verified().single), 'other');
    });

    test('a different file renamed over the aside (a sync client) is kept', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      w.beforeAsideDelete = (aside) async {
        final other = File('${root.path}/other.tmp')..writeAsStringSync('from sync');
        other.renameSync(aside.path);
      };
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.done);
      expect(f.readAsStringSync(), 'new');
      expect(verified(), hasLength(1));
      expect(verifiedText(verified().single), 'from sync');
      expect(names(), hasLength(2));
    });

    test('bytes written to the drop path between the check and the delete are kept', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      w.beforeFinalCheck = (path) async => File(path).writeAsStringSync('other');
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.done);
      expect(f.readAsStringSync(), 'new');
      expect(verified(), hasLength(1));
      expect(verifiedText(verified().single), 'other');
      expect(names(), hasLength(2));
    });

    test('a file arriving at the aside name is untouched; the verified drop is deleted', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      late String asidePath;
      w.beforeAsideDelete = (aside) async => asidePath = aside.path;
      w.beforeFinalCheck = (path) async => File(asidePath).writeAsStringSync('arrived');
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.done);
      expect(f.readAsStringSync(), 'new');
      expect(File(asidePath).readAsStringSync(), 'arrived');
      expect(verified(), isEmpty);
      expect(names(), hasLength(2));
    });

    test('a drop whose time changed during the final read, same bytes, is kept', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      w.afterFinalRead = (path) async => File(path).setLastModifiedSync(DateTime.now().add(const Duration(hours: 1)));
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.done);
      expect(f.readAsStringSync(), 'new');
      expect(verified(), hasLength(1));
      expect(verifiedText(verified().single), 'old');
    });

    test('equal-length other bytes with the time put back at the final read are kept', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      w.afterFinalRead = (path) async {
        final file = File(path);
        final time = file.lastModifiedSync();
        file.writeAsStringSync('xyz');
        file.setLastModifiedSync(time);
      };
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.done);
      expect(f.readAsStringSync(), 'new');
      expect(verified(), hasLength(1));
      expect(verifiedText(verified().single), 'xyz');
    });

    test('a kept drop is swept by Noted into a conflict copy that maps to the page', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      w.beforeAsideDelete = (aside) async => aside.writeAsStringSync('other');
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.done);
      expect(verified(), hasLength(1));
      await sweepAsideFiles(folder);
      expect(verified(), isEmpty);
      final copies = names().where((n) => n != 'p.canvas').toList();
      expect(copies, hasLength(1));
      expect(File('${folder.path}/${copies.single}').readAsStringSync(), 'other');
      expect(conflictCopyOriginalNames(copies.single), contains('p.canvas'));
      expect(f.readAsStringSync(), 'new');
    });

    test('a clean write leaves only the page', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.done);
      expect(names(), ['p.canvas']);
    });

    // R-2: right before the aside goes, the page's path must still hold exactly
    // the new text; otherwise the aside stays and the answer is unconfirmed.
    group('the publication is re-checked before the aside goes', () {
      // What a rival does to the page's path during the cleanup.
      void older(File f) => f.writeAsStringSync('old');
      final rivals = <(String, void Function(File f))>[
        ('the expected (older) bytes', older),
        ('newer bytes', (f) => f.writeAsStringSync('newer')),
        ('nothing', (f) => f.deleteSync()),
        ('a folder', (f) {
          f.deleteSync();
          Directory(f.path).createSync();
        }),
        ('a stub beside it', (f) => File('${folder.path}/.p.canvas.icloud').writeAsStringSync('')),
        ('equal-length other bytes with the time put back', (f) {
          final time = f.lastModifiedSync();
          f.writeAsStringSync('xyz');
          f.setLastModifiedSync(time);
        }),
      ];
      for (final (name, rival) in rivals) {
        test('$name at the page: unconfirmed, and the old bytes stay beside it', () async {
          final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
          w.beforeAsideDelete = (_) async => rival(f);
          expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.unconfirmed);
          final copies = names().where((n) => n != 'p.canvas' && !n.startsWith('.')).toList();
          expect(copies, hasLength(1), reason: names().join(', '));
          expect(verifiedText(copies.single), 'old');
        });
      }

      test('the expected bytes at the page: the rival is untouched', () async {
        final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
        w.beforeAsideDelete = (_) async => f.writeAsStringSync('rival');
        expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.unconfirmed);
        expect(f.readAsStringSync(), 'rival');
      });

      test('replaced between the final check and the unlink: unconfirmed', () async {
        final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
        w.beforeFinalCheck = (_) async => older(f);
        expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.unconfirmed);
        expect(verified(), hasLength(1));
        expect(verifiedText(verified().single), 'old');
      });

      // The aside's own doubt, with the page as published or not.
      for (final (aside, change) in <(String, void Function(File aside))>[
        ('changed', (a) => a.writeAsStringSync('other')),
        ('missing', (a) => a.deleteSync()),
        ('throwing', (_) => throw StateError('hook')),
      ]) {
        test('aside $aside, page as published: done', () async {
          final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
          w.beforeAsideDelete = (a) async => change(a);
          expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.done);
          expect(f.readAsStringSync(), 'new');
        });

        test('aside $aside, older bytes at the page: unconfirmed', () async {
          final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
          w.beforeAsideDelete = (a) async {
            older(f);
            change(a);
          };
          expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.unconfirmed);
          expect(f.readAsStringSync(), 'old');
        });
      }

      // Discovery R-1: the page's identity brackets the publication read.
      test('R-1: the page swapped for an equal copy right after the publication read: unconfirmed, the aside stays', () async {
        final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
        var calls = 0;
        w.stampOf = (p) {
          // The second stamp of the page is taken right after its read: a sync
          // client has put an identical copy (same bytes, same time) there.
          if (p == f.path && ++calls == 2) {
            final time = f.lastModifiedSync();
            File('${f.path}.swap')
              ..writeAsBytesSync(f.readAsBytesSync())
              ..setLastModifiedSync(time)
              ..renameSync(f.path);
          }
          return publicationStamp(p);
        };
        expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.unconfirmed);
        expect(calls, greaterThanOrEqualTo(2));
        expect(verified(), hasLength(1));
        expect(verifiedText(verified().single), 'old');
      });

      test('R-1: the page\'s identity unavailable: unconfirmed, nothing deleted', () async {
        final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
        w.stampOf = (_) => null;
        expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.unconfirmed);
        expect(f.readAsStringSync(), 'new');
        expect(verified(), hasLength(1));
        expect(verifiedText(verified().single), 'old');
      });

      test('no file stamps, the page as published: done, the aside goes', () async {
        final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
        w.stampOf = (_) => noStampsHere;
        expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.done);
        expect(names(), ['p.canvas']);
      });

      test('no file stamps, other bytes at the page: unconfirmed, the aside stays', () async {
        final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
        w.stampOf = (_) => noStampsHere;
        w.beforeAsideDelete = (_) async => f.writeAsStringSync('newer');
        expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.unconfirmed);
        expect(verifiedText(verified().single), 'old');
      });

      test('no file stamps once, then a stamp: unconfirmed, the aside stays', () async {
        final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
        var calls = 0;
        w.stampOf = (p) => p == f.path && ++calls > 1 ? publicationStamp(p) : noStampsHere;
        expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.unconfirmed);
        expect(calls, greaterThan(1));
        expect(verifiedText(verified().single), 'old');
      });

      // Verification R-2 (V-2): the publication confirmed, then the aside's
      // final read fails on a lock; during the wait before the retry the page
      // is put back to its older version, and the lock outlasts the retry's
      // reads. The first verdict must not stand.
      test('V-2: the page put back during a lock retry of the aside: unconfirmed, the aside stays', () async {
        final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
        RandomAccessFile? hold;
        addTearDown(() => hold?.closeSync());
        w.afterFinalRead = (path) async {
          if (hold != null) return;
          hold = File(path).openSync()..lockSync(FileLock.exclusive);
        };
        var stamps = 0;
        w.stampOf = (p) {
          // Right after the first try's publication check: the put back lands
          // in the wait before the retry.
          if (p == f.path && ++stamps == 2) Timer.run(() => older(f));
          return publicationStamp(p);
        };
        expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.unconfirmed);
        expect(f.readAsStringSync(), 'old', reason: 'the page was put back');
        hold?.closeSync();
        hold = null;
        expect(verified(), hasLength(1));
        expect(verifiedText(verified().single), 'old');
      }, skip: Platform.isWindows ? false : 'needs a read that fails (lock, Windows)');

      test('R-1 control: the real identity, nothing changes: done, the aside goes', () async {
        final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
        expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.done);
        expect(names(), ['p.canvas']);
      });

      test('rollover keeps the aside, page as published: done', () async {
        final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
        expect(
          await w.replacePage(f.path, expected: old, text: fresh, stillRedundant: () => false),
          PageReplace.done,
        );
        expect(verified(), hasLength(1));
      });

      test('rollover keeps the aside, older bytes at the page: unconfirmed', () async {
        final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
        w.beforeAsideDelete = (_) async => older(f);
        expect(
          await w.replacePage(f.path, expected: old, text: fresh, stillRedundant: () => false),
          PageReplace.unconfirmed,
        );
        expect(verifiedText(verified().single), 'old');
      });
    });

    test('changed bytes: nothing is written', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('someone else');
      expect(await w.replacePage(f.path, expected: utf8.encode('old'), text: utf8.encode('new')), PageReplace.changed);
      expect(f.readAsStringSync(), 'someone else');
      expect(folder.listSync(), hasLength(1));
    });

    test('refuses a folder it was not given, a file that is not a page, a missing file and a subfolder', () async {
      final other = Directory('${root.path}/Other')..createSync();
      final elsewhere = File('${other.path}/p.canvas')..writeAsStringSync('old');
      final notPage = File('${folder.path}/p.json')..writeAsStringSync('old');
      Directory('${folder.path}/sub').createSync();
      final nested = File('${folder.path}/sub/p.canvas')..writeAsStringSync('old');
      for (final f in [elsewhere, notPage, nested, File('${folder.path}/missing.canvas')]) {
        expect(await w.replacePage(f.path, expected: utf8.encode('old'), text: utf8.encode('new')), PageReplace.refused, reason: f.path);
      }
      expect(elsewhere.readAsStringSync(), 'old');
      expect(notPage.readAsStringSync(), 'old');
      expect(nested.readAsStringSync(), 'old');
      // A path that climbs out of the folder resolves outside it.
      expect(
        await w.replacePage('${folder.path}/../Other/p.canvas', expected: utf8.encode('old'), text: utf8.encode('new')),
        PageReplace.refused,
      );
      expect(elsewhere.readAsStringSync(), 'old');
    });

    test('refuses a link, whether it points inside or outside', () async {
      final target = File('${root.path}/Other.canvas')..writeAsStringSync('old');
      final link = Link('${folder.path}/l.canvas');
      try {
        link.createSync(target.path);
      } on FileSystemException {
        return; // Links need a privilege on this machine: nothing to test.
      }
      expect(await w.replacePage(link.path, expected: utf8.encode('old'), text: utf8.encode('new')), PageReplace.refused);
      expect(target.readAsStringSync(), 'old');
    });

    test('a folder that is a link out of the listed ones is not a listed folder', () async {
      final real = Directory('${root.path}/Real')..createSync();
      final f = File('${real.path}/p.canvas')..writeAsStringSync('old');
      final dirLink = Link('${folder.path}/viaLink');
      try {
        dirLink.createSync(real.path);
      } on FileSystemException {
        return;
      }
      expect(
        await w.replacePage('${dirLink.path}/p.canvas', expected: utf8.encode('old'), text: utf8.encode('new')),
        PageReplace.refused,
      );
      expect(f.readAsStringSync(), 'old');
    });

    test('appendLog tries again while a trim holds the log, and never throws', () async {
      final log = File('${data.path}/$aiMcpLogFileName')..writeAsStringSync('first\n');
      // Another process holds the log's lock, as the app's trim does.
      final lock = await RunningLock.holdLog(data);
      final started = DateTime.now();
      var finished = false;
      final append = w.appendLog('{"late":1}').whenComplete(() => finished = true);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(finished, isFalse, reason: 'nothing lands while the lock is held');
      await lock.release();
      expect(await append, isTrue);
      expect(DateTime.now().difference(started).inMilliseconds, greaterThanOrEqualTo(550));
      expect(log.readAsStringSync(), 'first\n{"late":1}\n');
    });

    test('appendLog after a torn last line starts a new line, and only appends', () async {
      final log = File('${data.path}/$aiMcpLogFileName');
      // A multi-byte character cut in half, no newline.
      log.writeAsBytesSync([...utf8.encode('{"a":1}\n{"t":"'), 0xE2, 0x82]);
      final before = log.readAsBytesSync();
      expect(await w.appendLog('{"b":2}'), isTrue);
      final after = log.readAsBytesSync();
      expect(after.sublist(0, before.length), before);
      expect(utf8.decode(after.sublist(before.length)), '\n{"b":2}\n');
      expect(await w.appendLog('{"c":3}'), isTrue);
      expect(utf8.decode(log.readAsBytesSync(), allowMalformed: true).split('\n').where((l) => l.isNotEmpty).last, '{"c":3}');
    });

    test('appendLog refuses a log that is a link', () async {
      final target = File('${root.path}/elsewhere.txt')..writeAsStringSync('keep');
      final link = Link('${data.path}/$aiMcpLogFileName');
      try {
        link.createSync(target.path);
      } on FileSystemException {
        return;
      }
      expect(await w.appendLog('{"x":1}'), isFalse);
      expect(target.readAsStringSync(), 'keep');
    });

    test('appendLog appends lines, refuses a line with a newline, and does not create the data folder', () async {
      expect(await w.appendLog('{"a":1}'), isTrue);
      expect(await w.appendLog('{"b":2}'), isTrue);
      expect(await w.appendLog('{"c":\n3}'), isFalse);
      expect(File('${data.path}/$aiMcpLogFileName').readAsStringSync(), '{"a":1}\n{"b":2}\n');
      final gone = ClosedWriter(dataDir: Directory('${root.path}/nope'), folders: const []);
      expect(await gone.appendLog('{}'), isFalse);
      expect(Directory('${root.path}/nope').existsSync(), isFalse);
    });
  });

  group('the narrow writer and files that are not downloaded', () {
    late Directory folder;
    late ClosedWriter w;
    final old = utf8.encode('old');
    final fresh = utf8.encode('new');

    setUp(() {
      folder = Directory('${root.path}/Writer')..createSync();
      w = ClosedWriter(dataDir: data, folders: [folder.path]);
    });
    tearDown(() {
      debugDatalessAbi = null;
      debugResetDataless();
    });

    // Every existing file counts as dataless: the lookup can't be made here.
    void failClosed() {
      debugDatalessAbi = Abi.macosX64; // no lstat$INODE64 off Apple: every existing file fails closed
      debugResetDataless();
    }

    const noLstat = 'a real lstat exists: nothing fails closed';
    final skipOnMac = Platform.isMacOS ? noLstat : null;

    List<String> names() => folder.listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last).toList()..sort();

    test('a missing page with its stub beside it is busy, never refused as absent', () async {
      File('${folder.path}/.p.canvas.icloud').writeAsStringSync('');
      expect(await w.replacePage('${folder.path}/p.canvas', expected: old, text: fresh), PageReplace.busy);
      expect(names(), ['.p.canvas.icloud']);
      // Without a stub it is refused, as before.
      expect(await w.replacePage('${folder.path}/q.canvas', expected: old, text: fresh), PageReplace.refused);
    });

    test('a dataless target is busy before any read, and nothing is written', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      failClosed();
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.busy);
      expect(names(), ['p.canvas']);
      debugDatalessAbi = null;
      expect(f.readAsStringSync(), 'old');
    }, skip: skipOnMac);

    test('a dataless aside is put back, then busy', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      // Fine at the first look; dataless once it is set aside.
      w.beforeAside = () async {
        debugDatalessAbi = Abi.macosX64; // no lstat$INODE64 off Apple: every existing file fails closed
        debugResetDataless();
      };
      // The target check runs before beforeAside, so only the aside's does.
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.busy);
      debugDatalessAbi = null;
      expect(names(), ['p.canvas']);
      expect(f.readAsStringSync(), 'old');
    }, skip: skipOnMac);

    test('a readable page with a stub beside it is busy before anything moves', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      File('${folder.path}/.p.canvas.icloud').writeAsStringSync('');
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.busy);
      expect(names(), ['.p.canvas.icloud', 'p.canvas']);
      expect(f.readAsStringSync(), 'old');
    });

    test('R-2: a page that is not downloaded when the aside goes is unconfirmed; the aside stays', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      w.beforeFinalCheck = (_) async => failClosed();
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.unconfirmed);
      debugDatalessAbi = null;
      expect(names(), hasLength(2));
      expect(f.readAsStringSync(), 'new');
    }, skip: skipOnMac);

    test('an ordinary replace still drops its aside', () async {
      final f = File('${folder.path}/p.canvas')..writeAsStringSync('old');
      expect(await w.replacePage(f.path, expected: old, text: fresh), PageReplace.done);
      expect(names(), ['p.canvas']);
    });

    test('the writer has no platform case: no Platform.isMacOS, Platform.isIOS or iCloud name', () {
      final src = File('lib/src/closed_writer.dart').readAsStringSync();
      final code = src.split(RegExp(r'\r?\n')).where((l) => !l.trimLeft().startsWith('//')).join('\n');
      expect(RegExp(r'Platform\.is(MacOS|IOS)|icloud', caseSensitive: false).hasMatch(code), isFalse);
    });
  });
}

// A save of the page at [path] by Noted, at the worst moment: the page is moved
// when the server makes its temporary file (after its first look), and is back
// once the server has found nothing at the path.
final class _MovedForAMoment extends IOOverrides {
  _MovedForAMoment(this.path);

  final String path;
  bool moved = false, back = false;

  // By name: the server spells the folder its own way (`\` on Windows).
  static String _name(String path) => path.split(RegExp(r'[\\/]')).last;

  @override
  File createFile(String path) {
    if (!moved && path.contains('.noted_mcp-')) {
      moved = true;
      super.createFile(this.path).renameSync('${this.path}.moved');
    }
    return super.createFile(path);
  }

  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) {
    final type = super.fseGetTypeSync(path, followLinks);
    if (moved && !back && _name(path) == _name(this.path) && type == FileSystemEntityType.notFound) {
      back = true;
      super.createFile('$path.moved').renameSync(path);
    }
    return type;
  }
}
