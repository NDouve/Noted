// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';

import 'model_test_support.dart';

void main() {
  SheetBuilt built(SheetBuilder builder) => switch (builder.finish()) {
    final SheetBuilt built => built,
    SheetBuildRefused(:final message) => throw StateError(message),
  };

  test('cells in any order, the last one at a place', () {
    final builder = SheetBuilder()
      ..startSheet('Main', header: true)
      ..addCell(300, 2, const NumberValue(3))
      ..addCell(0, 1, const TextValue('old'))
      ..addCell(0, 0, const TextValue('a'), style: SheetStyle.fromJson({'b': true}))
      ..addCell(0, 1, const TextValue('new'), style: SheetStyle.fromJson({'b': true}))
      ..addCell(1, 1, null)
      ..setWidth(0, 120)
      ..setWidth(-1, 120)
      ..setWidth(1, double.nan);
    final (data, report) = (built(builder).data, built(builder).report);
    expect(
      encoded(data),
      contains('"header":true,"cols":{"0":120},"rows":[[{"v":"a","s":0},{"v":"new","s":0}],299,[{"gap":2},3]]'),
    );
    expect(data.filled, 3);
    expect(identical(cellOf(data, 'A1')!.style, cellOf(data, 'B1')!.style), isTrue);
    expect(report.isEmpty, isTrue);
    expect(decoded(codec.encode(data)), data);
  });

  test('a file without a sheet gives a blank one', () {
    expect(codec.isEmpty(built(SheetBuilder()).data), isTrue);
  });

  test('what Excel showed is kept only for a formula Noted can\'t calculate', () {
    final builder = SheetBuilder()
      ..startSheet('Main')
      ..addCell(0, 0, const FormulaContent('=SUM(1,2)'), cached: const NumberValue(3))
      ..addCell(1, 0, const FormulaContent('=SIN(1)'), cached: const NumberValue(0.84))
      ..addCell(2, 0, const FormulaContent('=Later!A1'), cached: const TextValue('x'))
      ..addCell(3, 0, const FormulaContent('=SIN(2)'), cached: '#SPILL!')
      ..addCell(4, 0, const FormulaContent('=SIN(3)'), cached: DateValue.of(2024, 2, 29))
      ..addCell(5, 0, const NumberValue(1), cached: const NumberValue(2))
      ..startSheet('Later')
      ..addCell(0, 0, const FormulaContent('=[1]Book!A1'), cached: const BooleanValue(true));
    final done = built(builder);
    String? cached(String cell) => cellOf(done.data, cell)!.cachedText;
    expect([for (var row = 1; row <= 6; row++) cached('A$row')], [null, '0.84', null, '#SPILL!', '2024-02-29', null]);
    expect(cached('Later!A1'), 'TRUE');
    // A3 reads one of them, so it has an error here and a text in Excel.
    expect(
      done.report.text,
      'Formulas Noted doesn\'t calculate: 4 (Main!A2, Main!A4, Main!A5, Later!A1)\n'
      'Formulas with another result in Excel: 1 (Main!A3 = "x")',
    );
    expect(decoded(codec.encode(done.data)), done.data);
  });

  group('results compared with what Excel showed:', () {
    /// The report of a sheet of [cells]: a value, or a formula with what the
    /// file showed for it.
    String reportOf(Map<String, Object?> cells, {int dateOffset = 0}) {
      final builder = SheetBuilder(dateOffset: dateOffset)..startSheet('Main');
      cells.forEach((place, cell) {
        final at = Formula.parse('=$place').references.single.first;
        final (content, cached) = switch (cell) {
          (final String source, final Object? shown) => (FormulaContent(source), shown),
          _ => (cell! as CellContent, null),
        };
        builder.addCell(at.row!, at.column, content, cached: cached);
      });
      return built(builder).report.text;
    }

    test('a function refuses its arguments, alone and inside IFERROR', () {
      expect(
        reportOf({
          'A1': ('=TEXT(DATE(2024,1,5),"mmm")', const TextValue('Jan')),
          'A2': ('=IFERROR(TEXT(DATE(2024,1,5),"#,##0"),0)', const TextValue('45,296')),
        }),
        'Formulas with another result in Excel: 2 (Main!A1 = "Jan", Main!A2 = "45,296")',
      );
    });

    test('a SUMIF with a shorter sum range', () {
      expect(
        reportOf({
          for (var row = 1; row <= 3; row++) ...{
            'A$row': const NumberValue(1),
            'B$row': NumberValue(row * 10),
          },
          'C1': ('=SUMIF(A1:A3,1,B1:B2)', const NumberValue(60)),
        }),
        'Formulas with another result in Excel: 1 (Main!C1 = 60)',
      );
    });

    test('an approximate VLOOKUP over a header row inside IFERROR', () {
      expect(
        reportOf({
          'A1': const TextValue('From'),
          'B1': const TextValue('Rate'),
          'A2': const NumberValue(0),
          'B2': const NumberValue(5),
          'A3': const NumberValue(100),
          'B3': const NumberValue(7),
          'C1': ('=IFERROR(VLOOKUP(150,A1:B3,2),0)', const NumberValue(7)),
        }),
        'Formulas with another result in Excel: 1 (Main!C1 = 7)',
      );
    });

    test('no line when every result agrees', () {
      expect(
        reportOf({
          'A1': const NumberValue(0.1),
          'A2': DateValue.of(2024, 2, 29),
          'A3': DateValue.of(2024, 2, 29, 45001),
          'B1': ('=A1+0.2', const NumberValue(0.3)),
          'B2': ('=1/3', const NumberValue(0.333333333333333)),
          'B3': ('=A1+0.2-0.3', const NumberValue(0)),
          'B4': ('=A2', DateValue.of(2024, 2, 29)),
          'B5': ('=A2', const NumberValue(45351)),
          'B6': ('=A2+1', DateValue.of(2024, 3, 1)),
          'B7': ('=A3', const NumberValue(45351.5208449074)),
          'B8': ('="a"&"b"', const TextValue('ab')),
          'B9': ('=""', const TextValue('')),
          'B10': ('=1=1', const BooleanValue(true)),
          'B11': ('=1/0', const ErrorValue(FormulaError.divisionByZero)),
          'B12': ('=Z99', const NumberValue(0)),
          'B13': ('=10/3*1E+300', const NumberValue(3.33333333333333E+300)),
        }),
        '',
      );
    });

    test('each kind that differs, with Excel\'s value', () {
      expect(
        reportOf({
          'A1': ('=1/3', const NumberValue(0.33333333333334)),
          'A2': ('="a"', const TextValue('A')),
          'A3': ('=1=1', const NumberValue(1)),
          'A4': ('=1/0', const ErrorValue(FormulaError.notAvailable)),
          'A5': ('=DATE(2024,2,29)', DateValue.of(2024, 3, 1)),
        }),
        'Formulas with another result in Excel: 5 '
        '(Main!A1 = 0.33333333333334, Main!A2 = "A", Main!A3 = 1, Main!A4 = #N/A, Main!A5 = 2024-03-01)',
      );
      expect(
        reportOf({
          'A1': ('=1', '#SPILL!'),
          'A2': ('=1', TextValue('two\nlines ${'x' * 100}')),
          'A3': ('=1E-20', const NumberValue(2E-20)),
          'A4': ('="1"', const NumberValue(1)),
          'A5': ('=TRUE', const BooleanValue(false)),
          'A6': ('=1', const NumberValue(2)),
        }),
        'Formulas with another result in Excel: 6 '
        '(Main!A1 = #SPILL!, Main!A2 = "two lines ${'x' * 20}…", Main!A3 = 2e-20, Main!A4 = 1, Main!A5 = FALSE, …)',
      );
    });

    test('dates of the 1904 system against serial numbers', () {
      expect(reportOf({'A1': ('=DATE(2024,2,29)', const NumberValue(43889))}, dateOffset: 1462), '');
      expect(
        reportOf({'A1': ('=DATE(2024,2,29)', const NumberValue(43889))}),
        'Formulas with another result in Excel: 1 (Main!A1 = 43889)',
      );
    });

    test('nothing for what changes by itself, also through other cells and in a cycle', () {
      const other = NumberValue(12345);
      expect(
        reportOf({
          'A1': ('=TODAY()', other),
          'A2': ('=A1+1', other),
          'A3': ('=SUM(A1:A2)', other),
          'A4': ('=YEAR(NOW())', other),
          'B2': ('=B3+A1', other),
          'B3': ('=B2', other),
        }),
        '',
      );
      // The engine has no RAND, and reads no braces: only those two are told.
      expect(
        reportOf({
          'A1': ('=RAND()', other),
          'A2': ('={RANDBETWEEN(1,9)}', other),
          'B1': ('=A1*2', other),
          'B2': ('=SUM(A2:A2)', other),
        }),
        'Formulas Noted doesn\'t calculate: 2 (Main!A1, Main!A2)',
      );
      // One that reads any other formula Noted doesn't calculate is compared.
      expect(
        reportOf({'A1': ('=SIN(1)', other), 'B1': ('=A1*2', other), 'B2': ('="RAND()"', other)}),
        'Formulas Noted doesn\'t calculate: 1 (Main!A1)\n'
        'Formulas with another result in Excel: 2 (Main!B1 = 12345, Main!B2 = 12345)',
      );
    });

    test('nothing without a shown value, or for a cell that was replaced', () {
      final builder = SheetBuilder()
        ..startSheet('Main')
        ..addCell(0, 0, const FormulaContent('=1'))
        ..addCell(1, 0, const FormulaContent('=1'), cached: const BlankValue())
        ..addCell(2, 0, const FormulaContent('=1'), cached: const NumberValue(2))
        ..addCell(2, 0, const FormulaContent('=1'))
        ..addCell(3, 0, const FormulaContent('=1'), cached: const NumberValue(2))
        ..addCell(3, 0, const NumberValue(1));
      expect(built(builder).report.text, '');
    });

    test('formulas that take more work than the engine does aren\'t compared, and the report says so', () {
      final builder = SheetBuilder()..startSheet('Main');
      for (var row = 0; row <= const FormulaLimits().formulas; row++) {
        builder.addCell(row, 0, const FormulaContent('=1'), cached: const NumberValue(1));
      }
      expect(
        built(builder).report.text,
        'Formula results not compared with Excel\'s, too much to calculate: 50,001',
      );
    });

    test('the formulas stay as they are, without the shown value', () {
      final builder = SheetBuilder()
        ..startSheet('Main')
        ..addCell(0, 0, const FormulaContent('=1'), cached: const NumberValue(2));
      expect(encoded(built(builder).data), contains('"rows":[[{"f":"=1"}]]'));
    });
  });

  test('numbers and errors as a file spells them', () {
    final builder = SheetBuilder()..startSheet('My sheet');
    expect(SheetBuilder.importedNumber('1.5E3'), const NumberValue(1500));
    expect(SheetBuilder.importedNumber('1e999'), const TextValue('1e999'));
    expect(SheetBuilder.importedNumber('NaN'), const TextValue('NaN'));
    expect(builder.importedError('#REF!', 0, 0), const ErrorValue(FormulaError.reference));
    expect(builder.importedError('#SPILL!', 0, 1), const TextValue('#SPILL!'));
    expect(built(builder).report.text, "Error values Noted doesn't have, kept as text: 1 ('My sheet'!B1)");
  });

  test('sheet names no box can have are changed and reported', () {
    final builder = SheetBuilder();
    for (final name in ['Data', 'data', 'a/b', "'q'", '', 'x' * 40, 'x' * 40]) {
      expect(builder.startSheet(name), isTrue);
    }
    final done = built(builder);
    final names = done.data.sheets.map((sheet) => sheet.name);
    expect(names, ['Data', 'data 2', 'a_b', 'q', 'Sheet', 'x' * 31, '${'x' * 29} 2']);
    expect(done.report.entries.single.count, 6);
    expect(names.every(isSheetName), isTrue);
  });

  test('the report counts by kind and names the first places', () {
    final builder = SheetBuilder()
      ..lose(SheetLoss.macros)
      ..startSheet('Main')
      ..lose(SheetLoss.charts, count: 2);
    for (var row = 0; row < 7; row++) {
      builder.lose(SheetLoss.mergedCells, row: row, column: 0);
    }
    builder
      ..lose(SheetLoss.other, name: 'sparklineGroups')
      ..lose(SheetLoss.other, name: 'sparklineGroups');
    final report = built(builder).report;
    expect(report.text.split('\n'), [
      'Merged cells (the first value is kept): 7 (Main!A1, Main!A2, Main!A3, Main!A4, Main!A5, …)',
      'Charts: 2 (Main, …)',
      'Macros: 1',
      'sparklineGroups: 2 (Main, Main)',
    ]);
  });

  test('a file with endless unknown parts gives a short report', () {
    final builder = SheetBuilder()..startSheet('Main');
    for (var i = 0; i < 5000; i++) {
      builder.lose(SheetLoss.other, name: '$i ${'x' * 1000}');
    }
    final report = built(builder).report;
    expect(report.entries.length, lessThan(100));
    expect(report.entries.fold(0, (sum, entry) => sum + entry.count), 5000);
    expect(report.text.length, lessThan(20000));
  });

  group('stops at the first cell over a cap:', () {
    /// Adds cells until one is refused: how many went in, and why.
    (int, SheetRefusalReason?) fill(
      SheetLimits limits,
      bool Function(SheetBuilder builder, int i) add, {
      int most = 200,
    }) {
      final builder = SheetBuilder(limits: limits)..startSheet('Main');
      var added = 0;
      while (added < most && add(builder, added)) {
        added++;
      }
      // Nothing after it is taken.
      if (added < most) expect(builder.addCell(0, 0, const NumberValue(1)), isFalse);
      final build = builder.finish();
      if (build is SheetBuildRefused) expect(build.message, startsWith('has '));
      return (added, build is SheetBuildRefused ? build.reason : null);
    }

    test('filled cells', () {
      const limits = SheetLimits(cells: 10);
      bool add(SheetBuilder builder, int i) => builder.addCell(i, 0, const NumberValue(1));
      expect(fill(limits, add, most: 10), (10, null));
      expect(fill(limits, add), (10, SheetRefusalReason.tooManyCells));
      // A cell again, and a style alone, fill nothing.
      expect(fill(limits, (builder, i) => builder.addCell(0, 0, const NumberValue(1))), (200, null));
      final bold = SheetStyle.fromJson({'b': true});
      expect(fill(limits, (builder, i) => builder.addCell(i, 0, null, style: bold)), (200, null));
    });

    test('data', () {
      const limits = SheetLimits(encodedBytes: 1000);
      final (added, reason) = fill(limits, (builder, i) => builder.addCell(i, 0, TextValue('x' * 98)));
      expect(reason, SheetRefusalReason.tooLarge);
      expect(added, inInclusiveRange(8, 10));
      // The last bytes are counted at the end.
      expect(
        fill(limits, (builder, i) => builder.addCell(i, 0, TextValue('x' * 98)), most: 10).$2,
        SheetRefusalReason.tooLarge,
      );
      expect(fill(limits, (builder, i) => builder.addCell(i, 0, TextValue('x' * 98)), most: 8).$2, isNull);
    });

    test('the work of cells that are replaced, and of what a file showed', () {
      const limits = SheetLimits(encodedBytes: 1000);
      final text = TextValue('x' * 98);
      // The box never has more than one of them: the count is what was read.
      final (added, reason) = fill(limits, (builder, i) => builder.addCell(0, 0, text));
      expect(reason, SheetRefusalReason.tooLarge);
      expect(added, inInclusiveRange(9, 11));
      final (shown, why) = fill(
        limits,
        (builder, i) => builder.addCell(i % 5, 0, const FormulaContent('=SIN(1)'), cached: TextValue('x' * 1000)),
      );
      expect((shown, why), (16, SheetRefusalReason.tooLarge));
    });

    test('sheets, styles, text, formulas and places', () {
      expect(fill(const SheetLimits(sheets: 3), (builder, i) => builder.startSheet('s$i')), (
        2,
        SheetRefusalReason.tooManySheets,
      ));
      expect(
        fill(
          const SheetLimits(styles: 3),
          (builder, i) => builder.addCell(0, i, null, style: SheetStyle.fromJson({'later': i})),
        ),
        (3, SheetRefusalReason.tooManyStyles),
      );
      expect(fill(const SheetLimits(textLength: 5), (builder, i) => builder.addCell(0, i, TextValue('x' * i))), (
        6,
        SheetRefusalReason.textTooLong,
      ));
      expect(fill(const SheetLimits(), (builder, i) => builder.addCell(0, 0, FormulaContent('=${'1' * (8191 + i)}'))), (
        1,
        SheetRefusalReason.formulaTooLong,
      ));
      for (final (row, column) in [(maxRows, 0), (0, maxColumns), (-1, 0)]) {
        expect(fill(const SheetLimits(), (builder, i) => builder.addCell(row, column, const NumberValue(1))), (
          0,
          SheetRefusalReason.outsideSheet,
        ));
      }
    });
  });

  test('a box at the caps is built, stored and changed', () {
    final builder = SheetBuilder()..startSheet('Main');
    for (var row = 0; row < 60000; row++) {
      builder
        ..addCell(row, 0, NumberValue(row.toDouble()))
        ..addCell(row, 1, const TextValue('text'));
    }
    final data = built(builder).data;
    expect(data.filled, 120000);
    expect(builder.addCell(60000, 0, const NumberValue(1)), isFalse);
    expect((decodeSheetFile(encodeSheetFile(data)) as SheetFileOk).data, data);
    expect(
      refusalOf(SheetCommands(data).commitText(const CellAddress(0, 60000, 0), 'x')),
      SheetRefusalReason.tooManyCells,
    );
    expect(refusalOf(SheetCommands(data).commitText(const CellAddress(0, 0, 0), 'x')), isNull);
  });
}
