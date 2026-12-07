// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';

void main() {
  const codec = FlowCodec();

  test('type, version and sizing', () {
    expect(codec.typeId, 'noted.flow');
    expect(codec.dataVersion, 1);
    expect(codec.sizing, BoxSizing.fixed);
    expect(codec.isEmpty(codec.create()), isFalse);
    expect(codec.create().statuses.map((s) => s.label), ['Not started', 'In progress', 'Blocked', 'Done']);
  });

  test('encoding the decoded data gives the same bytes', () {
    // Also run under `flutter test --platform chrome`: the canonical
    // encoding holds only strings and whole numbers.
    final text = jsonEncode(codec.encode(sampleFlow()));
    expect(jsonEncode(codec.encode(codec.decode(jsonDecode(text), 1))), text);
    final record = commitBox(createBox(codec, const Bounds(0, 0, 700, 300)), codec, sampleFlow());
    final again = commitBox(record, codec, codec.decode(record.data!.decode(), 1));
    expect(again.data!.text, record.data!.text);
    expect(again.snapshotText, record.snapshotText);
  });

  test('the snapshot and the AI text come from noted_core', () {
    final d = sampleFlow();
    expect(codec.snapshotText(d), flowSnapshot(d));
    final ai = codec.aiExposure(d);
    expect(ai, isA<AiText>());
    expect((ai as AiText).text, flowAiText(d));
  });

  test('FlowEdit: apply and its inverse restore the bytes; a refused edit changes nothing', () {
    final d = sampleFlow();
    final (next, inverse) = FlowEdit([FlowWireOp.removeItem('a')]).apply(d);
    expect((next! as FlowData).itemsById.containsKey('a'), isFalse);
    final (back, redo) = inverse.apply(next);
    expect(jsonEncode(codec.encode(back! as FlowData)), jsonEncode(codec.encode(d)));
    final (again, _) = redo.apply(back);
    expect((again! as FlowData).itemsById.containsKey('a'), isFalse);
    final (same, _) = FlowEdit([FlowWireOp.removeItem('missing')]).apply(d);
    expect(identical(same, d), isTrue);
  });

  group('pass-through', () {
    BoxRecord flowRecord(int v) => BoxRecord.create(
      id: 'f000000000000001',
      typeId: 'noted.flow',
      dataVersion: v,
      bounds: const Bounds(0, 0, 700, 300),
      data: RawJson.parse('{"view": "timeline",  "items": [{"id":"x","secret":"$secretText"}], "future": 1}'),
      snapshotText: 'kept',
      rev: 'r1',
    );

    test('a v2 box is never decoded and is saved byte for byte', () {
      final counting = CountingFlowCodec();
      final codecs = CodecRegistry()..register(counting);
      final box = flowRecord(2);
      expect(codecs.resolve(box), isA<UnsupportedBox>());
      expect(counting.decodes, 0);
      final page = NotedPage.create(PageMeta.create(id: 'p', title: 'P', order: 0)).insertNode(box);
      final text = writePage(page);
      expect(text, contains('{"view": "timeline",  "items": [{"id":"x","secret":"$secretText"}], "future": 1}'));
      final back = readPage(text);
      expect((back.node(box.id)! as BoxRecord).data!.text, box.data!.text);
    });

    test('a switched-off module\'s box is never decoded, merged or changed', () {
      final counting = CountingFlowCodec();
      final codecs = CodecRegistry()..register(counting, enabled: false);
      final box = flowRecord(1);
      expect(codecs.resolve(box), isA<UnsupportedBox>());
      final base = NotedPage.create(PageMeta.create(id: 'p', title: 'P', order: 0)).insertNode(box);
      // Both sides changed it outside: conflicted, never decoded.
      BoxRecord changed(String data) => BoxRecord.create(
        id: box.id,
        typeId: 'noted.flow',
        dataVersion: 1,
        bounds: box.bounds,
        data: RawJson.parse(data),
        snapshotText: 'x',
        rev: 'r-$data'.hashCode.toRadixString(16),
      );
      final r = mergePage(
        base,
        base.replaceNode(changed('{"items":[{"id":"m"}]}')),
        base.replaceNode(changed('{"items":[{"id":"t"}]}')),
        codecs,
        theirsTime: 1,
      );
      expect(counting.decodes, 0);
      expect(counting.merges, 0);
      expect((r.page.node(box.id)! as BoxRecord).data!.text, '{"items":[{"id":"m"}]}');
    });
  });
}
