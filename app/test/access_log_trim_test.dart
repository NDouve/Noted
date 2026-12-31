// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The trim of the MCP server's access log, stopped at every point: no receipt
// of a filing that counts is lost, and none reads as what it never was (Codex
// 2026-12-29 run-diff R-2).

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/access_log_trim.dart';
import 'package:noted_core/noted_core.dart';

class _Stopped implements Exception {}

typedef _Overwrite = void Function(RandomAccessFile raf, int at, List<int> bytes);

class _Trim extends AccessLogTrim {
  _Trim(super.log, {this.onOverwrite, this.onFlush, this.onDelete});

  final _Overwrite? onOverwrite;
  final void Function()? onFlush;
  final void Function()? onDelete;

  @override
  void overwrite(RandomAccessFile raf, int at, List<int> bytes) =>
      onOverwrite == null ? super.overwrite(raf, at, bytes) : onOverwrite!(raf, at, bytes);

  @override
  void flush(RandomAccessFile raf) {
    super.flush(raf);
    onFlush?.call();
  }

  @override
  void deleteBeside() => onDelete == null ? super.deleteBeside() : onDelete!();
}

void main() {
  late Directory data;
  late File log;
  late File beside;
  final now = DateTime.utc(2026, 12, 31, 12);

  setUp(() {
    data = Directory.systemTemp.createTempSync('noted_log_trim');
    log = File('${data.path}/$aiMcpLogFileName');
    beside = File('${log.path}$inboxReceiptsFileSuffix');
  });
  tearDown(() => data.deleteSync(recursive: true));

  // With [old] too long ago for a finished one to count.
  String receipt(String id, AiEntryState state, int second, {bool old = false}) => InboxReceiptRow(
    time: DateTime.utc(2026, old ? 9 : 12, old ? 1 : 30, 10, 0, second),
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
  ).encode();

  String other(int i) => AiMcpLogEntry(
    time: DateTime.utc(2026, 12, 30, 9, 0, i),
    code: '0123456789abcdef',
    target: const AiCodeTarget.binder('bd'),
    op: 'op$i',
    result: 'ok',
  ).encode();

  // Lines of one length, so the end of an old one fits the start of a new one.
  final aligned = [
    other(1),
    receipt('a', AiEntryState.voided, 1),
    receipt('b', AiEntryState.voided, 9),
    receipt('a', AiEntryState.landed, 12),
    receipt('b', AiEntryState.landed, 13),
    receipt('c', AiEntryState.started, 14),
    other(2),
    receipt('d', AiEntryState.landed, 15),
    other(3),
  ];
  const alignedOutcome = {'a': 'landed', 'b': 'landed', 'c': 'started', 'd': 'landed'};

  // The clock was set back before the last row of `a` and of `b`.
  final setBack = [
    other(1),
    receipt('a', AiEntryState.started, 50),
    receipt('b', AiEntryState.voided, 51),
    receipt('a', AiEntryState.landed, 12),
    receipt('b', AiEntryState.started, 13),
    other(2),
    other(3),
  ];

  // A line to drop before the only receipt of an entry.
  final short = ['{"op":"x"}', receipt('a', AiEntryState.landed, 12), for (var i = 0; i < 3; i++) other(i)];

  late List<String> whole;
  late Map<String, String> outcome;
  setUp(() => (whole, outcome) = (aligned, alignedOutcome));

  void fill() {
    log.writeAsStringSync(whole.map((l) => '$l\n').join());
    if (beside.existsSync()) beside.deleteSync();
  }

  // As the server reads them.
  Map<String, String> read({bool both = true}) => {
    for (final r in parseInboxReceipts(
      utf8.decode(log.readAsBytesSync(), allowMalformed: true),
      beside: both && beside.existsSync() ? beside.readAsStringSync() : '',
    ).rows.values)
      r.entry: r.state.wire,
  };

  bool trim({_Overwrite? onOverwrite, void Function()? onFlush, void Function()? onDelete, int keep = 2}) =>
      _Trim(log, onOverwrite: onOverwrite, onFlush: onFlush, onDelete: onDelete).run(keep: keep, now: now);

  // After a stop: nothing is lost or made up, and the next trim leaves the log
  // alone with all of it.
  void stoppedWell(String where) {
    expect(read(), outcome, reason: where);
    trim();
    expect(read(both: false), outcome, reason: '$where, after the next trim');
    expect(beside.existsSync(), isFalse, reason: where);
  }

  test('a whole trim leaves the receipts that count and the last lines, and nothing beside the log', () {
    fill();
    expect(trim(), isTrue);
    expect(log.readAsLinesSync(), [whole[3], whole[4], whole[5], whole[7], whole[8]]);
    expect(beside.existsSync(), isFalse);
    expect(trim(), isFalse);
  });

  for (final (name, lines, expected) in [
    ('lines of one length', aligned, alignedOutcome),
    ('a short line first', short, {'a': 'landed'}),
    ('the clock set back', setBack, {'a': 'landed', 'b': 'started'}),
  ]) {
    test('stopped at any byte of the overwrite, every receipt that counts is still read as it was ($name)', () {
      (whole, outcome) = (lines, expected);
      fill();
      var total = 0;
      trim(
        onOverwrite: (raf, at, bytes) {
          total += bytes.length;
          raf.setPositionSync(at);
          raf.writeFromSync(bytes);
        },
      );
      expect(total, greaterThan(500));
      for (var stop = 0; stop <= total; stop++) {
        fill();
        var left = stop;
        final done = trim(
          onOverwrite: (raf, at, bytes) {
            final n = min(left, bytes.length);
            left -= n;
            raf.setPositionSync(at);
            raf.writeFromSync(bytes, 0, n);
            if (n < bytes.length || left == 0) throw _Stopped();
          },
        );
        expect(done, isFalse);
        stoppedWell('stopped at byte $stop of $total');
      }
    });
  }

  for (final (name, lines, expected) in [
    ('lines of one length', aligned, alignedOutcome),
    ('the clock set back', setBack, {'a': 'landed', 'b': 'started'}),
  ]) {
    test('the same with the parts of a write landing in any order ($name)', () {
      (whole, outcome) = (lines, expected);
      // [step]: the write that is torn, of those with a flush after each. [lands]:
      // whether its block at an offset reached the disk.
      void torn(String where, bool Function(int block) lands, {required int size, required int step}) {
        fill();
        var now = 0;
        trim(
          onOverwrite: (raf, at, bytes) {
            for (var i = 0; i < bytes.length; i += size) {
              if (now == step && !lands(at + i)) continue;
              raf.setPositionSync(at + i);
              raf.writeFromSync(bytes, i, min(i + size, bytes.length));
            }
          },
          onFlush: () {
            if (now++ == step) throw _Stopped();
          },
        );
        expect(now, step + 1, reason: 'the trim has that many writes');
        stoppedWell('$where, write $step');
      }

      final half = whole.take(4).join('\n').length;
      for (var step = 0; step < 3; step++) {
        torn('the second half alone', (at) => at >= half, size: 1, step: step);
        for (var seed = 0; seed < 150; seed++) {
          final random = Random(seed);
          torn('blocks of seed $seed', (_) => random.nextBool(), size: const [16, 64, 512][seed % 3], step: step);
        }
      }
    });
  }

  test('stopped before the copy is deleted: it is deleted by the next trim, also one with nothing to drop', () {
    for (final keep in [2, 100]) {
      fill();
      trim(onDelete: () => throw _Stopped());
      expect(beside.existsSync(), isTrue);
      final before = log.readAsStringSync();
      expect(trim(keep: keep), isFalse);
      expect(beside.existsSync(), isFalse);
      expect(log.readAsStringSync(), before);
    }
  });

  group('a receipt that landed too long ago to count goes, and no older one of its entry comes back:', () {
    final started = receipt('a', AiEntryState.started, 1, old: true);
    final landed = receipt('a', AiEntryState.landed, 2, old: true);
    for (final (name, lines, left) in [
      ('beside the log', [other(1), landed, other(2), other(3)], started),
      ('beside the log, with one that counts', [other(1), landed, receipt('c', AiEntryState.started, 14), other(2), other(3)], started),
      ('in the last lines', [other(1), started, landed], null),
    ]) {
      void start() {
        whole = lines;
        fill();
        if (left != null) beside.writeAsStringSync('$left\n');
      }

      void neverStarted(String where) {
        expect(read()['a'], isNot('started'), reason: where);
        for (final keep in [2, 100]) {
          trim(keep: keep);
          expect(read()['a'], isNot('started'), reason: '$where, after a trim to $keep');
        }
      }

      test('stopped at any byte, or with the parts of a write in any order ($name)', () {
        start();
        var total = 0, writes = 0;
        trim(
          onOverwrite: (raf, at, bytes) {
            total += bytes.length;
            raf.setPositionSync(at);
            raf.writeFromSync(bytes);
          },
          onFlush: () => writes++,
        );
        expect(total, greaterThan(200));
        expect(writes, greaterThan(1));
        for (var stop = 0; stop <= total; stop++) {
          start();
          var bytesLeft = stop;
          trim(
            onOverwrite: (raf, at, bytes) {
              final n = min(bytesLeft, bytes.length);
              bytesLeft -= n;
              raf.setPositionSync(at);
              raf.writeFromSync(bytes, 0, n);
              if (n < bytes.length || bytesLeft == 0) throw _Stopped();
            },
          );
          neverStarted('stopped at byte $stop of $total');
        }
        for (var step = 0; step < writes; step++) {
          for (var seed = 0; seed < 40; seed++) {
            start();
            final random = Random(seed);
            var now = 0;
            trim(
              onOverwrite: (raf, at, bytes) {
                for (var i = 0; i < bytes.length; i += 64) {
                  if (now == step && random.nextBool()) continue;
                  raf.setPositionSync(at + i);
                  raf.writeFromSync(bytes, i, min(i + 64, bytes.length));
                }
              },
              onFlush: () {
                if (now++ == step) throw _Stopped();
              },
            );
            neverStarted('write $step, seed $seed');
          }
        }
      });

      test('stopped before the delete, or the delete fails ($name)', () {
        for (final error in [_Stopped(), const FileSystemException('held')]) {
          start();
          trim(onDelete: () => throw error);
          neverStarted('$error');
        }
      });
    }

    test('what is beside the log can\'t be deleted: nothing is trimmed', () {
      whole = [other(1), landed, other(2), other(3)];
      fill();
      beside.writeAsStringSync('$started\n');
      final before = log.readAsStringSync();
      expect(trim(onDelete: () => throw const FileSystemException('held')), isFalse);
      expect(log.readAsStringSync(), before);
      expect(trim(), isTrue);
      expect(log.readAsLinesSync(), [other(2), other(3)]);
      expect(beside.existsSync(), isFalse);
    });
  });

  test('a copy another program holds stays for the next trim, and the trim counts', () {
    fill();
    expect(trim(onDelete: () => throw const FileSystemException('held')), isTrue);
    expect(beside.existsSync(), isTrue);
    expect(read(both: false), outcome);
  });

  test('receipts missing from the log are put back before anything else, whatever the log holds', () {
    log.writeAsStringSync('${other(1)}\n${receipt('a', AiEntryState.voided, 1)}\n{"time":"cut');
    beside.writeAsStringSync(
      '${receipt('a', AiEntryState.landed, 12)}\n${receipt('b', AiEntryState.landed, 13)}\n{"ti',
    );
    expect(trim(keep: 100), isFalse);
    expect(read(both: false), {'a': 'landed', 'b': 'landed'});
    expect(log.readAsLinesSync(), hasLength(5));
    expect(beside.existsSync(), isFalse);
  });

  test('a copy that is cut short leaves the log whole', () {
    fill();
    final before = log.readAsStringSync();
    beside.writeAsStringSync('${whole[3]}\n${whole[4].substring(0, 200)}');
    expect(read(), outcome);
    trim(keep: 100);
    expect(log.readAsStringSync(), before);
  });

  test('no copy can be written: no trim', () {
    fill();
    final before = log.readAsStringSync();
    Directory(beside.path).createSync();
    expect(trim(), isFalse);
    expect(log.readAsStringSync(), before);
  });

  test('a log without receipts is shortened without a copy', () {
    log.writeAsStringSync([for (var i = 0; i < 9; i++) '${other(i)}\n'].join());
    expect(trim(onDelete: () => fail('there is no copy')), isTrue);
    expect(log.readAsLinesSync(), [other(7), other(8)]);
    expect(beside.existsSync(), isFalse);
  });
}
