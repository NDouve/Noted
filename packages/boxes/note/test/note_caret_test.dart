// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/src/note_caret.dart';

// A note of one paragraph per line; `|` marks the caret.
(Node, Selection?) _read(String text) {
  Selection? at;
  final lines = text.split('\n');
  final nodes = <Node>[];
  for (final (i, line) in lines.indexed) {
    final p = line.indexOf('|');
    if (p >= 0) at = Selection.collapsed(Position(path: [i], offset: p));
    nodes.add(paragraphNode(text: line.replaceFirst('|', '')));
  }
  return (pageNode(children: nodes), at);
}

void main() {
  for (final (name, before, after) in [
    ('unchanged', 'one\nt|wo', 'one\nt|wo'),
    (
      'lines added above and below',
      'one\nt|wo\nthree',
      'new\none\nt|wo\nthree\nfour',
    ),
    ('lines removed above', 'a\nb\nt|wo', 't|wo'),
    ('its line moved', 'one\nt|wo\nthree', 'three\none\nt|wo'),
    ('words added on both sides', 'mi|ne', 'now mi|ne too'),
    ('text added at the caret', 'one|', 'one| THERE'),
    ('text added before it in the line', 'one tw|o', 'zero one tw|o'),
    ('its word replaced', 'one two| three four', 'one TWICE| three four'),
    ('its words deleted', 'zero one two| three four', 'zero |four'),
    ('its line deleted', 'one\nt|wo\nthree', 'one|\nthree'),
    ('the first line deleted', '|one\ntwo', '|two'),
    ('its line changed and one added above it', 'one\ntw|o', 'one\nnew\ntw|o!'),
    ('everything deleted', 'on|e', '|'),
    ('a line split in two after it', 'on|e two', 'on|e\ntwo'),
    ('never inside a character', 'a\u{1F600}| b', 'a\u{1F601}| b'),
  ]) {
    test('the caret, $name', () {
      final (old, at) = _read(before);
      final (now, want) = _read(after);
      expect(CarriedSelection(old, at!).into(now), want);
    });
  }

  test(
    'the caret in a table cell stays in its cell when a row is added above it',
    () {
      Node cell(String text, int col, int row) => Node(
        type: TableCellBlockKeys.type,
        attributes: {
          TableCellBlockKeys.colPosition: col,
          TableCellBlockKeys.rowPosition: row,
        },
        children: [paragraphNode(text: text)],
      );
      Node table(List<String> cells) => pageNode(
        children: [
          Node(
            type: TableBlockKeys.type,
            children: [for (final (i, c) in cells.indexed) cell(c, 0, i)],
          ),
        ],
      );
      final at = Selection.collapsed(Position(path: [0, 1, 0], offset: 1));
      expect(
        CarriedSelection(
          table(['a', 'bb']),
          at,
        ).into(table(['new', 'a', 'bb'])),
        Selection.collapsed(Position(path: [0, 2, 0], offset: 1)),
      );
    },
  );

  test('whatever changes, the caret is at a place of the new note', () {
    final r = Random(7);
    String line() => [
      for (var i = r.nextInt(6); i > 0; i--)
        'ab \u{1F600}'.substring(0, 1 + r.nextInt(3)),
    ].join();
    for (var n = 0; n < 2000; n++) {
      Node note() => pageNode(
        children: [
          for (var i = r.nextInt(5); i > 0; i--) paragraphNode(text: line()),
        ],
      );
      final old = note();
      final path = [r.nextInt(6)];
      final s = Selection.collapsed(
        Position(path: path, offset: r.nextInt(12)),
      );
      final now = note();
      final got = CarriedSelection(old, s).into(now).start;
      if (now.children.isEmpty) {
        expect(got.path, [0]);
        continue;
      }
      expect(got.path.single, lessThan(now.children.length));
      expect(
        got.offset,
        inInclusiveRange(0, now.children[got.path.single].delta!.length),
      );
    }
  });
}
