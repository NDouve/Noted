// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';

import 'sheet_test_support.dart';

const CellValue _cycle = ErrorValue(FormulaError.cycle);

void main() {
  group('cycles:', () {
    Map<String, CellValue> results(Map<String, Map<String, Object?>> sheets) =>
        resultsOf(calculate(TestSheets(sheets)).result!);

    test('of one, of two, and what reads them', () {
      expect(
        results({
          'Main': {'A1': '=A1', 'B1': '=B2+1', 'B2': '=B1', 'C1': '=B1', 'D1': '=C1&"x"', 'E1': '=E2', 'E2': 1},
        }),
        {
          '0!A1': _cycle, '0!B1': _cycle, '0!B2': _cycle, '0!C1': _cycle, '0!D1': _cycle, //
          '0!E1': const NumberValue(1),
        },
      );
    });

    test('through a range, a whole column and another sheet', () {
      expect(
        results({
          'Main': {'A3': '=SUM(A1:A5)', 'B1': '=COUNT(B:B)', 'C1': '=Other!A1', 'D1': '=SUM(A3:A4)'},
          'Other': {'A1': '=main!C1', 'A2': '=1+1'},
        }),
        {
          '0!A3': _cycle, '0!B1': _cycle, '0!C1': _cycle, '0!D1': _cycle, '1!A1': _cycle, //
          '1!A2': const NumberValue(2),
        },
      );
    });

    test('in a branch never taken, and IFERROR cannot mask them', () {
      final values = results({
        'Main': {'A1': '=IF(TRUE,1,A1)', 'B1': '=IFERROR(A1,0)', 'C1': '=IF(FALSE,A1,5)', 'D1': '=COUNT(A1)'},
      });
      expect(values.values, everyElement(_cycle));
      expect(values, hasLength(4));
    });
  });

  test('a chain of 50,000 formulas', () {
    final sheets = TestSheets.main({'A1': '=A2'});
    for (var row = 1; row < 49999; row++) {
      sheets.setAt(CellAddress(0, row, 0), '=A${row + 2}+1');
    }
    sheets.setAt(const CellAddress(0, 49999, 0), '=1');
    expect(calculate(sheets).result!.valueAt(0, 0, 0), const NumberValue(49999));

    // Closed into a ring, all of it is a cycle.
    sheets.setAt(const CellAddress(0, 49999, 0), '=A1');
    expect(calculate(sheets).result!.entries.every((entry) => entry.$2 == _cycle), isTrue);
  });

  test('a 50,000-row sum visits each cell once, however many formulas ask', () {
    final sheets = TestSheets.main({});
    for (var row = 0; row < 50000; row++) {
      sheets.setAt(CellAddress(0, row, 0), row + 1);
    }
    for (var row = 0; row < 1000; row++) {
      sheets.setAt(CellAddress(0, row, 1), '=A${row + 1}/SUM(A\$1:A\$50000)');
    }
    final calculation = calculate(sheets);
    expect(calculation.result!.valueAt(0, 0, 1), const NumberValue(1 / 1250025000));
    // One pass to find the formulas and one for the sum.
    expect(sheets.visits, 51000 + 50000);
    expect(calculation.work, lessThan(200000));
  });

  test('a whole column visits only its populated cells', () {
    final sheets = TestSheets.main({'A1': 1, 'A9': 2, 'A1048576': 3, 'B1': '=SUM(A:A)', 'C1': '=COUNTBLANK(A:A)'});
    final calculation = calculate(sheets);
    expect(calculation.result!.valueAt(0, 0, 1), const NumberValue(6));
    expect(calculation.result!.valueAt(0, 0, 2), const NumberValue(1048573));
    expect(sheets.visits, 5 + 3);
  });

  group('slices:', () {
    TestSheets busy() {
      final sheets = TestSheets.main({});
      for (var row = 0; row < 500; row++) {
        sheets
          ..setAt(CellAddress(0, row, 0), row)
          ..setAt(CellAddress(0, row, 1), '=COUNTIF(A:A,">"&A${row + 1})');
      }
      return sheets;
    }

    test('any budget gives the same result as one run', () {
      final whole = resultsOf(calculate(busy()).result!);
      for (final budget in [1, 777, 100000]) {
        final calculation = SheetCalculation(busy(), clock: testClock);
        var before = 0;
        while (calculation.step(budget) == CalculationStatus.running) {
          expect(calculation.result, isNull);
          expect(calculation.work, greaterThanOrEqualTo(before + budget));
          // One COUNTIF or one block of the scan past the budget at most.
          expect(calculation.work - before, lessThan(budget + 2500));
          before = calculation.work;
        }
        expect(calculation.status, CalculationStatus.done);
        expect(resultsOf(calculation.result!), whole);
      }
    });

    test('one heavy formula is split between its calls', () {
      final sheets = busy();
      final formula = '=${List.generate(100, (i) => 'COUNTIF(A:A,$i)').join('+')}';
      for (var row = 0; row < 500; row++) {
        sheets.remove(CellAddress(0, row, 1));
      }
      sheets.set('C1', formula);
      final calculation = SheetCalculation(sheets, clock: testClock);
      var slices = 0;
      var before = 0;
      while (calculation.step(5000) == CalculationStatus.running) {
        slices++;
        expect(calculation.work - before, lessThan(5000 + 2500));
        before = calculation.work;
      }
      expect(slices, greaterThan(10));
      expect(calculation.result!.valueAt(0, 0, 2), const NumberValue(100));
    });

    test('cancelling publishes nothing and leaves the earlier result', () {
      final sheets = busy();
      final earlier = calculate(sheets).result!;
      final before = resultsOf(earlier);
      sheets.set('A1', 1000);
      for (final calculation in [
        SheetCalculation(sheets, clock: testClock),
        SheetCalculation.changed(sheets, previous: earlier, changed: [sheets.at('A1')], clock: testClock),
      ]) {
        for (var i = 0; i < 5; i++) {
          expect(calculation.step(1000), CalculationStatus.running);
        }
        calculation.cancel();
        final work = calculation.work;
        expect(calculation.step(1000), CalculationStatus.cancelled);
        expect(calculation.run(), CalculationStatus.cancelled);
        expect(calculation.work, work);
        expect(calculation.result, isNull);
      }
      expect(resultsOf(earlier), before);
    });

    test('a cancel from inside a slice counts, and one after the end does not', () {
      final sheets = busy();
      late final SheetCalculation calculation;
      sheets.onVisit = () => calculation.cancel();
      calculation = SheetCalculation(sheets, clock: testClock);
      expect(calculation.run(), CalculationStatus.cancelled);
      expect(calculation.result, isNull);
      sheets.onVisit = null;
      final finished = calculate(sheets)..cancel();
      expect(finished.status, CalculationStatus.done);
      expect(finished.result, isNotNull);
    });

    test('a source that throws publishes nothing', () {
      final sheets = busy()..onVisit = (() => throw StateError('gone'));
      final calculation = SheetCalculation(sheets, clock: testClock);
      expect(calculation.run, throwsStateError);
      expect(calculation.status, CalculationStatus.cancelled);
      expect(calculation.result, isNull);
    });
  });

  group('calculation limits, on both sides:', () {
    void expectLimit(TestSheets sheets, FormulaLimits within, FormulaLimits over) {
      expect(calculate(sheets, limits: within).status, CalculationStatus.done);
      final calculation = calculate(sheets, limits: over);
      expect(calculation.status, CalculationStatus.overLimit);
      expect(calculation.result, isNull);
    }

    test('the defaults', () {
      const limits = FormulaLimits();
      expect((limits.populatedCells, limits.formulas, limits.work), (120000, 50000, 50000000));
    });

    test('populated cells, blanks not counted', () {
      final sheets = TestSheets({
        'Main': {'A1': 1, 'A2': 'x', 'A3': null},
        'Other': {'A1': '=1'},
      });
      expectLimit(sheets, const FormulaLimits(populatedCells: 3), const FormulaLimits(populatedCells: 2));
    });

    test('120,000 populated cells and 50,000 formulas', () {
      final sheets = TestSheets.main({});
      for (var row = 0; row < 60000; row++) {
        sheets
          ..setAt(CellAddress(0, row, 0), row < 50000 ? '=1' : 1)
          ..setAt(CellAddress(0, row, 1), 1);
      }
      expect(calculate(sheets).status, CalculationStatus.done);
      sheets.set('A60000', '=1');
      expect(calculate(sheets).status, CalculationStatus.overLimit);
      sheets
        ..set('A60000', 1)
        ..set('C1', 1);
      expect(calculate(sheets).status, CalculationStatus.overLimit);
    });

    test('work', () {
      final sheets = TestSheets.main({'A1': 1, 'A2': 2, 'B1': '=SUM(A1:A2)&"x"'});
      final work = calculate(sheets).work;
      expectLimit(sheets, FormulaLimits(work: work), FormulaLimits(work: work - 1));
    });

    test('a running sum over formulas ends over the limit', () {
      final sheets = TestSheets.main({});
      for (var row = 0; row < 12000; row++) {
        sheets
          ..setAt(CellAddress(0, row, 0), '=1')
          ..setAt(CellAddress(0, row, 1), '=SUM(A\$1:A${row + 1})');
      }
      final calculation = calculate(sheets);
      expect(calculation.status, CalculationStatus.overLimit);
      expect(calculation.result, isNull);
    });
  });

  group('after a change:', () {
    test('only the dependents are calculated, and the clock functions', () {
      final sheets = TestSheets.main({
        'A1': 1, 'A2': 2, 'B1': '=A1*10', 'B2': '=A2*10', 'C1': '=SUM(B1:B2)', 'D1': '=NOW()', 'E1': '=B2', //
      });
      final first = calculate(sheets);
      expect(first.evaluated, 5);
      sheets.set('A1', 5);
      final second = SheetCalculation.changed(
        sheets,
        previous: first.result!,
        changed: [sheets.at('A1')],
        clock: () => DateTime(2025, 1, 2, 3, 4, 5),
      )..run();
      expect(second.evaluated, 3); // B1, C1 and D1.
      expect(second.result!.valueAt(0, 0, 2), const NumberValue(70));
      expect(second.result!.valueAt(0, 0, 3)!.text, '2025-01-02T03:04:05');
      expect(first.result!.valueAt(0, 0, 2), const NumberValue(30));
    });

    test('random edits give what a full calculation and a window give', () {
      for (var seed = 0; seed < 60; seed++) {
        final random = Random(seed);
        final sheets = TestSheets({'Main': {}, 'Other': {}});
        CellAddress anywhere() => CellAddress(random.nextInt(2), random.nextInt(8), random.nextInt(4));
        for (var i = 0; i < 30; i++) {
          sheets.setAt(anywhere(), _content(random));
        }
        var result = calculate(sheets).result!;
        for (var step = 0; step < 25; step++) {
          final changed = [for (var i = random.nextInt(3); i >= 0; i--) anywhere()];
          for (final cell in changed) {
            random.nextInt(5) == 0 ? sheets.remove(cell) : sheets.setAt(cell, _content(random));
          }
          final next = SheetCalculation.changed(sheets, previous: result, changed: changed, clock: testClock);
          while (next.step(random.nextInt(40)) == CalculationStatus.running) {}
          final full = calculate(sheets).result!;
          expect(resultsOf(next.result!), resultsOf(full), reason: 'seed $seed, step $step');
          result = next.result!;

          final window = [for (var i = 0; i < 4; i++) anywhere()];
          final shown = evaluateWindow(sheets, window, clock: testClock)!;
          for (final cell in window) {
            expect(
              shown.valueAt(cell.sheet, cell.row, cell.column),
              full.valueAt(cell.sheet, cell.row, cell.column),
              reason: 'seed $seed, step $step, $cell',
            );
          }
        }
      }
    });
  });

  test('the clock is read once in a calculation', () {
    var reads = 0;
    final sheets = TestSheets.main({'A1': '=NOW()', 'A2': '=NOW()', 'A3': '=A1=A2'});
    final calculation = SheetCalculation(sheets, clock: () => DateTime(2024, 1, 1, 0, 0, reads++))..run();
    expect(reads, 1);
    expect(calculation.result!.valueAt(0, 2, 0), const BooleanValue(true));
    final late = SheetCalculation(sheets, clock: () => DateTime(12000))..run();
    expect(late.result!.valueAt(0, 0, 0), const ErrorValue(FormulaError.number));
  });

  group('a window:', () {
    test('reads only what its formulas need', () {
      final sheets = TestSheets.main({'A1': '=B1+C1', 'B1': '=SUM(D1:D2)', 'C1': 4, 'D1': 1, 'D2': '=2'});
      for (var row = 10; row < 5000; row++) {
        sheets.setAt(CellAddress(0, row, 0), '=ROW$row');
      }
      final window = evaluateWindow(sheets, [sheets.at('A1'), sheets.at('C1'), sheets.at('Z50')], clock: testClock)!;
      expect(resultsOf(window), {'0!A1': const NumberValue(7)});
      expect(sheets.visits, 4); // D1:D2, for its formulas and for the sum.
      expect(sheets.reads, lessThan(20));
    });

    test('a column at the populated-cells cap fits its limit', () {
      final sheets = TestSheets.main({'B1': '=SUM(A:A)'});
      for (var row = 0; row < 120000; row++) {
        sheets.setAt(CellAddress(0, row, 0), 1);
      }
      final window = evaluateWindow(sheets, [sheets.at('B1')], clock: testClock);
      expect(window!.valueAt(0, 0, 1), const NumberValue(120000));
    });

    test('over its limit it gives nothing', () {
      final sheets = TestSheets.main({'A1': '=1+1'});
      var work = 1;
      while (evaluateWindow(sheets, [sheets.at('A1')], clock: testClock, work: work) == null) {
        work++;
      }
      expect(work, inInclusiveRange(5, 50));
      expect(evaluateWindow(sheets, [sheets.at('A1')], clock: testClock, work: work - 1), isNull);
    });
  });
}

/// A random value or formula over `A1:D8` of both sheets.
Object? _content(Random random) {
  String cell() => '${'ABCD'[random.nextInt(4)]}${random.nextInt(8) + 1}';
  String sheet() => random.nextInt(3) == 0 ? 'Other!' : '';
  return switch (random.nextInt(14)) {
    0 => 'text',
    1 => true,
    2 => null,
    3 => const ErrorValue(FormulaError.notAvailable),
    < 7 => random.nextInt(10),
    7 => '=${sheet()}${cell()}+1',
    8 => '=SUM(${sheet()}${cell()}:${cell()})',
    9 => '=IF(${cell()}>3,${cell()},${sheet()}${cell()})',
    10 => '=COUNTIF(${sheet()}A:B,">2")',
    11 => '=IFERROR(${cell()}/${cell()},"none")',
    12 => '=COUNTBLANK(${sheet()}${cell()}:${cell()})&${cell()}',
    _ => '=XLOOKUP(${cell()},A1:A8,Other!B1:B8,0)',
  };
}
