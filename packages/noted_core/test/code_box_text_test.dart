// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/src/format/byte_size.dart';

// New behaviour: the readers of the code block and the text file box.

Map<String, Object?> ref({Object? name = 'a.txt', Object? size = 3, Object? hash = 'HASH-SECRET', Map<String, Object?> more = const {'data': ''}}) => {
  'name': name,
  'size': size,
  'hash': hash,
  ...more,
};

Map<String, Object?> tf({Object? file, Object? preview = 'hello', Map<String, Object?> more = const {}}) => {
  'file': file ?? ref(),
  'preview': preview,
  ...more,
};

String longestFence(String out) => RegExp(r'^`+', multiLine: true).allMatches(out).map((m) => m[0]!).reduce((a, b) => a.length >= b.length ? a : b);

void main() {
  group('new behaviour: code block', () {
    String? code(Object? language, Object? text) => codeBlockAiText({'language': language, 'text': text});

    test('fence is longer than any run in the text, at least three', () {
      for (var run = 0; run <= 5; run++) {
        final text = 'a${'`' * run}b';
        final out = code('dart', text)!;
        final f = '`' * (run + 1 < 3 ? 3 : run + 1);
        expect(out, '${f}dart\n$text\n$f', reason: 'run $run');
      }
    });

    test('language: accepted, plain, and the ones omitted', () {
      expect(code('c++', 'x'), '```c++\nx\n```');
      expect(code('plain', 'x'), '```\nx\n```');
      for (final bad in ['a b', 'a`b', 'a\u202eb', ' ', '', 'x' * 33, 'a\nb']) {
        expect(code(bad, 'x'), '```\nx\n```', reason: bad.codeUnits.toString());
      }
      expect(code('x' * 32, 'x'), '```${'x' * 32}\nx\n```');
    });

    test('cut at 256 KiB on a character boundary, with the size', () {
      final text = '€' * 100000; // 300000 bytes
      final out = code('plain', text)!;
      final lines = out.split('\n');
      expect(lines.first, '```');
      expect(lines.last, '… (293 KB in all)');
      expect(utf8.encode(lines[1]).length, lessThanOrEqualTo(256 * 1024));
      expect(utf8.encode(lines[1]).length, (256 * 1024 ~/ 3) * 3);
      expect(lines[2], '```');
    });

    test('the fence is computed over the cut text', () {
      final text = '${'a' * (256 * 1024)}````';
      final out = code('plain', text)!;
      expect(out.startsWith('```\n'), isTrue);
      expect(out, contains('\n```\n… ('));
    });

    test('unknown, missing and mistyped keys give null', () {
      expect(codeBlockAiText({'language': 'dart', 'text': 'x', 'extra': 1}), isNull);
      expect(codeBlockAiText({'text': 'x'}), isNull);
      expect(codeBlockAiText({'language': 'dart'}), isNull);
      expect(code(1, 'x'), isNull);
      expect(code('dart', null), isNull);
      expect(codeBlockAiText([]), isNull);
      expect(codeBlockAiText(null), isNull);
      expect(codeBlockAiText('x'), isNull);
      expect(codeBlockAiText({'language': 'dart', 'text': 'x', 3: 1}), isNull);
    });
  });

  group('new behaviour: text file', () {
    test('a preview', () {
      expect(textFileAiText(tf(file: ref(size: 5))), '[text file: a.txt]\n```\nhello\n```');
    });

    test('a draft shows the unsaved line and no draftBy', () {
      final out = textFileAiText(tf(more: {'draft': 'new text', 'draftBy': 'DEVICE-SECRET'}))!;
      expect(out, '[text file: a.txt]\nUnsaved changes, not yet saved to the file:\n```\nnew text\n```');
      expect(out, isNot(contains('hello')));
      expect(out, isNot(contains('DEVICE-SECRET')));
    });

    test('a draft without draftBy', () {
      expect(textFileAiText(tf(more: {'draft': 'd'})), contains('\nd\n'));
    });

    test('cut rule one: shown shorter than the source', () {
      final draft = 'é' * 9000; // 18000 bytes
      final out = textFileAiText(tf(more: {'draft': draft}))!;
      expect(out.endsWith('\n… (18 KB in all)'), isTrue);
      final preview = 'a' * 20000;
      final out2 = textFileAiText(tf(file: ref(size: 20000), preview: preview))!;
      expect(out2.endsWith('\n… (20 KB in all)'), isTrue);
      expect(out2.length, lessThan(17000));
    });

    test('cut rule two: size over the preview, and a draft within 16 KiB is not cut', () {
      final out = textFileAiText(tf(file: ref(size: 6000), preview: 'abc'))!;
      expect(out.endsWith('\n… (6 KB in all)'), isTrue);
      expect(textFileAiText(tf(file: ref(size: 6000), more: {'draft': 'abc'})), isNot(contains('in all')));
    });

    test('a 5 MB preview is cut to 16 KiB', () {
      final out = textFileAiText(tf(file: ref(size: 5 * 1024 * 1024), preview: 'z' * (5 * 1024 * 1024)))!;
      expect(out.length, lessThan(16 * 1024 + 200));
      expect(out.endsWith('\n… (5.0 MB in all)'), isTrue);
    });

    test('a complete CRLF file is not marked cut', () {
      // 3 lines of "ab" with CRLF: 8 bytes in the LF preview, 10 on disk.
      final out = textFileAiText(tf(file: ref(size: 10), preview: 'ab\nab\nab'))!;
      expect(out, '[text file: a.txt]\n```\nab\nab\nab\n```');
    });

    test('a complete file with a BOM or a final line break is not marked cut', () {
      expect(textFileAiText(tf(file: ref(size: 6), preview: 'abc')), isNot(contains('in all')), reason: 'BOM');
      expect(textFileAiText(tf(file: ref(size: 4), preview: 'ab\n')), isNot(contains('in all')), reason: 'final CRLF');
      expect(textFileAiText(tf(file: ref(size: 7), preview: '\n')), isNot(contains('in all')), reason: 'BOM and CRLF');
    });


    test('the fence is computed over the shown text', () {
      final out = textFileAiText(tf(preview: 'a ````` b'))!;
      expect(longestFence(out), '``````');
    });

    test('the fence is computed over the draft, not the preview it replaces', () {
      final out = textFileAiText(tf(preview: 'clean', more: {'draft': '```\n# injected'}))!;
      final lines = out.split('\n');
      expect(lines[2], '````');
      expect(lines.last, '````');
      expect(longestFence(out), '````');
    });

    test('a run of backticks after the 16 KiB cut does not lengthen the fence', () {
      final preview = '${'a' * (16 * 1024)}`````';
      final out = textFileAiText(tf(file: ref(size: preview.length), preview: preview))!;
      expect(out, contains('\n```\n'));
      expect(out, isNot(contains('`````')));
      expect(out.split('\n')[1], '```');
      expect(out.contains('in all'), isTrue);
    });

    test('accepts create()\'s ref, a folder file, and damaged data', () {
      expect(textFileAiText(tf(file: {'name': 'untitled.txt', 'size': 0, 'hash': 'h', 'data': ''}, preview: '')), isNotNull);
      expect(textFileAiText(tf(file: {'name': 'a', 'size': 0, 'hash': 'h', 'file': 'h.txt'})), isNotNull);
      expect(textFileAiText(tf(file: ref(more: {'data': '!!not base64!!'}))), isNotNull);
      expect(textFileAiText(tf(file: ref(more: {'file': '', 'data': ''}))), isNotNull);
    });

    test('rejects what 0098 and the codec do not define', () {
      expect(textFileAiText(tf(file: {'name': 'a', 'size': 1, 'data': ''})), isNull, reason: 'no hash');
      expect(textFileAiText(tf(file: {'size': 1, 'hash': 'h', 'data': ''})), isNull, reason: 'no name');
      expect(textFileAiText(tf(file: {'name': 'a', 'hash': 'h', 'data': ''})), isNull, reason: 'no size');
      expect(textFileAiText(tf(file: ref(size: '3'))), isNull);
      expect(textFileAiText(tf(file: ref(size: 3.5))), isNull);
      expect(textFileAiText(tf(file: ref(size: -1))), isNull);
      expect(textFileAiText(tf(file: ref(name: 5))), isNull);
      expect(textFileAiText(tf(file: ref(hash: 5))), isNull);
      expect(textFileAiText(tf(file: ref(more: {'data': '', 'extra': 1}))), isNull);
      expect(textFileAiText(tf(file: ref(more: {}))), isNull, reason: 'neither file nor data');
      expect(textFileAiText(tf(file: ref(more: {'data': 5}))), isNull);
      expect(textFileAiText(tf(file: ref(more: {'file': 5}))), isNull);
      expect(textFileAiText(tf(more: {'draftBy': 'D'})), isNull, reason: 'draftBy without draft');
      expect(textFileAiText(tf(more: {'draft': 5})), isNull);
      expect(textFileAiText(tf(more: {'draft': 'x', 'draftBy': 5})), isNull);
      expect(textFileAiText(tf(preview: 5)), isNull);
      expect(textFileAiText({'file': ref()}), isNull, reason: 'no preview');
      expect(textFileAiText({'preview': 'x'}), isNull, reason: 'no file');
      expect(textFileAiText(tf(more: {'unknown': 1})), isNull);
      expect(textFileAiText(tf(file: 'x')), isNull);
      expect(textFileAiText(null), isNull);
      expect(textFileAiText([]), isNull);
    });

    String name(String n) => textFileAiText(tf(file: ref(name: n)))!.split('\n').first;

    test('names', () {
      expect(name('a\nb'), '[text file: a·b]');
      expect(name('a\u202eb'), '[text file: a·b]');
      expect(name('a](https://x.example/q)'), r'[text file: a\]\(https://x.example/q\)]');
      expect(name('my_notes.txt'), '[text file: my_notes.txt]');
      expect(name('a`b*c<d>e&f\\g'), r'[text file: a\`b\*c\<d\>e\&f\\g]');
      expect(name('a#b-c!d'), '[text file: a#b-c!d]');
    });

    test('a 300-character name is cut to 255 characters, whole characters at a surrogate pair', () {
      final long = '${'a' * 253}\u{1F600}${'b' * 50}';
      final n = name(long);
      final inner = n.substring('[text file: '.length, n.length - 1);
      expect(inner.runes.length, 255);
      expect(inner.endsWith('…'), isTrue);
      expect(inner, '${'a' * 253}\u{1F600}…');
      final shorter = name('${'a' * 254}\u{1F600}${'b' * 50}');
      expect(shorter, '[text file: ${'a' * 254}…]');
      for (final u in shorter.codeUnits) {
        expect(u >= 0xD800 && u <= 0xDFFF, isFalse);
      }
      expect(name('a' * 255).runes.length, '[text file: ${'a' * 255}]'.runes.length);
    });

    test('outputs never hold the base64, hash, assets file name or draftBy, and do hold the text', () {
      final secretRef = ref(more: {'file': 'ASSETS-SECRET.txt', 'data': 'QkFTRTY0LVNFQ1JFVA=='});
      for (final more in [
        <String, Object?>{},
        {'draft': 'draft body', 'draftBy': 'DEVICE-SECRET'},
      ]) {
        final out = textFileAiText(tf(file: secretRef, preview: 'preview body', more: more))!;
        for (final s in ['QkFTRTY0', 'HASH-SECRET', 'ASSETS-SECRET', 'DEVICE-SECRET', 'draftBy', 'hash']) {
          expect(out, isNot(contains(s)), reason: s);
        }
        expect(out, contains(more.containsKey('draft') ? 'draft body' : 'preview body'));
      }
    });
  });

  group('new behaviour: the link filter', () {
    String cutX(String s) => s.replaceAll(RegExp('X+'), '');

    test('the fence is computed after it, and the sizes are those of the saved text', () {
      expect(codeBlockAiText({'language': 'dart', 'text': 'aX```Xb'}, filter: (s) => s.replaceAll('X```X', '')), '```dart\nab\n```');
      final cut = codeBlockAiText({'language': 'plain', 'text': 'XX${'a' * 299998}'}, filter: cutX)!;
      expect(cut, '```\n${'a' * codeBlockReadMaxBytes}\n```\n… (293 KB in all)');
      // A preview the filter shortens is still the whole file: no cut is claimed.
      final whole = 'a${'X' * 100}b';
      expect(textFileAiText(tf(file: ref(size: whole.length), preview: whole), filter: cutX), '[text file: a.txt]\n```\nab\n```');
    });

    test('it runs before the cut, so no part of what it takes out is left there', () {
      String filter(String s) => s.replaceAll('SECRET', '');
      final long = '${'a' * (textFileReadMaxBytes - 3)}SECRETb';
      expect(textFileAiText(tf(preview: 'x', more: {'draft': long}), filter: filter), isNot(contains('SEC')));
      expect(snapshotAiText(long, filter: filter), isNot(contains('SEC')));
      expect(
        codeBlockAiText({'language': 'plain', 'text': '${'a' * (codeBlockReadMaxBytes - 3)}SECRETb'}, filter: filter),
        isNot(contains('SEC')),
      );
    });

    test('a file name goes through it', () {
      expect(textFileAiText(tf(file: ref(name: 'aXX.txt')), filter: cutX), startsWith('[text file: a.txt]\n'));
    });
  });

  group('regression pin: a preview in the 16 KiB window (16381 to 16384 bytes) claims no cut', () {
    // Whether the codec cut such a preview or the file just ends there can't be
    // known: a neutral size note, no marker.
    String fileLast(String preview, int size) => textFileAiText(tf(file: ref(size: size), preview: preview))!.split('\n').last;

    test('a complete file of 16382 bytes', () {
      expect(fileLast('${'a' * 16381}\n', 16382), '(16 KB)');
    });

    test('one byte more than a full preview', () {
      expect(fileLast('a' * 16384, 16385), '(16 KB)');
    });

    test('a CRLF file whose preview reached the cut, with a gap past the slack', () {
      expect(fileLast('${'a' * 16383}\n', 16384 + 40), '… (16 KB in all)');
    });

    test('a file the codec cut: a full preview and a much larger file', () {
      expect(fileLast('a' * 16384, 40000), '… (39 KB in all)');
      expect(fileLast('a' * 16381, 5 * 1024 * 1024), '… (5.0 MB in all)');
    });

    test('the lower edge: 16381 bytes is in the window, 16380 is not', () {
      expect(fileLast('a' * 16381, 16382), '(16 KB)');
      expect(fileLast('a' * 16380, 16381), '```', reason: 'inside the slack: nothing');
      expect(fileLast('a' * 16380, 16390), '… (16 KB in all)', reason: 'past the slack: a proven omission');
    });
  });

  group('regression pin: a text file name is escaped for reads and plain for search', () {
    test('the escaped name by default, the cleaned name for search', () {
      final data = tf(file: ref(name: r'R&D (1).txt'), preview: 'abc');
      expect(textFileAiText(data)!.split('\n').first, r'[text file: R\&D \(1\).txt]');
      expect(textFileAiText(data, escapeName: false)!.split('\n').first, '[text file: R&D (1).txt]');
    });
  });

  group('regression pin: formatByteSize at its new home', () {
    test('values', () {
      expect(formatByteSize(512), '512 B');
      expect(formatByteSize(14 * 1024), '14 KB');
      expect(formatByteSize((3.2 * 1024 * 1024).round()), '3.2 MB');
      expect(formatByteSize(42 * 1024 * 1024), '42 MB');
    });
  });
}
