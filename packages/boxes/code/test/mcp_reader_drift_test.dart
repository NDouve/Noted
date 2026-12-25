// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_canvas/noted_canvas.dart' show cleanNameForDisplay;
import 'package:noted_core/noted_core_read.dart';

// New behaviour: drift guards between the MCP server's readers (noted_core,
// pure Dart) and the modules' snapshots, which the server can't import.

Object? roundTrip(Object? json) => jsonDecode(jsonEncode(json));

AttachmentRef ref(String name, int size, {bool embedded = false}) {
  final bytes = Uint8List(0);
  return embedded
      ? AttachmentRef(name: name, size: size, hash: 'h', bytes: bytes)
      : AttachmentRef(name: name, size: size, hash: 'h', file: 'h.txt');
}

void main() {
  group('new behaviour: code block reader equals the codec snapshot', () {
    const codec = CodeCodec();
    for (final d in [
      const CodeData(language: 'dart', text: 'void main() {}\n'),
      const CodeData(text: 'plain text'),
      const CodeData(language: 'python', text: 'a = """`"""'),
      const CodeData(language: 'c++', text: 'x ```` y\n```\n'),
      const CodeData(language: 'dart', text: ''),
      const CodeData(language: 'weird lang', text: 'x'),
      const CodeData(language: 'a`b', text: 'x'),
    ]) {
      test('${d.language}: ${d.text.length} chars', () {
        expect(codeBlockAiText(roundTrip(codec.encode(d))), codec.snapshotText(d));
      });
    }
  });

  group('new behaviour: text file reader equals the codec snapshot body', () {
    const codec = TextFileCodec();

    // The snapshot is `[text file: name]`, a line break and the body; the
    // reader fences the body, and adds the unsaved line for a draft.
    void check(TextFileData d) {
      final snap = codec.snapshotText(d);
      final out = textFileAiText(roundTrip(codec.encode(d)))!;
      final head = snap.substring(0, snap.indexOf('\n'));
      final body = snap.substring(head.length + 1);
      final lines = out.split('\n');
      expect(lines.first, head);
      var rest = lines.skip(1).toList();
      if (d.draft != null) {
        expect(rest.first, 'Unsaved changes, not yet saved to the file:');
        rest = rest.skip(1).toList();
      }
      final fence = rest.first;
      expect(fence, startsWith('```'));
      final close = rest.lastIndexOf(fence);
      final shown = rest.sublist(1, close).join('\n');
      final tail = rest.skip(close + 1).join('\n');
      expect(tail.isEmpty ? shown : '$shown\n$tail', body);
    }

    test('a preview', () => check(TextFileData(file: ref('a.txt', 5), preview: 'hello')));
    test('a draft', () => check(TextFileData(file: ref('a.txt', 5), preview: 'hello', draft: 'edited\nlines', draftBy: 'PC')));
    test('a cut preview', () => check(TextFileData(file: ref('a.txt', 40000), preview: 'a' * 20000)));
    test('size over the preview', () => check(TextFileData(file: ref('a.txt', 6000), preview: 'abc')));
    test('a long draft', () => check(TextFileData(file: ref('a.txt', 0), preview: '', draft: 'é' * 9000)));
    test('a file the codec cut: a full 16 KiB preview of a larger file', () {
      check(TextFileData(file: ref('a.txt', 40000), preview: 'a' * 16384));
      check(TextFileData(file: ref('a.txt', 5 * 1024 * 1024), preview: 'a' * 16381));
    });
    test('an embedded empty file', () => check(codec.create()));
    test('backticks in the text', () => check(TextFileData(file: ref('a.txt', 7), preview: 'a ``` b')));

    test('the reader and the codec cut at the same size', () {
      expect(textFileReadMaxBytes, textFilePreviewBytes);
    });

    // Known difference (follow-up: the module adopts the reader's rule): a
    // complete CRLF or BOM file is larger than its LF preview, so the module's
    // snapshot marks it cut and the reader does not.
    test('a complete CRLF or BOM file: the module still shows the marker, the reader does not', () {
      final d = TextFileData(file: ref('a.txt', 10), preview: 'ab\nab\nab');
      expect(codec.snapshotText(d), endsWith('\n… (10 B in all)'));
      expect(textFileAiText(roundTrip(codec.encode(d)))!, isNot(contains('in all')));
    });
  });

  test('new behaviour: the reader\'s name class equals cleanNameForDisplay\'s', () {
    const codec = TextFileCodec();
    // One character of each class the pattern names.
    for (final c in ['\u0001', '\n', '\u007f', '\u0085', '\u009f', '\u061c', '\u200b', '\u200f', '\u2028', '\u2029', '\u202a', '\u202e', '\u2060', '\u2069', '\ufeff']) {
      final name = 'a${c}b';
      final d = TextFileData(file: ref(name, 0), preview: '');
      final out = textFileAiText(roundTrip(codec.encode(d)))!.split('\n').first;
      expect(out, '[text file: ${cleanNameForDisplay(name, maxLength: 1 << 20)}]', reason: c.codeUnits.toString());
    }
    // Characters just outside the classes stay.
    for (final c in ['\u00a0', '\u2010', 'x', '\u206a']) {
      final name = 'a${c}b';
      final d = TextFileData(file: ref(name, 0), preview: '');
      final out = textFileAiText(roundTrip(codec.encode(d)))!.split('\n').first;
      expect(out, '[text file: ${cleanNameForDisplay(name, maxLength: 1 << 20)}]', reason: c.codeUnits.toString());
    }
  });
}
