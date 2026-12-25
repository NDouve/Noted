// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// encodeKeepingStored: a write into a box copies what it keeps and never
// decodes and encodes it again (area-data-integrity-3 2026-12-21, R-5).

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  // Encodes [change] of [stored] decoded; the result always decodes to it.
  String keep(String stored, Object? Function(dynamic v) change) {
    final value = change(jsonDecode(stored));
    final out = encodeKeepingStored(value, RawJson.parse(stored)).text;
    expect(jsonDecode(out), jsonDecode(jsonEncode(value)));
    return out;
  }

  test('nothing changed: the text as it is', () {
    const s = '{ "a" : [1, 2.50, "\\u0041"],\n "n":12345678901234567890 }';
    expect(keep(s, (v) => v), s);
    expect(keep(s, (v) => {'n': v['n'], 'a': v['a']}), s, reason: 'key order is no change');
  });

  test('a changed, a removed and an added member; the others keep key, spacing and value', () {
    const s = '{"\\u0061" : 1E2, "b": {"x": 1.0, "y": [ ]}, "gone": 1, "n":12345678901234567890}';
    expect(
      keep(s, (v) => {...(v as Map)..remove('gone'), 'b': {...v['b'] as Map, 'x': 2}, 'new': 'é'}),
      '{"\\u0061" : 1E2,"b": {"x": 2,"y": [ ]},"n":12345678901234567890,"new":"é"}',
    );
  });

  test('a list: kept items are copied, an item with a stored id is changed in place, new ones are encoded', () {
    const s = '[ {"id":"a", "t":"\\u0041"}, {"id":"b", "t":"x", "n":1E2}, "z", {"t": 1.0} ]';
    expect(
      keep(s, (v) => [v[1]..['t'] = 'y', v[3], {'id': 'c'}, v[0]]),
      '[{"id":"b","t":"y","n":1E2},{"t": 1.0},{"id":"c"},{"id":"a", "t":"\\u0041"}]',
    );
  });

  test('equal items keep their own text, in order, and one more of them is encoded', () {
    const s = '["\\u0041","A",1.0,1]';
    expect(keep(s, (v) => ['A', 'A', 'A', 1, 1]), '["\\u0041","A","A",1.0,1]');
  });

  // Two items whose numbers decode to the same double.
  const n1 = '{"n": 12345678901234567890}', n2 = '{"n": 12345678901234567891}';
  final rounded = jsonEncode(jsonDecode(n1));

  test('items that decode alike but differ as written: all there, each keeps its own text', () {
    expect(keep('[$n1,$n2]', (v) => [...v as List, 1]), '[$n1,$n2,1]');
    expect(keep('[$n1,"b",$n2]', (v) => [v[0], 'c', v[2]]), '[$n1,"c",$n2]');
  });

  test('items that decode alike but differ as written: one removed, the rest of the list says which', () {
    const s = '["a",$n1,"b",$n2,"c"]';
    expect(keep(s, (v) => (v as List)..removeAt(1)), '["a","b",$n2,"c"]');
    expect(keep(s, (v) => (v as List)..removeAt(3)), '["a",$n1,"b","c"]');
  });

  test('items that decode alike but differ as written: one removed, no telling which, neither text is given to it', () {
    for (final at in [0, 1]) {
      expect(keep('[$n1,$n2]', (v) => (v as List)..removeAt(at)), '[$rounded]');
      expect(keep('{"x":[[$n1],[$n2]]}', (v) => {'x': (v['x'] as List)..removeAt(at)}), '{"x":[[$rounded]]}');
    }
  });

  test('items equal as numbers however they are written are no such case', () {
    expect(keep('[1.0,1]', (v) => (v as List)..removeAt(0)), '[1.0]');
    expect(keep('[$n1,{"n":1234567890123456789.0E1}]', (v) => (v as List)..removeAt(0)), '[$n1]');
  });

  test('a changed item whose id two stored items have takes no number from the other one', () {
    const s = '[{"id":"a","n":12345678901234567890,"t":1},{"id":"a","n":12345678901234567891,"t":2}]';
    final out = keep(s, (v) => [v[0], v[1]..['t'] = 3]);
    expect('12345678901234567890'.allMatches(out), hasLength(1));
    expect(keep('[{"id":"a","n":1E2,"t":1},{"id":"a","t":2}]', (v) => [v[0]..['t'] = 3]), '[{"id":"a","n":1E2,"t":3}]');
  });

  test('a key written twice: the last one counts, and no old value is left before a changed one', () {
    const s = '{"a":1,"b":1E1,"a":2,"b":2E1}';
    expect(keep(s, (v) => {...v as Map, 'a': 3}), '{"b":1E1,"a":3,"b":2E1}');
  });

  test('another kind of value is encoded', () {
    expect(keep('{"a":[1]}', (v) => {'a': {'b': 1}}), '{"a":{"b":1}}');
    expect(keep('null', (v) => {'a': 1}), '{"a":1}');
  });

  // Marks, hashes and the content revision are over decoded values.
  test('an AI write: the content revision, the AI marks and the steward hash are those of the encoded form', () {
    const user = '{ "type":"paragraph", "data":{"delta":[{"insert":"\\u0041 mine"}],"n":12345678901234567890} }';
    final first = applyAiWrite(
      {'document': {'type': 'page', 'children': <Object?>[]}, 'settings': {'v': 1}},
      const AiWrite(connectionId: 'c', content: 'By an AI', mode: AiWriteMode.replace),
    );
    final ai = jsonEncode(((first['document']! as Map)['children'] as List).single);
    final stored = RawJson.parse('{"later": 1E1, "document": {"type":"page", "children":[$user, $ai]}, "settings": {"v" : 1}}');
    for (final mode in AiWriteMode.values) {
      final next = applyAiWrite(
        (stored.decode()! as Map).cast<String, Object?>(),
        AiWrite(connectionId: 'c', content: 'More', mode: mode),
      );
      final kept = encodeKeepingStored(next, stored);
      final encoded = RawJson.encode(next);
      final a = kept.decode()! as Map, b = encoded.decode()! as Map;
      expect(boxContentRevision(a), boxContentRevision(b));
      expect(stewardDocumentHash(a['document']), stewardDocumentHash(b['document']));
      List<bool> marks(Map<Object?, Object?> d) =>
          [for (final k in (d['document']! as Map)['children'] as List) isAiWritten(k as Map)];
      expect(marks(a), marks(b));
      expect(marks(a), contains(true));
      expect(kept.text, contains('"later": 1E1'));
      expect(kept.text, contains('"settings": {"v" : 1}'));
      expect(kept.text.contains(user), mode != AiWriteMode.replace);
      expect(kept.text.contains(ai), mode == AiWriteMode.append);
    }
  });

  test('commitBox with keepStored: what did not change keeps its bytes; without it the data is encoded', () {
    const codec = _MapCodec();
    const stored = r'{ "a": "\u0041", "n": 12345678901234567890, "b" : 1 }';
    final box = BoxRecord.create(
      id: 'b',
      typeId: codec.typeId,
      dataVersion: 1,
      bounds: const Bounds(0, 0, 10, 10),
      data: RawJson.parse(stored),
      snapshotText: '',
      rev: 'r',
    );
    final next = {...(box.data!.decode()! as Map).cast<String, Object?>(), 'b': 2};
    final kept = commitBox(box, codec, next, keepStored: true);
    expect(kept.data!.text, stringContainsInOrder([r'"a": "\u0041"', '"n": 12345678901234567890', '2']));
    expect(kept.rev, isNot('r'));
    expect(commitBox(box, codec, next).data!.text, isNot(contains(r'\u0041')));
  });
}

class _MapCodec extends BoxCodec<Map<String, Object?>> {
  const _MapCodec();
  @override
  String get typeId => 'test.map';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Map<String, Object?> create() => {};
  @override
  Map<String, Object?> decode(Object? json, int storedVersion) => (json! as Map).cast();
  @override
  Object? encode(Map<String, Object?> data) => data;
  @override
  String snapshotText(Map<String, Object?> data) => '';
  @override
  AiExposure aiExposure(Map<String, Object?> data) => const AiText('');
}
