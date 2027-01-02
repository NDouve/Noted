// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  final at = DateTime.utc(2026, 12, 27, 12);
  InboxReceiptRow row(String entry, AiEntryState state, {DateTime? time, String eol = '\n'}) => InboxReceiptRow(
    time: time ?? at,
    connection: localConnectionId,
    binder: 'b1',
    folder: 'vol 7',
    entry: entry,
    content: 'hash',
    made: at,
    label: 'An app',
    eol: eol,
    version: 'v1',
    state: state,
  );

  test('a row is one line that reads back whole, for each line ending', () {
    for (final eol in ['\n', '\r\n', '\r']) {
      final line = row('e1', AiEntryState.started, eol: eol).encode();
      expect(line, isNot(matches(RegExp('[\r\n]'))));
      final back = parseInboxReceipts('$line\r\n').rows[(localConnectionId, 'e1')]!;
      expect(back.encode(), line);
      expect(back.eol, eol);
    }
  });

  test('the last row of an entry counts; a line cut short and other lines are none', () {
    final cut = row('e2', AiEntryState.started).encode();
    final text = [
      row('e1', AiEntryState.started).encode(),
      'not json $inboxReceiptOp',
      row('e1', AiEntryState.landed).encode(),
      cut.substring(0, cut.length - 5),
    ].join('\n');
    final (:rows, :unreadable) = parseInboxReceipts(text);
    expect(rows.keys, [(localConnectionId, 'e1')]);
    expect(rows.values.single.state, AiEntryState.landed);
    expect(unreadable, isEmpty);
  });

  test('a receipt this build can\'t read is told apart', () {
    final json = jsonDecode(row('e1', AiEntryState.started).encode()) as Map<String, Object?>;
    final line = jsonEncode({...json, 'state': 'new'});
    expect(parseInboxReceipts(line).unreadable, {(localConnectionId, 'e1')});
    expect(inboxReceiptLinesToKeep([line], at.add(const Duration(days: 9999))), {0});
    expect(isInboxReceiptLine(line), isTrue);
  });

  test('kept in a trim: an unfinished one for good, a finished one for 90 days, of each entry the last', () {
    final lines = [
      row('open', AiEntryState.started).encode(),
      row('done', AiEntryState.started).encode(),
      row('done', AiEntryState.landed).encode(),
      '{"other":1}',
    ];
    expect(inboxReceiptLinesToKeep(lines, at.add(const Duration(days: 89))), {0, 2});
    expect(inboxReceiptLinesToKeep(lines, at.add(const Duration(days: 91))), {0});
  });

  group('the log and the file of its receipts:', () {
    const key = (localConnectionId, 'e1');
    final started = row('e1', AiEntryState.started).encode();
    final landed = row('e1', AiEntryState.landed, time: at.add(const Duration(seconds: 1))).encode();
    final voided = row('e1', AiEntryState.voided).encode();

    AiEntryState? stateOf(List<String> log, [List<String> beside = const []]) =>
        parseInboxReceipts(log.join('\n'), beside: beside.join('\n')).rows[key]?.state;

    test('in one file the last row counts, also when the clock was set back', () {
      final late = at.add(const Duration(hours: 1));
      for (final (first, then) in [(AiEntryState.started, AiEntryState.landed), (AiEntryState.voided, AiEntryState.started)]) {
        final lines = [row('e1', first, time: late).encode(), row('e1', then).encode()];
        expect(stateOf(lines), then);
        expect(stateOf([], lines), then);
        expect(inboxReceiptLinesToKeep(lines, late), {1});
        final merged = mergeInboxReceiptLines([], lines, late);
        expect(merged.beside, {1});
      }
    });

    test('between the files the newer by its time counts', () {
      expect(stateOf([started], [landed]), AiEntryState.landed);
      expect(stateOf([landed], [started]), AiEntryState.landed);
      expect(stateOf([], [landed]), AiEntryState.landed);
    });

    test('of one time in both, the one in the log', () {
      expect(stateOf([started, voided]), AiEntryState.voided);
      expect(stateOf([voided, started]), AiEntryState.started);
      expect(stateOf([started], [voided]), AiEntryState.started);
      expect(stateOf([], [started, voided]), AiEntryState.voided);
    });

    test('what counts is named by its line, and beside the log only what is missing from it', () {
      final other = row('e2', AiEntryState.started).encode();
      ({Set<int> log, Set<int> beside}) merged(List<String> log, List<String> beside, [int days = 0]) =>
          mergeInboxReceiptLines(log, beside, at.add(Duration(days: days)));
      void check(({Set<int> log, Set<int> beside}) got, Set<int> log, Set<int> beside) {
        expect(got.log, log);
        expect(got.beside, beside);
      }

      check(merged(['{"other":1}', other], [other, landed]), {1}, {1});
      check(merged([other, landed], [other, landed]), {0, 1}, {});
      check(merged([started], [landed]), {}, {0});
      // Finished long ago: the older row that says less doesn't come back.
      check(merged([started], [landed], 92), {}, {});
      // The side file cut short: the log wasn't touched yet.
      check(merged([other, landed], [other, landed.substring(0, 40)]), {0, 1}, {});
    });

    test('one this build can\'t read counts from either, once', () {
      final newer = jsonEncode({...jsonDecode(started) as Map<String, Object?>, 'state': 'new'});
      expect(parseInboxReceipts('', beside: newer).unreadable, {key});
      final both = mergeInboxReceiptLines([newer], [newer], at), one = mergeInboxReceiptLines([], [newer], at);
      expect(both.log, {0});
      expect(both.beside, isEmpty);
      expect(one.beside, {0});
    });
  });

  test('a Noted that doesn\'t know receipts keeps them as long when it trims', () {
    // Its rule for the lines before the last 1000.
    bool kept(InboxReceiptRow r, int days) => parseAiEntryRow(r.encode())?.inWindow(at.add(Duration(days: days))) ?? false;
    expect(kept(row('open', AiEntryState.started), 40000), isTrue);
    expect(kept(row('done', AiEntryState.landed), 90), isTrue);
    // Then only the unfinished row is left: the entry is looked for, not sent.
    expect(kept(row('done', AiEntryState.landed), 92), isFalse);
  });

  test('the access log\'s entries leave receipts out', () {
    final line = AiMcpLogEntry(
      time: at,
      code: localConnectionId,
      target: const AiCodeTarget.binder('b1'),
      op: 'file_to_inbox',
      result: 'filed',
    ).encode();
    final log = parseAiMcpLog('${row('e1', AiEntryState.started).encode()}\n$line\n');
    expect(log.single.op, 'file_to_inbox');
  });
}
