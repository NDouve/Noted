// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The key of a cell: exact, and without collisions in a hash table.

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_box_sheet/src/engine/address.dart' show cellKey, rowOfKey, sheetOfKey;

import 'sheet_test_support.dart';

/// The places a table looks at to put [keys] in, as Dart's does: from the low
/// bits on, one by one. It stops counting past [most].
int _probes(List<int> keys, {required int most}) {
  var size = 16;
  while (size < 2 * keys.length) {
    size *= 2;
  }
  final taken = Uint8List(size);
  var probes = 0;
  for (final key in keys) {
    var at = key % size;
    probes++;
    while (taken[at] == 1) {
      at = (at + 1) % size;
      if (++probes > most) return probes;
    }
    taken[at] = 1;
  }
  return probes;
}

void main() {
  test('a key gives its cell back, and stays exact on the web', () {
    final random = Random(7);
    final cells = [
      for (final sheet in [0, 1, 49])
        for (final row in [0, 1, 1023, 1024, maxRows - 1])
          for (final column in [0, 1, maxColumns - 1]) CellAddress(sheet, row, column),
      for (var i = 0; i < 20000; i++)
        CellAddress(random.nextInt(50), random.nextInt(maxRows), random.nextInt(maxColumns)),
    ];
    for (final cell in cells) {
      expect(CellAddress.ofKey(cell.key), cell);
      expect((sheetOfKey(cell.key), rowOfKey(cell.key)), (cell.sheet, cell.row));
      expect(cell.key, inInclusiveRange(0, 9007199254740991));
    }
  });

  test('50,000 cells of any shape take at most 3 probes each', () {
    for (final (sheets, rows, columns) in [
      (1, 50000, 1), (1, 25000, 2), (1, 10000, 5), (1, 2500, 20), (1, 500, 100), (1, 50, 1000), //
      (1, 4, 12500), (1, 3, 16384), (2, 25000, 1), (10, 500, 10), (50, 1000, 1), (50, 1, 1000),
    ]) {
      for (final step in [1, 2, 7]) {
        final keys = [
          for (var sheet = 0; sheet < sheets; sheet++)
            for (var row = 0; row < rows; row++)
              for (var column = 0; column < columns; column++) cellKey(sheet, row * step, column),
        ];
        final most = 3 * keys.length;
        expect(_probes(keys, most: most), lessThanOrEqualTo(most), reason: '$sheets x $rows x $columns, every $step');
      }
    }
  });

  test('a range finds a changed cell in it, whatever the order of the keys', () {
    final sheets = TestSheets.main({});
    for (var row = 0; row < 60; row++) {
      sheets
        ..setAt(CellAddress(0, row, 0), 1)
        ..setAt(CellAddress(0, row, 1), '=SUM(A${row + 1}:A${row + 2})');
    }
    final before = calculate(sheets).result!;
    final changed = [for (var row = 0; row < 60; row += 3) CellAddress(0, row, 0)];
    for (final cell in changed) {
      sheets.setAt(cell, 100);
    }
    final next = SheetCalculation.changed(sheets, previous: before, changed: changed, clock: testClock)..run();
    expect(resultsOf(next.result!), resultsOf(calculate(sheets).result!));
    expect(next.evaluated, 39, reason: 'only the sums that read one');
  });
}
