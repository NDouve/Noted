// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/src/model/dbf_reader.dart';

import 'reader_support.dart';

/// The text of the only value of a table.
String valueOf(String type, List<int> raw, {int language = 0, String? cpg}) => readDbf(
  'T.dbf',
  buildDbf(
    [(name: 'A', type: type, length: raw.length)],
    [
      [raw],
    ],
    language: language,
  ),
  cpgFile: 'T.cpg',
  cpg: cpg == null ? null : utf8.encode(cpg),
).valueOf(0, 0);

void main() {
  test('each field type as text', () {
    List<int> bytes(void Function(ByteData) write, [int length = 8]) {
      final data = ByteData(length);
      write(data);
      return data.buffer.asUint8List();
    }

    const little = Endian.little;
    final cases = <(String, List<int>, String)>[
      ('C', utf8.encode('  a b  '), '  a b'),
      ('C', [0x61, 0, 0x62], 'a'),
      ('C', [0x61, 7, 0x62], 'a b'),
      ('N', utf8.encode('   12.50'), '12.50'),
      ('N', utf8.encode('*****'), ''),
      ('F', utf8.encode(' 1.5e+003'), '1.5e+003'),
      ('L', utf8.encode('T'), 'Yes'),
      ('L', utf8.encode('n'), 'No'),
      ('L', utf8.encode('?'), ''),
      ('D', utf8.encode('20261224'), '2026-12-24'),
      ('D', utf8.encode('00000000'), ''),
      ('D', utf8.encode('Dec 2026'), 'Dec 2026'),
      ('I', bytes((d) => d.setInt32(0, -7, little), 4), '-7'),
      ('O', bytes((d) => d.setFloat64(0, 2.5, little)), '2.5'),
      ('O', bytes((d) => d.setFloat64(0, double.nan, little)), ''),
      (
        '@',
        bytes(
          (d) => d
            ..setInt32(0, 2440588, little)
            ..setInt32(4, 3661000, little),
        ),
        '1970-01-01 01:01:01',
      ),
      ('@', Uint8List(8), ''),
      ('@', bytes((d) => d.setInt32(0, 0x7FFFFFFF, little)), ''),
      ('M', utf8.encode('        12'), '        12'),
    ];
    for (final (type, raw, text) in cases) {
      expect(valueOf(type, raw), text, reason: '$type $raw');
    }
  });

  test('the types of fields, and names that repeat or are empty', () {
    final head = readDbf(
      'T.dbf',
      buildDbf([
        for (final (name, type, length) in [
          ('A', 'C', 1), ('A', 'N', 1), ('', 'L', 1), ('D', 'D', 8), ('E', 'I', 4), ('F', '@', 8), ('G', 'M', 10), //
        ])
          (name: name, type: type, length: length),
      ], []),
    ).head;
    expect(head.fields, [
      (name: 'A', type: MapFieldType.text),
      (name: 'A 2', type: MapFieldType.number),
      (name: 'Field 3', type: MapFieldType.yesNo),
      (name: 'D', type: MapFieldType.date),
      (name: 'E', type: MapFieldType.number),
      (name: 'F', type: MapFieldType.date),
      (name: 'G', type: MapFieldType.text),
    ]);
  });

  group('fields that hold bytes are left out by name', () {
    // The columns between two that are read, each with bytes that aren't text.
    void leftOut(List<(String, int)> types, {required int version}) {
      final table = buildDbf(
        [
          (name: 'FIRST', type: 'C', length: 5),
          for (final (type, length) in types) (name: 'X$type$length', type: type, length: length),
          (name: 'LAST', type: 'N', length: 3),
        ],
        [
          [
            'one',
            for (final (_, length) in types) [for (var i = 0; i < length; i++) 0x90 + i],
            '7',
          ],
        ],
        version: version,
      );
      final shapes = [pointShape(1, 2)];
      final parts = partsOf(buildShp(1, shapes), shx: buildShx(1, shapes), dbf: table);
      final features = readShapefile(parts, MapLimits.desktop, projector: null);
      expect([for (final field in features.fields) field.name], ['FIRST', 'LAST']);
      expect([features.values.valueOf(0, 0), features.values.valueOf(0, 1)], ['one', '7']);
      final note = features.notes.single;
      expect((note.note, note.count), (MapNote.binaryFields, types.length));
      expect(note.names, [for (final (type, length) in types) 'X$type$length']);
      expect(readShapefileHead(parts, MapLimits.desktop).fields, features.fields);
    }

    test('in each of FoxPro’s versions', () {
      for (final version in [0x30, 0x31, 0x32]) {
        leftOut([
          ('B', 8), ('T', 8), ('Y', 8), ('M', 4), ('G', 4), ('P', 4), ('W', 4), ('Q', 9), ('V', 9), ('0', 1), ('Z', 2), //
        ], version: version);
      }
    });

    test('in dBASE tables', () {
      leftOut([('B', 8), ('T', 8), ('Y', 8), ('M', 4), ('G', 4), ('+', 4), ('I', 2), ('O', 4), ('@', 4)], version: 3);
    });

    test('but FoxPro’s own column, which no user made, without a name', () {
      const columns = [
        (name: 'FIRST', type: 'C', length: 5),
        (name: '_NullFlags', type: '0', length: 2),
        (name: 'LAST', type: 'N', length: 3),
      ];
      const rows = [
        [
          'one',
          [0x90, 0x91],
          '7',
        ],
      ];
      for (final version in [0x30, 0x31, 0x32, 3]) {
        // The flags of the second column.
        final table = changed(buildDbf(columns, rows, version: version), (d) => d.setUint8(32 + 32 + 18, 1));
        final values = readDbf('T.dbf', table);
        expect([for (final field in values.head.fields) field.name], ['FIRST', 'LAST']);
        expect([values.valueOf(0, 0), values.valueOf(0, 1)], ['one', '7']);
        // That byte says nothing in a dBASE table.
        expect(values.head.leftOut, version == 3 ? ['_NullFlags'] : isEmpty, reason: '$version');
      }
      // Nor does it hide a column that is read.
      final text = changed(buildDbf(columns, rows), (d) => d.setUint8(32 + 18, 1));
      expect(readDbf('T.dbf', text).head.fields.first.name, 'FIRST');
    });

    test('and so is FoxPro’s text that is marked as bytes', () {
      final table = buildDbf([(name: 'A', type: 'C', length: 1)], [], version: 0x30);
      expect(readDbf('T.dbf', table).head.leftOut, isEmpty);
      expect(readDbf('T.dbf', changed(table, (d) => d.setUint8(50, 4))).head.leftOut, ['A']);
    });
  });

  group('a code page that is read as far as it is ASCII', () {
    test('by the language byte and by the .cpg', () {
      for (final language in [0x01, 0x02, 0x26, 0x7D, 0x7E, 0xC8, 0xC9]) {
        expect(valueOf('C', utf8.encode('Main St'), language: language), 'Main St', reason: '$language');
      }
      for (final cpg in ['437', 'CP850', 'IBM866', 'OEM 852', 'windows-1251', 'ISO-8859-2', '885915', '28597']) {
        expect(valueOf('C', utf8.encode('Main St'), cpg: cpg), 'Main St', reason: cpg);
      }
    });

    test('is refused by name for any other text', () {
      final cases = <(String Function(), String)>[
        (() => valueOf('C', [0x61, 0x82], language: 1), 'code page 437'),
        (() => valueOf('N', [0x31, 0x82], language: 2), 'code page 850'),
        (() => valueOf('C', [0xE0], language: 0x7D), 'code page 1255'),
        (() => valueOf('C', [0xE0], language: 0x7E), 'code page 1256'),
        (() => valueOf('C', [0x82], cpg: 'CP866'), 'code page 866'),
        (() => valueOf('C', [0xFF], cpg: '28592'), 'ISO 8859-2'),
      ];
      for (final (read, page) in cases) {
        expect(read, refuses(MapFileProblem.unsupported, 'T.dbf has text in $page that isn’t plain ASCII'));
      }
    });

    test('is refused for a field’s name, from the header alone', () {
      final table = buildDbf([(name: 'N\u0082', type: 'C', length: 1)], [], language: 1);
      expect(() => readDbfHead('T.dbf', table, table.length), refuses(MapFileProblem.unsupported, 'code page 437'));
    });

    test('is read when the other bytes aren’t text that shows', () {
      final table = buildDbf(
        [(name: 'A', type: 'C', length: 3), (name: 'I', type: 'I', length: 4), (name: 'Y', type: 'Y', length: 8)],
        [
          [
            [0x61, 0, 0x82],
            [0xFE, 0xFF, 0xFF, 0xFF],
            List.filled(8, 0x82),
          ],
          [
            null,
            [0x82],
            List.filled(4, 0x82),
            List.filled(8, 0x82),
          ],
        ],
        language: 1,
      );
      final values = readDbf('T.dbf', table);
      expect([values.valueOf(0, 0), values.valueOf(0, 1), values.valueOf(1, 0)], ['a', '-2', '']);
    });

    test('is looked through once', () {
      final table = textTable(List.filled(1000, 'Main St'), language: 1);
      final meter = MapReadMeter();
      readDbf('T.dbf', table, meter: meter);
      expect(meter.steps, inInclusiveRange(1000 * 20, table.length + 1000));
    });
  });

  group('text', () {
    test('by the .cpg, then the language byte, then Windows-1252', () {
      const euro = [0x80], eAcute = [0xC3, 0xA9];
      expect(valueOf('C', euro), '€');
      expect(valueOf('C', eAcute), 'Ã©');
      expect(valueOf('C', euro, language: 0x57), '€');
      for (final cpg in ['UTF-8', '\uFEFFutf8\r\n', '65001']) {
        expect(valueOf('C', eAcute, language: 1, cpg: cpg), 'é', reason: cpg);
      }
      for (final cpg in ['1252', 'ANSI 1252', 'CP1252', 'windows-1252', ' ']) {
        expect(valueOf('C', euro, cpg: cpg), '€', reason: cpg);
      }
      for (final cpg in ['ISO-8859-1', '88591', 'Latin1']) {
        expect(valueOf('C', [0xE9, 0x80], cpg: cpg), 'é', reason: cpg);
      }
    });

    test('another encoding is refused by name', () {
      // Not on the list of those that are read when they hold only ASCII.
      for (final (language, name) in [(0x13, '932'), (0x4D, '936'), (0x04, 'Macintosh'), (0x96, 'Macintosh')]) {
        expect(
          () => valueOf('C', utf8.encode('a'), language: language),
          refuses(MapFileProblem.unsupported, 'T.dbf has text in code page $name'),
        );
      }
      for (final cpg in ['864', '932', 'ISO-8859-12', 'KOI8-R', 'UTF-16']) {
        expect(
          () => valueOf('C', utf8.encode('a'), cpg: cpg),
          refuses(MapFileProblem.unsupported, 'T.cpg names the text encoding “$cpg”'),
        );
      }
      expect(() => valueOf('C', [1], language: 0xF0), refuses(MapFileProblem.unsupported, 'language code 240'));
      expect(
        () => valueOf('C', [1], cpg: 'Shift_JIS'),
        refuses(MapFileProblem.unsupported, 'T.cpg names the text encoding “Shift_JIS”'),
      );
      expect(() => valueOf('C', [1], cpg: 'x' * 1025), refuses(MapFileProblem.tooLarge, 'T.cpg'));
    });

    test('in the wrong encoding, or cut inside a character, is shown as far as it goes', () {
      expect(valueOf('C', [0x61, 0xE9, 0x62], cpg: 'UTF-8'), 'a\uFFFDb');
      expect(valueOf('C', [0x61, 0xE6, 0xB0], cpg: 'UTF-8'), 'a\uFFFD');
    });
  });

  test('a value that isn’t there is empty', () {
    final table = readDbf('T.dbf', textTable(['a']));
    expect([table.valueOf(-1, 0), table.valueOf(1, 0), table.valueOf(0, -1), table.valueOf(0, 1)], everyElement(''));
  });

  test('a table that is a view of a zip doesn’t hold the zip', () {
    final table = textTable(['a']);
    final zip = Uint8List(100000)..setAll(50, table);
    final values = readDbf('T.dbf', Uint8List.sublistView(zip, 50, 50 + table.length));
    zip.fillRange(0, zip.length, 0);
    expect(values.valueOf(0, 0), 'a');
    expect(values.heldBytes, table.length);
  });

  group('damage', () {
    final table = textTable(['one', 'two']);
    const little = Endian.little;
    final cases = <String, (Uint8List, String)>{
      'the version': (changed(table, (d) => d.setUint8(0, 0x99)), 'isn’t a dBASE table'),
      '2^31 rows': (changed(table, (d) => d.setUint32(4, 0x80000000, little)), 'ends before the 2,147,483,648 rows'),
      'a row too many': (changed(table, (d) => d.setUint32(4, 3, little)), 'ends before the 3 rows'),
      'a row too few': (changed(table, (d) => d.setUint32(4, 1, little)), 'has more in it than the 1 rows'),
      'a header length of zero': (changed(table, (d) => d.setUint16(8, 0, little)), 'a header that can’t be right'),
      'a header length past the end': (
        changed(table, (d) => d.setUint16(8, 0xFFFF, little)),
        'a header that can’t be right',
      ),
      'a header length too short': (changed(table, (d) => d.setUint16(8, 64, little)), 'without an end'),
      'a header length into the rows': (
        changed(
          table,
          (d) => d
            ..setUint16(8, 66, little)
            ..setUint32(4, 1, little),
        ),
        'a header that can’t be right',
      ),
      'a row length of zero': (changed(table, (d) => d.setUint16(10, 0, little)), 'a header that can’t be right'),
      'a row length too short': (changed(table, (d) => d.setUint16(10, 20, little)), 'longer than its rows'),
      'a row length too long': (
        changed(
          table,
          (d) => d
            ..setUint16(10, 42, little)
            ..setUint32(4, 1, little),
        ),
        'longer than its fields',
      ),
      'a field length': (changed(table, (d) => d.setUint8(48, 21)), 'longer than its rows'),
      'no end of the fields': (changed(table, (d) => d.setUint8(64, 1)), 'without an end'),
      'a row that isn’t one': (changed(table, (d) => d.setUint8(65, 0x41)), 'a row that doesn’t start as one'),
    };
    for (final MapEntry(key: name, value: (bytes, text)) in cases.entries) {
      test(name, () => expect(() => readDbf('T.dbf', bytes), refuses(MapFileProblem.damaged, text)));
    }

    test('cut anywhere', () {
      for (var length = 0; length < table.length; length++) {
        expect(
          () => readDbf('T.dbf', Uint8List.fromList(Uint8List.sublistView(table, 0, length))),
          refuses(MapFileProblem.damaged, 'T.dbf'),
          reason: '$length',
        );
      }
    });

    test('an end mark after the rows is fine', () {
      expect(readDbf('T.dbf', Uint8List.fromList([...table, 0x1A])).head.rows, 2);
    });

    test('a dBASE 7 table is refused by its name', () {
      expect(
        () => readDbf('T.dbf', changed(table, (d) => d.setUint8(0, 4))),
        refuses(MapFileProblem.unsupported, 'dBASE 7'),
      );
    });
  });

  test('255 fields are read, and one more is refused', () {
    Uint8List wide(int count) => buildDbf([for (var i = 0; i < count; i++) (name: 'F$i', type: 'C', length: 1)], []);
    final most = wide(255);
    expect(readDbf('T.dbf', most).head.fields, hasLength(255));
    expect(most.length, lessThanOrEqualTo(DbfHead.mostBytes));
    expect(() => readDbf('T.dbf', wide(256)), refuses(MapFileProblem.tooLarge, 'more than 255 fields'));
  });
}
