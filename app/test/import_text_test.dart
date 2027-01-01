// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/import/convert.dart';
import 'package:noted/src/import/csv_delimiter.dart';
import 'package:noted/src/import/csv_to_flow.dart';
import 'package:noted/src/import/import_format.dart';
import 'package:noted/src/import/import_limits.dart';
import 'package:noted/src/import/import_result.dart';
import 'package:noted/src/import/sheet_box_import.dart';

const _desktop = ImportLimits.desktop;

ConvertedNotes _import(ImportFormat format, String name, List<int> bytes) =>
    convertToNotesNow(format, name, Uint8List.fromList(bytes), _desktop);

/// The text of every block, table cells too, in the order of the note.
List<String> _texts(ConvertedNotes made) {
  expect(made.error, isNull);
  final out = <String>[];
  void visit(Map<String, Object?> block) {
    if ((block['data'] as Map?)?['delta'] case final List<Object?> delta) {
      out.add([for (final run in delta) (run! as Map)['insert']].join());
    }
    ((block['children'] as List?) ?? const []).cast<Map<String, Object?>>().forEach(visit);
  }

  for (final box in made.boxes) {
    box.forEach(visit);
  }
  return out;
}

/// [text] as UTF-16 with a byte order mark.
Uint8List _utf16(String text, Endian endian) {
  final data = ByteData(2 + text.length * 2)..setUint16(0, 0xFEFF, endian);
  for (var i = 0; i < text.length; i++) {
    data.setUint16(2 + i * 2, text.codeUnitAt(i), endian);
  }
  return data.buffer.asUint8List();
}

String _western(String name) => '"$name" isn\'t UTF-8: read as Western European. Check the accents.';

