// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';

// Which merges reach the flow codec: only a three-way page merge with a base
// where both sides changed the box in Noted. Conflict copies and base-less
// recovery never do; an outside edit that kept the rev is conflicted first
// (0203).
void main() {
  late CountingFlowCodec codec;
  late CodecRegistry codecs;
  late BoxRecord box;
  late NotedPage base;

  setUp(() {
    codec = CountingFlowCodec();
    codecs = CodecRegistry()..register(codec);
    box = commitBox(createBox(codec, const Bounds(0, 0, 700, 300)), codec, sampleFlow());
    base = NotedPage.create(PageMeta.create(id: 'p', title: 'P', order: 0)).insertNode(box);
  });

  NotedPage edited(List<FlowOp> ops) {
    final r = applyFlowOps(sampleFlow(), ops) as FlowOpsApplied;
    return base.replaceNode(commitBox(box, codec, r.data));
  }

  FlowData dataOf(NotedPage p) => codec.decode((p.node(box.id)! as BoxRecord).data!.decode(), 1);

  test('a two-device sync through the page merge calls the codec', () {
    final mine = edited([FlowWireOp.updateItem('a', {'title': 'Mine'})]);
    final theirs = edited([FlowWireOp.updateItem('b', {'owner': 'Kim'})]);
    final r = mergePage(base, mine, theirs, codecs, theirsTime: 5);
    expect(codec.merges, 1);
    expect(r.conflictedIds, isEmpty);
    final d = dataOf(r.page);
    expect(d.itemsById['a']!.title, 'Mine');
    expect(d.itemsById['b']!.owner, 'Kim');
  });

  test('a conflicting edit through the page merge records the other version', () {
    final mine = edited([FlowWireOp.updateItem('a', {'title': 'Mine'})]);
    final theirs = edited([FlowWireOp.updateItem('a', {'title': 'Theirs'})]);
    final r = mergePage(base, mine, theirs, codecs, theirsTime: 5);
    expect(codec.merges, 1);
    expect(r.conflictedIds, {box.id});
    expect((r.page.node(box.id)! as BoxRecord).conflicts, isNotEmpty);
  });

  test('recovery replay with a base merges through the codec', () {
    final mine = edited([FlowWireOp.setStatus(['a'], 'done')]);
    final theirs = edited([FlowWireOp.updateItem('c', {'title': 'Other'})]);
    mergePage(base, mine, theirs, codecs, theirsTime: 5, markLanded: false);
    expect(codec.merges, 1);
  });

  test('a conflict copy and a base-less recovery merge keep the original and never call the codec', () {
    final original = edited([FlowWireOp.updateItem('a', {'title': 'Original'})]);
    final copy = edited([FlowWireOp.updateItem('b', {'title': 'Copy'})]);
    for (final forRecovery in [false, true]) {
      final r = mergeConflictCopy(original, copy, codecs, copyTime: 7, topOfChain: true, forRecovery: forRecovery);
      final kept = r.page.node(box.id)! as BoxRecord;
      expect(kept.data!.text, (original.node(box.id)! as BoxRecord).data!.text);
      expect(kept.conflicts, isNotEmpty);
      expect(r.conflictedIds, {box.id});
    }
    expect(codec.merges, 0);
  });

  test('an outside edit that kept the rev is conflicted without the codec', () {
    final mine = edited([FlowWireOp.updateItem('a', {'title': 'Mine'})]);
    final outside = BoxRecord.create(
      id: box.id,
      typeId: 'noted.flow',
      dataVersion: 1,
      bounds: box.bounds,
      data: RawJson.encode(codec.encode(applyFlowOps(sampleFlow(), [FlowWireOp.updateItem('b', {'title': 'Outside'})]).let())),
      snapshotText: 'outside',
      rev: box.rev!,
    );
    final r = mergePage(base, mine, base.replaceNode(outside), codecs, theirsTime: 5);
    expect(codec.merges, 0);
    expect(r.conflictedIds, {box.id});
  });
}

extension on FlowOpsResult {
  FlowData let() => (this as FlowOpsApplied).data;
}
