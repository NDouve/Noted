// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/sheet.dart';

import 'sheet_support.dart';

/// Work is counted in units, never in time.
void main() {
  /// 2,000 numbers in column A, and [formulas] in column B from the top.
  SheetData column(List<String> formulas) => decodeSheet(
    mainOf([
      for (var row = 0; row < 2000; row++) [row, if (row < formulas.length) formula(formulas[row])],
    ]),
  );

  List<CellAddress> cellsOf(int count) => [for (var row = 0; row < count; row++) CellAddress(0, row, 1)];

  // Each COUNTIF visits the 2,000 cells again.
  String heavy(int n) => '=${List.filled(20, 'COUNTIF(A1:A2000,$n)').join('+')}';

  test('a heavy formula is given up and the rest have results', () {
    final data = column(['=A1+1', heavy(1), '=A3*2']);
    final budget = WorkBudget(40000);
    final (:results, :unfinished) = evaluateCells(data, cellsOf(4), clock: testClock, budget: budget);
    expect(unfinished, [const CellAddress(0, 1, 1)]);
    expect(results.length, 2, reason: 'and a cell without a formula is in neither');
    expect(results[const CellAddress(0, 0, 1)], const NumberValue(1));
    expect(results[const CellAddress(0, 2, 1)], const NumberValue(4));
    expect(budget.used, inInclusiveRange(10000, 10200), reason: 'a quarter, and two light formulas');
  });

  test('one within a quarter of the budget has its result, one above has not', () {
    final whole = WorkBudget(100000000);
    evaluateCells(column([heavy(1)]), cellsOf(1), clock: testClock, budget: whole);
    for (final (limit, done) in [(whole.used * 4, 1), (whole.used * 4 - 4, 0)]) {
      final (:results, unfinished: _) = evaluateCells(
        column([heavy(1)]),
        cellsOf(1),
        clock: testClock,
        budget: WorkBudget(limit),
      );
      expect(results.length, done);
    }
  });

  test('however many heavy formulas come first, light ones after them have results', () {
    final data = column([for (var n = 0; n < 200; n++) heavy(n), for (var n = 0; n < 50; n++) '=A${n + 1}+1']);
    final budget = WorkBudget(400000);
    final (:results, :unfinished) = evaluateCells(data, cellsOf(250), clock: testClock, budget: budget);
    expect(unfinished, hasLength(greaterThan(190)));
    expect(
      [for (var row = 200; row < 250; row++) results[CellAddress(0, row, 1)]],
      [for (var n = 0; n < 50; n++) NumberValue(n + 1)],
    );
    expect(budget.used, lessThan(budget.limit));
  });

  test('a formula that reads one given up is given up without its work', () {
    // B1 is heavy; B2 to B101 read it.
    final data = column([heavy(1), for (var n = 0; n < 100; n++) '=B1+$n', '=A1+7']);
    final budget = WorkBudget(40000);
    // The heavy cell isn't asked for itself.
    final cells = cellsOf(102).sublist(1);
    final (:results, :unfinished) = evaluateCells(data, cells, clock: testClock, budget: budget);
    expect(unfinished, cells.sublist(0, 100));
    expect(results[const CellAddress(0, 101, 1)], const NumberValue(7));
    expect(budget.givenUp, 1);
    expect(budget.used, lessThan(12000));
  });

  test('a budget is shared by calls, and a spent one gives nothing', () {
    final data = column(['=SUM(A1:A2000)', '=SUM(A1:A1999)']);
    final budget = WorkBudget(20000);
    evaluateCells(data, cellsOf(1), clock: testClock, budget: budget);
    final once = budget.used;
    expect(once, greaterThan(2000));
    evaluateCells(data, cellsOf(2), clock: testClock, budget: budget);
    expect(budget.used, greaterThan(2 * once));

    budget.used = budget.limit;
    final reads = SheetData.reads;
    final (:results, :unfinished) = evaluateCells(data, cellsOf(2), clock: testClock, budget: budget);
    expect((results.length, unfinished.length), (0, 2));
    expect(SheetData.reads - reads, lessThan(10));
  });

  test('what one formula read is kept for the next', () {
    final data = column([for (var n = 0; n < 500; n++) '=A${n + 1}/SUM(A\$1:A\$2000)']);
    final budget = WorkBudget(100000);
    final (:results, :unfinished) = evaluateCells(data, cellsOf(500), clock: testClock, budget: budget);
    expect((results.length, unfinished.length), (500, 0));
    expect(budget.used, lessThan(50000));
  });

  test('random sheets: with room it gives what a full calculation gives, and given-up formulas change no result', () {
    var gaveUp = 0, gave = 0;
    for (var seed = 0; seed < 400; seed++) {
      final random = Random(seed);
      String cell() => '${'ABC'[random.nextInt(3)]}${1 + random.nextInt(5)}';
      Object? content() => switch (random.nextInt(8)) {
        0 => null,
        1 => formula('=${cell()}+1'),
        2 => formula('=SUM(${cell()}:${cell()})'),
        3 => formula('=IF(${cell()}>1,${cell()},2)'),
        4 => formula('=COUNTIF(${cell()}:${cell()},">0")'),
        5 => formula('=IFERROR(${cell()}*2,9)'),
        _ => random.nextInt(5),
      };
      final data = decodeSheet(
        mainOf([
          for (var row = 0; row < 5; row++) [for (var column = 0; column < 3; column++) content()],
        ]),
      );
      final full = (SheetCalculation(data, clock: testClock)..run()).result!;
      final cells = [for (final (at, _) in full.entries) at]..shuffle(random);
      for (final limit in [100000, 200 + random.nextInt(2000)]) {
        final (:results, :unfinished) = evaluateCells(data, cells, clock: testClock, budget: WorkBudget(limit));
        expect(results.length + unfinished.length, cells.length);
        if (limit == 100000) expect(unfinished, isEmpty);
        gaveUp += unfinished.length;
        gave += limit == 100000 ? 0 : results.length;
        for (final MapEntry(key: at, :value) in results.entries) {
          expect(value, full.valueAt(at.sheet, at.row, at.column), reason: 'seed $seed, $at');
        }
      }
    }
    expect(gaveUp, greaterThan(100));
    expect(gave, greaterThan(100));
  });
}
