// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';

import 'model_test_support.dart';

void main() {
  List<String> column(SheetData data, int column) => [
    for (var row = 0; row < data.sheets[0].storedRows; row++) shownOf(data).textAt(0, row, column),
  ];

  SheetData sorted(SheetData data, String range, {int by = 0, bool descending = false}) =>
      changed(SheetCommands(data).sort(rangeOf(data, range), by, shownOf(data), descending: descending)).data;

  final mixed = box([
    [
      {'e': '#N/A'},
    ],
    [true],
    ['b'],
    [null, 'blank'],
    [10],
    ['A'],
    [
      {'d': '1900-01-05'},
    ],
    [false],
    [-3],
    ['a'],
    [
      {'f': '=1+2'},
    ],
    [
      {'e': '#REF!'},
    ],
  ]);

  test('numbers and dates, text without case, booleans, errors, blanks', () {
    expect(column(sorted(mixed, 'A1:B12'), 0), [
      '-3', '3', '1900-01-05', '10', 'A', 'a', 'b', 'FALSE', 'TRUE', '#N/A', '#REF!', '', //
    ]);
  });

  test('descending turns it around, equal rows and blanks aside', () {
    expect(column(sorted(mixed, 'A1:B12', descending: true), 0), [
      '#N/A', '#REF!', 'TRUE', 'FALSE', 'b', 'A', 'a', '10', '1900-01-05', '3', '-3', '', //
    ]);
  });

  test('only cells inside the range move, whole, and a moved formula is offset', () {
    final data = box(
      [
        [
          2,
          {'f': r'=A1+$A$9', 's': 0, 'later': 1, 'c': 7},
          'stays 1',
        ],
        [
          1,
          {'f': '=1', 'c': 8},
          'stays 2',
        ],
        [
          {'f': '=B1'},
        ],
      ],
      styles: [
        {'b': true},
      ],
    );
    final after = sorted(data, 'A1:B2');
    expect(contentAt(after, 'B2'), r'=A2+$A$9');
    expect(cellOf(after, 'B2')!.style!.bold, isTrue);
    expect(cellOf(after, 'B2')!.extra, {'later': 1});
    expect(cellOf(after, 'B2')!.cached, isNull);
    expect(cellOf(after, 'B1')!.cached, 8);
    expect(column(after, 2), ['stays 1', 'stays 2', '']);
    expect(contentAt(after, 'A3'), '=B1');
  });

  test('a sort of sorted rows changes nothing', () {
    final data = box([
      [1],
      [2],
      [2],
      ['x'],
    ]);
    expect(SheetCommands(data).sort(rangeOf(data, 'A1:A4'), 0, shownOf(data)), isA<SheetUnchanged>());
  });

  test('without results a formula column isn\'t sorted', () {
    final commands = SheetCommands(mixed);
    expect(refusalOf(commands.sort(rangeOf(mixed, 'A1:A12'), 0, ShownValues(mixed))), SheetRefusalReason.notCalculated);
    expect(refusalOf(commands.sort(rangeOf(mixed, 'A1:B12'), 1, ShownValues(mixed))), isNull);
    // Results can be on their way, or never come.
    expect(
      const SheetRefused(SheetRefusalReason.notCalculated, SheetLimits()).message,
      'The formulas in that column have no results to sort by.',
    );
  });

  test('one selected cell sorts the used range below the header', () {
    SheetCommands commands({required bool header}) => SheetCommands(
      box(
        [
          ['name', 'n'],
          ['b', 2],
        ],
        more: {'header': header},
      ),
    );
    expect(commands(header: false).sortRange(0), const CellRange(0, 0, 0, 1, 1));
    expect(commands(header: true).sortRange(0), const CellRange(0, 1, 0, 1, 1));
    expect(
      SheetCommands(
        box(
          [
            ['name'],
          ],
          more: {'header': true},
        ),
      ).sortRange(0),
      isNull,
    );
    expect(SheetCommands(box([])).sortRange(0), isNull);
  });
}
