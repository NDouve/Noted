// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_box_sheet/src/model/xlsx_writer.dart' show excelColumnWidth;
import 'package:noted_box_sheet/src/model/zip_writer.dart';

import 'model_test_support.dart';
import 'xlsx_test_reader.dart';

List<FileSheet> sheetsOf(SheetExport export) => readXlsx(export.bytes!);

void main() {
  test('CRC-32 of the known check text', () {
    expect(crc32(ascii.encode('123456789')), 0xcbf43926);
    expect(crc32(const []), 0);
  });

  test('values, formulas, formats and names', () {
    final data = boxOf(
      [
        sheetJson(
          [
            [
              'a<b>&"c"',
              12.5,
              true,
              {'e': '#N/A'},
              {'d': '2024-02-29'},
              {'d': '1900-02-28'},
            ],
            [
              {'f': '=SUM(B1,1)', 's': 0},
              {'f': '="a"&"<"'},
              {'f': '=1=2'},
              {'f': '=1/0'},
              {'f': '=DATE(2024,3,1)'},
              {'d': '2024-02-29T12:00:00', 's': 1},
            ],
            1,
            [
              {'s': 0},
            ],
          ],
          more: {
            'header': true,
            'cols': {'2': 145, '0': 75},
          },
        ),
        sheetJson([
          [
            {'f': '=Main!B1'},
          ],
        ], name: 'A & B'),
      ],
      styles: [
        {
          'b': true,
          'a': 'right',
          'n': {'k': 'currency', 'c': 'k"r', 'p': 1, 'g': true},
        },
        {'a': 'later'},
      ],
    );
    final export = sheetToXlsx(data, calculated(data));
    expect(export.notice, isNull);
    final sheets = sheetsOf(export);
    expect(sheets.map((sheet) => sheet.name), ['Main', 'A & B']);
    final main = sheets.first;
    String cell(String place) {
      final (:type, :value, :formula, :code, :bold, :alignment, :quoted) = main.cells[place]!;
      return [
        type,
        value,
        if (formula != null) '=$formula',
        if (code.isNotEmpty) code,
        if (bold) 'bold',
        ?alignment,
        if (quoted) 'quoted',
      ].join(' ');
    }

    expect(
      {for (final place in main.cells.keys) place: cell(place)},
      {
        'A1': 'inlineStr a<b>&"c"',
        'B1': 'n 12.5',
        'C1': 'b 1',
        'D1': 'e #N/A',
        'E1': 'n 45351 yyyy-mm-dd',
        'F1': 'n 59 yyyy-mm-dd',
        'A2': r'n 13.5 =SUM(B1,1) \k\"\r#,##0.0 bold right',
        'B2': 'str a< ="a"&"<"',
        'C2': 'b 0 =1=2',
        'D2': 'e #DIV/0! =1/0',
        'E2': 'n 45352 =DATE(2024,3,1) yyyy-mm-dd',
        'F2': 'n 45351.5 yyyy-mm-dd hh:mm:ss',
        'A4': r'n null \k\"\r#,##0.0 bold right',
      },
    );
    expect(main.xml.children.map((child) => child.name), ['sheetViews', 'sheetFormatPr', 'cols', 'sheetData']);
    final pane = main.xml.child('sheetViews')!.child('sheetView')!.child('pane')!;
    expect(pane.attributes, containsPair('state', 'frozen'));
    expect(main.xml.child('cols')!.children.map((col) => '${col.attributes['min']} ${col.attributes['width']}'), [
      '1 10',
      '3 20',
    ]);
    expect(sheets[1].xml.child('sheetViews')!.child('sheetView')!.children, isEmpty);
    expect(sheets[1].xml.child('cols'), isNull);
    final workbook = readXml(readStoredZip(export.bytes!)['xl/workbook.xml']!);
    expect(workbook.child('calcPr')!.attributes, containsPair('fullCalcOnLoad', '1'));
  });

  test('characters XML can\'t hold, and text that looks like their escape', () {
    const text = 'a\u0000\u0001\u001f\ufffe\ud800b\r\n\t_x0041_ _x41_ 🙂 ]]>';
    final data = changed(SheetCommands(box([])).commitText(const CellAddress(0, 0, 0), text)).data;
    final export = sheetToXlsx(data, calculated(data));
    expect(sheetsOf(export).single.cells['A1']!.value, text);
    final xml = utf8.decode(readStoredZip(export.bytes!)['xl/worksheets/sheet1.xml']!);
    expect(xml, contains('a_x0000__x0001__x001F__xFFFE__xD800_b_x000D_&#10;&#9;_x005F_x0041_ _x41_ 🙂 ]]&gt;'));
  });

  test('random text comes back', () {
    final random = Random(3);
    const pieces = ['_', 'x', '0041', '_x0041_', '\u0001', '\r', '\n', '<', '&amp;', '"', '\ud83d', '\ude42', 'é', ' '];
    for (var i = 0; i < 300; i++) {
      final text = 'z${[for (var n = 0; n < 8; n++) pieces[random.nextInt(pieces.length)]].join()}';
      final data = changed(SheetCommands(box([])).commitText(const CellAddress(0, 0, 0), text)).data;
      expect(sheetsOf(sheetToXlsx(data, null)).single.cells['A1']!.value, text, reason: jsonEncode(text));
    }
  });

  test('newer functions get their prefix', () {
    final data = box([
      [
        {'f': '=IFS(TRUE,concat("IFS(",IFNA(1,2)))&SUM(1)&STDEV.S(1,2)'},
      ],
    ]);
    expect(
      sheetsOf(sheetToXlsx(data, null)).single.cells['A1']!.formula,
      '_xlfn.IFS(TRUE,_xlfn.concat("IFS(",_xlfn.IFNA(1,2)))&SUM(1)&_xlfn.STDEV.S(1,2)',
    );
  });

  test('prefixes come off an imported formula, but not in its texts', () {
    expect(formulaFromExcel('_xlfn.XLOOKUP(1,A:A,B:B)&"_xlfn."'), '=XLOOKUP(1,A:A,B:B)&"_xlfn."');
    expect(formulaFromExcel('_xlfn._xlws.FILTER(A1:A2,1)'), '=FILTER(A1:A2,1)');
    expect(formulaFromExcel("'_xlfn.a'!A1"), "='_xlfn.a'!A1");
    // Unquoted, the same letters are part of a sheet's name.
    expect(formulaFromExcel('Plan_xlfn.Data!A1+_xlfn.Data!B2'), '=Plan_xlfn.Data!A1+_xlfn.Data!B2');
    expect(formulaFromExcel('=A1'), '=A1');
  });

  test('a formula Noted doesn\'t support, or Excel can\'t read, goes out as text', () {
    const formulas = [
      '=SUM(', '=SIN(1)', '=TaxRate*2', '=[1]Sheet1!A1', "='[Book.xlsx]Sheet1'!A1", "='C:\\[Book.xlsx]Sheet1'!A1",
      "=cmd|'/c calc'!A1", '=WEBSERVICE("http://x")', '=HYPERLINK("http://x")', '={1,2}', '=Missing!A1',
      // Readable here, but not in Excel.
      '=ABS()', '=A0', '=A1048577', '=IFERROR(#CYCLE!,1)', '=#ERROR!', '="\u0001"', //
    ];
    final data = box([
      for (final formula in formulas)
        [
          {'f': formula, 'c': 1},
        ],
      [
        {'f': '=A${formulas.length + 1}'},
      ],
      [
        {'f': '=A${formulas.length + 1}+1'},
      ],
      [
        {'f': '=#REF!+1'},
      ],
    ]);
    for (final results in [calculated(data), null]) {
      final export = sheetToXlsx(data, results);
      final cells = sheetsOf(export).single.cells;
      for (final (i, formula) in formulas.indexed) {
        final cell = cells['A${i + 1}']!;
        expect((cell.type, cell.value, cell.formula, cell.quoted), ('inlineStr', formula, null, true));
      }
      expect(cells['A${formulas.length + 3}']!.formula, '#REF!+1');
      // A cycle, and what reads it, are known from the results.
      final cycles = results == null ? 0 : 2;
      expect(cells['A${formulas.length + 1}']!.formula, results == null ? 'A${formulas.length + 1}' : isNull);
      expect(export.notice, startsWith('${formulas.length + cycles} formulas are text in the file'));
      expect(export.notice, results == null ? contains('no values yet') : isNot(contains('no values')));
    }
  });

  test('a formula over Excel\'s limits goes out as text', () {
    String text(int length) => '"${'x' * length}"';
    // IFNA gets six characters more in the file.
    String prefixed(int length) => '=IFNA(1,2)+${'1' * (length - 11)}';
    const most = FormulaLimits.formulaLength;
    final formulas = {
      '=${text(255)}&""': true,
      '=${text(256)}&""': false,
      '=LEN(-(1+LEN(${text(256)})%))': false,
      // A doubled quote is one character.
      '="${'x' * 254}"""&""': true,
      prefixed(most - 6): true,
      prefixed(most - 5): false,
    };
    final export = sheetToXlsx(
      box([
        for (final formula in formulas.keys)
          [
            {'f': formula},
          ],
      ]),
      null,
    );
    final cells = sheetsOf(export).single.cells;
    for (final (i, MapEntry(key: formula, value: kept)) in formulas.entries.indexed) {
      final cell = cells['A${i + 1}']!;
      expect(cell.formula != null, kept, reason: 'formula $i');
      if (!kept) expect((cell.type, cell.value), ('inlineStr', formula));
    }
    expect(export.notice, startsWith('3 formulas are text in the file'));
  });

  test('over the work limit formulas have no values', () {
    final cell = sheetsOf(
      sheetToXlsx(
        box([
          [
            {'f': '=1+1'},
          ],
        ]),
        null,
      ),
    ).single.cells['A1']!;
    expect((cell.formula, cell.value), ('1+1', null));
  });

  test('what else is left out is said', () {
    final data = changed(
      SheetCommands(
        box([
          [
            {'e': '#CYCLE!'},
            {'later': 1},
            '=x',
          ],
        ]),
      ).commitText(const CellAddress(0, 1, 0), 'x' * 32768, forced: true),
    ).data;
    final export = sheetToXlsx(data, calculated(data));
    final cells = sheetsOf(export).single.cells;
    expect((cells['A1']!.type, cells['A1']!.value), ('inlineStr', '#CYCLE!'));
    expect(cells['B1'], isNull);
    expect((cells['C1']!.type, cells['C1']!.quoted), ('inlineStr', true));
    expect(cells['A2']!.value, hasLength(32767));
    expect(
      export.notice,
      '1 error value is text in the file. 1 cell from a newer version of Noted left blank. '
      '1 text cut to the 32,767 characters Excel holds.',
    );
  });

  test('a raw Excel format goes back, and dates always have a date format', () {
    final data = box(
      [
        [
          {'v': 0.5, 's': 0},
          {'d': '2024-02-29', 's': 0},
          {'d': '2024-02-29', 's': 1},
          {'v': 60, 's': 2},
        ],
      ],
      styles: [
        {
          'n': {'x': '# ?/?'},
        },
        {
          'n': {'x': 'd-mmm'},
        },
        {
          'n': {'k': 'date'},
        },
      ],
    );
    final cells = sheetsOf(sheetToXlsx(data, null)).single.cells;
    expect(cells.values.map((cell) => '${cell.value} ${cell.code}'), [
      '0.5 # ?/?',
      '45351 yyyy-mm-dd',
      '45351 d-mmm',
      '60 yyyy-mm-dd',
    ]);
  });

  test('date formats are told from number formats', () {
    for (final code in ['yyyy-mm-dd', 'd-mmm-yy', 'h:mm', '[h]:mm', '[Red]mm/dd', '[mm]:ss']) {
      expect(isExcelDateFormat(code), isTrue, reason: code);
    }
    for (final code in ['General', '0.00', '# ?/?', '[Red]0', '0" days"', r'0\d', '@', '_d0', '0.00E+00']) {
      expect(isExcelDateFormat(code), code == 'General' ? anything : isFalse, reason: code);
    }
  });

  test('the name Excel keeps for itself is changed, in the formulas too', () {
    final data = boxOf([
      sheetJson([
        [1],
      ], name: 'History'),
      sheetJson([
        [
          {'f': '=History!A1'},
        ],
      ], name: 'B'),
    ]);
    final export = sheetToXlsx(data, calculated(data));
    final sheets = sheetsOf(export);
    expect(sheets[0].name, 'History_');
    expect(sheets[1].cells['A1']!.formula, 'History_!A1');
    expect(sheets[1].cells['A1']!.value, '1');
    expect(export.notice, contains('"History_"'));
  });

  test('that name goes even when a formula gets too long by it, which is then text', () {
    var formula = '=1';
    while (formula.length + 11 <= FormulaLimits.formulaLength) {
      formula += '+HISTORY!A1';
    }
    final data = boxOf([
      sheetJson([[1]], name: 'HISTORY'),
      sheetJson([[{'f': formula}, {'f': '=HISTORY!A1'}]], name: 'History_'),
    ]);
    final export = sheetToXlsx(data, calculated(data));
    final sheets = sheetsOf(export);
    expect(sheets.map((sheet) => sheet.name), ['History_ 2', 'History_']);
    expect(sheets[1].cells['A1']!.type, 'inlineStr');
    expect(sheets[1].cells['A1']!.value, startsWith("=1+'History_ 2'!A1+"));
    expect((sheets[1].cells['B1']!.formula, sheets[1].cells['B1']!.value), ("'History_ 2'!A1", '1'));
    expect(export.notice, startsWith('1 formula is text in the file'));
    expect(export.notice, contains('The sheet "HISTORY" is named "History_ 2"'));
  });

  test('column widths go to Excel\'s unit and back', () {
    for (final units in [5.0, 64.0, 140.0, 80.5]) {
      expect(columnUnits(excelColumnWidth(units)), closeTo(units, 1e-9));
    }
    expect(excelColumnWidth(0), 0);
    expect(excelColumnWidth(100000), 255);
  });

  test('the same box gives the same bytes', () {
    final data = RandomCells(Random(1)).data();
    expect(sheetToXlsx(data, null).bytes, sheetToXlsx(data, null).bytes);
  });

  test('random boxes give files that read back', () {
    // A folder for the check with another reader, run by hand.
    final folder = Platform.environment['SHEET_XLSX_OUT'];
    for (var seed = 0; seed < 60; seed++) {
      final data = RandomCells(Random(seed)).data();
      final export = sheetToXlsx(data, calculated(data));
      if (folder != null && seed < 10) File('$folder/random$seed.xlsx').writeAsBytesSync(export.bytes!);
      final sheets = sheetsOf(export);
      for (final (i, sheet) in data.sheets.indexed) {
        sheet.visitStored((row, column, cell) {
          final written = sheets[i].cells['${columnLetters(column)}${row + 1}'];
          if (cell.content case TextValue(:final value)) expect(written!.value, value, reason: 'seed $seed');
          if (cell.content case NumberValue(:final value)) expect(double.parse(written!.value!), value);
        });
      }
    }
  });
}
