// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_box_sheet/src/model/encoded_size.dart';
import 'package:noted_core/noted_core.dart';

import 'model_test_support.dart';

/// Encoded and decoded, [json] comes back as it was.
void expectKept(Object? json) => expect(jsonDecode(encoded(decoded(json))), json);

Map<String, Object?> boxJson(List<Object?> rows, {List<Object?>? styles, Map<String, Object?> more = const {}}) => {
  'v': 1,
  'styles': ?styles,
  'sheets': [sheetJson(rows)],
  ...more,
};

void main() {
  test('the layout of the design comes back as it was', () {
    expectKept({
      'v': 1,
      'styles': [
        {
          'b': true,
          'a': 'right',
          'n': {'k': 'number', 'p': 2, 'g': true},
        },
      ],
      'sheets': [
        {
          'id': 'one',
          'name': 'Sheet 1',
          'header': true,
          'cols': {'0': 140, '3': 80.5},
          'rows': [
            ['Item', 'Cost'],
            ['Wood', 12.5],
            3,
            [
              {'gap': 2},
              {'f': '=SUM(B2:B2)', 's': 0},
            ],
          ],
        },
      ],
    });
  });

  test('every kind of cell comes back as it was', () {
    expectKept(
      boxJson([
        ['', '=text', true, false, 0, -1.5, 1e21, 1e-7, null, 'x'],
        [
          {'d': '2024-02-29'},
          {'d': '2024-02-29T12:00:00'},
          {'e': '#N/A'},
          {'f': '=SIN(1)', 'c': 0.84},
          {
            'f': '=SIN(1)',
            'c': {'e': '#SPILL!'},
          },
          {'f': '=1+'},
        ],
      ]),
    );
  });

  test('unknown keys and values are kept at every level', () {
    const later = {
      'deep': [
        1,
        null,
        {'x': true},
      ],
    };
    final json = boxJson(
      [
        [
          {'v': 1, 'later': later},
          {'rich': later},
          {'s': 0, 'later': null},
          {'v': 'x', 's': 1},
          {'v': 'x', 's': 2},
          {'v': 2, 's': 99},
          {'v': 2, 's': -1},
        ],
      ],
      styles: [
        {'b': true, 'later': later},
        {
          'n': {'k': 'fraction', 'p': 2, 'later': later},
        },
        {'a': 'justify'},
        {'unused': true},
      ],
      more: {'later': later},
    );
    ((json['sheets']! as List).single as Map)['later'] = later;
    expectKept(json);
    final data = decoded(json);
    expect(cellOf(data, 'B1')!.isOpaque, isTrue);
    expect(shownOf(data).textAt(0, 0, 1), '?');
    expect(cellOf(data, 'D1')!.style!.format!.kind, isNull);
    expect(cellOf(data, 'E1')!.style!.alignment, isNull);
    expect(cellOf(data, 'F1')!.style, isNull);
  });

  test('styles are written in the order of first use, and an unused plain one goes', () {
    final data = box(
      [
        [
          {'v': 1, 's': 2},
          {'v': 1, 's': 1},
          {'v': 1, 's': 3},
        ],
      ],
      styles: [
        {'a': 'left'},
        {'b': true},
        {'a': 'right'},
        {'a': 'right'},
      ],
    );
    expect(identical(cellOf(data, 'A1')!.style, cellOf(data, 'C1')!.style), isTrue);
    final json = codec.encode(data)! as Map;
    expect(json['styles'], [
      {'a': 'right'},
      {'b': true},
    ]);
  });

  test('a style index without a style never gets one', () {
    final data = box(
      [
        [
          {'v': 1, 's': 1},
          {'v': 2, 's': 0},
        ],
      ],
      styles: [
        {'b': true},
      ],
    );
    final more = changed(SheetCommands(data).setAlignment(rangeOf(data, 'C1:C1'), SheetAlignment.left)).data;
    final again = decoded(codec.encode(more));
    expect(cellOf(again, 'A1')!.style, isNull);
    expect(cellOf(again, 'B1')!.style!.bold, isTrue);
    expect(cellOf(again, 'C1')!.style!.alignment, SheetAlignment.left);
  });

  test('a style index without a style outlives saves with edits between them', () {
    var data = box([
      [
        {'v': 1, 's': 1},
        {'s': 1},
        {'v': 2, 's': 3},
      ],
    ]);
    SheetOutcome edit(int round) {
      final commands = SheetCommands(data);
      final cell = CellRange(0, round + 1, 0, round + 1, 0);
      return switch (round) {
        0 => commands.setBold(cell, bold: true),
        1 => commands.setAlignment(cell, SheetAlignment.right),
        2 => commands.setAlignment(cell, SheetAlignment.left),
        3 => commands.setFormat(cell, const SheetNumberFormat(SheetFormatKind.date)),
        _ => commands.clear(const CellRange(0, 2, 0, 4, 0)),
      };
    }

    for (var round = 0; round < 6; round++) {
      if (edit(round) case SheetChanged(data: final after)) data = after;
      for (var save = 0; save < 2; save++) {
        final again = decoded(codec.encode(data));
        expect(again, data, reason: 'round $round');
        data = again;
      }
      expect([for (final cell in data.sheets[0].rowAt(0)!.cells) (cell.unknownStyle, cell.style)], [
        (1, null),
        (1, null),
        (3, null),
      ]);
    }
    expect([for (var row = 1; row < 5; row++) data.sheets[0].cellAt(row, 0)!.style!.json.keys.single], [
      'b', 'a', 'a', 'n', //
    ]);
  });

  test('trailing blanks and rows are not written', () {
    final data = box([
      [1, null, null],
      [null],
      5,
    ]);
    expect(encoded(data), contains('"rows":[[1]]'));
  });

  group('malformed data is refused, so it stays as it is:', () {
    final cases = <String, Object?>{
      'not an object': [],
      'no version': {
        'sheets': [sheetJson([])],
      },
      'another version': {
        'v': 2,
        'sheets': [sheetJson([])],
      },
      'no sheets': {'v': 1, 'sheets': <Object?>[]},
      'a style that is a number': boxJson([], styles: [1]),
      'two sheets with one id': {
        'v': 1,
        'sheets': [
          sheetJson([]),
          {...sheetJson([]), 'name': 'B'},
        ],
      },
      'two names apart in case': {
        'v': 1,
        'sheets': [sheetJson([], name: 'a'), sheetJson([], name: 'A')],
      },
      'a bad name': {
        'v': 1,
        'sheets': [sheetJson([], name: 'a/b')],
      },
      'a sheet without rows': {
        'v': 1,
        'sheets': [
          {'id': 'a', 'name': 'a'},
        ],
      },
      'a header that is a number': {
        'v': 1,
        'sheets': [
          sheetJson([], more: {'header': 1}),
        ],
      },
      'a width of a column that is none': {
        'v': 1,
        'sheets': [
          sheetJson(
            [],
            more: {
              'cols': {'01': 3},
            },
          ),
        ],
      },
      'a negative width': {
        'v': 1,
        'sheets': [
          sheetJson(
            [],
            more: {
              'cols': {'1': -3},
            },
          ),
        ],
      },
      for (final (name, row) in <(String, Object?)>[
        ('a row that is a text', 'x'),
        ('a row that is an object', {'later': 1}),
        ('a row that is null', null),
        ('zero blank rows', 0),
        ('half a blank row', 1.5),
        ('more rows than a sheet', maxRows + 1),
        ('a list in a cell', [<Object?>[]]),
        (
          'two values',
          [
            {'v': 1, 'f': '=A1'},
          ],
        ),
        (
          'a null value',
          [
            {'v': null},
          ],
        ),
        (
          'an object as a value',
          [
            {'v': <String, Object?>{}},
          ],
        ),
        (
          'a date that is none',
          [
            {'d': '2023-02-29'},
          ],
        ),
        (
          'a date with a space',
          [
            {'d': '2024-02-29 12:00:00'},
          ],
        ),
        (
          'a null date',
          [
            {'d': null},
          ],
        ),
        (
          'an unknown error',
          [
            {'e': '#SPILL!'},
          ],
        ),
        (
          'a formula without =',
          [
            {'f': 'A1'},
          ],
        ),
        (
          'a style index that is a text',
          [
            {'v': 1, 's': '0'},
          ],
        ),
        (
          'a shown value that is a list',
          [
            {'f': '=A1', 'c': <Object?>[]},
          ],
        ),
        (
          'a gap of zero',
          [
            {'gap': 0},
          ],
        ),
        (
          'a gap with a value',
          [
            {'gap': 1, 'v': 1},
          ],
        ),
        (
          'a gap past the last column',
          [
            {'gap': maxColumns + 1},
          ],
        ),
        (
          'a cell past the last column',
          [
            {'gap': maxColumns},
            1,
          ],
        ),
      ])
        name: boxJson([row]),
    };
    cases.forEach((name, json) {
      test(name, () => expect(() => decoded(json), throwsFormatException));
    });

    test('a number that is out of range, in a cell or in an unknown key', () {
      for (final cell in ['1e999', '{"later":[1e999]}', '{"f":"=A1","c":1e999}', '{"v":1,"s":1e999}']) {
        final text = '{"v":1,"sheets":[{"id":"a","name":"a","rows":[[$cell]]}]}';
        expect(() => codec.decode(jsonDecode(text), 1), throwsFormatException, reason: cell);
      }
    });

    test('data nested past any sense', () {
      final text = '{"v":1,"later":${'[' * 5000}${']' * 5000},"sheets":[{"id":"a","name":"a","rows":[]}]}';
      expect(() => codec.decode(jsonDecode(text), 1), throwsFormatException);
    });
  });

  test('random boxes come back equal, and the size estimate is never short', () {
    for (var seed = 0; seed < 300; seed++) {
      final data = RandomCells(Random(seed)).data();
      final text = encoded(data);
      final again = codec.decode(jsonDecode(text), 1);
      expect(again, data, reason: 'seed $seed');
      expect(encoded(again), text, reason: 'seed $seed');
      final exact = utf8.encode(text).length;
      expect(encodedBytes(data), exact, reason: 'seed $seed');
      expect(data.estimatedBytes, greaterThanOrEqualTo(exact), reason: 'seed $seed');
      expect(data.estimatedBytes, lessThan(exact * 1.3 + 200), reason: 'seed $seed');
    }
  });

  test('two boxes that differ in one thing are not equal', () {
    final data = box([
      [1, 2],
    ]);
    for (final other in [
      box([
        [1, 3],
      ]),
      box([
        [1, 2, 3],
      ]),
      box(
        [
          [1, 2],
        ],
        more: {'header': true},
      ),
      box(
        [
          [1, 2],
        ],
        more: {'later': 1},
      ),
      box(
        [
          [1, 2],
        ],
        styles: [
          {'unused': 1},
        ],
      ),
    ]) {
      expect(data == other, isFalse, reason: encoded(other));
    }
  });

  test('the engine reads the cells through the box', () {
    final data = box([
      [
        1,
        'x',
        {'s': 9},
        {'later': 1},
        {'f': '=A1+1'},
      ],
      300,
      [null, 5],
    ]);
    expect(data.rowCount(0), 302);
    expect(data.cellAt(0, 0, 2), isNull);
    expect(data.cellAt(0, 0, 3), const ErrorValue(FormulaError.notAvailable));
    final seen = <String>[];
    data.visitCells(
      0,
      top: 0,
      left: 1,
      bottom: maxRows - 1,
      right: 3,
      visit: (row, column, content) {
        seen.add('$row,$column ${content.toString()}');
        return true;
      },
    );
    expect(seen, ['0,1 TextValue(x)', '0,3 ErrorValue(#N/A)', '301,1 NumberValue(5)']);
    expect(calculated(data).valueAt(0, 0, 4), const NumberValue(2));
  });

  test('a row is found by column with and without gaps', () {
    final random = Random(4);
    for (var i = 0; i < 200; i++) {
      final cells = {
        for (var n = 0; n < random.nextInt(12); n++)
          (random.nextBool() ? n : random.nextInt(maxColumns)): SheetCell.of(content: NumberValue(n.toDouble()))!,
      };
      final columns = cells.keys.toList()..sort();
      final row = SheetRow.of(columns, [for (final column in columns) cells[column]!]);
      if (row == null) continue;
      for (final column in {...columns, for (var c = 0; c < 14; c++) c, maxColumns - 1}) {
        expect(row[column], cells[column], reason: '$columns at $column');
        expect(row.firstAt(column), columns.where((c) => c < column).length);
      }
    }
  });

  test('the box type', () {
    expect(codec.typeId, 'noted.sheet');
    expect(codec.dataVersion, 1);
    expect(codec.sizing, BoxSizing.fixed);
    final created = codec.create();
    expect(created.sheets.single.name, 'Sheet 1');
    expect(codec.isEmpty(created), isTrue);
    expect(codec.isEmpty(decoded(codec.encode(created))), isTrue);
    expect(
      (codec.aiExposure(
        box([
          ['secret'],
        ]),
      ) as AiPlaceholder).label,
      'Sheet box',
    );
    expect(codec.merge(created, created, created), isA<Conflicted<SheetData>>());
  });

  test('only a box as created is empty', () {
    final created = codec.create();
    final commands = SheetCommands(created);
    final first = CellRange(0, 0, 0, 0, 0);
    for (final outcome in [
      commands.commitText(const CellAddress(0, 0, 0), 'x'),
      commands.setBold(first, bold: true),
      commands.setWidths(0, {0: 100}),
      commands.setHeader(0, header: true),
      commands.renameSheet(0, 'Other'),
      commands.addSheet(),
    ]) {
      expect(codec.isEmpty(changed(outcome).data), isFalse);
    }
    for (final json in [
      {
        'v': 1,
        'later': 1,
        'sheets': [sheetJson([], name: 'Sheet 1')],
      },
      {
        'v': 1,
        'sheets': [
          sheetJson([], name: 'Sheet 1', more: {'later': 1}),
        ],
      },
      {
        'v': 1,
        'styles': [
          {'later': 1},
        ],
        'sheets': [sheetJson([], name: 'Sheet 1')],
      },
    ]) {
      expect(codec.isEmpty(decoded(json)), isFalse, reason: '$json');
    }
  });
}