void main() {
  const files = [(ImportFormat.text, 'a.txt'), (ImportFormat.markdown, 'a.md'), (ImportFormat.csv, 'a.csv')];

  test('UTF-16 with a byte order mark is read as that', () {
    for (final endian in [Endian.little, Endian.big]) {
      for (final (format, name) in files) {
        final made = _import(format, name, _utf16('Müller 😀 Łódź', endian));
        expect(_texts(made), ['Müller 😀 Łódź'], reason: '$name $endian');
        expect(made.notices, isEmpty, reason: '$name $endian');
      }
    }
  });

  test('a table in UTF-16 is split, also as an image, a sheet and a flow', () {
    // Excel's "Unicode text". Its "ਊ" (0A0A) is no line break.
    const text = 'name\tstart\r\nMüllerਊ\t2026-12-01\r\n';
    for (final endian in [Endian.little, Endian.big]) {
      final bytes = _utf16(text, endian);
      expect(csvDelimiters('a.csv', bytes), [CsvDelimiter.tab]);
      expect(_texts(_import(ImportFormat.csv, 'a.csv', bytes)), ['name', 'Müllerਊ', 'start', '2026-12-01']);
      expect(convertToSheetsNow(ImportFormat.csv, 'a.csv', bytes, _desktop).sheets.single.rows, [
        ['name', 'start'],
        ['Müllerਊ', '2026-12-01'],
      ]);
      expect(csvFitsFlow('a.csv', bytes, _desktop), isTrue);
      expect(utf8.decode(csvToFlowFile('a.csv', bytes, _desktop).file!.bytes), contains('Müllerਊ'));
      final sheet = convertToSheetBoxNow(ImportFormat.csv, 'a.csv', bytes, _desktop);
      expect(utf8.decode(sheet.file!.bytes), contains('Müllerਊ'));
      expect(sheet.report, isEmpty);
    }
  });

  test('a long table in UTF-16 or Windows-1252 is split as a short one', () {
    final text = 'näme;start\n${'Zoë;2026-12-01\n' * 9000}';
    for (final bytes in [_utf16(text, Endian.little), latin1.encode(text), latin1.encode('x$text')]) {
      expect(csvDelimiters('a.csv', bytes), [CsvDelimiter.semicolon]);
      expect(convertToSheetsNow(ImportFormat.csv, 'a.csv', bytes, _desktop).sheets.single.rows[1], ['Zoë', '2026-12-01']);
    }
  });

  test('UTF-16 with half a character says what is shown for it', () {
    for (final endian in [Endian.little, Endian.big]) {
      for (final bytes in [_utf16('ab\ud83d', endian), [..._utf16('ab', endian), 0x41]]) {
        final made = _import(ImportFormat.text, 'a.txt', bytes);
        expect(_texts(made), ['ab\ufffd']);
        expect(made.notices, ['"a.txt": characters that can\'t be read are shown as \ufffd.']);
      }
    }
  });

  test('other bytes are Windows-1252, and that is said', () {
    final bytes = [...latin1.encode('Müller '), 0x80, 0x31, 0x20, 0x93, 0x61, 0x94, 0x20, 0x96, 0x20, 0x8A, 0x9F];
    for (final (format, name) in files) {
      final made = _import(format, name, bytes);
      expect(_texts(made), ['Müller €1 “a” – ŠŸ'], reason: name);
      expect(made.notices, [_western(name)], reason: name);
    }
    final image = convertToSheetsNow(ImportFormat.csv, 'a.csv', Uint8List.fromList(bytes), _desktop);
    expect(image.sheets.single.rows, [['Müller €1 “a” – ŠŸ']]);
    expect(image.notices, [_western('a.csv')]);
  });

  test('every byte of Windows-1252 gives a character', () {
    // The five it doesn't use too.
    final all = [for (var b = 0x80; b < 0x100; b++) b];
    final text = _texts(_import(ImportFormat.text, 'a.txt', all)).single;
    expect(text.length, 128);
    expect(text.runes.toSet().length, 128);
    expect(text, isNot(contains('\ufffd')));
  });

  test('two Windows-1252 letters that look like a UTF-8 one stay two', () {
    // „MENÜ“: 0xDC 0x93 is also U+0713.
    expect(_texts(_import(ImportFormat.text, 'a.txt', [0x84, 0x4D, 0x45, 0x4E, 0xDC, 0x93])), ['„MENÜ“']);
  });

  test('one bad byte in a UTF-8 file doesn\'t damage the rest', () {
    final made = _import(ImportFormat.text, 'a.txt', [...utf8.encode('Łódź 😀 '), 0xE9, ...utf8.encode('日本')]);
    expect(_texts(made), ['Łódź 😀 é日本']);
    expect(made.notices, [_western('a.txt')]);
    // With UTF-8's own mark, however few characters it has.
    expect(_texts(_import(ImportFormat.text, 'a.txt', [0xEF, 0xBB, 0xBF, 0x61, 0xE9])), ['aé']);
  });

  test('bytes that only look like UTF-8 are not', () {
    // Overlong, a surrogate, past U+10FFFF, cut short; after enough real ones.
    for (final bad in [
      [0xE0, 0x80, 0x80],
      [0xED, 0xA0, 0x80],
      [0xF0, 0x80, 0x80, 0x80],
      [0xF4, 0x90, 0x80, 0x80],
      [0xE2, 0x82],
    ]) {
      final text = _texts(_import(ImportFormat.text, 'a.txt', [...utf8.encode('Łódźłódź'), ...bad])).single;
      expect(text, startsWith('Łódźłódź'));
      expect(text.length, 8 + bad.length, reason: '$bad');
      expect(text, isNot(contains('\ufffd')));
    }
  });

  test('a file that isn\'t text is refused', () {
    final files = {
      'png': [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D],
      'utf-32': [0xFF, 0xFE, 0, 0, 0x61, 0, 0, 0],
      'utf-16 without a mark': [0xFC, 0, 0x61, 0],
      // Also valid UTF-8.
      'utf-16 without a mark, ascii': [0x41, 0, 0x42, 0],
      'utf-8 with a NUL': [...utf8.encode('Łódź'), 0, 0x78],
    };
    files.forEach((what, bytes) {
      final data = Uint8List.fromList(bytes);
      const error = 'is not a text file';
      for (final (format, name) in [
        (ImportFormat.text, 'a.txt'), (ImportFormat.markdown, 'a.md'), (ImportFormat.csv, 'a.csv'), //
      ]) {
        expect(_import(format, name, bytes).error, error, reason: '$what $name');
      }
      expect(convertToSheetsNow(ImportFormat.csv, 'a.csv', data, _desktop).error, error, reason: what);
      expect(convertToSheetBoxNow(ImportFormat.csv, 'a.csv', data, _desktop).error, error, reason: what);
      expect(csvToFlowFile('a.csv', data, _desktop).error, error, reason: what);
      // These two run before the dialog and must not throw.
      expect(csvFitsFlow('a.csv', data, _desktop), isFalse, reason: what);
      expect(csvDelimiters('a.csv', data), isNotEmpty, reason: what);
    });
  });

  test('pin: valid UTF-8 is unchanged and nothing is said, with a mark or without', () {
    const text = 'Müller Ã© “x” 😀 日本 \u0081\ufffd';
    for (final (format, name) in files) {
      for (final bytes in [utf8.encode(text), [0xEF, 0xBB, 0xBF, ...utf8.encode(text)]]) {
        final made = _import(format, name, bytes);
        expect(_texts(made), [text], reason: name);
        expect(made.notices, isEmpty, reason: name);
      }
    }
  });
}
