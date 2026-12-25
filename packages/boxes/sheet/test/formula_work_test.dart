// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';

import 'sheet_test_support.dart';

/// Work is counted in units, never in time.
void main() {
  /// [rows] cells from A1 down, and [formula] in Z1.
  TestSheets column(int rows, Object? Function(int row) value, String formula) {
    final sheets = TestSheets.main({'Z1': formula});
    for (var row = 0; row < rows; row++) {
      sheets.setAt(CellAddress(0, row, 0), value(row));
    }
    return sheets;
  }

  String repeated(String call, int count, String separator) => List.filled(count, call).join(separator);

  final long = 'é' * 32767;

  group('text counts its length:', () {
    test('comparing, folding and searching', () {
      // A sorted search folds each cell once and compares it with the next.
      expect(calculate(column(500, (_) => long, '=MATCH("é",A1:A500)')).work, greaterThan(499 * 2 * 32767));
      // The same length, and another last character.
      final other = '${long.substring(1)}y';
      final sheets = column(500, (_) => long, '=MATCH(B1,A1:A500,0)')..set('B1', other);
      expect(calculate(sheets).work, greaterThan(500 * 32767));
      sheets.set('Z1', '=COUNTIF(A1:A500,B1)');
      expect(calculate(sheets).work, greaterThan(500 * 32767));
      sheets.set('Z1', '=XLOOKUP(B1,A1:A500,A1:A500,0,-1)');
      expect(calculate(sheets).work, greaterThan(500 * 32767));
      sheets.set('Z1', '=${repeated('(A1="y")', 100, '&')}');
      expect(calculate(sheets).work, greaterThan(100 * 32767));
    });

    test('a cell of another length costs one comparison', () {
      expect(calculate(column(500, (_) => long, '=MATCH("y",A1:A500,0)')).work, lessThan(5000));
    });

    test('reading a criterion', () {
      final sheets = column(1, (_) => long, '=SUM(${repeated('COUNTIF(B1,A1)', 200, ',')})');
      expect(calculate(sheets).work, greaterThan(200 * 32767));
    });

    test('converting and every text function', () {
      for (final (value, formula) in [
        ('1' * 32767, '=A1*1'),
        ('1' * 32767, '=-A1'),
        ('1' * 32767, '=VALUE(A1)'),
        ('1' * 32767, '=ABS(A1)'),
        ('1' * 32767, '=YEAR(A1)'),
        for (final call in [
          'LEFT(A1)', 'RIGHT(A1)', 'MID(A1,2,2)', 'LEN(A1)', 'TRIM(A1)', 'UPPER(A1)', 'LOWER(A1)', 'PROPER(A1)', //
          'FIND("y",A1)', 'FIND(A1,"y")', 'SEARCH("y",A1)', 'SEARCH(A1,"y")', 'SUBSTITUTE(A1,"é","e")', //
          'SUBSTITUTE("a",A1,"e")', 'SUBSTITUTE("a","a",A1)', 'CONCAT(A1)', 'TEXTJOIN(A1,TRUE,1)', 'A1&""', //
          'TEXT(1,A1)', 'DATEDIF(1,2,A1)', 'A1<"é"',
        ])
          (long, '=$call'),
      ]) {
        final work = calculate(column(1, (_) => value, formula)).work;
        expect(work, greaterThan(32767), reason: formula);
        expect(work, lessThan(200000), reason: formula);
      }
    });
  });

  /// Formulas with much work in one call or in one formula.
  final heavy = <String, TestSheets Function()>{
    'many COUNTIFs': () => column(3000, (_) => 1, '=${repeated('COUNTIF(A:A,1)', 200, '+')}'),
    'many RANKs': () => column(3000, (_) => 1, '=SUM(${repeated('RANK.EQ(1,A:A)', 255, ',')})'),
    'one long call': () => column(3000, (row) => row, '=MEDIAN(${repeated('A:A', 100, ',')})'),
    'LARGE': () => column(30000, (row) => row * 7919 % 30011, '=LARGE(A:A,9)'),
    'blank conditions': () => column(20000, (row) => row, '=COUNTIFS(A:A,"",B:B,"",C:C,"")'),
    'conditions': () => column(9000, (row) => row, '=SUMIFS(A:A,A:A,">5",B:B,"",A:A,"<>7",C:C,"<>x")'),
    'one sum': () => column(50000, (row) => row, '=SUM(A:A)+SUM(A1:A49999)'),
    'empty rows': () => column(1, (_) => 1, '=${repeated('SUM(B1:B40000)', 9, '+')}+COUNT(C:C)')..set('D60000', 1),
    'lookups': () =>
        column(20000, (row) => row, '=XLOOKUP(-1,A:A,A:A,,-1)&MATCH(1e9,A:A)&VLOOKUP(3,A:C,1,FALSE)')
          ..set('A20001', '=1/0'),
    'wildcards over long texts': () => column(20, (_) => 'a' * 32767, '=COUNTIF(A:A,"*${'a' * 60}b*")'),
    'one long search': () => column(1, (_) => 'a' * 32767, '=IFERROR(SEARCH("${'a' * 200}b",A1),0)'),
    'many conditions on long texts': () =>
        column(9, (_) => long, '=COUNTIFS(${repeated('A:A,A1', 100, ',')})&COUNTIF(A:A,"*y*")'),
    'joining long texts': () =>
        column(5000, (_) => 'ab', '=LEN(TEXTJOIN(",",FALSE,A1:A5000,B1:C5000,A1:A99))&CONCAT(A1:A99)'),
    'logic and errors': () => column(5000, (_) => 1, '=IFERROR(AND(A:A)*VAR.S(A:A)/0,NETWORKDAYS(1,9999,A:A))'),
    'nested calls': () =>
        column(2000, (row) => row, '=IF(COUNTIF(A:A,">1")>1,CHOOSE(2,1,SUM(LARGE(A:A,1),RANK.EQ(5,A:A))))'),
    'a wide row': () {
      final sheets = TestSheets.main({'A2': '=SUM(A1:XFD1)+COUNTIF(A1:XFD1,1)'});
      for (var column = 0; column < maxColumns; column++) {
        sheets.setAt(CellAddress(0, 0, column), column);
      }
      return sheets;
    },
    'many formulas': () {
      final sheets = column(300, (row) => row, '=1');
      for (var row = 0; row < 300; row++) {
        sheets
          ..setAt(CellAddress(0, row, 1), '=SUM(A\$1:A${row + 1})')
          ..setAt(CellAddress(0, row, 2), '=IFERROR(VLOOKUP(${row * 2},A\$1:B\$300,2,FALSE),"none")');
      }
      return sheets;
    },
  };

  for (final MapEntry(key: name, value: make) in heavy.entries) {
    final hasLongText = name.contains('long texts');

    test('$name: every step stays near its budget, and slicing changes neither the work nor the limit', () {
      final whole = calculate(make(), limits: const FormulaLimits(work: 200000000));
      expect(whole.status, CalculationStatus.done);
      for (final budget in [whole.work ~/ 300 + 1, 20000]) {
        final sliced = SheetCalculation(
          make(),
          clock: testClock,
          limits: FormulaLimits(work: whole.work),
        );
        var largest = 0;
        for (var before = 0; sliced.step(budget) == CalculationStatus.running; before = sliced.work) {
          largest = max(largest, sliced.work - before);
        }
        expect(sliced.status, CalculationStatus.done, reason: 'at the limit');
        expect(sliced.work, whole.work);
        expect(resultsOf(sliced.result!), resultsOf(whole.result!));
        // Without long texts, a step passes its budget by a block of the sort
        // or of the source at most.
        expect(largest, lessThan(budget + (hasLongText ? SheetCalculation.stepOverrun : 25000)));

        final over = SheetCalculation(
          make(),
          clock: testClock,
          limits: FormulaLimits(work: whole.work - 1),
        );
        while (over.step(budget) == CalculationStatus.running) {}
        expect(over.status, CalculationStatus.overLimit, reason: 'one unit under');
      }
    });
  }

  test('a step of one unit goes on too', () {
    final sheets = column(
      20,
      (row) => 'k$row',
      '=IF(COUNTIF(A:A,"*k1*")=11,MEDIAN(1,3,2)&SEARCH("1",A2),MATCH("k5",A:A,0))',
    );
    final whole = calculate(sheets);
    final sliced = SheetCalculation(sheets, clock: testClock);
    while (sliced.step(1) == CalculationStatus.running) {}
    expect(sliced.work, whole.work);
    expect(sliced.result!.valueAt(0, 0, 25), const TextValue('22'));
  });

  test('walking past rows without a cell is work', () {
    // Column B is empty; column A fills the rows.
    final sheets = column(20000, (_) => 1, '=SUM(B1:B20000)');
    expect(calculate(sheets).work, greaterThan(20000 + 20000));
    // Not past the rows the sheet has cells in.
    final far = TestSheets.main({'A1048576': 1, 'B1': '=SUM(A:A)'});
    expect(calculate(far).work, lessThan(3000));
  });

  test('a long text in a window', () {
    final sheets = column(1, (_) => long, '=COUNTIF(A1,A1)');
    expect(evaluateWindow(sheets, [sheets.at('Z1')], clock: testClock)!.valueAt(0, 0, 25), const NumberValue(1));
    sheets.set('Z1', '=${repeated('COUNTIF(A1,A1)', 100, '+')}');
    expect(evaluateWindow(sheets, [sheets.at('Z1')], clock: testClock), isNull);
  });

  test('random small sheets: changed, sliced, window and full agree', () {
    for (var seed = 0; seed < 400; seed++) {
      final random = Random(seed);
      String cell() => '${'ABC'[random.nextInt(3)]}${1 + random.nextInt(4)}';
      String reference() => '${random.nextInt(20) == 0 ? 'Nope!' : const ['', '', 'Two!'][random.nextInt(3)]}${cell()}';
      String range() => random.nextInt(6) == 0 ? '${random.nextBool() ? '' : 'Two!'}A:B' : '${reference()}:${cell()}';
      Object? content() => switch (random.nextInt(10)) {
        0 => null,
        1 => random.nextInt(4),
        2 => '=${reference()}+1',
        3 => '=SUM(${range()})',
        4 => '=IF(FALSE,${reference()},${random.nextInt(3)})',
        5 => '=IFERROR(${reference()},9)',
        6 => '=COUNTIF(${range()},">0")',
        7 => '=NOW()+${reference()}',
        8 => '=INDEX(${range()},1,1)',
        _ => random.nextInt(5),
      };
      CellAddress anywhere() => CellAddress(random.nextInt(2), random.nextInt(4), random.nextInt(3));

      final sheets = TestSheets({'Main': {}, 'Two': {}});
      for (var i = 0; i < 10; i++) {
        sheets.setAt(anywhere(), content());
      }
      var previous = calculate(sheets).result!;
      for (var step = 0; step < 8; step++) {
        final changed = [for (var i = random.nextInt(3); i >= 0; i--) anywhere()];
        for (final cell in changed) {
          final value = content();
          value == null && random.nextBool() ? sheets.remove(cell) : sheets.setAt(cell, value);
        }
        SheetCalculation change() =>
            SheetCalculation.changed(sheets, previous: previous, changed: changed, clock: testClock);
        final whole = change()..run();
        final sliced = change();
        while (sliced.step(1 + random.nextInt(5)) == CalculationStatus.running) {}
        final full = calculate(sheets).result!;
        final reason = 'seed $seed, step $step';
        expect(resultsOf(sliced.result!), resultsOf(full), reason: reason);
        expect(sliced.work, whole.work, reason: reason);
        final cells = [for (final (cell, _) in full.entries) cell]..shuffle(random);
        final window = evaluateWindow(sheets, cells.take(3), clock: testClock)!;
        for (final (cell, value) in window.entries) {
          expect(value, full.valueAt(cell.sheet, cell.row, cell.column), reason: '$reason, $cell');
        }
        previous = sliced.result!;
      }
    }
  });
}
