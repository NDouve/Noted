// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The number formats of an `.xlsx` brought in as a table or as an image (M-6):
// dates, times, percentages and leading zeros are as the workbook shows them,
// and a format that isn't applied is named.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/import/convert.dart';
import 'package:noted/src/import/import_format.dart';
import 'package:noted/src/import/import_limits.dart';

import 'support/xlsx_builder.dart';

/// What one row of numbers, each with its format's code, becomes.
typedef _Row = ({List<String> table, List<String> image, List<String> notices});

void main() {
  _Row read(Uint8List bytes) {
    final notes = convertToNotesNow(ImportFormat.sheet, 'x.xlsx', bytes, ImportLimits.desktop);
    final sheets = convertToSheetsNow(ImportFormat.sheet, 'x.xlsx', bytes, ImportLimits.desktop);
    expect(notes.error, isNull);
    expect(sheets.error, isNull);
    final table = notes.boxes.single.lastWhere((b) => b['type'] == 'table');
    String text(Object? cell) {
      final paragraph = ((cell! as Map)['children'] as List).single as Map;
      return [for (final run in (paragraph['data'] as Map)['delta'] as List) (run as Map)['insert']].join();
    }

    return (
      table: [for (final cell in table['children']! as List) text(cell)],
      image: sheets.sheets.single.rows.single,
      notices: [...notes.notices, '|', ...sheets.notices],
    );
  }

  _Row row(List<(String, String)> cells, {bool date1904 = false}) => read(
    buildWorkbook(
      [
        sheetXml('<row r="1">${[for (final (i, (value, _)) in cells.indexed) '<c s="${i + 1}"><v>$value</v></c>'].join()}</row>'),
      ],
      styles: stylesOf([for (final (_, code) in cells) code]),
      date1904: date1904,
    ),
  );

  test('dates, times, percentages and leading zeros are as the workbook shows them', () {
    final r = row([
      ('46095', 'm/d/yyyy'),
      ('46095.64583333334', 'm/d/yyyy h:mm'),
      ('0.6458333333333334', 'h:mm'),
      ('0.6458333333333334', 'h:mm:ss AM/PM'),
      ('46095.64583333334', '[\$-409]h:mm AM/PM;@'),
      ('1.25', '[h]:mm'),
      ('0.0520833333333333', '[mm]:ss'),
      ('0.125', '0.0%'),
      ('1234', '00000'),
      ('5551234', '000-0000'),
    ]);
    const shown = [
      '2026-03-14', '2026-03-14 15:30:00', '15:30', '15:30:00', '15:30', '30:00', '75:00', //
      '12.5%', '01234', '555-1234',
    ];
    expect(r.table, shown);
    expect(r.image, shown);
    expect(r.notices, ['|']);
  });

  group('fractions of a second are left out, and the notice says so:', () {
    void isNamed(_Row r, List<String> shown) {
      const notice = 'Noted left out fractions of a second from "x.xlsx".';
      expect(r.table, shown);
      expect(r.image, shown);
      expect(r.notices, [notice, '|', notice]);
    }

    _Row spelled(String text) =>
        read(buildWorkbook([sheetXml('<row r="1"><c t="d"><v>$text</v></c><c><v>1</v></c></row>')]));

    test('a date the file spells out', () {
      isNamed(spelled('2026-03-14T15:30:01.900Z'), ['2026-03-14 15:30:01', '1']);
    });

    // The file's own digits: no rounding to allow for.
    for (final digits in ['001', '002', '000001', '0' * 400 + '1']) {
      test('a date the file spells out, however small the fraction: .${digits.length > 9 ? '0…1' : digits}', () {
        isNamed(spelled('2026-03-14T15:30:01.${digits}Z'), ['2026-03-14 15:30:01', '1']);
      });
    }

    test('a date that is a number', () {
      isNamed(row([('${46095 + 55801.4 / 86400}', 'yyyy-mm-dd hh:mm:ss')]), ['2026-03-14 15:30:01']);
    });

    test('a time that is a number', () {
      isNamed(row([('${55801.4 / 86400}', 'h:mm:ss')]), ['15:30:01']);
    });

    test('and says nothing where there are none', () {
      expect(spelled('2026-03-14T15:30:01.000Z').notices, ['|']);
      expect(row([('${46095 + 55801 / 86400}', 'yyyy-mm-dd hh:mm:ss'), ('${55801 / 86400}', 'h:mm:ss')]).notices, ['|']);
      // Not read as a date, so kept whole.
      final kept = spelled('14 March 15:30:01.900');
      expect(kept.table.first, '14 March 15:30:01.900');
      expect(kept.notices, ['|']);
    });
  });

  test('a date in a layout of its own is a date, and one that counts from 1904 too', () {
    expect(row([('46095', 'mmm-yy'), ('46095.5', 'dddd d mmmm')]).table, ['2026-03-14', '2026-03-14 12:00:00']);
    expect(row([('44633', 'yyyy-mm-dd')], date1904: true).table, ['2026-03-14']);
  });

  test('the formats of Excel that a file only numbers', () {
    final r = read(
      buildWorkbook(
        [sheetXml('<row r="1"><c s="1"><v>46095</v></c><c s="2"><v>0.5</v></c><c s="3"><v>0.125</v></c></row>')],
        styles: '<cellXfs><xf/><xf numFmtId="14"/><xf numFmtId="20"/><xf numFmtId="10"/></cellXfs>',
      ),
    );
    expect(r.table, ['2026-03-14', '12:00', '12.50%']);
    expect(r.image, r.table);
  });

  test('a table keeps the numbers its formulas count, an image shows them; what is not applied is named', () {
    final r = row([
      ('1234.5', '#,##0.00'),
      ('3', '0'),
      ('0.5', '# ?/?'),
      ('-1', 'yyyy-mm-dd'),
      ('7', 'General'),
      ('8', '@'),
    ]);
    expect(r.table, ['1234.5', '3', '0.5', '-1', '7', '8']);
    expect(r.image, ['1,234.50', '3', '0.5', '-1', '7', '8']);
    expect(r.notices, [
      '"x.xlsx": number formats not applied (#,##0.00; # ?/?; yyyy-mm-dd).',
      '|',
      '"x.xlsx": number formats not applied (# ?/?; yyyy-mm-dd).',
    ]);
  });

  test('many or long formats keep the notice short', () {
    final long = '# ?/? "${'x' * 100}"';
    final r = row([for (final code in [long, '# ??/??', '0E+0', '0.0E+0', '0.00E+0', '0.000E+0']) ('5.5', code)]);
    expect(
      r.notices.first,
      '"x.xlsx": number formats not applied (${long.substring(0, 40)}…; # ??/??; 0E+0; 0.0E+0; and 2 more).',
    );
  });

  test('formats that cannot be read leave the numbers, and are named', () {
    final r = read(
      buildWorkbook(
        [sheetXml('<row r="1"><c s="1"><v>46095</v></c><c><v>2</v></c></row>')],
        parts: {'xl/styles.xml': '<styleSheet><cellXfs>'},
      ),
    );
    expect(r.table, ['46095', '2']);
    expect(r.notices.first, '"x.xlsx": number formats not applied (one that can’t be read).');
  });
}
