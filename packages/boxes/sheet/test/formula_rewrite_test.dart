// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';

void main() {
  /// Rewrites on `Main`, and checks that the predicate agrees.
  String rewrite(String source, ReferenceEdit edit, {String home = 'Main'}) {
    final rewritten = rewriteFormula(source, edit, home: home);
    expect(editTouchesFormula(source, edit, home: home), rewritten != source, reason: source);
    return rewritten;
  }

  void check(ReferenceEdit edit, Map<String, String> cases) {
    cases.forEach((source, expected) => expect(rewrite(source, edit), expected, reason: source));
  }

  test('inserting rows', () {
    check(const RowsInserted('Main', 2, 2), {
      '=A1+A2': '=A1+A2',
      '=A3': '=A5',
      r'=$a$3': r'=$a$5',
      '=SUM(A1:A3)': '=SUM(A1:A5)',
      '=SUM(A1:A2)': '=SUM(A1:A2)',
      '=SUM(B4:A1)': '=SUM(B6:A1)',
      '=SUM(A:B)': '=SUM(A:B)',
      '=A1048575': '=#REF!',
      '=SUM(A1:A1048576)': '=SUM(A1:A1048576)',
      '=Other!A3+main!A3': '=Other!A3+main!A5',
    });
  });

  test('deleting rows', () {
    check(const RowsDeleted('Main', 2, 2), {
      '=A2+A5': '=A2+A3',
      '=A3': '=#REF!',
      '=SUM(A3:A4)': '=SUM(#REF!)',
      '=SUM(A1:A3)': '=SUM(A1:A2)',
      '=SUM(A4:A9)': '=SUM(A3:A7)',
      '=SUM(A1:A9)': '=SUM(A1:A7)',
      '=SUM(B9:A4)': '=SUM(B7:A3)',
      r'=SUM(A$3:A$5)': r'=SUM(A$3:A$3)',
      '=SUM(A:A)': '=SUM(A:A)',
      '=Main!A3:B4': '=#REF!',
      "='Main' ! A4 : B9": "='Main' ! A3 : B7",
    });
  });

  test('inserting columns', () {
    check(const ColumnsInserted('Main', 1, 1), {
      '=A1+B1': '=A1+C1',
      '=SUM(A:B)': '=SUM(A:C)',
      r'=SUM($B:$B)': r'=SUM($C:$C)',
      '=XFD1': '=#REF!',
      '=SUM(C:XFD)': '=SUM(D:XFD)',
      '=Z1': '=AA1',
    });
  });

  test('deleting columns', () {
    check(const ColumnsDeleted('Main', 1, 2), {
      '=A1+B1+D1': '=A1+#REF!+B1',
      '=SUM(B:C)': '=SUM(#REF!)',
      '=SUM(A:B)': '=SUM(A:A)',
      '=SUM(D:C)': '=SUM(B:B)',
      '=SUM(C2:E5)': '=SUM(B2:C5)',
    });
  });

  test('an edit on another sheet leaves plain references alone', () {
    const edit = RowsInserted('Other', 0, 1);
    expect(rewrite('=A1+Other!A1+oTHER!B2:B3', edit), '=A1+Other!A2+oTHER!B3:B4');
    expect(rewrite('=A1', edit, home: 'Other'), '=A2');
  });

  test('renaming a sheet', () {
    check(const SheetRenamed('Main', "Bob's sheet"), {
      '=A1': '=A1',
      '=MAIN!A1&"Main!A1"': "='Bob''s sheet'!A1&\"Main!A1\"",
      "='Main'!A1:B2+Mainly!A1": "='Bob''s sheet'!A1:B2+Mainly!A1",
      '=Main(A1)': '=Main(A1)',
    });
    check(const SheetRenamed('Main', 'Data_1.x'), {"='main'!A1": '=Data_1.x!A1'});
    for (final name in ['A1', 'xfd9', 'R1C1', 'true', '2024', 'a b', 'Été', '']) {
      expect(quoteSheetName(name), "'$name'");
    }
  });

  test('a renamed sheet is read under its new name', () {
    for (final name in ["O'Neil", 'A1', 'R', 'TRUE', '[1]x', 'a!b', 'Été', 'Plain']) {
      final source = rewrite('=Main!A1', SheetRenamed('Main', name));
      expect(Formula.parse(source).references.single.sheet, name);
    }
  });

  test('deleting a sheet', () {
    check(const SheetDeleted('Main'), {
      '=A1+Other!A1': '=#REF!+Other!A1',
      '=SUM(Main!A1:B2, 2)': '=SUM(#REF!, 2)',
      '="Main!A1"': '="Main!A1"',
    });
    expect(rewrite('=Main!A:A+B1', const SheetDeleted('Main'), home: 'Other'), '=#REF!+B1');
  });

  test('moving cells on their sheet', () {
    // B2:C3 to E5.
    check(const CellsMoved('Main', CellRange(0, 1, 1, 2, 2), 'Main', 4, 4), {
      r'=B2+$C$3+c2': r'=E5+$F$6+F5',
      '=A1+D4': '=A1+D4',
      '=SUM(B2:C3)+SUM(C3:B2)': '=SUM(E5:F6)+SUM(F6:E5)',
      '=SUM(B2:C4)+SUM(B:B)': '=SUM(B2:C4)+SUM(B:B)',
      '=main!B2+Other!B2+"B2"': '=main!E5+Other!B2+"B2"',
      '=SUM(B2': '=SUM(B2',
    });
  });

  test('moving cells to another sheet', () {
    const edit = CellsMoved('Main', CellRange(0, 1, 1, 2, 2), "Bob's", 0, 0);
    expect(rewrite("=B2+Main!C3+A1+'Bob''s'!A1", edit), "='Bob''s'!A1+'Bob''s'!B2+A1+'Bob''s'!A1");
    expect(rewrite('=Main!B2:C3+B2', edit, home: "Bob's"), "='Bob''s'!A1:B2+B2");
    // The moved formulas themselves.
    expect(rewriteFormula('=B2+A1+Main!A1+Other!A1+A:A', edit, home: 'Main', newHome: "Bob's"),
        '=A1+Main!A1+Main!A1+Other!A1+Main!A:A');
  });

  test('a copy moves only the parts without a dollar sign', () {
    expect(offsetFormula(r'=a1+$a1+A$1+$A$1', 2, 1), r'=B3+$a3+B$1+$A$1');
    expect(offsetFormula(r'=SUM(B2:$A$1)', 1, 1), r'=SUM(C3:$A$1)');
    expect(offsetFormula(r'=SUM(A:$B)', 5, 2), r'=SUM(C:$B)');
    expect(offsetFormula("='My sheet'!A1*2", 1, 0), "='My sheet'!A2*2");
    expect(offsetFormula('=A1', 0, 0), '=A1');
  });

  test('a copy that leaves the sheet is #REF!', () {
    expect(offsetFormula('=A1+B2', -1, 0), '=#REF!+B1');
    expect(offsetFormula('=Main!B1', 0, -2), '=#REF!');
    expect(offsetFormula('=SUM(A1:XFD1)', 0, 1), '=SUM(#REF!)');
    expect(offsetFormula('=A1048576', 1, 0), '=#REF!');
    expect(Formula.parse(offsetFormula('=A1+B2', -1, 0)).isBroken, isFalse);
  });

  test('everything but the references stays as written', () {
    const source = '= sum( a1 , "A1 ""A1""" )  +1.50e0+ tRue&\'A1\'!b1 ';
    expect(offsetFormula(source, 1, 0), '= sum( a2 , "A1 ""A1""" )  +1.50e0+ tRue&\'A1\'!b2 ');
    expect(rewrite(source, const RowsInserted('Main', 0, 9)), '= sum( a10 , "A1 ""A1""" )  +1.50e0+ tRue&\'A1\'!b1 ');
  });

  test('a broken formula stays as it is', () {
    expect(offsetFormula('=A1+', 1, 1), '=A1+');
    expect(rewrite('=SUM(A1', const RowsInserted('Main', 0, 1)), '=SUM(A1');
  });
}
