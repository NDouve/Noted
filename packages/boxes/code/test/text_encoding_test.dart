// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_code/noted_box_code.dart';

Uint8List b(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  test('a BOM, CRLF and the final break are kept through a read and a write', () {
    final raw = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('one\r\ntwo\r\n')]);
    final d = decodeTextFile(raw)!;
    expect(d.text, 'one\ntwo');
    expect(d.format, const TextFileFormat(bom: true, defaultBreak: '\r\n', finalBreak: true));
    expect(encodeTextFile(d.text, d.format), raw);
  });

  // Review 2026-12-26, area R-3.
  test('a U+FEFF after the BOM is text, kept through a read and an edit', () {
    final raw = Uint8List.fromList([0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF, 0x61, 0x62, 0x63]);
    final d = decodeTextFile(raw)!;
    expect(d.format.bom, isTrue);
    expect(d.text, '\uFEFFabc');
    expect(encodeEditedTextFile(d, d.text), raw);
    expect(encodeEditedTextFile(d, '\uFEFFabX'), [0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF, 0x61, 0x62, 0x58]);
    expect(encodeTextFile(d.text, d.format), raw);
    // The first one is the file's mark alone; one later in the text stays too.
    expect(decodeTextFile(Uint8List.sublistView(raw, 3))!.text, 'abc');
    expect(decodeTextFile(b('a\uFEFFb'))!.text, 'a\uFEFFb');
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

  test('each line keeps its own break; the default is the first break\'s', () {
    final crlfFirst = decodeTextFile(b('a\r\nb\nc\rd'))!;
    expect(crlfFirst.text, 'a\nb\nc\nd');
    expect(crlfFirst.lineBreaks, ['\r\n', '\n', '\r', '']);
    expect(crlfFirst.format.defaultBreak, '\r\n');
    expect(crlfFirst.hasCrlf, isTrue);
    expect(decodeTextFile(b('a\nb\r\nc'))!.format.defaultBreak, '\n');
    final crFirst = decodeTextFile(b('a\rb\r\nc'))!;
    expect(crFirst.format.defaultBreak, '\r');
    expect(crFirst.format.crlf, isFalse);
    expect(decodeTextFile(b('no break'))!.format.defaultBreak, '\n');
    expect(decodeTextFile(b('a\r'))!.lineBreaks, ['\r']);
    expect(decodeTextFile(b('a\n\n'))!.lineBreaks, ['\n', '\n']);
  });

  group('encodeEditedTextFile', () {
    String edit(String raw, String text) => utf8.decode(encodeEditedTextFile(decodeTextFile(b(raw))!, text));

    test('an unchanged text writes the original bytes', () {
      for (final raw in ['a\r\nb\nc\rd', 'a\r\nb\nc\r', 'a\rb\r\n\nc\n', '', '\n', '\r\n\r\n', 'one']) {
        final d = decodeTextFile(b(raw))!;
        expect(encodeEditedTextFile(d, d.text), b(raw), reason: raw);
      }
      final bom = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('a\r\nb\nc\r')]);
      final d = decodeTextFile(bom)!;
      expect(encodeEditedTextFile(d, d.text), bom);
    });

    test('editing line 3 of a mixed file changes only that line', () {
      expect(edit('a\r\nb\nc\rd', 'a\nb\nX\nd'), 'a\r\nb\nX\rd');
    });

    test('a line added at the end of a file without a final break', () {
      expect(edit('a\nb', 'a\nb\nc'), 'a\nb\nc');
      expect(edit('a\r\nb', 'a\nb\nc'), 'a\r\nb\r\nc');
    });

    test('the final break is kept only if the file had one', () {
      expect(edit('a\nb\n', 'a\nb\nc'), 'a\nb\nc\n');
      expect(edit('a\r\nb', 'a'), 'a');
      expect(edit('a\r\nb\r', 'a'), 'a\r\n');
      expect(edit('a\r\nb\r', 'a\nb\nc\nd'), 'a\r\nb\rc\r\nd\r\n');
    });

    test('a lone-CR file stays CR', () {
      expect(edit('a\rb\rc\r', 'a\nbX\nc\nd'), 'a\rbX\rc\rd\r');
    });

    test('a file without a break gets LF for new lines; a CRLF one gets CRLF', () {
      expect(edit('abc', 'abc\ndef\nghi'), 'abc\ndef\nghi');
      expect(edit('a\r\n', 'a\nb\nc'), 'a\r\nb\r\nc\r\n');
    });

    test('a changed hunk pairs deleted and inserted lines by position', () {
      expect(edit('a\r\nb\nc', 'a\nX\nY\nc'), 'a\r\nX\nY\r\nc');
      expect(edit('a\r\nb\nc\rd\ne', 'a\nX\ne'), 'a\r\nX\ne');
    });

    test('the BOM is kept', () {
      final raw = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('a\r\nb')]);
      expect(encodeEditedTextFile(decodeTextFile(raw)!, 'a\nbc'), [0xEF, 0xBB, 0xBF, ...utf8.encode('a\r\nbc')]);
    });

    test('a diff past the cap is one changed hunk, paired by position', () {
      final old = [for (var i = 0; i < 3000; i++) 'o$i'];
      final brk = [for (var i = 0; i < 3000; i++) i.isEven ? '\r\n' : '\n'];
      final raw = [for (var i = 0; i < 3000; i++) '${old[i]}${brk[i]}'].join();
      final text = [for (var i = 0; i < 3000; i++) 'n$i'].join('\n');
      final out = utf8.decode(encodeEditedTextFile(decodeTextFile(b(raw))!, text));
      expect(out, [for (var i = 0; i < 3000; i++) 'n$i${brk[i]}'].join());
    });

    test('random edits: the text is the new text and untouched lines keep their breaks', () {
      final rnd = Random(7);
      for (var round = 0; round < 200; round++) {
        final n = rnd.nextInt(30);
        final lines = [for (var i = 0; i < n; i++) 'L$i'];
        const all = ['\n', '\r\n', '\r'];
        final breaks = {for (final l in lines) l: all[rnd.nextInt(3)]};
        final raw = lines.map((l) => '$l${breaks[l]}').join();
        final next = <String>[];
        for (final l in lines) {
          if (rnd.nextInt(4) == 0) continue;
          if (rnd.nextInt(5) == 0) next.add('N${rnd.nextInt(1 << 20)}-$round');
          next.add(l);
        }
        final out = utf8.decode(encodeEditedTextFile(decodeTextFile(b(raw))!, next.join('\n')));
        final back = decodeTextFile(b(out))!;
        expect(back.text, next.join('\n'), reason: raw);
        final got = back.lineBreaks;
        for (var j = 0; j < next.length - 1; j++) {
          if (breaks.containsKey(next[j])) expect(got[j], breaks[next[j]], reason: '$raw -> $out');
        }
      }
    });

    test('a 1 MiB file with one edited line (the time is logged, not asserted)', () {
      final sb = StringBuffer();
      var i = 0;
      while (sb.length < 1024 * 1024 - 64) {
        sb.write('line number $i of the file${i % 3 == 0 ? '\r\n' : '\n'}');
        i++;
      }
      final raw = sb.toString();
      final d = decodeTextFile(b(raw))!;
      final lines = d.text.split('\n');
      lines[i ~/ 2] = 'edited';
      final sw = Stopwatch()..start();
      final out = encodeEditedTextFile(d, lines.join('\n'));
      sw.stop();
      // ignore: avoid_print
      print('1 MiB, one line edited: ${sw.elapsedMilliseconds} ms');
      final expected = raw.split(RegExp(r'(?<=\n)')).toList();
      final at = i ~/ 2;
      expected[at] = 'edited${expected[at].endsWith('\r\n') ? '\r\n' : '\n'}';
      expect(utf8.decode(out), expected.join());
    });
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
