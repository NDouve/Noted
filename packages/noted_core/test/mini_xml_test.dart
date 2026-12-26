// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/foreign_files.dart';

/// Writes down what it is told, one line for each start and end.
final class _Log implements XmlHandler {
  final List<String> lines = [];

  @override
  void start(String name, Map<String, String> attributes) => lines.add('<$name $attributes');

  @override
  void end(String name) => lines.add('>$name');

  @override
  void text(String text) {}
}

List<String> _read(String xml, {bool keepPrefixes = false, int? maxAttributes}) {
  final log = _Log();
  parseXml(xml, log, keepPrefixes: keepPrefixes, maxAttributes: maxAttributes);
  return log.lines;
}

Matcher _refuses(String text) => throwsA(isA<ImportException>().having((e) => e.reason, 'reason', contains(text)));

void main() {
  const prefixed = '<w:p xmlns:w="u" id="1" r:id="2"><w:t/></w:p>';

  test('names lose their prefixes, and the last attribute of a name counts, unless asked otherwise', () {
    expect(_read(prefixed), ['<p {w: u, id: 2}', '<t {}', '>t', '>p']);
    expect(_read('<a x="1" x="2"/>'), ['<a {x: 2}', '>a']);
    expect(_read('<w:a></v:a>'), ['<a {}', '>a']);
  });

  test('keepPrefixes reports names as written', () {
    expect(_read(prefixed, keepPrefixes: true), ['<w:p {xmlns:w: u, id: 1, r:id: 2}', '<w:t {}', '>w:t', '>w:p']);
    expect(() => _read('<w:a></v:a>', keepPrefixes: true), _refuses('can’t be read'));
  });

  test('keepPrefixes refuses an attribute that is there twice', () {
    expect(() => _read('<a x="1" y="1" x="1"/>', keepPrefixes: true), _refuses('can’t be read'));
  });

  test('an element holds as many attributes as asked, and any number without a cap', () {
    String element(int count, [String rest = '']) =>
        '<a ${[for (var i = 0; i < count; i++) 'x$i="1"'].join(' ')}$rest/>';
    expect(_read(element(64), maxAttributes: 64), hasLength(2));
    expect(() => _read(element(65), maxAttributes: 64), _refuses('too many attributes'));
    // One name again and again is no way round it.
    expect(() => _read('<a ${'x="1" ' * 65}/>', maxAttributes: 64), _refuses('too many attributes'));
    expect(_read(element(1000)), hasLength(2));
    // It stops there: what follows, which can't be read, isn't looked at.
    expect(() => _read(element(65, ' x65="1" <'), maxAttributes: 64), _refuses('too many attributes'));
    expect(() => _read(element(64, ' <'), maxAttributes: 64), _refuses('too many attributes'));
  });

  test('parseXmlTree is as it was', () {
    final root = parseXmlTree('<w:a x="1" x="2"><w:b ${[for (var i = 0; i < 100; i++) 'n$i=""'].join(' ')}/></w:a>');
    expect((root.name, root.attributes['x']), ('a', '2'));
    expect(root.child('b')!.attributes, hasLength(100));
  });
}
