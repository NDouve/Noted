// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';

import 'report_test_support.dart';

void main() {
  group('fields', () {
    test('every line ending ends a row, and the last one needs none', () async {
      for (final end in ['\n', '\r\n', '\r']) {
        for (final tail in ['', end]) {
          final table = await csv('a,b${end}1,2${end}3,4$tail');
          expect(namesOf(table), ['a', 'b']);
          expect(cellsOf(table), [
            ['1', '2'],
            ['3', '4'],
          ]);
          // Here a line break read twice would be a row.
          expect((await csv('a${end}1${end}2$tail')).rowCount, 2);
        }
      }
    });

    test('a quoted field keeps delimiters, line breaks and doubled quotes', () async {
      final table = await csv('a,b\r\n"x,y","1\r\n2\n3"\r\n"say ""hi""",""""\r\n"",z');
      expect(cellsOf(table), [
        ['x,y', '1\r\n2\n3'],
        ['say "hi"', '"'],
        ['', 'z'],
      ]);
    });

    test('space is text, and a quote inside a field is itself', () async {
      expect(cellsOf(await csv('a,b\n x , "y"\n5" pipe,z')), [
        [' x ', ' "y"'],
        ['5" pipe', 'z'],
      ]);
    });

    test('a short row lacks cells, and a long one adds a column without a name', () async {
      final table = await csv('a,b\n1\n1,2,3\n1,');
      expect(table.columns, const [TableColumn('a'), TableColumn('b'), TableColumn('')]);
      expect(cellsOf(table), [
        ['1', null, null],
        ['1', '2', '3'],
        ['1', '', null],
      ]);
    });

    test('a row whose fields are all empty is skipped', () async {
      expect((await csv('\n\na,b\n\n1,2\n\n')).rowCount, 1);
      final table = await csv(';\nn;v\na;1\nb;2\n;\n"";""\n;\n');
      expect(namesOf(table), ['n', 'v']);
      expect(cellsOf(table), [
        ['a', '1'],
        ['b', '2'],
      ]);
      // A skipped row doesn't widen the table.
      expect((await csv('a,b\n1,2\n,,,\n')).columns, hasLength(2));
      expect((await csv('a,b\n ,\n,0')).rowCount, 2);
    });

    test('in one column a blank line is skipped, and a quoted empty field is a row', () async {
      expect(cellsOf(await csv('a\n1\n\n""\n2\n\n')), [
        ['1'],
        [''],
        ['2'],
      ]);
    });

    test('a header can repeat, be blank or be missing', () async {
      expect((await csv('x,x,,\n1,2,3,4')).columns, const [
        TableColumn('x', 0, 2),
        TableColumn('x', 1, 2),
        TableColumn('', 0, 2),
        TableColumn('', 1, 2),
      ]);
      final table = await csv('x,y\n1,2', hasHeader: false);
      expect(namesOf(table), ['A', 'B']);
      expect(cellsOf(table), [
        ['x', 'y'],
        ['1', '2'],
      ]);
    });

    test('an empty file is an empty table', () async {
      for (final content in ['', '\uFEFF', '\n\n']) {
        final table = await csv(content);
        expect((table.columns.length, table.rowCount, table.delimiter), (0, 0, DelimitedTable.noDelimiter));
      }
      expect((await csv('a,b\n')).rowCount, 0);
    });
  });

  group('delimiter', () {
    test('is found and reported', () async {
      expect((await csv('a,b\n1,2')).delimiter, ',');
      expect((await csv('a;b\n1;2')).delimiter, ';');
      expect((await csv('a\tb\n1\t2')).delimiter, '\t');
    });

    test('that isn\'t there leaves one column, whatever its values hold', () async {
      const contents = {
        'Betrag\n1,5\n2,25\n': ['1,5', '2,25'],
        '"a,b"\n"1,5"\n"x;y"\n': ['1,5', 'x;y'],
        'a\n1': ['1'],
      };
      for (final MapEntry(key: content, value: cells) in contents.entries) {
        final found = await csv(content);
        expect(found.delimiter, DelimitedTable.noDelimiter, reason: content);
        // What is stored reads the same table.
        for (final table in [found, await csv(content, delimiter: found.delimiter)]) {
          expect(table.columns, hasLength(1), reason: content);
          expect(cellsOf(table), [
            for (final cell in cells) [cell],
          ]);
        }
      }
      expect(await inferTypes(await csv('Betrag\n1,5\n2,25\n')), [text]);
    });

    test('of a damaged file is still found, so that the file is refused', () async {
      await expectLater(csv('a,"b\n1,2'), refuses(NoteCode.badFile, contains('never closed')));
      await expectLater(csv('a,b\n1,"2\n3,4'), refuses(NoteCode.badFile, contains('never closed')));
      expect(cellsOf(await csv('x;y,z\n"1",2')), [
        ['1', '2'],
      ]);
    });

    test('says whether a point can group thousands', () async {
      expect(await inferTypes(await csv('a;b\n1.234;1.234\n5.678;1.5')), [text, number]);
      expect(await inferTypes(await csv('n;v\na;950\nb;1.200\n')), [text, text]);
      expect(await inferTypes(await csv('a,b\n1.234,1\n5.678,2')), [number, integer]);
    });

    test('a decimal comma doesn\'t pass for one', () async {
      final table = await csv('a;b\n1,5;2,5\n3,5;4,5');
      expect(table.delimiter, ';');
      expect(cellsOf(table).first, ['1,5', '2,5']);
      expect((await csv('1,5;2,5\n3,5;4,5', hasHeader: false)).delimiter, ';');
    });

    test('quoted text and a few odd rows don\'t decide it', () async {
      expect((await csv('a,b\n"1;2;3",x\n"1;2;3",y')).delimiter, ',');
      expect((await csv('a,b,c\n1,2,3;4\n1,2,3\n1,2,3')).delimiter, ',');
      expect((await csv('a;x,b\n1,2\n3,4')).delimiter, ',');
      expect((await csv('"a";"b"\n"1";"2"')).delimiter, ';');
    });

    test('is found in the first part of a long file', () async {
      // That part ends inside the third row, between its comma and semicolon.
      expect((await csv('a,b;c\n${'1,${'2' * 30000};3\n' * 3}')).delimiter, ';');
      // The first row alone is longer than that part.
      expect((await csv('a;${'n' * 70000}\n1;2')).delimiter, ';');
      expect((await csv('a;b\n${'1;2\n' * 40000}')).delimiter, ';');
    });

    test('that is stored isn\'t looked for again', () async {
      expect(namesOf(await csv('a;b,c\n1;2,3', delimiter: ',')), ['a;b', 'c']);
      await expectLater(DelimitedTable.parse(Uint8List(0), delimiter: '|'), throwsArgumentError);
    });
  });

  group('text', () {
    test('a byte order mark is dropped at the start and kept elsewhere', () async {
      final table = await csv('\uFEFFa,b\n\uFEFFx,\uFEFF\uFEFFy');
      expect(namesOf(table), ['a', 'b']);
      expect(cellsOf(table).single, ['\uFEFFx', '\uFEFF\uFEFFy']);
    });

    test('text beyond ASCII comes through', () async {
      expect(cellsOf(await csv('a,b\n"Zürich ""☃""",\u{1F600}')).single, ['Zürich "☃"', '\u{1F600}']);
    });

    test('bytes that aren\'t UTF-8 are refused with their line', () async {
      const sentence = 'Line 2: the text isn\'t UTF-8. Save the file as UTF-8 and pick it again.';
      for (final bad in [
        [0xFC], // Latin-1
        [0xC3], // cut off
        [0xC0, 0xAF], // overlong
        [0xED, 0xA0, 0x80], // half of a pair
      ]) {
        final bytes = Uint8List.fromList([...'a,b\nx'.codeUnits, ...bad, ...',y\n'.codeUnits]);
        await expectLater(DelimitedTable.parse(bytes), refuses(NoteCode.badFile, sentence));
      }
    });

    test('a quote that isn\'t closed, or has text behind it, is refused', () async {
      await expectLater(
        csv('a,b\n1,"2\n3,4\n'),
        refuses(NoteCode.badFile, 'Line 2: a quotation mark is opened and never closed.'),
      );
      await expectLater(
        csv('a,b\r\n1,2\r\n"3"x,4'),
        refuses(NoteCode.badFile, 'Line 3: there is text behind a closing quotation mark.'),
      );
    });
  });

  group('caps', () {
    const small = ReportLimits(fileBytes: 60, rows: 3, fields: 4, cells: 8);

    test('each is refused in a sentence', () async {
      await expectLater(csv('x' * 61, limits: small), refuses(NoteCode.tooLarge, 'The file is larger than 0 MB.'));
      await expectLater(
        csv('a,b\n1,2\n1,2\n1,2\n1,2', limits: small),
        refuses(NoteCode.tooLarge, 'The source has more than 3 rows.'),
      );
      await expectLater(
        csv('a,b\n1,2,3,4,5', limits: small),
        refuses(NoteCode.tooLarge, 'The source has more than 4 columns.'),
      );
      await expectLater(
        csv('a,b,c\n1,2,3\n1,2,3\n1', limits: small),
        refuses(NoteCode.tooLarge, 'The source has more than 8 cells.'),
      );
    });

    test('a table at the caps is read; its header is no row', () async {
      expect((await csv('a,b\n1,2\n1,2\n1,2', limits: small)).rowCount, 3);
      expect((await csv('a,b\n1,2\n1,2\n1,2\n,\n,', limits: small)).rowCount, 3);
      expect((await csv('a,b,c,d\n1,2,3,4\n1,2,3,4', limits: small)).columns, hasLength(4));
    });

    test('one long row makes all rows long', () async {
      await expectLater(
        csv('a\n1\n1\n1,2,3', delimiter: ',', limits: small),
        refuses(NoteCode.tooLarge, contains('8 cells')),
      );
    });

    test('the file is refused before a byte of it is read', () async {
      final token = RunToken();
      final bytes = Uint8List(20 * ReportLimits.megabyte + 1);
      await expectLater(
        DelimitedTable.parse(bytes, token: token),
        refuses(NoteCode.tooLarge, 'The file is larger than 20 MB.'),
      );
      expect(token.work, 0);
    });

    test('a header of millions of columns stops at the cap', () async {
      final token = RunToken();
      final bytes = Uint8List(20 * ReportLimits.megabyte)..fillRange(0, 20 * ReportLimits.megabyte, 0x2C);
      await expectLater(
        DelimitedTable.parse(bytes, token: token),
        refuses(NoteCode.tooLarge, 'The source has more than 200 columns.'),
      );
      expect(token.pauses, 0);
    });

    test('a line of 20 MB is one value, and no number', () async {
      final bytes = Uint8List(20 * ReportLimits.megabyte)..fillRange(0, 20 * ReportLimits.megabyte, 0x31);
      final table = (await DelimitedTable.parse(bytes, hasHeader: false))!;
      expect(table.valueAt(0, 0), hasLength(bytes.length));
      expect(await inferTypes(table), [text]);
      expect(convertValue(number, table.valueAt(0, 0)), isA<DataFault>());
    });
  });

  test('a cancelled run gives nothing, and stops at its next pause', () async {
    final bytes = bytesOf('a,b\n${'1,2\n' * 300000}');
    final limits = ReportLimits(rows: 1 << 20, cells: 1 << 22);
    final whole = RunToken();
    expect((await DelimitedTable.parse(bytes, token: whole, limits: limits))!.rowCount, 300000);
    expect(whole.work, bytes.length);
    expect(whole.pauses, bytes.length ~/ ReportLimits.bytesPerSlice);

    final token = RunToken();
    final run = DelimitedTable.parse(bytes, token: token, limits: limits);
    token.cancel();
    expect(await run, isNull);
    expect((token.pauses, token.work), (1, ReportLimits.bytesPerSlice));

    final early = RunToken()..cancel();
    expect(await DelimitedTable.parse(bytes, token: early, limits: limits), isNull);
    expect(early.work, 0);
  });
}
