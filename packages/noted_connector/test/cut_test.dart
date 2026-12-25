// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/cut.dart';
import 'package:noted_mcp/noted_mcp.dart' show RemoteOutput, RenderedBox;

void main() {
  String answer(Object? data) => jsonEncode({'status': 'ok', 'data': data});
  RemoteOutput output(String text, [List<RenderedBox> boxes = const []]) => (text: text, isError: false, boxes: boxes);
  Map<String, Object?> cut(String tool, Object? data, [List<RenderedBox> boxes = const []]) {
    final out = cutAnswer(tool, output(answer(data), boxes));
    expect(out.length, lessThanOrEqualTo(maxAnswer));
    return jsonDecode(out) as Map<String, Object?>;
  }

  (String, List<RenderedBox>) pageOf(List<(String, String)> parts) {
    final b = StringBuffer('# Page\n');
    final boxes = <RenderedBox>[];
    for (final (id, text) in parts) {
      b.write('**note** · box `$id`\n$text\n');
      boxes.add((id: id, end: b.length));
    }
    return ('$b', boxes);
  }

  test('an answer that fits is given as it is', () {
    final short = answer('x' * 1000);
    expect(cutAnswer('read_page', output(short)), same(short));
  });

  test('a long page says it is cut and names the boxes that are cut or missing', () {
    final (page, boxes) = pageOf([for (var i = 0; i < 5; i++) ('box$i', 'line $i\n' * 8000)]);
    final json = cut('read_page', page, boxes);
    expect(json['status'], 'ok');
    expect(json['note'], startsWith('Cut: this is the start of the page. Read the boxes that are cut or missing with read_box'));
    final text = json['data']! as String;
    expect(text, startsWith('# Page\n**note** · box `box0`'));
    final last = RegExp(r'box `(box\d)`').allMatches(text).last[1]!;
    expect((json['boxes']! as List<Object?>).first, last, reason: 'the box the cut falls in comes first');
    expect(json['boxes'], contains('box4'));
    expect(text.length, greaterThan(100000));
  });

  test('a cut answer keeps the warning about its age', () {
    for (final (tool, Object? data) in [
      ('read_page', 'line\n' * 60000),
      ('read_box', 'line\n' * 60000),
      ('search', [for (var i = 0; i < 9000; i++) 'entry $i of a long list']),
      ('search', {'x': 'y' * 200000}),
    ]) {
      final out = cutAnswer(tool, output(jsonEncode({'status': 'ok', 'warning': 'From a copy.', 'data': data})));
      expect(out.length, lessThanOrEqualTo(maxAnswer));
      expect((jsonDecode(out) as Map)['warning'], 'From a copy.', reason: tool);
    }
  });

  test('a page of very many boxes still fits', () {
    final (page, boxes) = pageOf([for (var i = 0; i < 9000; i++) ('$i'.padLeft(90, 'x'), 'short')]);
    expect(cut('read_page', page, boxes)['boxes'], hasLength(500));
  });

  test('ids of any length leave the answer within its limit, and it says when there are more', () {
    List<Object?> ids(List<String> of) {
      // The first box alone is too long, so every box is cut or missing.
      final (page, boxes) = pageOf([for (final id in of) (id, 'text\n' * (id == of.first ? 40000 : 1))]);
      final json = cut('read_page', page, boxes);
      final named = json['boxes']! as List<Object?>;
      final note = json['note']! as String;
      expect(note, named.length == of.length ? endsWith('`boxes` has their ids.') : endsWith('some of them, and there are more.'));
      return named;
    }

    expect(ids(['a', 'b', 'c', 'd']), ['a', 'b', 'c', 'd']);
    // One that can't be named doesn't hide the others.
    expect(ids(['x' * 200000, 'b', 'c', 'd']), ['b', 'c', 'd']);
    expect(ids([for (var i = 0; i < 9; i++) '$i${'x' * 20000}']), hasLength(3));
    // Written as JSON each of these is six times as long.
    expect(ids(['\u0001' * 30000, 'b', 'c', 'd']), ['b', 'c', 'd']);
    expect(ids([for (var i = 0; i < 600; i++) '$i']), hasLength(500));
  });

  test('a long box is cut, says so, and half a character is never left', () {
    // The cut falls inside a character in one of the two.
    for (final before in ['', 'a']) {
      final json = cut('read_box', '$before${'\u{1F600}' * 100000}');
      expect(json['note'], contains('too long to read here'));
      final text = json['data']! as String;
      expect(text.codeUnitAt(text.length - 1) & 0xfc00, 0xdc00);
    }
  });

  test('text that grows when written as JSON still fits', () {
    expect(cut('read_box', '"\\\u0001' * 60000)['data'], isNotEmpty);
  });

  test('a long list keeps whole entries from its start', () {
    final json = cut('list_pages', [
      for (var i = 0; i < 5000; i++) {'id': '$i', 'title': 'page ' * 10},
    ]);
    final list = json['data']! as List<Object?>;
    expect(list.first, containsPair('id', '0'));
    expect(list.length, inExclusiveRange(1000, 5000));
    expect(json['note'], startsWith('Cut: only the first entries are here.'));
  });
}
