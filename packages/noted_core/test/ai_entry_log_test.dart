// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';

// The log of `entry_id` appends (run 2026-12-13-02, task 1): what its rows say
// about an entry, and the keys on the link.
void main() {
  final now = DateTime.utc(2026, 12, 13, 12);
  AiEntryRow row(
    String attempt,
    AiEntryState state, {
    String content = 'hash',
    String entry = 'e1',
    String? before = 'b',
    String? saved,
    String? after = 'a',
    String? page,
    Duration ago = Duration.zero,
  }) => AiEntryRow(
    time: now.subtract(ago),
    code: 'code',
    box: 'box',
    entry: entry,
    content: content,
    attempt: attempt,
    state: state,
    before: before,
    saved: saved,
    after: after,
    page: page,
  );
  AiEntryView standing(List<AiEntryRow> rows, {String? except}) =>
      aiEntryStanding(rows, code: 'code', box: 'box', entry: 'e1', content: 'hash', now: now, except: except);

  test('a row comes back from its line, also from a line of the server\'s access log', () {
    final r = row('t1', AiEntryState.started, saved: 's');
    expect(parseAiEntryRow(jsonEncode(r.toJson()))!.toJson(), r.toJson());
    final line = jsonEncode({
      ...AiMcpLogEntry(
        time: now,
        code: 'code',
        target: const AiCodeTarget.box('box'),
        op: aiEntryLogOp,
        result: aiMcpResultOk,
      ).toJson(),
      ...r.toJson(),
    });
    expect(parseAiEntryRow(line)!.toJson(), r.toJson());
    expect(parseAiMcpLog(line).single.op, aiEntryLogOp, reason: 'still an access-log line');
  });

  test('a torn line, another kind of line and an unknown state are skipped, the rest is read', () {
    final good = jsonEncode(row('t1', AiEntryState.landed).toJson());
    final text = [
      '\uFEFF$good',
      '',
      '{"time":"2026-12-13T12:00:00Z","op":"read_box"}',
      jsonEncode({...row('t2', AiEntryState.kept).toJson(), 'state': 'later'}),
      good.substring(0, 40),
    ].join('\r\n');
    expect([for (final r in parseAiEntryRows(text)) r.attempt], ['t1']);
  });

  test('the standing is taken over all tries: landed, then kept, then open, and void cancels only its own', () {
    final started = row('t1', AiEntryState.started);
    final voided = row('t2', AiEntryState.voided);
    expect(standing([]).standing, AiEntryStanding.none);
    expect(standing([started, row('t1', AiEntryState.voided)]).standing, AiEntryStanding.none);
    final open = standing([started, row('t2', AiEntryState.started), voided]);
    expect(open.standing, AiEntryStanding.unfinished);
    expect([for (final r in open.unfinished) r.attempt], ['t1']);
    expect(standing([row('t1', AiEntryState.kept), row('t2', AiEntryState.started), voided]).standing, AiEntryStanding.kept);
    final landed = standing([row('t1', AiEntryState.landed, after: 'x'), row('t3', AiEntryState.kept), voided]);
    expect(landed.standing, AiEntryStanding.landed);
    expect(landed.row!.after, 'x');
  });

  test('its own try, another entry and a row older than 24 hours do not count', () {
    expect(standing([row('t1', AiEntryState.started)], except: 't1').standing, AiEntryStanding.none);
    expect(standing([row('t1', AiEntryState.landed, entry: 'e2')]).standing, AiEntryStanding.none);
    expect(standing([row('t1', AiEntryState.landed, ago: aiEntryWindow)]).standing, AiEntryStanding.none);
    expect(
      standing([row('t1', AiEntryState.landed, ago: aiEntryWindow - const Duration(seconds: 1))]).standing,
      AiEntryStanding.landed,
    );
  });

  test('the same id with other content is told apart', () {
    expect(standing([row('t1', AiEntryState.landed, content: 'other')]).standing, AiEntryStanding.otherContent);
    expect(aiEntryContentHash('x'), matches(RegExp(r'^[0-9a-f]{16}$')));
    expect(aiEntryContentHash('x'), isNot(aiEntryContentHash('y')));
  });

  test('an open try is settled by the box in the file, and never guessed', () {
    final open = [row('t1', AiEntryState.started), row('t2', AiEntryState.started, before: 'live', saved: 's2', after: 'a2')];
    expect(settleAiEntry(open, 'a2', page: 'p', held: true).row!.attempt, 't2');
    expect(settleAiEntry(open, 'a', page: 'p', held: false).outcome, AiEntryOutcome.landed);
    for (final at in ['b', 'live', 's2']) {
      expect(settleAiEntry(open, at, page: 'p', held: false).outcome, AiEntryOutcome.notLanded, reason: at);
      expect(settleAiEntry(open, at, page: 'p', held: true).outcome, AiEntryOutcome.unknown, reason: '$at, recovery holds the page');
    }
    expect(settleAiEntry(open, 'else', page: 'p', held: false).outcome, AiEntryOutcome.unknown);
    expect(settleAiEntry(open, null, page: 'p', held: false).outcome, AiEntryOutcome.unknown);
  });

  test('an open try is settled only on the page its row names, and one for another page is never written again', () {
    final on = row('t1', AiEntryState.started, page: 'p');
    final off = row('t2', AiEntryState.started, page: 'q', after: 'a2');
    expect(settleAiEntry([on], 'a', page: 'p', held: false).outcome, AiEntryOutcome.landed);
    expect(settleAiEntry([on], 'b', page: 'p', held: false).outcome, AiEntryOutcome.notLanded);
    for (final at in ['a2', 'b']) {
      expect(settleAiEntry([off], at, page: 'p', held: false).outcome, AiEntryOutcome.unknown, reason: at);
    }
    final both = settleAiEntry([off, on], 'a', page: 'p', held: false);
    expect(both.outcome, AiEntryOutcome.landed);
    expect(both.row!.attempt, 't1');
    expect(settleAiEntry([off, on], 'b', page: 'p', held: false).outcome, AiEntryOutcome.unknown);
    expect(settleAiEntry([off, row('t3', AiEntryState.started)], 'b', page: 'p', held: false).outcome, AiEntryOutcome.unknown);
  });

  test('the page of a row is optional: kept over its states, and none for a row without one or with another value', () {
    final r = row('t1', AiEntryState.started, page: 'p');
    expect(r.toJson()['page'], 'p');
    expect(parseAiEntryRow(jsonEncode(r.to(AiEntryState.landed, now).toJson()))!.page, 'p');
    final old = row('t1', AiEntryState.started).toJson();
    expect(old.containsKey('page'), isFalse, reason: 'written as before');
    for (final page in [null, '', 7, {'id': 'p'}]) {
      expect(AiEntryRow.fromJson({...old, 'page': page})!.page, isNull, reason: '$page');
    }
    expect(AiEntryRow.fromJson({...old, 'later': 1}), isNotNull, reason: 'a key it does not know is no reason to drop the row');
  });

  test('entry_id on the link: sent for an append, refused in another form or with a replace', () {
    AiLinkRequest? parse(Object? id, {String mode = 'append'}) => AiLinkRequest.parse(
      jsonEncode({
        'noted': aiLinkProtocol,
        'op': 'write_box',
        'code': 'c',
        'session': 's',
        'box': 'b',
        'mode': mode,
        'content': 'x',
        'entry_id': id,
      }),
    );
    expect((parse('day-1_A')! as AiLinkWriteBox).entryId, 'day-1_A');
    expect((AiLinkRequest.parse(parse('day-1_A')!.encode())! as AiLinkWriteBox).entryId, 'day-1_A');
    expect((parse(null)! as AiLinkWriteBox).entryId, isNull);
    expect((parse('a' * 64)! as AiLinkWriteBox).entryId, 'a' * 64);
    for (final bad in <Object>['', 'a' * 65, 'a b', 'é', 'a\n', 7, true]) {
      expect(parse(bad), isA<AiLinkMalformed>(), reason: '$bad');
    }
    for (final mode in ['replace', 'replace_ai']) {
      expect(parse('a', mode: mode), isA<AiLinkMalformed>(), reason: mode);
    }
    expect(aiLinkFeatures, contains(aiLinkFeatureEntry));
  });

  test('duplicate on the answer, absent when false', () {
    final r = AiLinkResponse.decode(const AiLinkWritten(box: 'b', revision: 'r', duplicate: true).encode())! as AiLinkWritten;
    expect((r.duplicate, r.revision), (true, 'r'));
    expect(const AiLinkWritten(box: 'b').encode(), isNot(contains('duplicate')));
    expect((AiLinkResponse.decode('{"ok":true,"box":"b"}')! as AiLinkWritten).duplicate, isFalse);
  });
}
