// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  group('RawObject.parse', () {
    test('keeps each value as its exact source text', () {
      const src = '{ "a" : 1.0 , "b":[1e2, -0.5E-3],"c": "\\u00e9\\n", "d" : {"x":null} }';
      final o = RawObject.parse(src);
      expect(o.entries.map((e) => e.$1), ['a', 'b', 'c', 'd']);
      expect(o['a']!.text, '1.0');
      expect(o['b']!.text, '[1e2, -0.5E-3]');
      expect(o['c']!.text, '"\\u00e9\\n"');
      expect(o['d']!.text, '{"x":null}');
      expect(o.string('c'), 'é\n');
    });

    test('decodes escaped keys', () {
      final o = RawObject.parse(r'{"type":true}');
      expect(o['type']!.text, 'true');
    });

    test('rejects malformed input', () {
      for (final bad in [
        '',
        '[]',
        '{',
        '{"a":}',
        '{"a":1,}',
        '{"a":01}',
        '{"a":1} x',
        '{"a":"\u0001"}',
        '{"a":tru}',
        '{"a":"\\x"}',
      ]) {
        expect(() => RawObject.parse(bad), throwsFormatException, reason: bad);
      }
    });

    test('set keeps position and other values untouched', () {
      final o = RawObject.parse('{"a":1.50,"b":2,"c":[ 3 ]}');
      final n = o.set('b', RawJson.encode(9)).set('z', RawJson.encode('new'));
      expect(n.toRaw().text, '{"a":1.50,"b":9,"c":[ 3 ],"z":"new"}');
      expect(n.remove('a').toRaw().text, '{"b":9,"c":[ 3 ],"z":"new"}');
    });
  });

  group('readArray', () {
    test('splits items verbatim', () {
      final items = JsonSpanReader.readArray('[ {"a": 1} ,2.0, "x" ]');
      expect(items.map((e) => e.text), ['{"a": 1}', '2.0', '"x"']);
    });

    test('handles empty arrays', () {
      expect(JsonSpanReader.readArray(' [ ] '), isEmpty);
    });
  });

  group('removeTopLevelMembers (design R-6)', () {
    String cut(String src, Set<String> keys, {bool bom = false}) {
      final bytes = [if (bom) ...[0xEF, 0xBB, 0xBF], ...utf8.encode(src)];
      final out = removeTopLevelMembers(bytes, keys);
      expect(bom ? out.take(3).toList() : <int>[], bom ? [0xEF, 0xBB, 0xBF] : <int>[], reason: 'the BOM stays');
      final text = utf8.decode(bom ? out.sublist(3) : out);
      expect(() => jsonDecode(text), returnsNormally, reason: 'the output parses: $text');
      return text;
    }

    const indented = '{\r\n  "a": 1,\r\n  "b": {"x": [1, 2]},\r\n  "c": "three",\r\n  "d": null\r\n}\r\n';

    test('the member first, middle, last and only', () {
      expect(cut(indented, {'a'}), '{\r\n  "b": {"x": [1, 2]},\r\n  "c": "three",\r\n  "d": null\r\n}\r\n');
      expect(cut(indented, {'b'}), '{\r\n  "a": 1,\r\n  "c": "three",\r\n  "d": null\r\n}\r\n');
      expect(cut(indented, {'d'}), '{\r\n  "a": 1,\r\n  "b": {"x": [1, 2]},\r\n  "c": "three"\r\n}\r\n');
      expect(cut('{"only":1}', {'only'}), '{}');
    });

    test('adjacent members form one run; every member removed cuts no comma', () {
      expect(cut(indented, {'a', 'b'}), '{\r\n  "c": "three",\r\n  "d": null\r\n}\r\n');
      expect(cut(indented, {'c', 'd'}), '{\r\n  "a": 1,\r\n  "b": {"x": [1, 2]}\r\n}\r\n');
      expect(cut('{"a":1, "b":2}', {'a', 'b'}), '{}');
      expect(cut(indented, {'a', 'c'}), '{\r\n  "b": {"x": [1, 2]},\r\n  "d": null\r\n}\r\n');
    });

    test('a duplicate key next to itself, and an escaped spelling, are removed', () {
      expect(cut('{"a":1,"x":1,"x":2,"b":3}', {'x'}), '{"a":1,"b":3}');
      expect(cut(r'{"a":1,"x":2,"b":3,"x":4}', {'x'}), '{"a":1,"b":3}');
    });

    test('BOM, no final newline and unrelated bytes stay', () {
      expect(cut('{"a":1.50,"inboxState":{"k":1},"z":"\\u00e9"}', {'inboxState'}, bom: true), '{"a":1.50,"z":"\\u00e9"}');
    });

    test('no listed member: the bytes come back as they were; not an object throws', () {
      final src = utf8.encode(' { "a" : 1 } ');
      expect(removeTopLevelMembers(src, {'q'}), src);
      expect(() => removeTopLevelMembers(utf8.encode('[1]'), {'a'}), throwsFormatException);
    });
  });

  test('RawJson.parse validates a single value', () {
    expect(RawJson.parse(' [1, {"a": [true]}] ').decode(), [
      1,
      {
        'a': [true],
      },
    ]);
    expect(() => RawJson.parse('1 2'), throwsFormatException);
  });
}
