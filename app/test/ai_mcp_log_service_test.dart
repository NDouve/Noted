// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted_core/noted_core.dart';

import 'support/real_io.dart';

void main() {
  late Directory data;
  late AiAccessService service;
  final codes = <String, String>{}; // target id -> code id

  setUp(() {
    data = Directory.systemTemp.createTempSync('noted_mcplog');
    service = AiAccessService(aliasFolder: Directory('${data.path}/aliases'), dataFolder: data);
    // The codes the log entries below are about.
    for (final t in [
      const AiCodeTarget.box('b1', page: 'p1'),
      const AiCodeTarget.box('other'),
      const AiCodeTarget.page('pg'),
      const AiCodeTarget.binder('bd'),
    ]) {
      codes[t.id] = service.store.issue(target: t, role: AiCodeRole.reader, label: 'Chat ${t.id}').record.id;
    }
  });

  tearDown(() {
    service.dispose();
    data.deleteSync(recursive: true);
  });

  AiMcpLogEntry entry(
    int second, {
    AiCodeTarget? target,
    String result = 'ok',
    String op = 'write_box',
    String app = 'Claude Code',
  }) => AiMcpLogEntry(
    time: DateTime.utc(2026, 11, 1, 10, 0, second),
    code: codes[(target ?? const AiCodeTarget.box('b1')).id]!,
    target: target ?? const AiCodeTarget.box('b1', page: 'p1'),
    op: op,
    app: app,
    label: 'Chat as the server saw it',
    result: result,
  );

  void append(Iterable<AiMcpLogEntry> entries) {
    service.mcpLog.writeAsStringSync(
      [for (final e in entries) '${e.encode()}\n'].join(),
      mode: FileMode.append,
    );
  }

  group('activity', () {
    test('merges the server log into a box\'s activity, marked closed, sorted by time', () {
      service.log.append(
        AiActivityEntry(
          time: DateTime.utc(2026, 11, 1, 10, 0, 5),
          code: 'c1',
          target: const AiCodeTarget.box('b1'),
          op: 'read_box',
          app: 'App',
          label: 'Chat',
          result: 'ok',
        ),
      );
      append([entry(9), entry(1), entry(3, target: const AiCodeTarget.box('other'))]);
      final merged = service.activity('b1');
      expect(merged.map((e) => (e.time.second, e.op)), [(1, 'write_box'), (5, 'read_box'), (9, 'write_box')]);
      expect(merged.map((e) => e.extra['closed']), [true, null, true]);
      expect(merged.first.app, 'Claude Code');
      expect(merged.first.label, 'Chat b1', reason: 'the code is named in the store');
      expect(merged.first.target.page, 'p1');
    });

    test('drops entries of a code that is not a code of that target, and cleans the app name', () {
      append([
        entry(1),
        entry(2, app: 'Evil\n\u0007App\u202E x'),
        AiMcpLogEntry(
          time: DateTime.utc(2026, 11, 1, 10, 0, 3),
          code: '0123456789abcdef', // not a code
          target: const AiCodeTarget.box('b1'),
          op: 'write_box',
          result: 'ok',
        ),
        AiMcpLogEntry(
          time: DateTime.utc(2026, 11, 1, 10, 0, 4),
          code: codes['other']!, // a code of another box
          target: const AiCodeTarget.box('b1'),
          op: 'write_box',
          result: 'ok',
        ),
      ]);
      final shown = service.activity('b1');
      expect(shown.map((e) => e.time.second), [1, 2]);
      expect(shown.last.app, 'Evil  App x');
      // A revoked code's old entries stay, marked revoked.
      service.store.revoke(codes['b1']!);
      final after = service.activity('b1');
      expect(after.map((e) => e.time.second), [1, 2]);
      expect(after.every((e) => e.extra['revoked'] == true), isTrue);
      expect(after.where((e) => e.extra['closed'] == true), isNotEmpty);
    });

    test('a page or binder gets the entries about it, a refusal and a pending approval included', () {
      append([
        entry(1, target: const AiCodeTarget.page('pg'), op: 'read_page'),
        entry(2, target: const AiCodeTarget.page('pg'), op: 'search', result: 'pending_approval'),
        entry(3, target: const AiCodeTarget.binder('bd'), op: 'list_pages', result: 'expired'),
      ]);
      expect(service.activityFor(AiCodeTargetKind.page, 'pg').map((e) => e.result), ['ok', 'pending_approval']);
      expect(service.activityFor(AiCodeTargetKind.binder, 'bd').single.op, 'list_pages');
      expect(service.activityFor(AiCodeTargetKind.binder, 'pg'), isEmpty);
    });

    test('skips lines that are not entries, and a missing or unreadable log is empty', () {
      expect(service.activity('b1'), isEmpty);
      service.mcpLog.writeAsStringSync('junk\n${entry(1).encode()}\n{"time":"x"}\n');
      expect(service.activity('b1'), hasLength(1));
      service.mcpLog.deleteSync();
      service.mcpLog.createSync();
      service.mcpLog.writeAsBytesSync([0xFF, 0xFE, 0x00]);
      expect(service.activity('b1'), isEmpty);
    });

    test('a torn multi-byte last line hides no other entry, a pending approval included', () {
      service.mcpLog.writeAsBytesSync([
        ...utf8.encode('${entry(1).encode()}\n${entry(2, target: const AiCodeTarget.page('pg'), result: 'pending_approval').encode()}\n'),
        ...utf8.encode('{"time":"2026-11-01T10:00:03Z","app":"'),
        0xE2,
        0x82, // the first two bytes of a three-byte character
      ]);
      expect(service.mcpLogEntries().map((e) => e.result), ['ok', 'pending_approval']);
      expect(service.mcpLogEntries().where((e) => e.isPendingApproval), hasLength(1));
      expect(service.activity('b1'), hasLength(1));
    });

    test('pruning revoked codes still works with a torn multi-byte last line', () {
      service.mcpLog.writeAsBytesSync([...utf8.encode('${entry(1).encode()}\n{"app":"'), 0xE2, 0x82]);
      service.store.revoke(codes['other']!);
      expect(service.pruneRevokedCodes(), 1);
      expect(service.store.codes().any((r) => r.id == codes['b1']), isTrue, reason: 'still has activity');
    });

    test('listeners are told when the log file changes', () async {
      final polled = AiAccessService(aliasFolder: Directory('${data.path}/aliases'), dataFolder: data, pollInterval: const Duration(milliseconds: 50));
      addTearDown(polled.dispose);
      var told = 0;
      polled.addListener(() => told++);
      // no-fixed-wait: a negative check, an unchanged log tells nobody
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(told, 0);
      append([entry(1)]);
      await realIoUntil(() => told > 0, 'the listener to be told');
      expect(told, greaterThan(0));
      expect(polled.activity('b1'), hasLength(1));
    });
  });

  group('trimming the server log', () {
    List<String> lines() => service.mcpLog.readAsStringSync().split('\n').where((l) => l.isNotEmpty).toList();

    test('keeps the last 1000 lines once it holds more, in place', () {
      append([for (var i = 0; i < 1200; i++) entry(i % 60, op: 'op$i')]);
      expect(service.trimMcpLog(), isTrue);
      final kept = lines();
      expect(kept, hasLength(1000));
      expect(parseAiMcpLog(kept.first).single.op, 'op200');
      expect(parseAiMcpLog(kept.last).single.op, 'op1199');
      expect(service.mcpLog.readAsStringSync(), endsWith('\n'));
    });

    test('keeps the receipts of filings that count, before the lines it drops', () {
      InboxReceiptRow receipt(String id, AiEntryState state, int days) => InboxReceiptRow(
        time: DateTime.now().toUtc().subtract(Duration(days: days)),
        connection: localConnectionId,
        binder: 'bd',
        folder: 'vol 7',
        entry: id,
        content: 'hash',
        made: DateTime.utc(2026),
        label: 'An app',
        eol: '\n',
        version: 'v1',
        state: state,
      );
      final receipts = [
        receipt('open', AiEntryState.started, 400),
        receipt('done', AiEntryState.started, 89),
        receipt('done', AiEntryState.landed, 89),
        receipt('old', AiEntryState.started, 91),
        receipt('old', AiEntryState.landed, 91),
      ];
      // The last of 'later' is among the lines that stay anyway.
      final later = [receipt('later', AiEntryState.started, 1), receipt('later', AiEntryState.landed, 1)];
      service.mcpLog.writeAsStringSync(
        [
          for (final r in receipts) r.encode(),
          later.first.encode(),
          for (var i = 0; i < 12; i++) entry(1, op: 'op$i').encode(),
          later.last.encode(),
          '',
        ].join('\n'),
      );
      expect(service.trimMcpLog(keep: 3), isTrue);
      expect(lines(), [
        receipts[0].encode(),
        receipts[2].encode(),
        entry(1, op: 'op10').encode(),
        entry(1, op: 'op11').encode(),
        later.last.encode(),
      ]);
    });

    test('leaves a log of 1000 lines or fewer alone', () {
      append([for (var i = 0; i < 1000; i++) entry(1, op: 'op$i')]);
      final before = service.mcpLog.readAsBytesSync();
      expect(service.trimMcpLog(), isFalse);
      expect(service.mcpLog.readAsBytesSync(), before);
      expect(service.trimMcpLog(), isFalse);
    });

    test('a log another handle holds locked is not rewritten, and nothing throws', () {
      if (!Platform.isWindows) return; // in-process locks only conflict on Windows
      append([for (var i = 0; i < 1100; i++) entry(1, op: 'op$i')]);
      final before = service.mcpLog.readAsBytesSync();
      final other = service.mcpLog.openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
      expect(service.trimMcpLog(), isFalse);
      other
        ..unlockSync()
        ..closeSync();
      expect(service.mcpLog.readAsBytesSync(), before);
      expect(service.trimMcpLog(), isTrue, reason: 'once it is free');
    });

    test('a missing file is not created', () {
      expect(service.trimMcpLog(), isFalse);
      expect(service.mcpLog.existsSync(), isFalse);
    });

    test('a line being written (no newline yet) is kept, and a later append still lands after it', () {
      append([for (var i = 0; i < 12; i++) entry(1, op: 'op$i')]);
      service.mcpLog.writeAsStringSync('{"time":"2026-11-01T10:00:00Z","co', mode: FileMode.append);
      expect(service.trimMcpLog(keep: 5), isTrue);
      final text = service.mcpLog.readAsStringSync();
      expect(text.split('\n').length, 5, reason: '4 whole lines and the partial one');
      expect(text, endsWith('{"time":"2026-11-01T10:00:00Z","co'));
      expect(text, contains('op11'));
      expect(text, isNot(contains('op6"')), reason: 'only the 4 newest whole lines');
      // The appender finishes its line and appends the next after trimming.
      service.mcpLog.writeAsStringSync('de":"x"}\n${entry(2, op: 'after').encode()}\n', mode: FileMode.append);
      expect(parseAiMcpLog(service.mcpLog.readAsStringSync()).last.op, 'after');
    });

    test('trimming with a torn multi-byte last line keeps the whole lines and the torn bytes', () {
      append([for (var i = 0; i < 12; i++) entry(1, op: 'op$i')]);
      final torn = [0xE2, 0x82];
      service.mcpLog.writeAsBytesSync(torn, mode: FileMode.append);
      expect(service.trimMcpLog(keep: 5), isTrue);
      final bytes = service.mcpLog.readAsBytesSync();
      expect(bytes.sublist(bytes.length - 2), torn);
      final entries = parseAiMcpLog(utf8.decode(bytes, allowMalformed: true));
      expect(entries.map((e) => e.op), ['op8', 'op9', 'op10', 'op11']);
    });

    test('a log that cannot be opened is not touched', () {
      // A directory where the file should be: nothing to read or write.
      service.mcpLog.createSync();
      final dirService = AiAccessService(dataFolder: Directory('${data.path}/sub')..createSync());
      addTearDown(dirService.dispose);
      Directory(dirService.mcpLog.path).createSync();
      expect(dirService.trimMcpLog(), isFalse);
      expect(Directory(dirService.mcpLog.path).existsSync(), isTrue);
    });

    test('with polling on, the service trims when the log has grown too long', () async {
      append([for (var i = 0; i < 1100; i++) entry(1, op: 'op$i')]);
      final polled = AiAccessService(aliasFolder: Directory('${data.path}/aliases'), dataFolder: data, pollInterval: const Duration(milliseconds: 50));
      addTearDown(polled.dispose);
      expect(lines(), hasLength(1000), reason: 'trimmed when the service started');
      append([for (var i = 0; i < 50; i++) entry(1, op: 'more$i')]);
      await realIoUntil(
        () => lines().length == 1000 && parseAiMcpLog(lines().last).single.op == 'more49',
        'the changed log to be trimmed',
      );
      expect(lines(), hasLength(1000), reason: 'and when it changed');
      expect(parseAiMcpLog(lines().last).single.op, 'more49');
    });
  });
}
