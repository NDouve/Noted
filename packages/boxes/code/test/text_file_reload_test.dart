// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  // A page with a code block and text files (folder, embedded, one with a
  // pending draft) saved, read and saved again is byte-identical.
  test('reload equivalence: save, load, save', () {
    const text = TextFileCodec();
    const code = CodeCodec();
    final bytes = Uint8List.fromList(utf8.encode('line one\nline two\n'));
    final hash = contentHash(bytes);
    final folder = AttachmentRef(name: 'f.txt', size: bytes.length, hash: hash, file: attachmentFileName(hash, 'txt'));
    final embedded = AttachmentRef(name: 'e.md', size: bytes.length, hash: hash, bytes: bytes);

    BoxRecord box(BoxCodec<Object?> c, Object? d, double y) =>
        commitBox(createBox(c, Bounds(0, y, 400, 200), device: 'dev', at: 1), c, d, device: 'dev', at: 2);

    var page = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0));
    page = page.insertNode(box(code, const CodeData(language: 'dart', text: 'a `` b', extra: {'x': 1}), 0));
    page = page.insertNode(box(text, TextFileData(file: folder, preview: 'line one\nline two'), 220));
    page = page.insertNode(box(text, TextFileData(file: embedded, preview: 'line one\nline two'), 440));
    page = page.insertNode(
      box(text, TextFileData(file: folder, preview: 'line one', draft: 'edited\ntext', draftBy: 'dev', extra: {'k': [1]}), 660),
    );
    final first = writePage(page);
    final second = writePage(readPage(first));
    expect(second, first);
    expect(first, contains('noted.textfile'));
    expect(first, contains('"draftBy"'));
  });

  test('every box decodes and re-encodes to the same JSON', () {
    const text = TextFileCodec();
    final bytes = Uint8List.fromList(utf8.encode('hi'));
    final ref = AttachmentRef(name: 'e.txt', size: 2, hash: contentHash(bytes), bytes: bytes);
    final json = text.encode(TextFileData(file: ref, preview: 'hi', draft: 'ho', draftBy: 'd', extra: const {'z': 1}));
    expect(jsonEncode(text.encode(text.decode(json, 1))), jsonEncode(json));
  });
}
