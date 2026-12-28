// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart' show SearchQuery, foldString;
import 'package:noted_core/sheet.dart';

import 'sheet_support.dart';

/// The places of the cells, else the rows, that hold every word, as the server
/// looks for them.
List<String> find(SheetSearchTexts texts, String words) {
  final query = SearchQuery.parse(words);
  final places = <String>[];
  for (final row in texts.rows) {
    final cells = row.cells.where((cell) => query.matchesFolded(foldString(cell.text)));
    if (cells.isNotEmpty) {
      places.addAll(cells.map((cell) => cell.place));
    } else if (query.matchesFolded(foldString([for (final cell in row.cells) cell.text].join('\n')))) {
      places.add(row.place);
    }
  }
  return places;
}

void main() {
  SheetSearchTexts texts(Object? json, {WorkBudget? budget, String Function(String)? filter}) =>
      sheetSearchPlaces(json, budget: budget, clock: testClock, filter: filter)!;

  final json = boxOf([
    sheetOf('Budget', [
      ['Item', 'Cost'],
      200,
      [
        null,
        'Rent',
        {'gap': 60},
        'Übertrag Miete',
        null,
        formula('=B202&" due"'),
      ],
      [
        'one',
        {'later': 1},
        'three',
        {'s': 9},
      ],
    ]),
    sheetOf('Empty one', []),
    sheetOf('My\nsheet', [
      [formula('=SUM(Budget!A1:A9)+1')],
    ]),
  ]);

  test('places: a cell, a row, a formula, a result and a sheet name', () {
    final all = texts(json);
    expect(find(all, 'miete ubertrag'), ['Budget!BK202'], reason: 'below row 60 and past column 20');
    expect(find(all, 'rent miete'), ['Budget!B202:BM202']);
    expect(find(all, 'one three'), ['Budget!A203:C203']);
    expect(find(all, 'rent due'), ['Budget!BM202']);
    expect(find(all, 'sum'), ["'My sheet'!A1"]);
    expect(find(all, '"sum budget"'), isEmpty);
    expect(find(all, 'budget'), ['Budget!A1:BM203', "'My sheet'!A1"]);
    expect(find(all, 'empty'), ["'Empty one'!A1"]);
    expect(find(all, 'item rent'), isEmpty, reason: 'two rows');
    expect(all.unfinished, 0);
  });

  test('every place is a range that shows its cells', () {
    for (final row in texts(json).rows) {
      for (final (place, text) in [(row.place, row.cells.first.value), for (final c in row.cells) (c.place, c.value)]) {
        expect(textOf(json, range: place), contains(text), reason: place);
      }
    }
  });

  test('the filter is applied to values, results and formulas', () {
    final linked = mainOf([
      ['a noted:page/p1', formula('="noted:page/"&"p2"')],
    ]);
    String filter(String text) => text.replaceAll(RegExp(r'noted:\S+'), '');
    final cells = texts(linked, filter: filter).rows.last.cells;
    expect([for (final cell in cells) cell.text], ['a ', '\n="']);
  });

  test('results left out are counted, and their formulas still found', () {
    final heavy = mainOf([
      for (var row = 0; row < 1000; row++)
        [
          row,
          if (row == 0) formula('=${List.filled(30, 'COUNTIF(A1:A1000,1)').join('+')}'),
          if (row == 1) formula('=A2&"x"'),
        ],
    ]);
    final all = texts(heavy, budget: WorkBudget(40000));
    expect(find(all, 'countif'), ['Main!B1']);
    expect(all.unfinished, 1);
    expect(find(all, '1x'), ['Main!B2'], reason: 'the rest go on');
    expect(all.unfinished, 1, reason: 'counted once');
    expect(all.rows.elementAt(1).cells.last.value, '');
  });

  test('the rows end where the cells hold more characters than asked for', () {
    final copies = boxOf([
      sheetOf('One', [
        ['x' * 100],
        for (var i = 0; i < 9; i++) [i, formula('=A1')],
        ['last'],
      ]),
      sheetOf('Two', []),
    ]);
    // 100, then 1 + 3 + 100 for each row: the third formula doesn't fit.
    SheetSearchTexts most(int characters) => sheetSearchPlaces(copies, clock: testClock, characters: characters)!;
    final cut = most(411);
    expect([for (final row in cut.rows) row.place], ['One!A1:B11', 'One!A1', 'One!A2:B2', 'One!A3:B3', 'One!A4']);
    expect((cut.stoppedAt, cut.characters), ('One!B4', 309));
    expect(cut.rows, hasLength(5));
    expect((cut.stoppedAt, cut.characters), ('One!B4', 309), reason: 'counted once');
    final whole = most(100 + 9 * 104 + 4);
    expect([for (final row in whole.rows) row.place].last, 'Two!A1');
    expect((whole.stoppedAt, whole.characters), (null, 1040));
  });

  test('a long text many cells show is filtered once, in a search and in an answer', () {
    final long = 'okapi ' * 50;
    final copies = mainOf([
      [long],
      for (var i = 0; i < 1000; i++) [formula('=A1')],
    ]);
    var filtered = 0;
    String filter(String text) {
      if (text == long) filtered++;
      return text == long ? '' : text;
    }

    expect(texts(copies, filter: filter).rows, hasLength(1002));
    expect(filtered, 1);
    textOf(copies, filter: filter);
    expect(filtered, 2);
  });

  test('long texts that differ only at the end stay apart, in a search and in an answer', () {
    final json = mainOf([
      for (final end in ['okapi', 'gnu']) ['${'x' * 300} $end', formula('="${'y' * 300} $end"')],
    ]);
    final all = texts(json);
    for (final (row, end) in ['okapi', 'gnu'].indexed) {
      final cells = all.rows.elementAt(row + 1).cells;
      expect([for (final cell in cells) cell.value], ['${'x' * 300} $end', '${'y' * 300} $end']);
      expect(cells.last.formula, endsWith(' $end"'));
      expect(textOf(json, range: 'A${row + 1}:B${row + 1}'), allOf(contains('x $end\t'), contains('y $end ⟦'), contains(' $end"⟧')));
      expect(linesOf(json).where((line) => line.startsWith('${row + 1}\t')).single, contains('x $end\t'));
    }
  });

  test('a search that stops early reads no further', () {
    final long = mainOf([
      for (var row = 0; row < 500; row++) [formula('=$row+1')],
    ]);
    final budget = WorkBudget(sheetTextWork);
    texts(long, budget: budget).rows.take(4).toList();
    expect(budget.used, lessThan(200));
  });
}
