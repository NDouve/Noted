// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A CSV or TSV as a sheet box: the delimiter, what each field becomes, the
// caps, and the way back from Noted's own CSV export.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/import/csv_delimiter.dart';
import 'package:noted_box_sheet/sheet_model.dart';

import 'support/sheet_import.dart';

/// The contents of the first row of [text], from A.
List<CellContent?> _row(String text, {String name = 'a.csv', CsvDelimiter? delimiter}) {
  final data = sheetDataOf(importSheet(name, utf8.encode(text), delimiter: delimiter));
  final sheet = data.sheets.single;
  return [for (var column = 0; column < sheet.usedColumns; column++) sheet.cellAt(0, column)?.content];
}

void main() {
  group('delimiter', () {
    List<CsvDelimiter> found(String text, [String name = 'a.csv']) => csvDelimiters(name, utf8.encode(text));

    test('the one in every line', () {
      expect(found('a,b\n1,2\n'), [CsvDelimiter.comma]);
      expect(found('a;b\r\n1;2\r\n'), [CsvDelimiter.semicolon]);
      expect(found('a\tb\n1\t2\n'), [CsvDelimiter.tab]);
      expect(found('\ufeffa;b\n'), [CsvDelimiter.semicolon]);
    });

    test('without one, the one the name says', () {
      expect(found('a\nb\n'), [CsvDelimiter.comma]);
      expect(found('a\nb\n', 'a.TSV'), [CsvDelimiter.tab]);
      expect(found(''), [CsvDelimiter.comma]);
    });

    test('quoted text doesn\'t count, with line breaks and doubled quotes in it', () {
      expect(found('a,"x;y"\n1,"p;""q"";\n;r"\n2,"";\n'), [CsvDelimiter.comma]);
    });

    test('a comma in some lines is text', () {
      expect(found('name;note\na;b\nc;d, e\nf;g\n'), [CsvDelimiter.semicolon]);
      expect(found('name;price\na;1,5\nb;2,5\n'), [CsvDelimiter.semicolon], reason: 'not in the first line');
    });

    test('two that fit are both given, the likelier one first', () {
      expect(found('1,5;2,5\n3,5;4,5\n'), [CsvDelimiter.semicolon, CsvDelimiter.comma]);
      expect(found('a,b;c\n1,2;3\n4,5\n6,7\n8,9;1\n'), [CsvDelimiter.comma, CsvDelimiter.semicolon]);
      expect(found('City, State\tPop\nA, B\t1\n', 'a.tsv'), [CsvDelimiter.tab, CsvDelimiter.comma]);
      expect(found('Prices\n1,5;2,5\n3,5;4,5\n'), [CsvDelimiter.semicolon, CsvDelimiter.comma], reason: 'a title line');
      expect(found('a;b\tc\n1;2\t3\n'), [CsvDelimiter.tab, CsvDelimiter.semicolon], reason: 'neither is its own');
    });

    test('the one that gives the most lines the same columns', () {
      const comma = CsvDelimiter.comma, semicolon = CsvDelimiter.semicolon;
      for (final (text, first, why) in [
        ('Prijslijst\nName;Prijs\nKaas;1,50\n', semicolon, 'a title above'),
        ('Prijzen, 2024\nName;Prijs\nKaas;1,50\nBrood;2,25\n', semicolon, 'a title with a comma'),
        ('Product;Prijs (EUR, incl. btw)\nKaas;1,50\nBrood;2,25\n', semicolon, 'a comma in the header'),
        ('Kaas;1,50\nBrood;2,25\n', semicolon, 'no header'),
        ('Jaar;1,5;2,5\n2024;3,5;4,5\n', semicolon, 'decimal commas in the header'),
        ('Naam;Adres\n${'Jan;Dam 1, Edam\n' * 30}', semicolon, 'a comma in every line but the header'),
        ('a;b\n1;2\n3;4\n5;6\nTotal\n', semicolon, 'a line without'),
        ('Name,Tags (a; b)\nx,1; 2\ny,3; 4\n', comma, 'a tie is the file\'s own'),
        ('a,b\n${'x,1; 2\n' * 20}', comma, 'semicolons in every line but the header'),
        ('Comment\nyes; but later\nfine\n', comma, 'one line of three'),
        ('Comment\nyes; but later\n', comma, 'one line is no table under a title'),
        ('Good; bad\nyes\nno; never\nfine\n', comma, 'half of the lines'),
        ('a,b,c\n1,2,3\n2024,5,7\n', comma, 'numbers'),
        ('1,2,3\n2024,5,7\n', comma, 'numbers alone'),
        ('Id,Qty,Tags\n1,2,a; b\n3,4,c; d\n', comma, 'more lines have its columns'),
        ('Id,Qty,Tags (a; b)\n1,2,a; b\n3,4,c; d\n', comma, 'numbers side by side'),
        ('a;b\n1;2\n\n\n', semicolon, 'blank lines at the end'),
        ('\ufeffName;Prijs\nKaas;1,50\n', semicolon, 'a BOM, two lines'),
        ('${'Smith, Pat;West\n' * 10}Jones;East\n', semicolon, 'more lines, if by less than a tenth'),
        ('"a;b",c\n"1;2",3\n', comma, 'quoted'),
      ]) {
        expect(found(text).first, first, reason: why);
      }
      expect(found('a,b\nc,d\n', 'a.tsv').first, comma);
      expect(found('Note\none, two\nthree\n', 'a.tsv').first, CsvDelimiter.tab);
    });

    test('the one used is named when another is likely, or its name says another', () {
      String? named(String text, [String name = 'a.csv']) => delimiterNotice(name, utf8.encode(text));
      expect(named('Name,Tags (a; b)\nx,1; 2\ny,3; 4\n'), '"a.csv": columns split at commas.');
      expect(named('Name;Prijs\nKaas;1,50\n'), '"a.csv": columns split at semicolons.');
      expect(named('a\tb\n1\t2\n'), '"a.csv": columns split at tabs.');
      expect(named('a\tb\n1\t2\n', 'a.tsv'), isNull);
      expect(named('a,b\n1,2\n'), isNull);
      expect(named('Comment\nyes; but later\nfine\n'), isNull);
    });

    test('a tsv without tabs is one column first', () {
      expect(found('Prijs\n1,50\n2,25\n', 'a.tsv'), [CsvDelimiter.tab, CsvDelimiter.comma]);
    });

    test('only the start of a file is read, and its cut line left out', () {
      final text = 'a;b\n${'1;2\n' * 20000}${'x,y,z\n' * 50000}';
      expect(found(text), [CsvDelimiter.semicolon]);
    });
  });

  group('fields', () {
    test('numbers, dates and booleans only where nothing of the text is lost', () {
      expect(_row('12.5,-3,1e3,0.5,123456789012345'), const [
        NumberValue(12.5), NumberValue(-3), NumberValue(1000), NumberValue(0.5), NumberValue(123456789012345), //
      ]);
      expect(_row('2024-02-29,2024-02-29T12:30:00,TRUE,FALSE'), [
        DateValue.of(2024, 2, 29), DateValue.of(2024, 2, 29, 45000), const BooleanValue(true), //
        const BooleanValue(false),
      ]);
      for (final text in [
        '007',
        '1234567890123456',
        '+45',
        '1/2/24',
        '2023-02-29',
        '1e999',
        'NaN',
        'true',
        ' 5',
        '50%',
      ]) {
        expect(_row(text), [TextValue(text)], reason: text);
      }
    });

    test('a formula is text, and Noted\'s guard goes', () {
      expect(_row('=1+1'), const [TextValue('=1+1')]);
      expect(_row("'=1+1,'-5,'@a,'+1,''x,'Twas"), const [
        TextValue('=1+1'), TextValue('-5'), TextValue('@a'), TextValue('+1'), TextValue("'x"), TextValue("'Twas"), //
      ]);
    });

    test('empty fields and lines stay blank and keep their place', () {
      final data = sheetDataOf(importSheet('a.csv', utf8.encode('a,,b\n\n,,c\n')));
      expect(data.filled, 3);
      expect(sheetContent(data, 'C1'), const TextValue('b'));
      expect(sheetContent(data, 'C3'), const TextValue('c'));
    });

    test('bytes that aren\'t UTF-8 are read as Western European, which is no loss', () {
      final made = importSheet('a.csv', [0x61, 0x2C, 0xE9]);
      expect(sheetContent(sheetDataOf(made), 'B1'), const TextValue('é'));
      expect(made.report, isEmpty);
      expect(importSheet('a.csv', utf8.encode('é')).report, isEmpty);
    });

    test('the chosen delimiter is the one used', () {
      expect(_row('1,5;2,5', delimiter: CsvDelimiter.comma), const [NumberValue(1), TextValue('5;2'), NumberValue(5)]);
      expect(_row('1,5;2,5', delimiter: CsvDelimiter.semicolon), const [TextValue('1,5'), TextValue('2,5')]);
    });
  });

  group('fixtures', () {
    SheetData read(String name) => sheetDataOf(importSheet(name, sheetFixture(name)));

    test('bom.csv', () {
      final data = read('bom.csv');
      expect(sheetContent(data, 'A1'), const TextValue('id'));
      expect(sheetContent(data, 'B2'), const TextValue('café'));
      expect(data.sheets.single.usedRows, 3);
    });

    test('quoted.csv', () {
      final data = read('quoted.csv');
      expect(sheetContent(data, 'B2'), const TextValue('air, water'));
      expect(sheetContent(data, 'B3'), const TextValue('a "quote"'));
      expect((data.sheets.single.usedRows, data.sheets.single.usedColumns), (3, 3));
    });

    test('multiline.csv', () {
      final data = read('multiline.csv');
      expect(sheetContent(data, 'B2'), const TextValue('first\nsecond'));
      expect((data.sheets.single.usedRows, data.sheets.single.usedColumns), (3, 2));
    });

    test('semicolon.csv', () {
      expect(csvDelimiters('semicolon.csv', sheetFixture('semicolon.csv')), [CsvDelimiter.semicolon]);
      final data = read('semicolon.csv');
      expect(sheetContent(data, 'B2'), const TextValue('semi;colon'));
      expect(sheetContent(data, 'C2'), const NumberValue(2.5));
      expect(sheetContent(data, 'C3'), const NumberValue(3.25));
      expect((data.sheets.single.usedRows, data.sheets.single.usedColumns), (3, 3));
    });

    test('50,000 rows', () {
      // As `50k.csv` of the fixtures: the readings go 1 to 99 and 0 again.
      final text = StringBuffer('row,reading\r\n');
      for (var i = 1; i <= 50000; i++) {
        text.write('$i,${i % 100}\r\n');
      }
      final data = sheetDataOf(importSheet('50k.csv', utf8.encode('$text')));
      final sheet = data.sheets.single;
      expect(data.filled, 100002);
      expect(sheet.cellAt(1, 0)!.content, const NumberValue(1));
      expect(sheet.cellAt(50000, 0)!.content, const NumberValue(50000));
      var sum = 0.0;
      for (var row = 1; row <= 50000; row++) {
        sum += (sheet.cellAt(row, 1)!.content! as NumberValue).value;
      }
      expect(sum, 2475000);
    });
  });

  group('caps: no box, and the limit named', () {
    test('filled cells', () {
      const caps = SheetLimits(cells: 4);
      expect(sheetDataOf(importSheet('a.csv', utf8.encode('1,2\n3,4\n'), caps: caps)).filled, 4);
      final over = importSheet('a.csv', utf8.encode('1,2\n3,4\n5'), caps: caps);
      expect(over.file, isNull);
      expect(over.error, 'has more than 4 filled cells. A Sheet box holds 4 filled cells');
    });

    test('the box\'s own caps', () {
      final cells = importSheet('a.csv', utf8.encode('1,2,3,4,5,6,7,8\n' * 15001));
      expect(cells.file, isNull);
      expect(cells.error, 'has more than 120,000 filled cells. A Sheet box holds 120,000 filled cells');
      final data = importSheet('a.csv', utf8.encode('${'x' * 30000}\n' * 80));
      expect(data.file, isNull);
      expect(data.error, 'has too much data. A Sheet box holds 2 MB of data');
      final long = importSheet('a.csv', utf8.encode('a,${'x' * 32768}'));
      expect(long.file, isNull);
      expect(long.error, "has a longer text in 'Sheet 1'!B1. A cell holds 32,767 characters");
    });

    test('nothing in it', () {
      for (final text in ['', '\n\n', ',,\n', '\ufeff']) {
        expect(importSheet('a.csv', utf8.encode(text)).error, 'has nothing to import', reason: text);
      }
    });
  });

  test('Noted\'s CSV export reads back the same', () {
    final builder = SheetBuilder()..startSheet('Sheet 1');
    final cells = <(int, int), CellContent>{
      (0, 0): const TextValue('=HYPERLINK("x")'),
      (0, 1): const TextValue("'quoted"),
      (0, 2): const TextValue('-5'),
      (1, 0): const TextValue('a, "b"\nc'),
      (1, 2): const NumberValue(-5),
      (4, 1): DateValue.of(2024, 2, 29)!,
      (5, 0): DateValue.of(2024, 2, 29, 60)!,
      (5, 1): const BooleanValue(false),
      (5, 2): const NumberValue(0.1),
      (6, 0): const TextValue('007'),
    };
    cells.forEach((place, content) => builder.addCell(place.$1, place.$2, content));
    final data = (builder.finish() as SheetBuilt).data;
    final back = sheetDataOf(importSheet('x.csv', sheetToCsv(data, 0, sheetResults(data)).bytes!));
    final read = <(int, int), CellContent>{};
    back.sheets.single.visitStored((row, column, cell) => read[(row, column)] = cell.content!);
    expect(read, cells);
  });
}
