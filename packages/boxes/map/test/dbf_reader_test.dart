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
          ('A', 'C', 1), ('A', 'N', 1), ('', 'L', 1), ('D', 'D', 8), ('E', 'I', 4), ('F', '@', 8), ('G', 'I', 3), //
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
      expect(
        () => valueOf('C', [1], language: 0x26),
        refuses(MapFileProblem.unsupported, 'T.dbf has text in code page 866'),
      );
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
