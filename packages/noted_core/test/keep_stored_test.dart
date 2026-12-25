// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// encodeKeepingStored: a write into a box copies what it keeps and never
// decodes and encodes it again (area-data-integrity-3 2026-12-21, R-5).

import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/json/keep_stored.dart' show jsonValuesEqual;

void main() {
  // Encodes [change] of [stored] decoded; the result always decodes to it.
  String keep(String stored, Object? Function(dynamic v) change) {
    final value = change(jsonDecode(stored));
    final out = encodeKeepingStored(value, RawJson.parse(stored)).text;
    expect(jsonDecode(out), value);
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

  test('items that decode alike but differ as written: with one more of them, each stored one keeps its text and place', () {
    expect(keep('[$n1,$n2]', (v) => [...v as List, v[0]]), '[$n1,$n2,$rounded]');
    expect(keep('[$n1,"b",$n2]', (v) => [...v as List, v[0], 'c']), '[$n1,"b",$n2,$rounded,"c"]');
    expect(keep('[$n1,$n1]', (v) => [...v as List, v[0]]), '[$n1,$n1,$rounded]');
  });

  test('a number too large for a double never fails: it takes the text of a stored one, else a number that reads the same', () {
    expect(keep('[1e400,1e401,"x"]', (v) => [v[0], v[2]]), anyOf('[1e400,"x"]', '[1e401,"x"]'));
    expect(keep('[1e400,"x",1e401]', (v) => (v as List)..removeAt(0)), '["x",1e401]');
    expect(keep('[-1e400,1]', (v) => [v[1], v[0], v[0]]), '[1,-1e400,-1e400]');
    expect(keep('[{"id":"q","n":1e400},{"id":"q","n":2}]', (v) => [{...v[0] as Map, 't': 3}]), '[{"id":"q","n":1e400,"t":3}]');
    expect(keep('[{"id":"q","n":1e400},{"id":"q","n":1e401}]', (v) => [v[0], {...v[1] as Map, 't': 3}]), contains('"n":1e400'));
    expect(keep('{"a":1e400}', (v) => {'a': [v['a']], 'b': v['a']}), '{"a":[1e999],"b":1e999}');
    expect(encodeKeepingStored([double.nan, 1], RawJson.parse('[1]')).text, '[null,1]', reason: 'no JSON number is not a number');
  });

  test('the one changed item without an id keeps what did not change in it', () {
    Object? set(Object? v) {
      (((v as List)[1] as Map)['items'] as List)[0] = 2;
      return v;
    }

    expect(keep('[ 1.0,{"items":[1, 1],"n":$n1 ,"t":"\\u0041"},3]', set), '[1.0,{"items":[2,1],"n":$n1,"t":"\\u0041"},3]');
    // Another item changed too, or came or went: not known to be the same item.
    expect(keep('[1,{"items":[1],"n":$n1}]', (v) => (set(v)! as List)..[0] = 5), '[5,${jsonEncode({'items': [2], 'n': jsonDecode(n1)})}]');
    expect(keep('[1,{"items":[1],"n":$n1}]', (v) => (set(v)! as List)..add(5)), '[1,${jsonEncode({'items': [2], 'n': jsonDecode(n1)})},5]');
    // An item with an id and one without are not the same item.
    expect(keep('[{"id":"a","n":$n1}]', (_) => [{'n': jsonDecode(n1), 'x': 1}]), '[${jsonEncode({'n': jsonDecode(n1), 'x': 1})}]');
  });

  test('random changes: never fails, decodes to the value, and what is appended to moves nothing', () {
    final r = Random(7);
    const atoms = [
      '1', '1.0', '-0.5', '1e2', 'true', 'null', '"A"', r'"\u0041"', '""', '0.1', '0.1000000000000000000001',
      '12345678901234567890', '12345678901234567891', '1e400', '1e401', '-1e400', '1e-400', //
    ];
    const keys = ['"a"', '"b"', '"id"', r'"\u0061"', '"c"'];
    String ws() => const ['', ' ', '\r\n  ', '\t'][r.nextInt(4)];
    String gen(int depth) {
      final kind = depth > 3 ? 0 : r.nextInt(3);
      if (kind == 0) return atoms[r.nextInt(atoms.length)];
      final n = r.nextInt(4);
      if (kind == 2) return '{${[for (var i = 0; i < n; i++) '${keys[r.nextInt(keys.length)]}${ws()}:${ws()}${gen(depth + 1)}'].join(',${ws()}')}}';
      final items = <String>[];
      for (var i = 0; i < n; i++) {
        items.add(items.isNotEmpty && r.nextInt(3) == 0 ? items[r.nextInt(items.length)] : gen(depth + 1));
      }
      return '[${items.join(',${ws()}')}]';
    }

    Object? change(Object? v) {
      if (r.nextInt(8) == 0) return jsonDecode(gen(3));
      if (v is List) {
        final l = [for (final e in v) change(e)];
        if (r.nextInt(4) == 0 && l.isNotEmpty) l.removeAt(r.nextInt(l.length));
        if (r.nextInt(3) == 0 && l.isNotEmpty) l.insert(r.nextInt(l.length + 1), l[r.nextInt(l.length)]);
        if (r.nextInt(6) == 0) l.shuffle(r);
        return l;
      }
      if (v is Map) {
        final m = {for (final e in v.entries) '${e.key}': change(e.value)};
        if (r.nextInt(6) == 0 && m.isNotEmpty) m.remove(m.keys.first);
        if (r.nextInt(6) == 0) m['z'] = v.isEmpty ? 2 : v.values.first;
        return m;
      }
      return v;
    }

    for (var i = 0; i < 20000; i++) {
      final stored = gen(0);
      final decoded = jsonDecode(stored);
      final value = change(decoded);
      final reason = '$i: $stored to $value';
      final String out;
      try {
        out = encodeKeepingStored(value, RawJson.parse(stored)).text;
      } on Object catch (e) {
        fail('$reason: $e');
      }
      expect(jsonValuesEqual(jsonDecode(out), value), isTrue, reason: '$reason: $out');
      if (decoded is! List || decoded.isEmpty) continue;
      final more = encodeKeepingStored([...decoded, decoded[r.nextInt(decoded.length)]], RawJson.parse(stored)).text;
      final texts = [for (final t in JsonSpanReader.readArray(stored)) t.text];
      expect([for (final t in JsonSpanReader.readArray(more).take(texts.length)) t.text], texts, reason: reason);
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
