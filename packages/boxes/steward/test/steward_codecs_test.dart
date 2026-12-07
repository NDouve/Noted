// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_steward/noted_box_steward.dart';
import 'package:noted_core/noted_core.dart';

const _a = '00000000000000a1';

Map<String, Object?> _code(String id) => StewardCode.entry(
  id: id,
  label: 'Mine',
  hash: aiKeyHash('k'),
  created: DateTime.utc(2026, 12, 6),
  binder: 'bdr',
  box: 'stw',
);

void main() {
  const codec = StewardBoxCodec();
  const inbox = StewardInboxCodec();

  test('the steward box round-trips, and its snapshot and AI text never hold a hash', () {
    final d = codec.create().withCode(_code(_a));
    final back = codec.decode(codec.encode(d), 1);
    expect(back.codes.single.id, _a);
    expect(codec.snapshotText(back), isNot(contains(aiKeyHash('k'))));
    expect((codec.aiExposure(back) as AiText).text, isNot(contains(aiKeyHash('k'))));
    expect(() => codec.decode({'codes': []}, 1), throwsFormatException);
  });

  test('codes, tombstones and closed writes are its settings: kept out of undo and stripped from copies', () {
    final d = codec.create().withCode(_code(_a)).withRevoked(['00000000000000b2']).withClosedWrites(true);
    final s = codec.boxSettings(d);
    expect(BoxSettings.read(s)!.access!.closedWritesSwitch, isTrue);
    final copy = codec.withBoxSettings(d, boxSettingsForCopy(s))!;
    expect(copy.codes, isEmpty);
    expect(copy.revoked, {'00000000000000b2'});
    expect(copy.closedWrites, isTrue, reason: 'a scalar is kept; the copy has no code to use it');
    final back = codec.withBoxSettings(codec.create(), s)!;
    expect(back.codes.single.id, _a);
  });

  test('a conflict choice keeps a tombstone from the dropped side', () {
    final live = codec.create().withCode(_code(_a));
    final revoked = live.withRevoked([_a]);
    final merged = mergeBoxSettingsTwoWay(codec.boxSettings(live), codec.boxSettings(revoked));
    expect(codec.withBoxSettings(live, merged.value)!.revoked, {_a});
  });

  test('the inbox shows a placeholder to page readers and merges without conflict', () {
    final d = inbox.create().withEntry({'id': 'e1', 'text': 'x', 'type': 'finding', 'status': 'open'});
    expect(inbox.aiExposure(d), isA<AiPlaceholder>());
    expect(inbox.snapshotText(d), '[finding] x');
    expect(inbox.merge(d, d.withStatus('e1', 'dismissed'), d.withStatus('e1', 'filed', filed: (page: 'p', box: null))), isA<Merged<StewardInboxData>>());
  });

  group('the steward box\'s codes go through conflict choices and undo (B1)', () {
    BoxRecord record(StewardBoxData d, {String rev = 'r'}) => BoxRecord.create(
      id: 'stw',
      typeId: stewardBoxTypeId,
      dataVersion: 1,
      bounds: const Bounds(0, 0, 100, 100),
      data: RawJson.encode(d.json),
      snapshotText: '',
      rev: rev,
    );
    NotedPage page(BoxRecord b) => NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(b);
    StewardBoxData dataOf(NotedPage p, String id) => codec.decode((p.node(id)! as BoxRecord).data!.decode(), 1);

    // A revoked K and a rules edit on A; another rules edit on B: conflicted.
    final live = codec.create().withCode(_code(_a));
    final onA = live.withRevoked([_a]).withRules({'document': {'type': 'page', 'children': [{'type': 'paragraph', 'data': {'delta': [{'insert': 'A'}]}}]}});
    final onB = live.withRules({'document': {'type': 'page', 'children': [{'type': 'paragraph', 'data': {'delta': [{'insert': 'B'}]}}]}});
    BoxRecord conflicted() => record(onB).withConflicts([BoxConflict.other(node: record(onA, rev: 'rA').toRaw(), at: 1)]);

    test('keep mine, keep theirs, accept merged and keep both never revive K', () {
      expect(dataOf(keepMine(page(conflicted()), 'stw', codec: codec), 'stw').revoked, {_a});
      expect(dataOf(keepOther(page(conflicted()), 'stw', codec: codec), 'stw').revoked, {_a});
      expect(dataOf(acceptMerged(page(conflicted()), 'stw', codec, onB), 'stw').revoked, {_a});
      final both = placeBoth(page(conflicted()), 'stw', codec: codec);
      expect(dataOf(both, 'stw').revoked, {_a});
      final copy = both.nodes.whereType<BoxRecord>().firstWhere((b) => b.id != 'stw');
      expect(dataOf(both, copy.id).codes, isEmpty, reason: 'the copy carries no codes');
    });

    test('undo of a rules edit after a revoke keeps K revoked, and the step is not stale', () {
      final codecs = CodecRegistry()..register(codec);
      final h = PageHistory(settings: CodecBoxSettingsGraft(codecs));
      final b0 = record(live);
      var p = page(b0);
      final b1 = commitBox(b0, codec, live.withRules(onB.rules));
      h.record(PageChange.replaced(b0));
      p = p.replaceNode(b1);
      final b2 = commitBox(b1, codec, codec.decode(b1.data!.decode(), 1).withRevoked([_a]));
      final revoked = p.replaceNode(b2);
      h.changedElsewhere(p, revoked);
      final step = h.undo(revoked, codecs);
      expect(step.page, isNotNull, reason: 'a code change is never an undo step');
      expect(dataOf(step.page!, 'stw').revoked, {_a});
    });
  });
}
