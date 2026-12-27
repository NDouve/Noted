// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';

import 'sheet_test_support.dart';

/// What the vectors don't cover.
void main() {
  void check(Map<String, Object> cases, [Map<String, Object?> cells = const {}]) {
    cases.forEach((formula, expected) => expect(plain(formula, cells), expected, reason: formula));
  }

  final date = DateValue.tryParse('2024-02-29')!;

  test('MOD of large numbers is exact, with the sign of the divisor', () {
    check({
      '=MOD(10^16,3)': 1,
      '=MOD(-(10^16),3)': 2,
      '=MOD(10^16,-3)': -2,
      '=MOD(-(10^16),-3)': -1,
      '=MOD(2^60,7)': 1,
      '=MOD(2^60,1000)': 976,
      '=MOD(2^100,7)': 2,
      '=MOD(10^16,0)': '#DIV/0!',
      '=MOD(10^300,10^-300)': '#NUM!',
      // Small ones as before: 0.1 is stored as a little more.
      '=MOD(1,0.1)': 0,
      '=MOD(-7,3)': 2,
      '=MOD(7,-3)': -2,
      '=MOD(5.5,2)': 1.5,
    });
    expect((valueOf('=MOD(-(2^60),2)', const {}) as NumberValue).value.isNegative, isFalse);
  });

  test('no negative zero, NaN or infinity leaves the engine', () {
    for (final formula in ['=-0', '=0*-1', '=-A1', '=ROUND(-0.4,0)', '=INT(-0)', '=MOD(-3,3)', '=MIN(-0,0)']) {
      final value = valueOf(formula, {'A1': 0}) as NumberValue;
      expect(value.value.isNegative, isFalse, reason: formula);
    }
    check(
      {
        '=1e999': '#NUM!',
        '="1e999"+1': '#NUM!',
        '=-1e308-1e308': '#NUM!',
        '=SUM(1e308,1e308)': '#NUM!',
        '=ROUND(1.7e308,-308)': '#NUM!',
        '=ROUNDUP(1.7e308,-308)': '#NUM!',
        '=(-8)^(1/3)': '#NUM!',
        '=A1': '#NUM!',
        '=SUM(A1)': '#NUM!',
        '=MEDIAN(1.7e308,1.7e308)': 1.7e308,
      },
      {'A1': const NumberValue(double.infinity)},
    );
  });

  test('rounding works on the shortest decimal', () {
    check({
      '=ROUND(2.675,2)': 2.68,
      '=ROUND(-2.5,0)': -3,
      '=ROUND(0.05,0)': 0,
      '=ROUND(0.5,0)': 1,
      '=ROUND(5e-7,6)': 0.000001,
      '=ROUND(1e21,-21)': 1e21,
      '=ROUND(499,-3)': 0,
      '=ROUND(500,-3)': 1000,
      '=ROUNDUP(1,-3)': 1000,
      '=ROUNDUP(3.0000001,2)': 3.01,
      '=ROUNDUP(1.1,1)': 1.1,
      '=ROUNDDOWN(9.99,-2)': 0,
      '=ROUND(9.996,2)': 10,
      '=ROUND(1.23456789,2.9)': 1.23,
      '=TEXT(1.005,"0.00")': '1.01',
      '=TEXT(-0.001,"0.00")': '0.00',
      '=TEXT(-12.5,"0")': '-13',
      '=TEXT(0.0005,"0.0%")': '0.1%',
      '=TEXT(1e22,"0.0")': '10000000000000000000000.0',
      '=TEXT(1.5e-7,"0.000000")': '0.000000',
    });
  });

  test('numbers join as their shortest decimal', () {
    check(
      {
        '=1/4&""': '0.25',
        '=1e20&""': '100000000000000000000',
        '=1e21&""': '1e+21',
        '=0.1+0.2&""': '0.30000000000000004',
        '=("1e+21"&"")*1': 1e21,
        '=A1&"|"&TRUE&"|"&A2': '2024-02-29|TRUE|',
      },
      {'A1': date},
    );
  });

  test('comparisons order the types and take a blank as zero, empty or false', () {
    check(
      {
        '=9<"1"': true,
        '="z"<FALSE': true,
        '=A9=0': true,
        '=A9=""': true,
        '=A9=FALSE': true,
        '=A9=A8': true,
        '=A9<"a"': true,
        '=A1=45351': true,
        '="ΣΑΣ"="σας"': true,
        '=1<2<3': false,
      },
      {'A1': date},
    );
  });

  test('dates and the day that never was', () {
    check(
      {
        '=DATE(1900,2,28)+0': 59,
        '=DATE(1900,3,1)+0': 61,
        '=DATE(1900,3,1)-DATE(1900,2,28)': 2,
        '=EDATE(59,0)': '1900-02-28',
        '=EDATE(61,0)': '1900-03-01',
        '=EDATE(60.5,0)': '#NUM!',
        '=YEAR(0)': '#NUM!',
        '=YEAR(2958465)': 9999,
        '=YEAR(2958466)': '#NUM!',
        '=TEXT(59.9999999,"yyyy-mm-dd hh:mm:ss")': '1900-03-01 00:00:00',
        '=TEXT(45351.75,"yyyy-mm-dd hh:mm:ss")': '2024-02-29 18:00:00',
        '=DATE(0,1,1)': '1900-01-01',
        '=DATE(1899,1,1)': '3799-01-01',
        '=DATE(-1,1,1)': '#NUM!',
        '=DATE(2024,-1,1)': '2023-11-01',
        '=DATE(2024,1e300,1)': '#NUM!',
        '=YEAR("2023-02-29")': '#VALUE!',
        '="2024-02-29"+1': '#VALUE!',
        '=WEEKDAY(1,2)': 1,
        '=WEEKDAY("2024-03-03")': 1,
        '=WEEKDAY("2024-03-03",11)': 7,
        '=WEEKDAY("2024-03-02",16)': 1,
        '=EDATE("2024-01-31",1e300)': '#NUM!',
        '=DATEDIF("2024-01-31","2024-02-29","M")': 0,
        '=DATEDIF("2020-02-29","2021-02-28","Y")': 0,
        '=DATEDIF("2024-01-01","2024-01-02","YD")': '#VALUE!',
        '=NETWORKDAYS("1900-01-01","9999-12-31")': 2113190,
        '=NETWORKDAYS("2024-02-26","2024-03-10",A1:A4)': 9,
        '=NETWORKDAYS("2024-02-26","2024-03-10",A1:A5)': '#VALUE!',
      },
      {'A1': date, 'A2': date, 'A4': DateValue.tryParse('2024-03-02'), 'A5': 'soon'},
    );
  });

  test('a date and a time read and write back', () {
    for (final text in ['1900-01-01', '9999-12-31T23:59:59', '2024-02-29T00:00:00']) {
      expect(DateValue.tryParse(text)!.text, text);
      expect(DateValue.fromSerial(DateValue.tryParse(text)!.serial)!.serial, DateValue.tryParse(text)!.serial);
    }
    for (final text in ['1899-12-31', '2024-02-30', '2024-13-01', '2024-01-01T24:00:00', '2024-1-1', 'x']) {
      expect(DateValue.tryParse(text), isNull);
    }
  });

  test('criteria', () {
    final cells = {
      'A1': 3, 'A2': '3', 'A3': 'Three', 'A4': true, 'A5': '', 'A6': date, 'A7': '*', 'A8': '#N/A', //
      'A9': const ErrorValue(FormulaError.notAvailable),
    };
    check(
      {
        '=COUNTIF(A1:A10,3)': 1,
        '=COUNTIF(A1:A10,"=3")': 2,
        '=COUNTIF(A1:A10,"<>3")': 7,
        '=COUNTIF(A1:A10,"<=3")': 1,
        '=COUNTIF(A1:A10,"")': 2,
        '=COUNTIF(A1:A10,"<>")': 7,
        '=COUNTIF(A1:A10,"~*")': 1,
        '=COUNTIF(A1:A10,"?")': 2,
        '=COUNTIF(A1:A10,"T*e")': 1,
        '=COUNTIF(A1:A10,TRUE)': 1,
        '=COUNTIF(A1:A10,"true")': 1,
        '=COUNTIF(A1:A10,">="&A6)': 1,
        '=COUNTIF(A1:A10,A6)': 1,
        '=COUNTIF(A1:A10,">s")': 1,
        '=COUNTIF(A:A,"")': 1048576 - 8,
        '=COUNTIFS(A:A,"",B:B,"")': 1048576 - 9,
        '=COUNTIFS(A:A,"",B:B,1)': 1,
        '=SUMIFS(B:B,A:A,"")': 1,
        '=SUMIFS(B1:B10,A1:A10,"",B1:B10,"<>")': 1,
        '=SUMIF(A1:A3,3,A1:C1)': '#VALUE!',
        '=COUNTIF(5,5)': '#VALUE!',
        '=COUNTIFS(A1,1,A2)': '#VALUE!',
      },
      {...cells, 'B1': 5, 'B10': 1},
    );
  });

  test('wildcards do not backtrack over a hostile text', () {
    final hostile = '=COUNTIF(A1,"${'a*' * 2000}b")';
    final sheets = TestSheets.main({'A1': 'a' * 32767, 'B1': FormulaContent(hostile)});
    final calculation = calculate(sheets);
    expect(calculation.result!.valueAt(0, 0, 1), const NumberValue(0));
    expect(calculation.work, lessThan(200000));
    // Many places that almost match cost what they compare.
    sheets.set('B1', '=SEARCH("${'a' * 4000}b",A1)');
    expect(calculate(sheets).work, greaterThan(50000000));
  });

  test('searching by scalar values', () {
    check({
      '=SEARCH("b?d","abcde")': 2,
      '=SEARCH("c*e","abcde")': 3,
      '=SEARCH("e*c","abcde")': '#VALUE!',
      '=SEARCH("~?","a?")': 2,
      '=SEARCH("","abc",4)': 4,
      '=SEARCH("","abc",5)': '#VALUE!',
      '=FIND("b","😀b😀b",3)': 4,
      '=MID("😀b😀",2,2)': 'b😀',
      '=RIGHT("a😀",1)': '😀',
      '=LEFT("😀a",1e300)': '😀a',
      '=PROPER("o\'NEIL élan 2x")': "O'Neil Élan 2X",
    });
  });

  test('lookups', () {
    final cells = {
      'A1': 5, 'A3': 1, 'A4': 9, 'A5': 1, 'B1': 'five', 'B2': 'gap', 'B3': 'one', 'B5': 'uno', //
      'C1': 1, 'C2': 'x', 'D1': 9, 'D2': 5, 'D3': 5, 'D4': 2, 'E1': 'a?', 'E2': 'ab', //
      'F1': 3, 'F2': 1, 'F3': '=1/0', 'F4': '=#N/A',
    };
    check({
      '=XLOOKUP(A9,A1:A5,B1:B5)': 'gap',
      '=MATCH(A9,A:A,0)': 2,
      '=XLOOKUP(A9,A1:A5,B1:B5,,0,-1)': 'gap',
      '=XLOOKUP(A9,A:A,A:A,,0,-1)': 0,
      '=XLOOKUP(2,A1:A5,B1:B5,,-1)': 'one',
      '=XLOOKUP(2,A1:A5,B1:B5,,-1,-1)': 'uno',
      '=XLOOKUP(2,A1:A5,B1:B5,,1)': 'five',
      '=XLOOKUP(10,A1:A5,B1:B5,,1)': '#N/A',
      '=XLOOKUP(10,A1:A5,B1:B5,A9)': 0,
      '=XLOOKUP(1,A1:B5,A1:B5)': '#VALUE!',
      '=XLOOKUP(1,A1:A5,B1:B5,,3)': '#VALUE!',
      '=MATCH(5,A1:A5)': '#N/A',
      '=MATCH(1,C1:C2)': '#N/A',
      '=MATCH(5,F1:F4)': '#DIV/0!',
      '=MATCH(5,F1:F4,-1)': '#DIV/0!',
      '=VLOOKUP("x",F1:F4,1)': '#DIV/0!',
      '=MATCH(5,D1:D4,-1)': 3,
      '=MATCH(4,D1:D4,-1)': 3,
      '=MATCH(10,D1:D4,-1)': '#N/A',
      '=MATCH(5,D1:D4,1)': '#N/A',
      '=MATCH(5,D1:D4,2)': '#VALUE!',
      '=MATCH("a~?",E1:E2,0)': 1,
      '=MATCH("a?",E1:E2,0)': 1,
      '=MATCH("A?",E2:E2,0)': 1,
      '=VLOOKUP("one",B1:B1,1,FALSE)': '#N/A',
      '=INDEX(A1:B2,1,3)': '#REF!',
    }, cells);
  });

  test('arguments left empty are blanks, or the default of XLOOKUP', () {
    check(
      {
        '=IF(TRUE,,2)': 0,
        '=SUM(,1)': 1,
        '=COUNT(1,,2)': 3,
        '=COUNTA(1,,2)': 2,
        '=ROUND(2.5,)': 3,
        '=VLOOKUP(2,A1:B2,2,)': '#N/A',
        '=TODAY( )': '2024-02-29',
      },
      {'A1': 1, 'A2': 3, 'B1': 1, 'B2': 3},
    );
  });

  test('only the chosen branch runs, and errors come from the left', () {
    check({
      '=IF(TRUE,1,foo(1))': 1,
      '=IFERROR(foo,"caught")': 'caught',
      '=IFERROR(#CYCLE!,1)': '#CYCLE!',
      '=1/0+#N/A': '#DIV/0!',
      '=#N/A+1/0': '#N/A',
      for (final operator in ['+', '-', '*', '/', '^']) '="a"${operator}1/0': '#VALUE!',
      '=1/0*"a"': '#DIV/0!',
      '="a"%/#REF!': '#VALUE!',
      '="a"&1/0': '#DIV/0!',
      '="a"=1/0': '#DIV/0!',
      '=SUM("a",1/0)': '#VALUE!',
      '=AND("a",1/0)': '#VALUE!',
      '=MOD("a",1/0)': '#VALUE!',
      '=DATE("a",1/0,1)': '#VALUE!',
      '=NETWORKDAYS(1,"a",1/0)': '#VALUE!',
      '=RANK.EQ("a",#REF!)': '#VALUE!',
      '=MATCH(1/0,Gone!A1:A2,0)': '#DIV/0!',
      '=VLOOKUP(1/0,#REF!,1)': '#DIV/0!',
      '=XLOOKUP(1/0,Gone!A1,A1)': '#DIV/0!',
      '=XLOOKUP(1,Gone!A1,A1)': '#REF!',
      '=COUNTIFS(A1,1/0,Gone!A1,1)': '#DIV/0!',
      '=COUNTIFS(A1,1/0,A1:A2,1)': '#VALUE!',
      '=SUMIF(A1,1/0,Gone!A1)': '#DIV/0!',
      '=TEXTJOIN(1/0,"a",1)': '#DIV/0!',
      '=OR(TRUE,1/0)': '#DIV/0!',
      '=+"text"': 'text',
      '=-"text"': '#VALUE!',
      '=COUNTA(1/0,A1)': 1,
    });
  });
}
