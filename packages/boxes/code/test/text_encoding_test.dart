// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_code/noted_box_code.dart';

Uint8List b(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  test('a BOM, CRLF and the final break are kept through a read and a write', () {
    final raw = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('one\r\ntwo\r\n')]);
    final d = decodeTextFile(raw)!;
    expect(d.text, 'one\ntwo');
    expect(d.format, const TextFileFormat(bom: true, crlf: true, finalBreak: true));
    expect(encodeTextFile(d.text, d.format), raw);
  });

  test('LF without a final break is kept too', () {
    final raw = b('one\ntwo');
    final d = decodeTextFile(raw)!;
    expect(d.text, 'one\ntwo');
    expect(d.format, const TextFileFormat());
    expect(encodeTextFile(d.text, d.format), raw);
  });

  test('an empty file and a file of one break', () {
    expect(decodeTextFile(b(''))!.text, '');
    expect(decodeTextFile(b(''))!.format.finalBreak, isFalse);
    final one = decodeTextFile(b('\n'))!;
    expect(one.text, '');
    expect(one.format.finalBreak, isTrue);
    expect(encodeTextFile(one.text, one.format), b('\n'));
  });

  test('a blank last line is not lost', () {
    final d = decodeTextFile(b('a\n\n'))!;
    expect(d.text, 'a\n');
    expect(encodeTextFile(d.text, d.format), b('a\n\n'));
  });

  test('mixed endings come out in the first break\'s style', () {
    final crlfFirst = decodeTextFile(b('a\r\nb\nc\rd'))!;
    expect(crlfFirst.text, 'a\nb\nc\nd');
    expect(utf8.decode(encodeTextFile(crlfFirst.text, crlfFirst.format)), 'a\r\nb\r\nc\r\nd');
    final lfFirst = decodeTextFile(b('a\nb\r\nc'))!;
    expect(utf8.decode(encodeTextFile(lfFirst.text, lfFirst.format)), 'a\nb\nc');
    final crFirst = decodeTextFile(b('a\rb\r\nc'))!;
    expect(crFirst.format.crlf, isFalse);
  });

  test('invalid UTF-8 is refused', () {
    expect(decodeTextFile(Uint8List.fromList([0x61, 0xFF, 0xFE])), isNull);
    expect(decodeTextFile(Uint8List.fromList([0xC3])), isNull);
  });

  test('size bands: 1 MiB edits, up to 5 MiB reads, more is refused', () {
    expect(textFileBand(0), TextFileBand.editable);
    expect(textFileBand(1024 * 1024), TextFileBand.editable);
    expect(textFileBand(1024 * 1024 + 1), TextFileBand.readOnly);
    expect(textFileBand(5 * 1024 * 1024), TextFileBand.readOnly);
    expect(textFileBand(5 * 1024 * 1024 + 1), TextFileBand.refused);
  });

  test('the accepted extensions', () {
    for (final n in ['a.txt', 'A.MD', 'x.markdown', 'x.json', 'x.csv', 'x.tsv', 'x.log', 'x.yaml', 'x.yml', 'x.xml',
      'x.ini', 'x.toml', 'x.dart', 'x.py', 'x.js', 'x.ts', 'x.html', 'x.css', 'x.sql', 'x.sh', 'x.ps1', 'x.c',
      'x.h', 'x.cpp', 'x.cs', 'x.java', 'x.kt', 'x.swift', 'x.go', 'x.rs']) {
      expect(isTextFileName(n), isTrue, reason: n);
    }
    for (final n in ['a.exe', 'a.pdf', 'a', 'a.png', 'txt']) {
      expect(isTextFileName(n), isFalse, reason: n);
    }
  });

  test('utf8Length and cutting at a character boundary', () {
    expect(utf8Length('aé€😀'), 1 + 2 + 3 + 4);
    expect(cutUtf8Text('aé€😀', 100), 'aé€😀');
    expect(cutUtf8Text('aé€😀', 3), 'aé');
    expect(cutUtf8Text('aé€😀', 5), 'aé');
    expect(cutUtf8Text('aé€😀', 6), 'aé€');
    expect(cutUtf8Text('aé€😀', 9), 'aé€');
    expect(cutUtf8Text('aé€😀', 10), 'aé€😀');
  });
}
