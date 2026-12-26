// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_box_sheet/src/model/sheet_snapshot.dart';

import 'model_test_support.dart';

void main() {
  test('one sheet: its shown values, without its name', () {
    final data = box([
      ['Item', 'Cost'],
      ['Wood', 12.5],
      1,
      [
        null,
        null,
        {'f': '=B2*2'},
        {'later': 1},
      ],
    ]);
    expect(codec.snapshotText(data), 'Item\tCost\nWood\t12.5\n\n\t\t25\t?');
  });

  test('several sheets have their names', () {
    final data = boxOf([
      sheetJson([
        [1],
      ]),
      sheetJson([
        [
          {'f': '=Main!A1+1'},
        ],
      ], name: 'Other'),
    ]);
    expect(codec.snapshotText(data), 'Main\n1\n\nOther\n2');
  });

  test('the window, and where it cuts', () {
    List<Object?> rows(int count) => [
      for (var i = 1; i <= count; i++) ['r$i'],
    ];
    expect(codec.snapshotText(box(rows(60))).split('\n').last, 'r60');
    expect(codec.snapshotText(box(rows(61))).split('\n').sublist(59), ['r60', '… more rows']);
    final wide = codec.snapshotText(
      box([
        [for (var i = 1; i <= 21; i++) 'c$i'],
      ]),
    );
    expect(wide, '${[for (var i = 1; i <= 20; i++) 'c$i'].join('\t')}\n… more columns');
  });

  test('a long cell is cut, and its breaks are spaces', () {
    expect(
      codec.snapshotText(
        box([
          ['x' * 200, 'x' * 201, 'a\r\nb\tc'],
        ]),
      ),
      '${'x' * 200}\t${'x' * 200}…\ta b c',
    );
    expect(
      codec.snapshotText(
        box([
          ['${'x' * 199}🙂'],
        ]),
      ),
      '${'x' * 199}…',
    );
  });

  test('it stays under 16 KiB', () {
    final rows = [
      for (var i = 0; i < 60; i++) [for (var c = 0; c < 20; c++) 'é' * 200],
    ];
    final text = codec.snapshotText(box(rows));
    expect(utf8.encode(text).length, inInclusiveRange(snapshotBytes ~/ 2 - 1000, snapshotBytes));
    expect(text, endsWith('\n… more rows'));
    final many = codec.snapshotText(
      boxOf([
        for (var i = 0; i < 40; i++)
          sheetJson([
            for (var r = 0; r < 60; r++) ['x' * 30],
          ], name: 'S$i'),
      ]),
    );
    expect(utf8.encode(many).length, lessThanOrEqualTo(snapshotBytes));
    expect(many, contains('… more'));
  });

  test('heavy formulas show …, and only on their own sheet', () {
    final data = boxOf([
      sheetJson([
        for (var i = 0; i < 1000; i++) [i],
        [
          {'f': '=1+1'},
        ],
      ]),
      sheetJson([
        [
          5,
          {'f': '=SUM(Main!A1:A1000)'},
        ],
      ], name: 'Heavy'),
      sheetJson([
        [
          {'f': '=1+1'},
        ],
      ], name: 'Light'),
    ]);
    final text = sheetSnapshot(data, work: 1000);
    expect(text, contains('Heavy\n5\t…'));
    expect(text, endsWith('Light\n2'));
  });

  test('kept results are taken instead of a calculation', () {
    final data = box([
      [
        {'f': '=1+1'},
      ],
    ]);
    keepResults(
      data,
      calculated(
        box([
          [
            {'f': '=40+2'},
          ],
        ]),
      ),
    );
    expect(codec.snapshotText(data), '42');
  });

  test('its reads don\'t grow with the sheet', () {
    int reads(int rows) {
      final data = box([
        for (var i = 0; i < rows; i++)
          [
            i,
            'text',
            {'f': '=A${i + 1}*2'},
          ],
      ]);
      final before = SheetData.reads;
      codec.snapshotText(data);
      return SheetData.reads - before;
    }

    final small = reads(100);
    expect(small, inInclusiveRange(60, 1000));
    expect(reads(20000), small);
  });
}
