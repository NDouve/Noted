// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An `.xlsx` as a sheet box: the fixtures, what each kind of cell becomes, the
// report, the caps, hostile files, and the way back from Noted's own export.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/import/excel_number_format.dart';
import 'package:noted/src/import/import_limits.dart';
import 'package:noted/src/import/sheet_box_import.dart';
import 'package:noted/src/import/xlsx_to_sheet.dart';
import 'package:noted_box_sheet/sheet_model.dart';

import 'support/sheet_import.dart';
import 'support/xlsx_builder.dart';
import 'support/zip_builder.dart';

SheetData _read(Uint8List bytes) => sheetDataOf(importSheet('book.xlsx', bytes));

ConvertedSheetBox _import(Uint8List bytes, {SheetLimits caps = const SheetLimits()}) =>
    importSheet('book.xlsx', bytes, caps: caps);

/// The cells of one sheet's `sheetData`.
SheetData _cells(String data, {List<String> strings = const [], String styles = '', bool date1904 = false}) =>
    _read(buildWorkbook([sheetXml(data)], strings: strings, styles: styles, date1904: date1904));

String _cached(SheetData data, String place) => sheetCell(data, place)!.cachedText ?? '-';

void main() {
  group('fixtures', () {
    void common(SheetData data) {
      expect(data.sheets.map((sheet) => sheet.name), ['Main', 'Sheet2', 'Empty']);
      expect(sheetContent(data, 'A1'), const TextValue('Energy sample'));
      expect(sheetContent(data, 'B4'), const NumberValue(4));
      expect(sheetShown(data, 'C3'), '0.25');
      expect(sheetShown(data, 'E4'), '1');
      expect(sheetShown(data, 'E5'), '8');
      expect(sheetContent(data, 'D3'), DateValue.of(2024, 2, 29));
      expect(sheetShown(data, 'G3'), '12.5%');
      expect(sheetShown(data, 'F3'), '#NAME?');
      expect(_cached(data, 'F3'), '0');
      expect(_cached(data, 'F4'), '3.141592653589793');
      expect(data.sheets[2].filled, 0);
      expect(data.sheets[0].widths, {0: 145, 3: 110});
      expect(data.sheets[0].header, isFalse);
    }

    test('multi-sheet-1900.xlsx', () {
      final made = importSheet('m.xlsx', sheetFixture('multi-sheet-1900.xlsx'));
      final data = sheetDataOf(made);
      common(data);
      expect(sheetShown(data, 'E3'), '6');
      expect(sheetCell(data, 'E3')!.cached, isNull);
      expect(sheetContent(data, 'D4'), DateValue.of(1900, 3, 1));
      expect(made.report, [
        'Merged cells (the first value is kept): 1 (Main!A1)',
        'Formulas Noted doesn\'t calculate: 2 (Main!F3, Main!F4)',
      ]);
      expect(made.file!.name, 'm.noted-sheet.json');
    });

    test('phantom-date-1900.xlsx: the day that never was is #NUM!, its number kept', () {
      final made = importSheet('p.xlsx', sheetFixture('phantom-date-1900.xlsx'));
      final data = sheetDataOf(made);
      common(data);
      expect(sheetContent(data, 'D4'), const NumberValue(60));
      expect(sheetCell(data, 'D4')!.style!.format!.kind, SheetFormatKind.date);
      expect(sheetShown(data, 'D4'), '#NUM!');
      expect(made.report, contains('Dates Noted doesn\'t have, kept as numbers: 1 (Main!D4)'));
    });

    test('broken-formula.xlsx: the source stays, and what Excel showed isn\'t the result', () {
      final made = importSheet('b.xlsx', sheetFixture('broken-formula.xlsx'));
      final data = sheetDataOf(made);
      common(data);
      expect(sheetContent(data, 'E3'), const FormulaContent('=SUM(B3:'));
      expect(sheetShown(data, 'E3'), '#ERROR!');
      expect(_cached(data, 'E3'), '6');
      expect(made.report, contains('Formulas Noted doesn\'t calculate: 3 (Main!E3, Main!F3, Main!F4)'));
    });

    test('dates-1904.xlsx', () {
      final made = importSheet('d.xlsx', sheetFixture('dates-1904.xlsx'));
      final data = sheetDataOf(made);
      expect(
        [
          for (final at in ['A2', 'A3', 'A4']) sheetShown(data, at),
        ],
        ['1904-01-01', '1904-01-02', '2024-02-29'],
      );
      expect(
        [
          for (final at in ['B2', 'B3', 'B4']) sheetContent(data, at),
        ],
        const [
          NumberValue(0), NumberValue(1), NumberValue(43889), //
        ],
      );
      expect(made.report, isEmpty);
    });
  });

  group('cells', () {
    test('texts, booleans, errors and numbers', () {
      final data = _cells(
        '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c>'
        '<c r="C1" t="inlineStr"><is><t>in</t></is></c><c r="D1" t="str"><v>a_x000D_b</v></c></row>'
        '<row r="2"><c r="A2" t="b"><v>1</v></c><c r="B2" t="b"><v>0</v></c><c r="C2" t="e"><v>#N/A</v></c>'
        '<c r="D2"><v>1.5E3</v></c><c r="E2" t="n"><v></v></c><c r="F2" t="d"><v>2024-02-29T00:01:00Z</v></c></row>'
        '<row><c><v>1</v></c><c><v>2</v></c></row>',
        strings: ['<t>one</t>', '<r><rPr><b/></rPr><t>t</t></r><r><t>wo</t></r><rPh sb="0" eb="1"><t>x</t></rPh>'],
      );
      expect(
        [
          for (final at in ['A1', 'B1', 'C1', 'D1']) sheetContent(data, at),
        ],
        const [TextValue('one'), TextValue('two'), TextValue('in'), TextValue('a\rb')],
      );
      expect(
        [
          for (final at in ['A2', 'B2', 'C2', 'D2', 'E2', 'F2']) sheetContent(data, at),
        ],
        [
          const BooleanValue(true), const BooleanValue(false), const ErrorValue(FormulaError.notAvailable), //
          const NumberValue(1500), null, DateValue.of(2024, 2, 29, 60),
        ],
      );
      // Without references, the next row and the next columns.
      expect((sheetContent(data, 'A3'), sheetContent(data, 'B3')), (const NumberValue(1), const NumberValue(2)));
    });

    test('a shared formula moves with its cell, its fixed parts don\'t', () {
      final data = _cells(
        '<row r="1"><c r="A1"><v>1</v></c><c r="B1"><v>2</v></c></row>'
        '<row r="2"><c r="C2"><f t="shared" ref="C2:D3" si="7">A1+\$A\$1+Main!A\$1</f><v>3</v></c>'
        '<c r="D2"><f t="shared" si="7"/><v>4</v></c></row>'
        '<row r="3"><c r="C3"><f t="shared" si="7"/><v>1</v></c><c r="D3"><f t="shared" si="8"/><v>9</v></c></row>',
      );
      expect(sheetContent(data, 'C2'), const FormulaContent(r'=A1+$A$1+Main!A$1'));
      expect(sheetContent(data, 'D2'), const FormulaContent(r'=B1+$A$1+Main!B$1'));
      expect(sheetContent(data, 'C3'), const FormulaContent(r'=A2+$A$1+Main!A$1'));
      expect(sheetContent(data, 'D3'), const NumberValue(9), reason: 'a formula the file doesn\'t have');
    });

    test('an array formula keeps its source in braces and what Excel showed, also after an edit', () {
      final made = _import(
        buildWorkbook([
          sheetXml(
            '<row r="1"><c r="A1"><v>1</v></c><c r="B1"><v>10</v></c>'
            '<c r="C1"><f t="array" ref="C1">SUM(A1:A2*B1:B2)</f><v>50</v></c><c r="D1"><f>SUM(A1:A2)</f><v>3</v></c></row>'
            '<row r="2"><c r="A2"><v>2</v></c><c r="B2"><v>20</v></c></row>',
          ),
        ]),
      );
      final data = sheetDataOf(made);
      expect(made.report, contains('Array formulas, kept in braces in their first cell: 1 (Main!C1)'));
      expect(made.report, contains(startsWith('Formulas Noted doesn\'t calculate: 1 (Main!C1)')));
      final edited = SheetCommands(data).commitText(const CellAddress(0, 0, 0), '5') as SheetChanged;
      for (final (box, sum) in [(data, '3'), (edited.data, '7')]) {
        // Reading the results calculates every formula.
        expect(sheetShown(box, 'D1'), sum);
        expect(sheetContent(box, 'C1'), const FormulaContent('={SUM(A1:A2*B1:B2)}'));
        expect(_cached(box, 'C1'), '50');
      }
    });

    test('an array formula the braces take over the limit is kept as its value, and the rest is imported', () {
      // With its =, a formula of 8,190 characters is the longest that fits.
      for (final (length, fits) in [(8189, true), (8190, false), (8191, false), (8192, false)]) {
        final formula = 'A1+${'1' * (length - 3)}';
        final made = _import(
          buildWorkbook([
            sheetXml(
              '<row r="1"><c r="A1"><v>1</v></c><c r="B1"><f t="array" ref="B1">$formula</f><v>50</v></c>'
              '<c r="C1"><f>A1+1</f><v>2</v></c></row>',
            ),
          ]),
        );
        expect(made.error, isNull, reason: '$length');
        final data = sheetDataOf(made);
        expect(sheetContent(data, 'B1'), fits ? FormulaContent('={$formula}') : const NumberValue(50));
        expect(sheetShown(data, 'C1'), '2');
        const line = 'Array formulas too long for a cell, kept as values: 1 (Main!B1)';
        expect(made.report, fits ? isNot(contains(line)) : [line]);
      }
    });

    test('a shared formula Noted can\'t read stays in its first cell only', () {
      for (final source in ['SUM(Table1[Qty])+A1', 'A1 B1', 'SUM((A1,B1))', 'A1*{1,2}']) {
        final made = _import(
          buildWorkbook([
            sheetXml(
              '<row r="1"><c r="C1"><f t="shared" ref="C1:C2" si="0">$source</f><v>7</v></c></row>'
              '<row r="2"><c r="C2"><f t="shared" si="0"/><v>8</v></c></row>',
            ),
          ]),
        );
        final data = sheetDataOf(made);
        expect(sheetContent(data, 'C1'), FormulaContent('=$source'), reason: source);
        expect(_cached(data, 'C1'), '7', reason: source);
        expect(sheetContent(data, 'C2'), const NumberValue(8), reason: source);
        expect(made.report, contains('Copied formulas Noted can\'t read, kept as values: 1 (Main!C2)'), reason: source);
      }
    });

    test('inline text is read whatever type the cell says', () {
      final made = _import(
        buildWorkbook([
          sheetXml(
            '<row r="1"><c r="A1"><is><t>no type</t></is></c><c r="B1" t="str"><is><t>other type</t></is></c>'
            '<c r="C1" t="inlineStr"><v>no inline text</v></c><c r="D1"><f>SIN(1)</f><is><t>shown</t></is></c>'
            '<c r="E1"><v>5</v><is><t>both</t></is></c></row>',
          ),
        ]),
      );
      final data = sheetDataOf(made);
      expect(sheetContent(data, 'A1'), const TextValue('no type'));
      expect(sheetContent(data, 'B1'), const TextValue('other type'));
      expect(sheetContent(data, 'C1'), const TextValue('no inline text'));
      expect(_cached(data, 'D1'), 'shown');
      expect(sheetContent(data, 'E1'), const NumberValue(5));
      expect(made.report, contains('Second values of a cell: 1 (Main!E1)'));
    });

    test('newer functions lose their prefix', () {
      final data = _cells(
        '<row r="1"><c r="A1" t="str"><f>_xlfn.TEXTJOIN(",",TRUE,"_xlfn.a",1)</f><v>_xlfn.a,1</v></c></row>',
      );
      expect(sheetContent(data, 'A1'), const FormulaContent('=TEXTJOIN(",",TRUE,"_xlfn.a",1)'));
      expect(sheetShown(data, 'A1'), '_xlfn.a,1');
    });

    test('what Excel showed is kept for a formula Noted doesn\'t have, as its kind', () {
      final data = _cells(
        '<row r="1"><c r="A1"><f>SIN(1)</f><v>0.84</v></c><c r="B1" s="1"><f>SIN(2)</f><v>45351</v></c>'
        '<c r="C1" t="e"><f>SIN(3)</f><v>#SPILL!</v></c><c r="D1" t="str"><f>SIN(4)</f><v>x</v></c>'
        '<c r="E1"><f>[1]Book!A1</f><v>5</v></c><c r="F1"><f>MyName*2</f></c></row>',
        styles: stylesOf(['yyyy-mm-dd']),
      );
      expect(
        [
          for (final at in ['A1', 'B1', 'C1', 'D1', 'E1', 'F1']) _cached(data, at),
        ],
        [
          '0.84', '2024-02-29', '#SPILL!', 'x', '5', '-', //
        ],
      );
    });

    test('dates in both systems, times and numbers past the calendar', () {
      const row =
          '<row r="1"><c r="A1" s="1"><v>1</v></c><c r="B1" s="1"><v>59</v></c><c r="C1" s="1"><v>61</v></c>'
          '<c r="D1" s="2"><v>45351.5</v></c><c r="E1" s="3"><v>0.25</v></c><c r="F1" s="1"><v>-1</v></c></row>';
      final styles = stylesOf(['yyyy-mm-dd', 'yyyy-mm-dd hh:mm:ss', 'h:mm']);
      final data = _cells(row, styles: styles);
      expect(
        [
          for (final at in ['A1', 'B1', 'C1', 'D1', 'E1', 'F1']) sheetShown(data, at),
        ],
        [
          '1900-01-01', '1900-02-28', '1900-03-01', '2024-02-29 12:00:00', '0.25', '#NUM!', //
        ],
      );
      final other = _cells(row, styles: styles, date1904: true);
      expect(
        [
          for (final at in ['A1', 'B1', 'E1']) sheetShown(other, at),
        ],
        ['1904-01-02', '1904-02-29', '0.25'],
      );
    });

    test('a fraction of a second is lost, and reported, in a date spelled out as in a number', () {
      final made = _import(
        buildWorkbook([
          sheetXml(
            '<row r="1"><c r="A1" t="d"><v>2024-02-29T12:00:00.900Z</v></c><c r="B1" t="d"><v>2024-02-29T12:00:00.5</v></c>'
            '<c r="C1" t="d"><v>2024-02-29T12:00:00.000Z</v></c><c r="D1" t="d"><v>2024-02-29T12:00:00.002Z</v></c>'
            '<c r="E1" t="d"><v>2024-02-29</v></c><c r="F1" t="d"><f>A1</f><v>2024-02-29T12:00:00.900Z</v></c></row>',
          ),
        ]),
      );
      final data = sheetDataOf(made);
      for (final at in ['A1', 'B1', 'C1', 'D1']) {
        expect(sheetContent(data, at), DateValue.of(2024, 2, 29, 12 * 3600));
      }
      expect(made.report, ['Fractions of a second: 2 (Main!A1, Main!B1)']);
    });

    test('bold, alignment, widths and the header row', () {
      final data = _read(
        buildWorkbook(
          [
            sheetXml(
              '<row r="1"><c r="A1" s="1" t="str"><v>h</v></c><c r="B1" s="2"/></row>',
              before:
                  '<sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" state="frozen"/>'
                  '</sheetView></sheetViews><cols><col min="1" max="2" width="10" customWidth="1"/>'
                  '<col min="3" max="16384" width="20"/></cols>',
            ),
          ],
          styles:
              '<fonts><font><sz val="11"/></font><font><b/><sz val="11"/></font><font><b val="0"/><sz val="11"/></font>'
              '</fonts><cellXfs><xf/><xf fontId="1"><alignment horizontal="right"/></xf>'
              '<xf fontId="2" numFmtId="10"><alignment horizontal="center"/></xf></cellXfs>',
        ),
      );
      final sheet = data.sheets.single;
      expect(sheet.header, isTrue);
      expect(sheet.widths, {0: 75, 1: 75}, reason: 'a run to the edge isn\'t stored');
      expect(sheet.cellAt(0, 0)!.style!.json, {'b': true, 'a': 'right'});
      expect(sheet.cellAt(0, 1)!.style!.json, {
        'a': 'center',
        'n': {'k': 'percent', 'p': 2},
      });
    });
  });

  group('number formats', () {
    Map<String, Object?>? stored(String code) =>
        styleWithFormat(null, readExcelFormat(code).format)?.json['n'] as Map<String, Object?>?;

    test('Noted\'s own', () {
      expect(stored('General'), isNull);
      expect(stored('0'), {'k': 'number', 'p': 0});
      expect(stored('0.00_)'), {'k': 'number', 'p': 2});
      expect(stored('#,##0.0;-#,##0.0'), {'k': 'number', 'p': 1, 'g': true});
      expect(stored('#,##0.###'), {'k': 'number', 'g': true});
      expect(stored('0.0%'), {'k': 'percent', 'p': 1});
      expect(stored(r'"$"#,##0.00'), {'k': 'currency', 'p': 2, 'g': true, 'c': r'$'});
      expect(stored('[\$€-407]0'), {'k': 'currency', 'p': 0, 'c': '€'});
      expect(stored(r'\k\r\ 0.00;\-\k\r\ 0.00'), {'k': 'currency', 'p': 2, 'c': 'kr '});
      expect(stored('yyyy-mm-dd'), {'k': 'date'});
      for (final code in ['m/d/yyyy', '[\$-409]d-mmm-yy;@', 'dd.mm.yyyy', 'yyyy"年"m"月"d"日"']) {
        final format = readExcelFormat(code);
        expect(stored(code), {'k': 'date'}, reason: code);
        expect((format.isShown, format.sameLayout), (true, false), reason: code);
      }
      for (final code in ['yyyy-mm-dd hh:mm:ss', 'm/d/yy h:mm AM/PM', r'yyyy\-mm\-dd\ hh:mm']) {
        expect(stored(code), {'k': 'datetime'}, reason: code);
      }
    });

    test('anything else is kept as it is', () {
      const dates = ['mmm-yy', 'dddd, mmmm d, yyyy', 'd-mmm'];
      const others = [
        'h:mm', '[h]:mm:ss', 'mm:ss.0', '0.00E+00', '# ?/?', '00000', '0;[Red]-0', r'#,##0_);\(#,##0\)', '0.00 "kg"', //
        '0;;', '"longer"0', '#', '0.00000000000', '0.0.0', '??0',
      ];
      for (final code in [...dates, ...others]) {
        final format = readExcelFormat(code);
        expect(stored(code), {'x': code}, reason: code);
        expect(format.isShown, isFalse, reason: code);
        expect(format.isDate, dates.contains(code), reason: code);
      }
      expect(stored('@'), {'x': '@'});
      expect(readExcelFormat('@').isShown, isTrue, reason: 'nothing of it is lost');
      expect(readExcelFormat('0' * 300).isShown, isFalse);
      expect(excelNumberFormat(14, null).format!.kind, SheetFormatKind.date);
      expect(excelNumberFormat(170, null).isShown, isFalse);
    });

  });

  group('report', () {
    test('a file with each kind has a line for each', () {
      const drawing =
          '<xdr:wsDr $xlsxNamespaces>'
          '<xdr:twoCellAnchor><xdr:from><xdr:col>1</xdr:col><xdr:row>4</xdr:row></xdr:from><xdr:graphicFrame><a:graphic>'
          '<a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/chart"/></a:graphic></xdr:graphicFrame>'
          '</xdr:twoCellAnchor>'
          '<xdr:oneCellAnchor><xdr:from><xdr:col>2</xdr:col><xdr:row>5</xdr:row></xdr:from><xdr:pic/></xdr:oneCellAnchor>'
          '<xdr:oneCellAnchor><xdr:from><xdr:col>3</xdr:col><xdr:row>6</xdr:row></xdr:from>'
          '<mc:AlternateContent><mc:Choice Requires="x"><xdr:sp/></mc:Choice><mc:Fallback><xdr:pic/></mc:Fallback>'
          '</mc:AlternateContent></xdr:oneCellAnchor></xdr:wsDr>';
      final made = _import(
        buildWorkbook(
          [
            sheetXml(
              '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" s="1"><v>1</v></c><c r="C1" s="2"><v>2</v></c>'
              '<c r="D1" s="3"><v>45351</v></c><c r="E1" t="e"><v>#SPILL!</v></c><c r="F1"><f>SIN(1)</f><v>0.8</v></c></row>'
              '<row r="2" hidden="1" ht="40" customHeight="1" outlineLevel="1"><c r="A2"><f t="array" ref="A2:A3">B1:B2</f>'
              '<v>1</v></c><c r="B2"><f t="dataTable" ref="B2:B3"/><v>4</v></c><c r="C2" s="99"><v>1</v></c>'
              '<c r="D2" t="s"><v>55</v></c><c r="E2" vm="1" t="e"><v>#VALUE!</v></c><c r="F2"><v>1e999</v></c></row>'
              '<row r="3" s="1" customFormat="1"><c r="A3"><v>1</v></c><c r="A3"><v>2</v></c>'
              '<c r="B3" s="4"><v>45351.0000001</v></c><c r="C3" t="d"><v>soon</v></c><c r="D3"><v>1</v><odd/></c></row>',
              before:
                  '<sheetPr><tabColor rgb="FF0000"/></sheetPr><sheetViews><sheetView showGridLines="0">'
                  '<pane xSplit="2" ySplit="3" state="frozen"/></sheetView></sheetViews>'
                  '<sheetFormatPr defaultColWidth="12"/><cols><col min="4" max="5" hidden="1"/>'
                  '<col min="6" max="900" width="9" customWidth="1"/></cols>',
              after:
                  '<sheetProtection sheet="1"/><autoFilter ref="A1:B2"/><mergeCells><mergeCell ref="A5:B6"/>'
                  '<mergeCell ref="C5:C6"/></mergeCells><conditionalFormatting sqref="B1:B9 D1"/>'
                  '<dataValidations><dataValidation sqref="C1"/></dataValidations><hyperlinks><hyperlink ref="A1" r:id="h"/>'
                  '</hyperlinks><pageMargins/><pageSetup/><rowBreaks/><headerFooter/><drawing r:id="rId1"/><brandNew/>'
                  '<oleObjects><mc:AlternateContent><mc:Choice><oleObject/></mc:Choice><mc:Fallback><oleObject/>'
                  '</mc:Fallback></mc:AlternateContent></oleObjects><controls><control/></controls><scenarios/>'
                  '<customSheetViews/><extLst><ext><sparklineGroups><sparklineGroup/></sparklineGroups></ext></extLst>',
            ),
            sheetXml('<row r="1"><c r="A1"><v>1</v></c></row>', name: 'Second', entry: 'state="hidden"'),
            sheetXml('<row/>', name: 'a/b'),
          ],
          strings: ['<r><t>ri</t></r><r><t>ch</t></r><rPh><t>x</t></rPh>'],
          styles:
              '<numFmts><numFmt numFmtId="200" formatCode="m/d/yyyy"/><numFmt numFmtId="201" formatCode="yyyy-mm-dd"/>'
              '</numFmts><fonts><font/><font><i/></font></fonts><fills><fill/></fills><borders><border/></borders>'
              '<cellXfs><xf/><xf fontId="1"/><xf numFmtId="12"/><xf numFmtId="200"/><xf numFmtId="201"/></cellXfs>',
          workbook:
              '<definedNames><definedName name="Rate">1</definedName><definedName name="_xlnm.Print_Area">A1</definedName>'
              '</definedNames><calcPr iterate="1"/><workbookProtection/><somethingNew/>',
          parts: {
            'xl/worksheets/_rels/sheet1.xml.rels': relationsXml([
              ('rId1', 'drawing', '../drawings/drawing1.xml'),
              ('rId2', 'comments', '../comments1.xml'),
              ('rId3', 'pivotTable', '../pivotTables/pivotTable1.xml'),
              ('rId4', 'table', '../tables/table1.xml'),
              ('rId5', 'slicer', '../slicers/slicer1.xml'),
            ]),
            'xl/drawings/drawing1.xml': drawing,
            'xl/drawings/_rels/drawing1.xml.rels': relationsXml([
              ('rId1', 'chart', '../charts/chart1.xml'),
              ('rId2', 'image', '../media/image1.png'),
            ]),
            'xl/charts/chart1.xml': '<c/>',
            'xl/media/image1.png': 'png',
            'xl/comments1.xml':
                '<comments><commentList><comment ref="B2"/><comment ref="C3"/></commentList></comments>',
            'xl/pivotTables/pivotTable1.xml': '<p/>',
            'xl/pivotCache/pivotCacheDefinition1.xml': '<p/>',
            'xl/tables/table1.xml': '<t/>',
            'xl/slicers/slicer1.xml': '<s/>',
            'xl/vbaProject.bin': 'vba',
            'xl/externalLinks/externalLink1.xml': '<e/>',
            'xl/connections.xml': '<c/>',
            'xl/model/item.data': 'model',
            'xl/theme/theme1.xml': '<t/>',
            'docProps/core.xml': '<c/>',
            'customXml/item1.xml': '<c/>',
          },
        ),
      );
      expect(sheetDataOf(made).filled, greaterThan(10));
      expect(
        made.report..sort(),
        [
          'Merged cells (the first value is kept): 2 (Main!A5, Main!C5)',
          'Charts: 1 (Main!B5)',
          'Images: 1 (Main!C6)',
          'Comments: 2 (Main!B2, Main!C3)',
          'Links: 1 (Main!A1)',
          'Conditional formats: 1 (Main!B1)',
          'Data validation: 1 (Main!C1)',
          'Pivot tables: 1 (Main)',
          'Macros: 1',
          'Hidden sheets, shown now: 1 (Second)',
          'Hidden rows, shown now: 1 (Main!A2)',
          'Hidden columns, shown now: 2 (Main!D1, …)',
          'Other cell styles: 1 (Main!B1)',
          'Text with several styles: 1 (Main!A1)',
          'Defined names: 1',
          'Formulas Noted doesn\'t calculate: 2 (Main!F1, Main!A2)',
          'Number formats Noted doesn\'t show: 1 (Main!C1)',
          'Error values Noted doesn\'t have, kept as text: 1 (Main!E1)',
          'Renamed sheets: 1 (a_b)',
          'Array formulas, kept in braces in their first cell: 1 (Main!A2)',
          'Cells the file has twice, the last one kept: 1 (Main!A3)',
          'Custom views: 1 (Main)',
          'Data connections: 1',
          'Data tables, kept as values: 1 (Main!B2)',
          'Data types and pictures in cells: 1 (Main!E2)',
          'Date layouts, shown as 2024-02-29: 1 (Main!D1)',
          'Dates that can\'t be read, kept as text: 1 (Main!C3)',
          'Default column width: 1 (Main)',
          'Embedded objects: 1 (Main)',
          'Form controls: 1 (Main)',
          'Formats of whole rows and columns: 1 (Main!A3)',
          'Formats the file doesn\'t have: 1 (Main!C2)',
          'Fractions of a second: 1 (Main!B3)',
          'Frozen or split panes, the first row aside: 1 (Main)',
          'Headers and footers: 1 (Main)',
          'Iterative calculation: 1',
          'Links to other workbooks: 1',
          'Numbers that can\'t be read, kept as text: 1 (Main!F2)',
          'Phonetic text: 1 (Main!A1)',
          'Print settings: 2 (Main, …)',
          'Row and column groups: 1 (Main)',
          'Row heights: 1 (Main!A2)',
          'Scenarios: 1 (Main)',
          'Shapes and text boxes: 1 (Main!D7)',
          'Sheet protection: 1 (Main)',
          'Slicers: 1 (Main)',
          'Sorting and filters: 1 (Main)',
          'Tab colours: 1 (Main)',
          'Tables, their cells kept: 1 (Main)',
          'Texts the file doesn\'t have: 1 (Main!D2)',
          'View settings: 1 (Main)',
          'Widths of blank columns: 1 (Main!G1)',
          'Workbook protection: 1',
          'brandNew: 1 (Main)',
          'customXml/item1.xml: 1',
          'odd: 1 (Main)',
          'somethingNew: 1',
          'sparklineGroups: 1 (Main)',
          'xl/model/item.data: 1',
        ]..sort(),
      );
    });

    test('formulas with another result in Excel, by sheet and cell', () {
      final made = _import(
        buildWorkbook([
          sheetXml(
            '<row r="1"><c r="A1" t="str"><f>TEXT(DATE(2024,1,5),"mmm")</f><v>Jan</v></c>'
            '<c r="B1"><f>1+1</f><v>2</v></c><c r="C1"><f>TODAY()</f><v>45000</v></c><c r="D1"><f>1+2</f></c></row>',
          ),
          sheetXml(
            '<row r="1"><c r="A1" t="str"><f>IFERROR(TEXT(DATE(2024,1,5),"#,##0"),0)</f><v>45,296</v></c></row>',
            name: 'My sheet',
          ),
        ]),
      );
      expect(made.report, [
        'Formulas with another result in Excel: 2 (Main!A1 = "Jan", \'My sheet\'!A1 = "45,296")',
      ]);
      expect(sheetCell(sheetDataOf(made), 'A1')!.cached, isNull);
      expect(sheetContent(sheetDataOf(made), 'A1'), const FormulaContent('=TEXT(DATE(2024,1,5),"mmm")'));
    });

    test('a 1904 workbook whose results agree has no line', () {
      final made = _import(
        buildWorkbook(
          [
            sheetXml(
              '<row r="1"><c r="A1" s="1"><v>43889</v></c><c r="B1"><f>A1</f><v>43889</v></c>'
              '<c r="C1" s="1"><f>A1+1</f><v>43890</v></c><c r="D1" s="2"><f>C1-A1-0.5</f><v>0.5</v></c></row>',
            ),
          ],
          styles: stylesOf(['yyyy-mm-dd', 'h:mm']),
          date1904: true,
        ),
      );
      expect(made.report, isNot(contains(startsWith('Formulas with another result'))));
    });

    test('charts and images no sheet names, chart sheets and lost sheets', () {
      final made = _import(
        buildZip({
          'xl/workbook.xml':
              '<workbook $xlsxNamespaces><sheets><sheet name="C" r:id="rId1"/><sheet name="Gone" r:id="rId2"/>'
              '<sheet name="Main" r:id="rId3"/></sheets></workbook>',
          'xl/_rels/workbook.xml.rels': relationsXml([
            ('rId1', 'chartsheet', 'chartsheets/sheet1.xml'),
            ('rId2', 'worksheet', 'worksheets/gone.xml'),
            ('rId3', 'worksheet', 'worksheets/sheet3.xml'),
          ]),
          'xl/chartsheets/sheet1.xml': '<chartsheet/>',
          'xl/worksheets/sheet3.xml': '<worksheet><sheetData><row><c><v>1</v></c></row></sheetData></worksheet>',
          'xl/charts/chart1.xml': '<c/>',
          'xl/charts/style1.xml': '<c/>',
          'xl/media/image1.png': 'x',
          'xl/comments2.xml': '<c/>',
        }),
      );
      expect(made.report, [
        'Charts: 1', 'Images: 1', 'Comments: 1', 'Chart sheets: 1', 'Sheets the file doesn\'t have: Gone: 1', //
      ]);
      expect(sheetDataOf(made).sheets.single.name, 'Main');
    });

    test('blank cells with a format are kept up to a number, and the rest reported', () {
      final row = [for (var i = 0; i < maxFormattedBlanks + 5; i++) '<row><c s="1"/></row>'].join();
      final made = _import(buildWorkbook([sheetXml('$row<row><c><v>1</v></c></row>')], styles: stylesOf(['0.00'])));
      expect(sheetDataOf(made).sheets.single.cellAt(maxFormattedBlanks - 1, 0)!.style, isNotNull);
      expect(made.report.single, startsWith('Formats of blank cells past the first 20,000: 5 (Main!A20001'));
    });
  });

  group('caps: no box, and the limit named', () {
    test('cells, all sheets together', () {
      const caps = SheetLimits(cells: 3);
      Uint8List file(int second) => buildWorkbook([
        sheetXml('<row><c><v>1</v></c><c><v>1</v></c></row>'),
        sheetXml('<row>${'<c><v>1</v></c>' * second}</row>', name: 'B'),
      ]);
      expect(sheetDataOf(_import(file(1), caps: caps)).filled, 3);
      final over = _import(file(2), caps: caps);
      expect(over.file, isNull);
      expect(over.error, 'has more than 3 filled cells. A Sheet box holds 3 filled cells');
      expect(over.report, isEmpty);
    });

    test('sheets, text, styles, formulas and data', () {
      final sheets = _import(
        buildWorkbook([for (var i = 0; i < 51; i++) sheetXml('<row><c><v>1</v></c></row>', name: 'S$i')]),
      );
      expect((sheets.file, sheets.error), (null, 'has more than 50 sheets. A Sheet box holds 50 sheets'));

      String? refused(String data, {List<String> strings = const [], String styles = ''}) {
        final made = _import(buildWorkbook([sheetXml(data)], strings: strings, styles: styles));
        expect(made.file, isNull);
        return made.error;
      }

      expect(
        refused('<row><c t="s"><v>0</v></c></row>', strings: ['<t>${'x' * 32768}</t>']),
        'has a longer text in Main!A1. A cell holds 32,767 characters',
      );
      expect(
        refused('<row><c><f>${'1' * 8192}</f></c></row>'),
        'has a longer formula in Main!A1. A formula holds 8,192 characters',
      );
      final codes = [for (var i = 0; i < 1001; i++) '"$i"0'];
      expect(
        refused(
          '<row>${[for (var i = 1; i <= 1001; i++) '<c s="$i"><v>1</v></c>'].join()}</row>',
          styles: stylesOf(codes),
        ),
        'has more than 1,000 cell styles. A Sheet box holds 1,000 cell styles',
      );
      expect(
        refused('<row><c t="s"><v>0</v></c></row>' * 80, strings: ['<t>${'x' * 30000}</t>']),
        'has too much data. A Sheet box holds 2 MB of data',
      );
    });

    test('nothing in it', () {
      expect(_import(buildWorkbook([sheetXml('<row/>')])).error, 'has nothing to import');
    });
  });

  group('hostile files', () {
    String? error(Uint8List bytes, {ImportLimits limits = ImportLimits.desktop}) {
      final made = importSheet('x.xlsx', bytes, limits: limits);
      expect(made.file, isNull);
      return made.error;
    }

    Uint8List withData(String data) => buildWorkbook([sheetXml(data)]);

    test('not a workbook, and a truncated one', () {
      expect(error(Uint8List.fromList(utf8.encode('hello'))), 'can’t be read');
      expect(error(buildZip({'a.txt': 'x'})), 'is not an Excel workbook');
      final whole = withData('<row><c><v>1</v></c></row>');
      expect(error(Uint8List.sublistView(whole, 0, whole.length - 30)), 'can’t be read');
    });

    test('a bomb stops at the limit', () {
      const limits = ImportLimits(sourceBytes: 1 << 20, entryBytes: 1 << 16, archiveBytes: 1 << 20);
      expect(error(withData('<row>${' ' * (1 << 22)}</row>'), limits: limits), 'is too large to import');
      final styles = buildWorkbook([sheetXml('')], styles: ' ' * (1 << 22));
      expect(error(styles, limits: limits), 'is too large to import');
    });

    test('deep nesting, a document type and broken XML', () {
      expect(error(withData('<row>${'<a>' * 300}${'</a>' * 300}</row>')), 'is nested too deeply to import');
      final doctype = buildWorkbook(
        [sheetXml('')],
        parts: {'xl/sharedStrings.xml': '<!DOCTYPE sst [<!ENTITY a "aaaa">]><sst><si><t>&a;</t></si></sst>'},
      );
      expect(error(doctype), 'has a document type declaration, which can’t be imported');
      expect(error(withData('<row><c><v>1</c></row>')), 'has XML that can’t be read');
    });

    test('references outside a sheet and ones that are none', () {
      const outside = 'has a cell outside a sheet. That would push cells past the edge of the sheet';
      expect(error(withData('<row><c r="A1048577"><v>1</v></c></row>')), outside);
      expect(error(withData('<row><c r="XFE1"><v>1</v></c></row>')), outside);
      expect(error(withData('<row r="999999999"><c><v>1</v></c></row>')), outside);
      for (final reference in ['A99999999999999999999', 'ZZZZ1', 'A0', '1', 'A', '-1', '']) {
        expect(error(withData('<row><c r="$reference"><v>1</v></c></row>')), 'has a cell reference that can’t be read');
      }
      expect(error(withData('<row r="99999999999999999999"/>')), 'has a row number that can’t be read');
      // The edge itself is fine, and costs nothing.
      final edge = _read(withData('<row><c r="XFD1048576"><v>1</v></c></row>'));
      expect(edge.sheets.single.cellAt(1048575, 16383)!.content, const NumberValue(1));
    });

    test('a cell twice keeps the last, and bad indexes give no text and no format', () {
      final made = _import(
        buildWorkbook([
          sheetXml(
            '<row><c r="A1"><v>1</v></c><c r="A1"><v>2</v></c><c r="B1" t="s"><v>-1</v></c>'
            '<c r="C1" t="s"><v>99999999999999999999</v></c><c r="D1" s="-1"><v>3</v></c>'
            '<c r="E1" s="1"><v>4</v></c></row>',
          ),
        ], styles: '<cellXfs><xf/><xf numFmtId="-5" fontId="999" fillId="-1" borderId="7"/></cellXfs>'),
      );
      final data = sheetDataOf(made);
      expect(data.filled, 3);
      expect(sheetContent(data, 'A1'), const NumberValue(2));
      expect(sheetContent(data, 'D1'), const NumberValue(3));
      expect(made.report, contains('Texts the file doesn\'t have: 2 (Main!B1, Main!C1)'));
      expect(made.report, contains('Formats the file doesn\'t have: 1 (Main!D1)'));
    });

    test('a relation to something outside the file is never followed', () {
      final made = _import(
        buildWorkbook(
          [sheetXml('<row><c><v>1</v></c></row>', after: '<drawing r:id="rId1"/>')],
          parts: {
            'xl/worksheets/_rels/sheet1.xml.rels': relationsXml([
              ('rId1', 'drawing', 'http://example.com/drawing.xml'),
              ('rId2', 'comments', '../comments1.xml'),
            ], external: true),
            'xl/comments1.xml': '<comments><comment ref="A1"/></comments>',
          },
        ),
      );
      expect(made.report, ['Comments: 1', 'drawing: 1 (Main)']);

      final sheet = buildWorkbook(
        [sheetXml('<row><c><v>1</v></c></row>')],
        parts: {
          'xl/_rels/workbook.xml.rels': relationsXml([('rId1', 'worksheet', '../../../etc/passwd')]),
        },
      );
      expect(importSheet('x.xlsx', sheet).error, 'has no sheets to import');
    });

    test('one long text named by thousands of repeated cells is refused', () {
      final text = 'x' * 32000;
      for (final cell in ['<c r="A1" t="s"><v>0</v></c>', '<c r="A1" t="s"><f>SIN(1)</f><v>0</v></c>']) {
        final made = _import(buildWorkbook([sheetXml('<row>${cell * 8000}</row>')], strings: ['<t>$text</t>']));
        expect((made.file, made.error), (null, 'has too much data. A Sheet box holds 2 MB of data'), reason: cell);
      }
    });

    test('a run of columns that goes back over others is left out', () {
      const runs =
          '<cols><col min="1" max="3" width="10"/><col min="2" max="2" width="50" hidden="1"/>'
          '<col min="1" max="16384" width="50"/>'
          '<col min="4" max="4" width="20"/></cols>';
      final made = _import(buildWorkbook([sheetXml('<row><c r="XFD1"><v>1</v></c></row>', before: runs)]));
      expect(sheetDataOf(made).sheets.single.widths, {0: 75, 1: 75, 2: 75, 3: 145});
      expect(made.report, contains('Hidden columns, shown now: 1 (Main!B1)'));
      expect(made.report, contains('Column settings the box can\'t use: 2 (Main!B1, Main!A1)'));
    });
  });

  test('Noted\'s Excel export reads back the same', () {
    SheetStyle style(Map<String, Object?> json) => SheetStyle.fromJson(json)!;
    final builder = SheetBuilder()
      ..startSheet('Main', header: true)
      ..setWidth(0, 140)
      ..setWidth(5, 33.5);
    final date = style({
      'n': {'k': 'date'},
    });
    final cells = <(CellContent?, SheetStyle?)>[
      (const TextValue('=1+1'), null),
      (const TextValue("'a_x0041_ <&> \"\n é🙂 "), style({'b': true, 'a': 'center'})),
      (const TextValue(''), null),
      (const NumberValue(0.1), null),
      (
        const NumberValue(-1234.5),
        style({
          'n': {'k': 'currency', 'p': 2, 'g': true, 'c': '€'},
        }),
      ),
      (
        const NumberValue(0.125),
        style({
          'n': {'k': 'percent', 'p': 1},
          'a': 'right',
        }),
      ),
      (
        const NumberValue(5),
        style({
          'n': {'k': 'number', 'g': true},
        }),
      ),
      (
        const NumberValue(5),
        style({
          'n': {'k': 'number', 'p': 3},
        }),
      ),
      (
        const NumberValue(5),
        style({
          'n': {'x': '0.00 "kg"'},
        }),
      ),
      (const NumberValue(60), date),
      (DateValue.of(2024, 2, 29), date),
      (
        DateValue.of(2024, 2, 29, 61),
        style({
          'n': {'k': 'datetime'},
        }),
      ),
      (
        DateValue.of(1900, 1, 1),
        style({
          'n': {'x': 'mmm-yy'},
        }),
      ),
      (const BooleanValue(true), null),
      (const ErrorValue(FormulaError.divisionByZero), null),
      (const FormulaContent("=SUM(D1:D4)+'It''s'!A1"), null),
      (const FormulaContent('=TEXTJOIN("-",TRUE,A4,"_xlfn.x")'), null),
      (null, style({'b': true})),
    ];
    for (final (row, (content, style)) in cells.indexed) {
      builder.addCell(row, row % 4, content, style: style);
    }
    builder
      ..startSheet("It's")
      ..addCell(700, 0, const NumberValue(7));
    final data = (builder.finish() as SheetBuilt).data;
    final written = sheetToXlsx(data, sheetResults(data));
    expect(written.notice, isNull);
    final made = _import(written.bytes!);
    final back = sheetDataOf(made);
    expect(
      [for (final sheet in back.sheets) (sheet.name, sheet.header, sheet.widths)].toString(),
      [for (final sheet in data.sheets) (sheet.name, sheet.header, sheet.widths)].toString(),
    );
    for (final (i, sheet) in data.sheets.indexed) {
      final read = <(int, int), SheetCell>{}, wanted = <(int, int), SheetCell>{};
      back.sheets[i].visitStored((row, column, cell) => read[(row, column)] = cell);
      sheet.visitStored((row, column, cell) => wanted[(row, column)] = cell);
      expect(read, wanted);
    }
    expect(made.report, [
      'Number formats Noted doesn\'t show: 2 (Main!A9, Main!A13)',
      'Dates Noted doesn\'t have, kept as numbers: 1 (Main!B10)',
    ]);

    // A second time, nothing changes at all.
    expect(sheetDataOf(_import(sheetToXlsx(back, sheetResults(back)).bytes!)).sheets.map((sheet) => sheet.filled), [
      17,
      1,
    ]);
  });
}
