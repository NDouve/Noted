// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';

import 'sheet_test_support.dart';

void main() {
  group('formula limits, on both sides:', () {
    test('8,192 characters', () {
      String sized(int length) => '="${'a' * (length - 3)}"';
      expect(Formula.parse(sized(8192)).isBroken, isFalse);
      expect(Formula.parse(sized(8193)).isBroken, isTrue);
      expect(plain(sized(8193)), '#ERROR!');
    });

    test('64 levels of parentheses and calls', () {
      String nested(int depth) => '=${'(' * (depth - 1)}ABS(1)${')' * (depth - 1)}';
      expect(plain(nested(64)), 1);
      expect(plain(nested(65)), '#ERROR!');
      expect(plain('=${'ABS(' * 64}1${')' * 64}'), 1);
      expect(plain('=${'ABS(' * 65}1${')' * 65}'), '#ERROR!');
    });

    test('nesting counts open levels, not parentheses', () {
      expect(plain('=${List.filled(100, '(1)').join('+')}'), 100);
    });

    test('255 arguments', () {
      String call(int count) => '=SUM(${List.filled(count, '1').join(',')})';
      expect(plain(call(255)), 255);
      expect(plain(call(256)), '#ERROR!');
    });

    test('32,767 characters of text', () {
      final half = 'a' * 16383;
      expect(plain('=LEN(A1&A1&"b")', {'A1': half}), 32767);
      expect(plain('=LEN(A1&A1&"bb")', {'A1': half}), '#VALUE!');
      expect(plain('=LEN(CONCAT(A1,A1,"b"))', {'A1': half}), 32767);
      expect(plain('=LEN(CONCAT(A1,A1,"bb"))', {'A1': half}), '#VALUE!');
      expect(plain('=LEN(SUBSTITUTE(A1,"a","bb"))', {'A1': half}), 32766);
      expect(plain('=LEN(SUBSTITUTE(A1&"aa","a","bb"))', {'A1': half}), '#VALUE!');
      expect(plain('=TEXTJOIN(",",FALSE,A:A)'), '#VALUE!');
      expect(plain('=TEXTJOIN(",",FALSE,A1:A32768)'), ',' * 32767);
      expect(plain('=TEXTJOIN(",",FALSE,A1:A32769)'), '#VALUE!');
    });
  });

  group('hostile input never throws:', () {
    test('long operator runs', () {
      expect(plain('=${'-' * 8000}1'), 1);
      expect(plain('=${'-' * 8001}1'), -1);
      expect(plain('=1${'+1' * 4000}'), 4001);
      expect(plain('=1${'%' * 8000}'), 0);
      expect(plain('=1${'=1' * 4000}'), isA<bool>());
      expect(plain('=1${'^1' * 4000}'), 1);
    });

    test('unclosed and deep brackets', () {
      for (final text in ['(', 'SUM(', "'", '"', '[', '{', ')', '#', ',', ':', '!', '\$']) {
        for (final count in [1, 2, 63, 64, 65, 8191]) {
          expect(Formula.parse('=${text * count}').source, isNotEmpty);
        }
      }
    });

    test('random strings', () {
      final random = Random(7);
      const pieces = [
        'A1', r'$B$2', 'A:C', 'Main!', "'O''k'!", '(', ')', ',', ':', '+', '-', '*', '/', '^', '%', '&', '=', '<', //
        '>', '"', "'", '#REF!', '#N/A', '1', '.5', '1e9', 'SUM(', 'IF(', 'XLOOKUP(', 'TEXT(', 'foo', 'TRUE', ' ', //
        '\n', '\u{1F600}', '\uD800', '[1]', '!', r'$', '~*?', '99999999999999999999', 'XFE1', '\u0000',
      ];
      for (var i = 0; i < 20000; i++) {
        final source = '=${List.generate(random.nextInt(12), (_) => pieces[random.nextInt(pieces.length)]).join()}';
        final value = valueOf(source, {'A1': 1, 'B2': 'x'});
        expect(value is! NumberValue || value.value.isFinite, isTrue, reason: source);
        offsetFormula(source, 3, -1);
        for (final edit in const [RowsDeleted('Main', 0, 1), ColumnsInserted('Main', 0, 2), SheetDeleted('Main')]) {
          final rewritten = rewriteFormula(source, edit, home: 'Main');
          expect(Formula.parse(rewritten).isBroken, Formula.parse(source).isBroken, reason: '$source > $rewritten');
        }
      }
    });
  });

  test('what does not parse is #ERROR!', () {
    for (final source in [
      '', 'A1', '=', '=1 2', '=A1 B1', '=A:B2', '=A1:B', '=A1:B2:C3', '=1:3', '=SUM(1;2)', '={1,2}', '="a', //
      "='a", '=Main!', '=Main!B', '=A1#', '=@A1', '=1,2', '=2A', '=SUM(1', '=*1', '=Table[Column]', '=A1:Main!B2',
    ]) {
      expect(Formula.parse(source).isBroken, isTrue, reason: source);
    }
  });

  test('references', () {
    const cells = {'A1': 1, 'B1': 2, 'A2': 3, 'B2': 4, 'XFD1048576': 9};
    expect(plain('=a1+\$b\$2', cells), 5);
    expect(plain('=SUM( B2 : A1 )', cells), 10);
    expect(plain('=SUM(B1:A2)', cells), 10);
    expect(plain(r'=SUM($A:b)', cells), 10);
    expect(plain('=SUM(B:A)', cells), 10);
    expect(plain('=XFD1048576', cells), 9);
    expect(plain('=main!A1', cells), 1);
    expect(plain("='MAIN'!A1:A1", cells), 1);
    for (final outside in ['XFE1', 'A1048577', 'A0', 'A1:A0', 'XFE:XFE', 'A99999999999999999999999']) {
      expect(plain('=$outside', cells), '#REF!', reason: outside);
    }
    expect(plain('=A1:A2', cells), '#VALUE!');
    expect(plain('=A:A', cells), '#VALUE!');
    expect(plain('=foo', cells), '#NAME?');
    expect(plain('=foo(1/0)', cells), '#NAME?');
  });

  test('error constants read back', () {
    for (final error in FormulaError.values) {
      expect(plain('=${error.code}'), error.code);
      expect(plain('=${error.code.toLowerCase()}'), error.code);
    }
    expect(plain('=SUM(#REF!)'), '#REF!');
    expect(plain('=COUNTIF(#REF!,1)'), '#REF!');
    expect(plain('=Main!#REF!+1'), '#REF!');
    expect(plain(r'=SUM(#REF!A1:$B$2)'), '#REF!');
  });

  test('sheet names with quotes and other alphabets', () {
    final sheets = TestSheets({
      'Main': {'A1': "='Bob''s [x]'!A1+Été!A1"},
      "Bob's [x]": {'A1': 1},
      'Été': {'A1': 2},
    });
    expect(calculate(sheets).result!.valueAt(0, 0, 0), const NumberValue(3));
  });

  test('what the engine does not support is listed', () {
    final formula = Formula.parse('=sum(foo,WEBSERVICE("x"))+[1]Sheet1!A1+NOW()');
    expect(formula.unknownNames, ['foo', 'WEBSERVICE']);
    expect(formula.hasExternalReference, isTrue);
    expect(formula.isVolatile, isTrue);
    expect([for (final call in formula.calls) (call.name, call.start)], [('WEBSERVICE', 9), ('SUM', 1), ('NOW', 39)]);
    expect(plain('=[1]Sheet1!A1'), '#REF!');
    expect(plain("='[Book.xlsx]Sheet1'!A1"), '#REF!');
  });

  test('all 65 functions of the spec are registered', () {
    expect(sheetFunctionNames.toSet(), {
      'SUM', 'SUMIF', 'SUMIFS', 'AVERAGE', 'AVERAGEIF', 'MIN', 'MAX', 'COUNT', 'COUNTA', 'COUNTBLANK', //
      'COUNTIF', 'COUNTIFS', 'ROUND', 'ROUNDUP', 'ROUNDDOWN', 'ABS', 'MOD', 'INT', 'POWER', 'SQRT', 'IF', //
      'IFS', 'AND', 'OR', 'NOT', 'IFERROR', 'IFNA', 'XLOOKUP', 'VLOOKUP', 'HLOOKUP', 'INDEX', 'MATCH', //
      'CHOOSE', 'CONCAT', 'TEXTJOIN', 'LEFT', 'RIGHT', 'MID', 'LEN', 'TRIM', 'UPPER', 'LOWER', 'PROPER', //
      'FIND', 'SEARCH', 'SUBSTITUTE', 'TEXT', 'VALUE', 'TODAY', 'NOW', 'DATE', 'YEAR', 'MONTH', 'DAY', //
      'WEEKDAY', 'EDATE', 'EOMONTH', 'DATEDIF', 'NETWORKDAYS', 'MEDIAN', 'STDEV.S', 'VAR.S', 'LARGE', //
      'SMALL', 'RANK.EQ',
    });
    expect(sheetFunctionNames, hasLength(65));
  });
}
