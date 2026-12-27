// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_box_sheet/src/model/encoded_size.dart';
import 'package:noted_box_sheet/src/model/sheet_rows.dart';

import 'model_test_support.dart';

void main() {
  group('editing keeps what this version doesn\'t know:', () {
    final data = box(
      [
        [
          {'v': 5, 's': 0, 'later': 1},
          {'f': '=SIN(1)', 'c': 0.84, 'later': 2},
        ],
      ],
      styles: [
        {
          'b': true,
          'later': 3,
          'n': {'k': 'number', 'p': 2, 'later': 4},
        },
      ],
    );
    final commands = SheetCommands(data);
    Object? first(SheetOutcome outcome, [int column = 0]) =>
        (((codec.encode(changed(outcome).data)! as Map)['sheets'] as List).first as Map)['rows'] is List
        ? ((((codec.encode(changed(outcome).data)! as Map)['sheets'] as List).first as Map)['rows'] as List)
              .first[column]
        : null;

    test('a new value', () {
      expect(first(commands.commitText(const CellAddress(0, 0, 0), 'x')), {'v': 'x', 's': 0, 'later': 1});
      expect(first(commands.commitText(const CellAddress(0, 0, 1), 'x'), 1), {'v': 'x', 'later': 2});
    });

    test('Delete', () {
      expect(first(commands.clear(rangeOf(data, 'A1:B1'))), {'s': 0});
      final cleared = changed(commands.clear(rangeOf(data, 'A1:B1')));
      expect(cellOf(cleared.data, 'B1'), isNull);
      expect(cleared.undo.applyTo(cleared.data).$1, data);
    });

    test('Delete on a cell shown as ? empties it, and undo brings it back', () {
      final opaque = box(
        [
          [
            {'later': 1},
            {'s': 0, 'later': 1},
            {'s': 9, 'later': 1},
            {'s': 0},
          ],
        ],
        styles: [
          {'b': true},
        ],
      );
      final cleared = changed(SheetCommands(opaque).clear(rangeOf(opaque, 'A1:D1')));
      expect(encoded(cleared.data), contains('"rows":[[null,{"s":0},{"s":9},{"s":0}]]'));
      expect(cleared.undo.applyTo(cleared.data).$1, opaque);
      expect(SheetCommands(cleared.data).clear(rangeOf(opaque, 'A1:D1')), isA<SheetUnchanged>());
    });

    test('every action that empties a cell takes its unknown keys, and undo brings them back', () {
      final cells = box([
        [null, {'rich': 1}, 7],
        [{'v': 5, 'later': 1}, {'v': 5, 'later': 1}, {'v': 5, 'later': 1}],
        [{'later': 1}, {'later': 1}, {'later': 1}],
      ]);
      final commands = SheetCommands(cells);
      final blank = copyCells(ShownValues(cells), rangeOf(cells, 'A1:A1'))!;
      for (final (outcome, gone) in [
        (commands.commitText(at(cells, 'A2'), ''), 'A2'),
        (commands.pasteText('\r\n\r\n', at(cells, 'A2')), 'A2'),
        (commands.pasteText('\r\n\r\n', at(cells, 'A2')), 'A3'),
        (commands.pasteClip(blank, at(cells, 'A3')), 'A3'),
        (commands.fillDown(rangeOf(cells, 'A1:A3')), 'A2'),
        (commands.fillDown(rangeOf(cells, 'A1:A3')), 'A3'),
      ]) {
        final done = changed(outcome);
        expect(cellOf(done.data, gone), isNull);
        expect(done.undo.applyTo(done.data).$1, cells);
      }
      // A copy brings its own keys, and a typed value leaves the cell's.
      final filled = changed(commands.fillDown(rangeOf(cells, 'B1:C2'))).data;
      expect(cellOf(filled, 'B2'), cellOf(cells, 'B1'));
      expect(cellOf(filled, 'C2'), cellOf(cells, 'C1'));
      expect(cellOf(changed(commands.commitText(at(cells, 'A3'), 'x')).data, 'A3')!.extra, {'later': 1});
    });

    test('a style change changes one key', () {
      Object? style(SheetOutcome outcome) => cellOf(changed(outcome).data, 'A1')!.style!.json;
      const format = {'k': 'number', 'p': 2, 'later': 4};
      expect(style(commands.setBold(rangeOf(data, 'A1:A1'), bold: false)), {'later': 3, 'n': format});
      expect(style(commands.setAlignment(rangeOf(data, 'A1:A1'), SheetAlignment.center)), {
        'b': true,
        'later': 3,
        'n': format,
        'a': 'center',
      });
      expect(style(commands.setFormat(rangeOf(data, 'A1:A1'), const SheetNumberFormat(SheetFormatKind.date))), {
        'b': true,
        'later': 3,
        'n': {'k': 'date', 'later': 4},
      });
      expect(style(commands.setFormat(rangeOf(data, 'A1:A1'), null)), {
        'b': true,
        'later': 3,
        'n': {'later': 4},
      });
    });

    test('a deleted row takes them along', () {
      expect(encoded(changed(commands.deleteRows(0, 0, 1)).data), isNot(contains('"later":1')));
    });
  });

  test('typing the text the editor starts with changes nothing', () {
    final data = box([
      [
        0.30000000000000004,
        {'e': '#N/A'},
        '007',
        {'later': 1},
      ],
    ]);
    final commands = SheetCommands(data);
    for (var column = 0; column < 5; column++) {
      final cell = CellAddress(0, 0, column);
      expect(commands.commitText(cell, editTextOf(data.cell(cell))), isA<SheetUnchanged>(), reason: '$column');
    }
  });

  test('a typed percent or amount sets the format of a cell without one', () {
    final data = box(
      [
        [
          null,
          {'s': 0},
          {'s': 1},
        ],
      ],
      styles: [
        {'b': true},
        {
          'n': {'k': 'number', 'p': 0},
        },
      ],
    );
    SheetStyle? typed(int column, String text) =>
        changed(SheetCommands(data).commitText(CellAddress(0, 0, column), text)).data
            .cell(CellAddress(0, 0, column))!
            .style;
    expect(typed(0, '12.5%')!.json, {
      'n': {'k': 'percent', 'p': 1},
    });
    expect(typed(1, r'$1,200')!.json, {
      'b': true,
      'n': {'k': 'currency', 'p': 0, 'g': true, 'c': r'$'},
    });
    expect(typed(2, '12.5%')!.json, {
      'n': {'k': 'number', 'p': 0},
    });
  });

  group('rows, columns and sheets:', () {
    final data = boxOf(
      [
        sheetJson(
          [
            [1, 2],
            [3, 4],
            [
              {'f': '=SUM(A1:A2)', 's': 0},
              {'f': '=Other!A1'},
            ],
          ],
          more: {
            'cols': {'0': 100, '1': 200},
          },
        ),
        sheetJson([
          [
            {'f': '=Main!A2'},
            {'f': '=1+'},
          ],
        ], name: 'Other'),
      ],
      styles: [
        {'b': true},
      ],
    );
    final commands = SheetCommands(data);

    test('references follow in every sheet, in the same undo step', () {
      final inserted = changed(commands.insertRows(0, 1, 2));
      expect(contentAt(inserted.data, 'A5'), '=SUM(A1:A4)');
      expect(contentAt(inserted.data, 'Other!A1'), '=Main!A4');
      expect(contentAt(inserted.data, 'Other!B1'), '=1+');
      expect(cellOf(inserted.data, 'A5')!.style!.bold, isTrue);
      expect(inserted.undo.applyTo(inserted.data).$1, data);

      final deleted = changed(commands.deleteColumns(0, 0, 1));
      expect(contentAt(deleted.data, 'A3'), '=Other!A1');
      expect(contentAt(deleted.data, 'Other!A1'), '=#REF!');
      expect(deleted.data.sheets[0].widths, {0: 200});
      expect(deleted.undo.applyTo(deleted.data).$1, data);
    });

    test('a rename rewrites references, and quotes where it has to', () {
      final renamed = changed(commands.renameSheet(0, 'My sheet')).data;
      expect(contentAt(renamed, 'Other!A1'), "='My sheet'!A2");
      expect(changed(commands.renameSheet(0, 'MAIN')).data.sheets[0].name, 'MAIN');
      expect(commands.renameSheet(0, 'Main'), isA<SheetUnchanged>());
    });

    test('a deleted sheet leaves #REF!, and undo brings all of it back', () {
      final deleted = changed(commands.deleteSheet(1));
      expect(contentAt(deleted.data, 'B3'), '=#REF!');
      expect(deleted.undo.applyTo(deleted.data).$1, data);
    });

    test('names', () {
      for (final name in ['', 'a' * 32, 'a:b', 'a/b', r'a\b', 'a?', 'a*', '[a', 'a]', "'a", "a'"]) {
        expect(refusalOf(commands.renameSheet(0, name)), SheetRefusalReason.badName, reason: name);
        expect(refusalOf(commands.addSheet(name: name)), SheetRefusalReason.badName, reason: name);
      }
      expect(refusalOf(commands.renameSheet(0, 'oTHER')), SheetRefusalReason.nameTaken);
      expect(refusalOf(commands.addSheet(name: 'other')), SheetRefusalReason.nameTaken);
      expect(changed(commands.addSheet(name: 'a' * 31, at: 1)).data.sheets.map((s) => s.name), [
        'Main',
        'a' * 31,
        'Other',
      ]);
      final one = changed(commands.addSheet()).data;
      final two = changed(SheetCommands(one).addSheet()).data;
      expect(two.sheets.map((sheet) => sheet.name), ['Main', 'Other', 'Sheet 1', 'Sheet 2']);
      expect(two.sheets.map((sheet) => sheet.id).toSet(), hasLength(4));
    });

    test('the last sheet stays', () {
      expect(refusalOf(SheetCommands(box([])).deleteSheet(0)), SheetRefusalReason.lastSheet);
    });

    test('nothing is pushed off the sheet', () {
      final low = changed(commands.commitText(const CellAddress(0, maxRows - 1, 0), 'x')).data;
      expect(refusalOf(SheetCommands(low).insertRows(0, 0, 1)), SheetRefusalReason.outsideSheet);
      final wide = changed(commands.commitText(const CellAddress(0, 0, maxColumns - 1), 'x')).data;
      expect(refusalOf(SheetCommands(wide).insertColumns(0, 0, 1)), SheetRefusalReason.outsideSheet);
      expect(refusalOf(SheetCommands(low).insertRows(1, 0, 1)), isNull);
      final near = changed(commands.commitText(const CellAddress(0, maxRows - 2, 0), 'x')).data;
      expect(contentAt(changed(SheetCommands(near).insertRows(0, 0, 1)).data, 'A$maxRows'), 'TextValue(x)');
    });

    test('a width at the edge comes back with undo', () {
      final wide = changed(commands.setWidths(0, {maxColumns - 1: 50})).data;
      final inserted = changed(SheetCommands(wide).insertColumns(0, 5, 1));
      expect(inserted.data.sheets[0].widths, {0: 100, 1: 200});
      expect(inserted.undo.applyTo(inserted.data).$1, wide);
    });

    test('an edit of a sheet that is gone does nothing', () {
      final gone = changed(commands.deleteSheet(1)).data;
      final onOther = changed(commands.commitText(at(data, 'Other!A1'), 'x')).undo;
      final (after, undo) = onOther.applyTo(gone);
      expect(identical(after, gone), isTrue);
      expect(undo.steps, isEmpty);
    });
  });

  group('whole columns and rows', () {
    final data = box([
      [1, 2],
      [3],
    ]);
    final commands = SheetCommands(data);
    const column = CellRange(0, 0, 0, maxRows - 1, 0);

    test('are styled as far as there are cells', () {
      final bold = changed(commands.setBold(column, bold: true)).data;
      expect(bold.sheets[0].storedRows, 2);
      expect(cellOf(bold, 'A2')!.style!.bold, isTrue);
      expect(cellOf(bold, 'B1')!.style, isNull);
      final row = changed(commands.setBold(const CellRange(0, 0, 0, 0, maxColumns - 1), bold: true)).data;
      expect(row.sheets[0].storedColumns, 2);
    });

    test('are filled as far as there are cells', () {
      expect(contentAt(changed(commands.fillDown(column)).data, 'A2'), 'NumberValue(1)');
      expect(changed(commands.fillDown(column)).data.sheets[0].storedRows, 2);
    });
  });

  test('fill offsets formulas and clears under a blank', () {
    final data = box([
      [
        {'f': r'=B1+$B$1'},
        1,
        null,
      ],
      [null, 2, 'gone'],
      [null, 3],
    ]);
    final down = changed(SheetCommands(data).fillDown(rangeOf(data, 'A1:C3'))).data;
    expect(contentAt(down, 'A3'), r'=B3+$B$1');
    expect(contentAt(down, 'B3'), 'NumberValue(1)');
    expect(contentAt(down, 'C2'), isNull);
    final right = changed(SheetCommands(data).fillRight(rangeOf(data, 'A1:B2'))).data;
    expect(contentAt(right, 'B1'), r'=C1+$B$1');
    expect(contentAt(right, 'B2'), isNull);
    expect(SheetCommands(data).fillDown(rangeOf(data, 'A1:C1')), isA<SheetUnchanged>());
  });

  group('a cap is refused above and allowed at', () {
    final data = box([
      ['a', 'b'],
      ['c'],
    ]);
    const next = CellAddress(0, 5, 0);

    void bothSides(
      SheetRefusalReason reason,
      SheetOutcome Function(SheetCommands commands) edit,
      SheetLimits atCap,
      SheetLimits belowCap,
    ) {
      expect(refusalOf(edit(SheetCommands(data, limits: atCap))), isNull);
      final refused = edit(SheetCommands(data, limits: belowCap));
      expect(refusalOf(refused), reason);
      expect((refused as SheetRefused).message, isNotEmpty);
    }

    test('filled cells', () {
      bothSides(
        SheetRefusalReason.tooManyCells,
        (commands) => commands.commitText(next, 'x'),
        const SheetLimits(cells: 4),
        const SheetLimits(cells: 3),
      );
      bothSides(
        SheetRefusalReason.tooManyCells,
        (commands) => commands.pasteText('1\t2\n3\t4', next),
        const SheetLimits(cells: 7),
        const SheetLimits(cells: 6),
      );
      bothSides(
        SheetRefusalReason.tooManyCells,
        (commands) => commands.fillDown(rangeOf(data, 'A2:A6')),
        const SheetLimits(cells: 7),
        const SheetLimits(cells: 6),
      );
    });

    test('data, to the byte', () {
      final bytes = encodedBytes(changed(SheetCommands(data).commitText(next, 'é"x')).data);
      bothSides(
        SheetRefusalReason.tooLarge,
        (commands) => commands.commitText(next, 'é"x'),
        SheetLimits(encodedBytes: bytes),
        SheetLimits(encodedBytes: bytes - 1),
      );
    });

    test('sheets', () {
      bothSides(
        SheetRefusalReason.tooManySheets,
        (commands) => commands.addSheet(),
        const SheetLimits(sheets: 2),
        const SheetLimits(sheets: 1),
      );
    });

    test('styles', () {
      final bold = changed(SheetCommands(data).setBold(rangeOf(data, 'A1:A1'), bold: true)).data;
      final range = rangeOf(data, 'B1:B1');
      expect(
        refusalOf(SheetCommands(bold, limits: const SheetLimits(styles: 1)).setAlignment(range, SheetAlignment.left)),
        SheetRefusalReason.tooManyStyles,
      );
      expect(refusalOf(SheetCommands(bold, limits: const SheetLimits(styles: 1)).setBold(range, bold: true)), isNull);
    });

    test('text and formula length', () {
      bothSides(
        SheetRefusalReason.textTooLong,
        (commands) => commands.commitText(next, 'x' * 10),
        const SheetLimits(textLength: 10),
        const SheetLimits(textLength: 9),
      );
      bothSides(
        SheetRefusalReason.textTooLong,
        (commands) => commands.pasteText('1\n${'x' * 10}', next),
        const SheetLimits(textLength: 10),
        const SheetLimits(textLength: 9),
      );
      final commands = SheetCommands(data);
      final longest = '=${'1' * (FormulaLimits.formulaLength - 1)}';
      expect(refusalOf(commands.commitText(next, longest)), isNull);
      expect(refusalOf(commands.commitText(next, '${longest}1')), SheetRefusalReason.formulaTooLong);
    });

    test('a formula that a new row makes too long', () {
      final source = '=${'A9+' * 2729}A';
      final long = changed(SheetCommands(data).commitText(next, '${source}9')).data;
      expect(refusalOf(SheetCommands(long).insertRows(0, 0, 1)), SheetRefusalReason.formulaTooLong);
      expect(refusalOf(SheetCommands(long).insertRows(0, 20, 1)), isNull);
    });

    test('a selection to style', () {
      bothSides(
        SheetRefusalReason.selectionTooLarge,
        (commands) => commands.setBold(rangeOf(data, 'A1:C4'), bold: true),
        const SheetLimits(cells: 12),
        const SheetLimits(cells: 11),
      );
    });
  });

  test('the real caps', () {
    const limits = SheetLimits();
    expect(limits.encodedBytes, 2 * 1024 * 1024);
    expect([limits.cells, limits.sheets, limits.textLength, limits.styles], [120000, 50, 32767, 1000]);
    expect(
      const SheetRefused(SheetRefusalReason.tooManyCells, limits).message,
      'A Sheet box holds 120,000 filled cells.',
    );
    expect(const SheetRefused(SheetRefusalReason.tooLarge, limits).message, 'A Sheet box holds 2 MB of data.');
  });

  group('a fill whose copies alone are over the cap', () {
    final text = '"\u00e9' * 100;
    for (final (what, source) in [
      ('a long text', text),
      ('a long formula', {'f': '=LEN("${'x' * 200}")+B1'}),
      ('a styled cell', {'v': text, 's': 0}),
    ]) {
      final styles = [
        {'b': true},
      ];
      final down = box([
        [source],
        for (var row = 0; row < 198; row++) [null],
        [null, 'end'],
      ], styles: styles);
      final right = box([
        [source],
        [for (var column = 0; column < 199; column++) null, 'end'],
      ], styles: styles);
      final fills = <(String, SheetData, SheetOutcome Function(SheetCommands))>[
        ('down', down, (commands) => commands.fillDown(rangeOf(down, 'A1:A200'))),
        ('right', right, (commands) => commands.fillRight(rangeOf(right, 'A1:GR1'))),
      ];
      for (final (way, data, fill) in fills) {
        test('builds nothing: $what, $way', () {
          final built = RowChunk.built;
          expect(
            refusalOf(fill(SheetCommands(data, limits: const SheetLimits(encodedBytes: 20000)))),
            SheetRefusalReason.tooLarge,
          );
          expect(RowChunk.built - built, 0);
        });

        test('is made when it fits to the byte: $what, $way', () {
          final filled = changed(fill(SheetCommands(data))).data;
          final size = encodedBytes(filled);
          expect(refusalOf(fill(SheetCommands(data, limits: SheetLimits(encodedBytes: size)))), isNull);
          expect(
            refusalOf(fill(SheetCommands(data, limits: SheetLimits(encodedBytes: size - 1)))),
            SheetRefusalReason.tooLarge,
          );
          // Over the cap already, and it doesn't grow.
          const low = SheetLimits(encodedBytes: 100);
          expect(fill(SheetCommands(filled, limits: low)), isA<SheetUnchanged>());
        });
      }
    }

    test('is made when the box is over it already and shrinks', () {
      final data = box([
        ['short text'],
        for (var row = 0; row < 50; row++) ['a text that is longer'],
      ]);
      final commands = SheetCommands(data, limits: const SheetLimits(encodedBytes: 100));
      expect(refusalOf(commands.fillDown(rangeOf(data, 'A1:A51'))), isNull);
    });
  });

  test('a box over the caps can change as long as it doesn\'t grow', () {
    final data = box([
      ['long text', 'b'],
      ['c'],
    ]);
    const limits = SheetLimits(cells: 2, encodedBytes: 10, textLength: 4);
    final commands = SheetCommands(data, limits: limits);
    expect(refusalOf(commands.commitText(at(data, 'A1'), 'long tex')), isNull);
    expect(refusalOf(commands.commitText(at(data, 'A1'), 'long text!')), SheetRefusalReason.textTooLong);
    expect(refusalOf(commands.commitText(at(data, 'B1'), 'd')), isNull);
    expect(refusalOf(commands.commitText(at(data, 'B1'), 'dd')), SheetRefusalReason.tooLarge);
    expect(refusalOf(commands.commitText(at(data, 'B2'), 'd')), SheetRefusalReason.tooManyCells);
    expect(refusalOf(commands.clear(rangeOf(data, 'A1:A1'))), isNull);
    expect(refusalOf(commands.deleteRows(0, 0, 1)), isNull);
  });

  test('a commit the host asks for goes over every cap', () {
    final data = box([
      ['a'],
    ]);
    const limits = SheetLimits(cells: 1, encodedBytes: 10, textLength: 4);
    final commands = SheetCommands(data, limits: limits);
    final text = 'x' * 40000;
    expect(refusalOf(commands.commitText(at(data, 'B1'), text)), isNotNull);
    final forced = changed(commands.commitText(at(data, 'B1'), text, forced: true));
    expect(contentAt(forced.data, 'B1'), 'TextValue($text)');
    expect(decoded(codec.encode(forced.data)), forced.data);
    final formula = '=${'1' * 9000}';
    expect(contentAt(changed(commands.commitText(at(data, 'B1'), formula, forced: true)).data, 'B1'), formula);
  });

  test('a formula that can\'t be read is kept', () {
    final data = changed(SheetCommands(box([])).commitText(const CellAddress(0, 0, 0), '=SUM(')).data;
    expect(contentAt(data, 'A1'), '=SUM(');
    expect(shownOf(data).textAt(0, 0, 0), '#ERROR!');
  });

  group('counters:', () {
    final data = box([
      for (var row = 0; row < 5000; row++)
        [
          row,
          {'f': '=A${row + 1}*2'},
        ],
    ]);

    test('one commit copies one chunk, and its undo one', () {
      data.estimatedBytes;
      final built = RowChunk.built, sizes = exactSizes;
      final commit = changed(SheetCommands(data).commitText(const CellAddress(0, 2600, 0), 'x'));
      expect(RowChunk.built - built, 1);
      expect(exactSizes, sizes);
      commit.undo.applyTo(commit.data);
      expect(RowChunk.built - built, 2);
      final chunks = commit.data.sheets[0].chunks;
      expect(
        [
          for (var i = 0; i < chunks.length; i++)
            if (!identical(chunks[i], data.sheets[0].chunks[i])) i,
        ],
        [10],
      );
      expect(commit.undo.steps.single, isA<Object>());
    });

    test('changed cells are found without looking into shared chunks', () {
      final after = changed(SheetCommands(data).commitText(const CellAddress(0, 2600, 0), 'x')).data;
      expect(changedCells(data, after), [const CellAddress(0, 2600, 0)]);
      expect(changedCells(after, data), [const CellAddress(0, 2600, 0)]);
      expect(
        changedCells(data, changed(SheetCommands(data).setBold(const CellRange(0, 0, 0, 9, 1), bold: true)).data),
        isEmpty,
      );
      expect(changedCells(data, changed(SheetCommands(data).renameSheet(0, 'New')).data), isNull);
      expect(changedCells(data, changed(SheetCommands(data).addSheet()).data), isNull);
      final before = calculated(data);
      final part = SheetCalculation.changed(
        after,
        previous: before,
        changed: changedCells(data, after)!,
        clock: DateTime.now,
      )..run();
      expect(part.evaluated, 1);
      expect(part.result!.valueAt(0, 2600, 1), calculated(after).valueAt(0, 2600, 1));
    });
  });
}
