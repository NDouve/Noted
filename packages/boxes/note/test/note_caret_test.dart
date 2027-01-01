// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/src/note_caret.dart';

// A note of one paragraph per line. `|` marks the caret, or the end the user was
// moving of a selection that starts at `<`.
(Node, Selection?) _read(String text) {
  Position? start;
  Position? end;
  final lines = text.split('\n');
  final nodes = <Node>[];
  for (final (i, line) in lines.indexed) {
    final p = line.replaceFirst('<', '').indexOf('|');
    if (p >= 0) end = Position(path: [i], offset: p);
    final q = line.replaceFirst('|', '').indexOf('<');
    if (q >= 0) start = Position(path: [i], offset: q);
    nodes.add(paragraphNode(text: line.replaceAll(RegExp('[<|]'), '')));
  }
  return (
    pageNode(children: nodes),
    end == null ? null : Selection(start: start ?? end, end: end),
  );
}

void main() {
  // Those marked (guard) hold for the old selection too: they pin that it is not
  // moved needlessly.
  for (final (name, before, after) in [
    ('unchanged (guard)', 'one\nt|wo', 'one\nt|wo'),
    (
      'lines added above and below',
      'one\nt|wo\nthree',
      'new\none\nt|wo\nthree\nfour',
    ),
    ('lines removed above', 'a\nb\nt|wo', 't|wo'),
    ('its line moved', 'one\nt|wo\nthree', 'three\none\nt|wo'),
    ('words added on both sides', 'mi|ne', 'now mi|ne too'),
    ('text added at the caret (guard)', 'one|', 'one| THERE'),
    ('text added before it in the line', 'one tw|o', 'zero one tw|o'),
    ('its word replaced', 'one two| three four', 'one TWICE| three four'),
    ('its words deleted', 'zero one two| three four', 'zero |four'),
    ('its line deleted', 'one\nt|wo\nthree', 'one|\nthree'),
    ('its line replaced', 'one\nt|wo\nthree', 'one|\nXYZ\nthree'),
    ('its line replaced, the first', 't|wo\nthree', 'XYZ\n|three'),
    ('the first line deleted (guard)', '|one\ntwo', '|two'),
    ('its line changed and one added above it', 'one\ntw|o', 'one\nnew\ntw|o!'),
    ('everything deleted', 'on|e', '|'),
    ('a line split in two after it (guard)', 'on|e two', 'on|e\ntwo'),
    ('never inside a character', '\u{1F600}|', 'a\u{1F601}|'),
    ('on a blank line, a line above it and the next changed', 'a\n|\nb', 'a\nx\n|\nb2'),
    ('on a blank line, both neighbours changed', 'a\n|\nb', 'a2\nx\n|\nb2'),
    ('on a blank line with another above', 'a\n\nb\n|\nc', 'b\n|\nc'),
    ('on a blank line that went', 'a\n|\nb', 'a|\nx\nb'),
    ('on a blank line that went, the first', '|\nb', 'x\n|b'),
    ('on a blank line that went, the one above changed', 'shopping\n|', 'shopping list|\nmilk'),
    ('on a blank line that went, the one below changed', '|\nshopping', 'milk\n|shopping list'),
    ('on a blank line that went, all else new (guard)', 'one\n|', 'milk\n|\neggs'),
    ('on a blank line that went, no line surely left (guard)', 'shop\n|', 'milk\nsheep|\neggs'),
    ('in a line that went, the one above changed', 'shopping\nx|yz', 'shopping list|\nmilk'),
  ]) {
    test('the caret, $name', () {
      final (old, at) = _read(before);
      final (now, want) = _read(after);
      expect(CarriedSelection(old, at!).into(now), want);
    });
  }

  for (final (name, before, after) in [
    ('kept over lines added around it', 'a\n<one\ntwo|\nb', 'new\na\n<one\ntwo|\nb'),
    ('kept backward', 'a\n|one\ntwo<\nb', 'new\na\n|one\ntwo<\nb'),
    ('kept over text added beside it', 'a <one| b', 'new a <one| b too'),
    ('kept over a line gone from it', '<a\nb\nc|', '<a\nc|'),
    ('collapsed over a line that arrived in it', '<alpha\nomega|', 'alpha\nTHEIRS\nomega|'),
    ('collapsed, backward', '|alpha\nomega<', '|alpha\nTHEIRS\nomega'),
    ('collapsed over a blank line that arrived', '<alpha\nomega|', 'alpha\n\nomega|'),
    ('collapsed over text that arrived in one line', 'a <one two| b', 'a one THEIRS two| b'),
    ('collapsed over text added to a line inside', '<a\nbeta\nc|', 'a\nbeta more\nc|'),
    ('collapsed over a line replaced by letters it had', '<a\nthese things are here\nc|', 'a\nthe hare\nc|'),
  ]) {
    test('a selection, $name', () {
      final (old, at) = _read(before);
      final (now, want) = _read(after);
      expect(CarriedSelection(old, at!).into(now), want);
    });
  }

  test('a selection collapses over an image or a formula that changed inside it', () {
    Node image(String url) => Node(type: 'image', attributes: {'url': url});
    Node formula(String source) => paragraphNode(
      delta: Delta()
        ..insert('is ')
        ..insert(r'$', attributes: {'formula': source}),
    );
    final at = Selection(
      start: Position(path: [0], offset: 1),
      end: Position(path: [2], offset: 1),
    );
    for (final (a, b) in [(image('a'), image('b')), (formula('a'), formula('b'))]) {
      Node note(Node inside) => pageNode(
        children: [paragraphNode(text: 'one'), inside, paragraphNode(text: 'two')],
      );
      expect(CarriedSelection(note(a), at).into(note(a.copyWith())), at);
      expect(CarriedSelection(note(a), at).into(note(b)), Selection.collapsed(at.end));
    }
  });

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

  test('a note of which every line was replaced is compared within one budget', () {
    // No line has three letters in a row of another.
    Node note(int n, int first, int step) => pageNode(
      children: [
        for (var i = 0; i < n; i++)
          paragraphNode(
            text: String.fromCharCodes([
              for (var k = 0; k < 60; k++) first + (i * 7 + k * step) % 2000,
            ]),
          ),
      ],
    );
    for (final n in [40, 400]) {
      final carried = CarriedSelection(
        note(n, 0x4E00, 3),
        Selection.collapsed(Position(path: [n ~/ 2], offset: 5)),
      );
      carried.into(note(n, 0x6000, 11));
      expect(carried.cells, greaterThan(n * n), reason: 'control');
      expect(carried.cells, lessThanOrEqualTo(CarriedSelection.budget));
    }
  });

  test('of thousands of lines only some are compared, and one that moved is found', () {
    const n = 10000;
    Node note(Iterable<String> lines) => pageNode(children: [for (final l in lines) paragraphNode(text: l)]);
    final at = Selection.collapsed(Position(path: [n ~/ 2], offset: 5));
    final old = [for (var i = 0; i < n; i++) 'old $i'];
    // None has a letter of an old one.
    final now = [for (var i = 0; i < n; i++) String.fromCharCode(0x4E00 + i)];
    final carried = CarriedSelection(note(old), at);
    carried.into(note(now));
    expect(carried.looks, greaterThan(n), reason: 'control');
    expect(carried.looks, lessThanOrEqualTo(CarriedSelection.budget));

    // The caret's line is the first now.
    final moved = CarriedSelection(note(old), at);
    expect(
      moved.into(note([old[n ~/ 2], ...now.skip(1)])),
      Selection.collapsed(Position(path: [0], offset: 5)),
    );
    expect(moved.looks, 0);
  });

  test('the budget goes to the lines nearest the caret', () {
    // Line 300, right below the caret's, is now in the middle of another text;
    // only a deep comparison sees it.
    String line(int i, int first) => String.fromCharCodes([
      for (var k = 0; k < 60; k++) first + (i * 61 + k * 7) % 3000,
    ]);
    final old = [for (var i = 0; i < 600; i++) line(i, 0x4E00)];
    final now = [for (var i = 0; i < 100; i++) line(i, 0x6000)];
    now[50] = 'XXXXX${old[300]}YYYYY';
    Node note(List<String> lines) =>
        pageNode(children: [for (final l in lines) paragraphNode(text: l)]);
    final carried = CarriedSelection(
      note(old),
      Selection.collapsed(Position(path: [299], offset: 5)),
    );
    expect(
      carried.into(note(now)),
      Selection.collapsed(Position(path: [50], offset: 0)),
    );
  });

  // Text that arrives is in capitals here.
  test('whatever arrives, no caret is inside it and no selection covers it', () {
    final r = Random(11);
    final small = RegExp('[a-z]');
    String word(int from, int least) => String.fromCharCodes([
      for (var i = least + r.nextInt(6); i > 0; i--) from + r.nextInt(26),
    ]);
    for (var n = 0; n < 20000; n++) {
      final old = [
        for (var i = 1 + r.nextInt(5); i > 0; i--) r.nextInt(3) == 0 ? '' : word(97, 4),
      ];
      final now = <String>[];
      for (final line in old) {
        while (r.nextInt(3) == 0) {
          now.add(r.nextInt(4) == 0 ? '' : word(65, 1));
        }
        final what = r.nextInt(6);
        if (what == 0) continue; // deleted
        if (what > 2 || line.isEmpty) {
          now.add(line);
          continue;
        }
        final at = [0, line.length, r.nextInt(line.length)][r.nextInt(3)];
        now.add(line.replaceRange(at, at, word(65, 1)));
      }
      if (now.isEmpty) continue;
      Node note(List<String> lines) =>
          pageNode(children: [for (final l in lines) paragraphNode(text: l)]);
      Position place() {
        final i = r.nextInt(old.length);
        return Position(path: [i], offset: r.nextInt(old[i].length + 1));
      }

      final end = place();
      final s = Selection(start: r.nextBool() ? end : place(), end: end);
      final got = CarriedSelection(note(old), s).into(note(now));
      final why = '$old $s to $now: $got';
      final lines = now.sublist(got.normalized.start.path.first, got.normalized.end.path.first + 1);
      if (!got.isCollapsed) {
        final covered = lines.join('\n').substring(
          got.normalized.start.offset,
          lines.join('\n').length - lines.last.length + got.normalized.end.offset,
        );
        expect(covered, isNot(matches('[A-Z]')), reason: why);
        continue;
      }
      if (now.every((l) => l.isNotEmpty && !l.contains(small))) continue; // no other place
      final line = lines.single;
      expect(line.isEmpty || line.contains(small), isTrue, reason: why);
      final at = got.end.offset;
      final inside = at > 0 && at < line.length && !line[at - 1].contains(small) && !line[at].contains(small);
      expect(inside, isFalse, reason: why);
    }
  });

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
