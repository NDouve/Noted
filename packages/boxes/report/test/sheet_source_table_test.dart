// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';
import 'package:noted_box_report/src/source/sheet_source_table.dart';
import 'package:noted_box_report/src/source/visual_state.dart' show formulaPending;
import 'package:noted_box_sheet/sheet_model.dart';

import 'page_test_support.dart';

void main() {
  SheetData dataOf(Map<String, Object?> json) => const SheetCodec().decode(jsonDecode(jsonEncode(json)), 1);

  test('cells become values, never a blank or a 0 for one that has none', () async {
    final data = dataOf(
      sheetBox(
        [
          ['T', 'V'],
          ['text', 'a'],
          ['number', 1.5],
          ['yes', true],
          ['nothing', null],
          [
            'date',
            {'d': '2024-02-29'},
          ],
          [
            'date and time',
            {'d': '2024-02-29T10:30:00'},
          ],
          [
            'a number shown as a date',
            {'v': 45351, 's': 0},
          ],
          ['error', formula('=1/0')],
          ['formula', formula('=1+2')],
        ],
        styles: [
          {
            'n': {'k': 'date'},
          },
        ],
      ),
    );
    final table = SheetTable.of(data, 'id-Main', header: true)!;
    final adapter = (await SheetSourceTable.read(table, data.sheets.first, null, RunToken()))!;
    expect([for (final column in adapter.columns) column.name], ['T', 'V']);
    expect((adapter.rowCount, adapter.isUntyped), (9, false));
    expect(adapter.valueAt(8, 1), formulaPending);
    await table.calculate();
    expect(
      [for (var row = 0; row < 9; row++) adapter.valueAt(row, 1)],
      [
        'a',
        1.5,
        true,
        null,
        DataDate.of(2024, 2, 29),
        DataTime.parse('2024-02-29T10:30:00Z'),
        DataDate.of(2024, 2, 29),
        const DataFault('#DIV/0!'),
        3.0,
      ],
    );
  });

  test('a range is read from its own corner', () async {
    final data = dataOf(
      sheetBox(
        [
          ['x', 'x', 'x'],
          ['x', 'Day', 'N'],
          [
            'x',
            {'v': 45351, 's': 0},
            2,
          ],
          ['x', 'x', 'x'],
        ],
        styles: [
          {
            'n': {'k': 'date'},
          },
        ],
      ),
    );
    const range = CellRange(0, 1, 1, 2, 2);
    final table = SheetTable.of(data, 'id-Main', range: range, header: true)!;
    final adapter = (await SheetSourceTable.read(table, data.sheets.first, range, RunToken()))!;
    expect([for (final column in adapter.columns) column.name], ['Day', 'N']);
    expect((adapter.rowCount, adapter.valueAt(0, 0), adapter.valueAt(0, 1)), (1, DataDate.of(2024, 2, 29), 2.0));
  });

  test('a blank row is no row, and one with an error, a formula, a 0 or a no is', () async {
    final data = dataOf(
      sheetBox(
        [
          ['T', 'V'],
          [null, null],
          ['a', null],
          ['', null],
          [null, formula('=1/0')],
          [formula('=""'), null],
          [null, 0],
          [],
          [null, false],
          [
            null,
            {'v': 45351, 's': 0},
          ],
        ],
        styles: [
          {
            'n': {'k': 'date'},
          },
        ],
      ),
    );
    final table = SheetTable.of(data, 'id-Main', header: true)!;
    final before = await SheetSourceTable.read(table, data.sheets.first, null, RunToken());
    expect(before!.rowCount, 6, reason: 'a formula without a result is no blank');
    await table.calculate();
    final adapter = (await SheetSourceTable.read(table, data.sheets.first, null, RunToken()))!;
    expect(
      [for (var row = 0; row < adapter.rowCount; row++) (adapter.valueAt(row, 0), adapter.valueAt(row, 1))],
      [
        ('a', null),
        (null, const DataFault('#DIV/0!')),
        (null, 0.0),
        (null, false),
        // The style is that of its own row.
        (null, DataDate.of(2024, 2, 29)),
      ],
    );
  });

  test('blank rows are looked for in slices, and a cancelled run ends', () async {
    final data = dataOf(
      sheetBox([
        ['T', 'V'],
        for (var row = 0; row < 5000; row++) [],
        ['a', 1],
      ]),
    );
    final table = SheetTable.of(data, 'id-Main', header: true)!, token = RunToken();
    expect((await SheetSourceTable.read(table, data.sheets.first, null, token))!.rowCount, 1);
    expect(token.pauses, 5);
    final cancelled = RunToken()..cancel();
    expect(await SheetSourceTable.read(table, data.sheets.first, null, cancelled), isNull);
    expect(cancelled.pauses, 1);
  });

  test('reads the clock: a formula with TODAY or NOW, on any sheet', () {
    expect(
      readsClock(
        dataOf(
          sheetBox([
            ['TODAY()', formula('=1+1')],
          ]),
        ),
      ),
      isFalse,
    );
    expect(
      readsClock(
        dataOf(
          sheetBox([
            [1, formula('=YEAR(TODAY())')],
          ]),
        ),
      ),
      isTrue,
    );
    final two = sheetBox([
      [1],
    ]);
    (two['sheets']! as List<Object?>).add({
      'id': 'id-2',
      'name': 'Two',
      'rows': [
        [formula('=NOW()')],
      ],
    });
    expect(readsClock(dataOf(two)), isTrue);
  });
}
