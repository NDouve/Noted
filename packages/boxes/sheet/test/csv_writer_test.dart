// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';

import 'model_test_support.dart';

String textOf(SheetExport export) {
  expect(export.bytes!.take(3), [0xef, 0xbb, 0xbf]);
  return utf8.decode(export.bytes!.sublist(3));
}

void main() {
  test('values unformatted, dates as ISO, rows padded', () {
    final data = box(
      [
        ['a,b', 'say "x"', 'two\nlines'],
        [
          {'v': 1234.5, 's': 0},
          {'d': '2024-02-29T12:00:00', 's': 1},
          {'v': 45351, 's': 1},
        ],
        1,
        [
          {'v': 60, 's': 1},
          null,
          true,
          {'s': 0},
        ],
        [
          {'f': '=1/0'},
          {'f': '=0.1+0.2'},
        ],
      ],
      styles: [
        {
          'n': {'k': 'currency', 'c': r'$', 'g': true},
        },
        {
          'n': {'k': 'date'},
        },
      ],
    );
    final export = sheetToCsv(data, 0, calculated(data));
    expect(
      textOf(export),
      '"a,b","say ""x""","two\nlines"\r\n'
      '1234.5,2024-02-29T12:00:00,2024-02-29\r\n'
      ',,\r\n'
      '60,,TRUE\r\n'
      '#DIV/0!,0.30000000000000004,\r\n',
    );
    expect(export.notice, 'Formulas are written as their results. Formatting is left out.');
  });

  test('the guard: every text a spreadsheet would run, formula results too, and no number', () {
    final data = box([
      ['=1', '+1', '-1', '@a', '\ta', '\ra', "'a", 'a=1'],
      [
        -1,
        {'f': '=-1'},
        {'f': '="="&"cmd"'},
        {'f': '=1/0'},
      ],
    ]);
    expect(
      textOf(sheetToCsv(data, 0, calculated(data))),
      "'=1,'+1,'-1,'@a,\"'\ta\",\"'\ra\",''a,a=1\r\n-1,-1,'=cmd,#DIV/0!,,,,\r\n",
    );
  });

  test('text that holds a separator of another program is quoted', () {
    expect(textOf(sheetToCsv(box([['a;=1+1', 'a\t=1']]), 0, null)), '"a;=1+1","a\t=1"\r\n');
  });

  test('an export is read back as it was', () {
    final data = box([
      [
        '=1',
        "'a",
        '007',
        12.5,
        true,
        {'d': '2024-02-29'},
        'x',
      ],
    ]);
    final fields = textOf(sheetToCsv(data, 0, null)).trimRight().split(',');
    for (var column = 0; column < 7; column++) {
      expect(readImported(fields[column]), data.cell(CellAddress(0, 0, column))!.content);
    }
  });

  test('the notice names the sheets and cells left out', () {
    final data = boxOf([
      sheetJson([
        [1],
      ], name: 'A'),
      sheetJson([
        [
          2,
          {'later': 1},
        ],
      ], name: 'B'),
      sheetJson([], name: 'C'),
    ]);
    final export = sheetToCsv(data, 1, null);
    expect(textOf(export), '2,\r\n');
    expect(export.notice, 'Only "B" is in the file. Left out: A, C. 1 cell from a newer version of Noted left blank.');
    expect(textOf(sheetToCsv(data, 2, null)), '');
  });

  test('the notice says only what the sheet has to lose', () {
    String? noticeOf(Object? cell) {
      final data = box([
        [cell],
      ], styles: [
        {'b': true},
      ]);
      return sheetToCsv(data, 0, calculated(data)).notice;
    }

    expect(noticeOf(1), isNull);
    expect(noticeOf({'f': '=1'}), 'Formulas are written as their results.');
    expect(noticeOf({'v': 1, 's': 0}), 'Formatting is left out.');
  });

  test('without results a sheet with formulas makes no file', () {
    final export = sheetToCsv(
      box([
        [
          1,
          {'f': '=1'},
        ],
      ]),
      0,
      null,
    );
    expect(export.bytes, isNull);
    expect(export.notice, contains('Too many calculations'));
  });

  test('a sheet with cells too far apart makes no file', () {
    final data = changed(SheetCommands(box([])).commitText(const CellAddress(0, maxRows - 1, maxColumns - 1), 'x'))
        .data;
    final export = sheetToCsv(data, 0, null);
    expect(export.bytes, isNull);
    expect(export.notice, contains('too far apart'));
  });
}
