// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_box_sheet/src/model/sheet_snapshot.dart' show resultsOf;

import 'model_test_support.dart';

const _na = ErrorValue(FormulaError.notAvailable);
DateTime _noon() => DateTime(2024, 2, 29, 12);

Object? _f(String source) => {'f': source};

/// Many formulas that each read a column.
SheetData _busy() => box([
  for (var row = 0; row < 300; row++) [row, _f('=SUM(A1:A300)')],
]);

void main() {
  test('the used area by the sheet id, without a header: letters and every row', () {
    final data = boxOf([
      sheetJson([[1]], name: 'First'),
      sheetJson([['x', 2], [null, null, true]], name: 'Second'),
    ]);
    final table = SheetTable.of(data, 'id-Second')!;
    expect((table.rowCount, table.columnCount, table.cellCount), (2, 3, 6));
    expect([for (var c = 0; c < 3; c++) table.columnName(c)], ['A', 'B', 'C']);
    expect(table.valueAt(0, 0), const TextValue('x'));
    expect(table.valueAt(1, 2), const BooleanValue(true));
    expect(table.valueAt(1, 0), const BlankValue());
    expect(SheetTable.of(data, 'Second'), isNull);
    expect(() => table.valueAt(2, 0), throwsRangeError);
  });

  test('a header row names the columns and is no row', () {
    final table = SheetTable.of(box([['Name', null, 3], ['a', 1, 2]]), 'id-Main', header: true)!;
    expect((table.rowCount, table.cellCount), (1, 3));
    expect([for (var c = 0; c < 3; c++) table.columnName(c)], ['Name', '', '3']);
    expect(table.valueAt(0, 0), const TextValue('a'));
  });

  test('a range starts at its own corner and ends at the last filled row', () {
    final data = box([[1, 2, 3], ['h', 'i', 'j'], [4, 5, 6]]);
    final table = SheetTable.of(data, 'id-Main', range: const CellRange(7, 1, 1, maxRows - 1, 4), header: true)!;
    expect((table.rowCount, table.columnCount), (1, 4));
    expect(table.columnName(0), 'i');
    expect(table.valueAt(0, 1), const NumberValue(6));
    final letters = SheetTable.of(data, 'id-Main', range: const CellRange(0, 0, 1, 0, 2))!;
    expect(letters.columnName(0), 'B');
  });

  test('an empty sheet, and a range below the cells, have no rows', () {
    final empty = SheetTable.of(box([]), 'id-Main', header: true)!;
    expect((empty.rowCount, empty.columnCount, empty.cellCount), (0, 0, 0));
    final below = SheetTable.of(box([[1]]), 'id-Main', range: const CellRange(0, 5, 0, 9, 1), header: true)!;
    expect((below.rowCount, below.columnName(0)), (0, ''));
  });

  test('making one reads and calculates nothing; a formula is then pending, never blank', () {
    final data = box([[_f('=1+1'), null]]);
    SheetData.reads = 0;
    final table = SheetTable.of(data, 'id-Main', range: const CellRange(0, 0, 0, 0, 1))!;
    expect(table.cellCount, 2);
    expect(SheetData.reads, 0);
    expect(table.status, CalculationStatus.running);
    expect((table.valueAt(0, 0), table.isPending(0, 0)), (_na, true));
    expect((table.valueAt(0, 1), table.isPending(0, 1)), (const BlankValue(), false));
  });

  test('calculate gives results, a cycle and a cell of a newer version as errors, and keeps them', () async {
    final data = box([[_f('=1+1'), _f('=B1'), {'zz': 1}]]);
    final table = SheetTable.of(data, 'id-Main')!;
    expect(await table.calculate(clock: _noon), CalculationStatus.done);
    expect(table.valueAt(0, 0), const NumberValue(2));
    expect(table.valueAt(0, 1), const ErrorValue(FormulaError.cycle));
    expect(table.valueAt(0, 2), _na);
    expect(table.isPending(0, 2), isFalse);
    expect(resultsOf(data), isNotNull);
  });

  test('results kept with the data are used without a calculation', () async {
    final data = box([[_f('=1+1')]]);
    keepResults(data, calculated(box([[_f('=40+2')]])));
    final table = SheetTable.of(data, 'id-Main')!;
    expect(table.status, CalculationStatus.done);
    expect(table.valueAt(0, 0), const NumberValue(42));
  });

  test('results the box keeps while it calculates are taken', () async {
    final data = _busy();
    final table = SheetTable.of(data, 'id-Main')!;
    final done = table.calculate(clock: _noon, slice: 1000);
    final kept = calculated(data);
    keepResults(data, kept);
    expect(await done, CalculationStatus.done);
    expect(resultsOf(data), same(kept));
  });

  test('over the work limit: said so, and every formula stays pending', () async {
    final data = box([[1, _f('=SUM(A1:A1)')]]);
    final table = SheetTable.of(data, 'id-Main')!;
    expect(await table.calculate(clock: _noon, limits: const FormulaLimits(work: 5)), CalculationStatus.overLimit);
    expect((table.valueAt(0, 1), table.isPending(0, 1)), (_na, true));
    expect(table.valueAt(0, 0), const NumberValue(1));
    expect(resultsOf(data), isNull);
  });

  test('a cancelled calculation gives nothing, and other work runs between the slices', () async {
    final data = _busy();
    final table = SheetTable.of(data, 'id-Main')!;
    var cancelled = false;
    Timer(Duration.zero, () => cancelled = true);
    expect(await table.calculate(clock: _noon, slice: 1000, isCancelled: () => cancelled), CalculationStatus.cancelled);
    expect(table.isPending(0, 1), isTrue);
    expect(resultsOf(data), isNull);
    expect(await table.calculate(clock: _noon), CalculationStatus.done);
    expect(table.valueAt(299, 1), const NumberValue(44850));
  });

  test('an area without formulas needs no calculation of the others', () async {
    final data = box([[1, _f('=SUM(A1:A1)')]]);
    final table = SheetTable.of(data, 'id-Main', range: const CellRange(0, 0, 0, 0, 0))!;
    expect(await table.calculate(clock: _noon, limits: const FormulaLimits(work: 1)), CalculationStatus.done);
    expect(table.valueAt(0, 0), const NumberValue(1));
  });

  test('TODAY reads the clock it is given, and its result is not kept', () async {
    final data = box([[_f('=TODAY()')]]);
    for (final day in [1, 2]) {
      final table = SheetTable.of(data, 'id-Main')!;
      await table.calculate(clock: () => DateTime(2024, 3, day, 9));
      expect(table.valueAt(0, 0), DateValue.of(2024, 3, day));
    }
    expect(resultsOf(data), isNull);
  });

  test('kept results that read the clock are of their moment: calculated again', () async {
    final data = box([[_f('=TODAY()'), _f('=A1+1')]]);
    keepResults(data, (SheetCalculation(data, clock: () => DateTime(2024, 3, 1))..run()).result!);
    final table = SheetTable.of(data, 'id-Main')!;
    expect((table.status, table.isPending(0, 0)), (CalculationStatus.running, true));
    expect(await table.calculate(clock: () => DateTime(2024, 3, 2)), CalculationStatus.done);
    expect(table.valueAt(0, 0), DateValue.of(2024, 3, 2));
  });
}
