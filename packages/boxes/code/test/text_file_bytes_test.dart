// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Bytes the text file box must not change: unknown keys in the file reference
// (R-3) and the file's own line breaks (R-4).

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart' show Size;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:re_editor/re_editor.dart';

import 'code_test_support.dart';
import 'fake_store.dart';
import 'text_test_support.dart';

/// The box's data JSON for [data], with [later] added inside `file`.
Map<String, Object?> withLater(TextFileData data) {
  final json = Map<String, Object?>.of(textCodec.encode(data)! as Map<String, Object?>);
  json['file'] = {...json['file']! as Map<String, Object?>, 'later': 1};
  return json;
}

Map<String, Object?> fileJson(TextHarness h) =>
    ((h.c.page.node(h.id)! as BoxRecord).data!.decode()! as Map)['file']! as Map<String, Object?>;

void main() {
  group('R-3: unknown keys of the file reference', () {
    test('survive decode and encode', () async {
      final store = FakeStore();
      final json = withLater(await textData(store, 'x'));
      final back = textCodec.encode(textCodec.decode(json, 1))! as Map;
      expect((back['file']! as Map)['later'], 1);
      expect(jsonEncode(back), jsonEncode(json));
    });

    codeTest('survive a keystroke', (t) async {
      final store = FakeStore();
      final h = await TextHarness.pump(
        t,
        store: store,
        data: await textData(store, 'start'),
        raw: withLater(await textData(store, 'start')),
      );
      await h.focusEditor(t);
      await h.type(t, 'X');
      expect(h.saved.draft, isNotNull);
      expect(fileJson(h)['later'], 1);
    });

    test('survive a merge on either side', () async {
      final store = FakeStore();
      final data = await textData(store, 'x');
      final base = textCodec.decode(withLater(data), 1);
      final mine = base.copyWith(draft: 'y', draftBy: 'me');
      final merged = textCodec.merge(base, mine, base) as Merged<TextFileData>;
      expect((textCodec.encode(merged.data)! as Map)['file'], containsPair('later', 1));
      final other = withLater(data);
      (other['file']! as Map<String, Object?>)['later'] = 2;
      final theirs = textCodec.decode(other, 1);
      final taken = textCodec.merge(base, base, theirs) as Merged<TextFileData>;
      expect((textCodec.encode(taken.data)! as Map)['file'], containsPair('later', 2));
    });

    test('survive Embed and Move to folder', () async {
      final store = PageFolderFakeStore();
      final data = textCodec.decode(withLater(await textData(store, 'start')), 1);
      final module = TextFileModule();
      final embedded = await module.convertAttachments(data, AttachmentStorage.embedded, store, []);
      expect(embedded!.file.isEmbedded, isTrue);
      expect((textCodec.encode(embedded)! as Map)['file'], containsPair('later', 1));
      final back = await module.convertAttachments(embedded, AttachmentStorage.folder, store, []);
      expect((textCodec.encode(back!)! as Map)['file'], containsPair('later', 1));
    });

    // Characterisation for the drop: a save of different text replaces the
    // file the keys described; the old ref keeps them in the undo step.
    codeTest('a save of different text drops them; undo brings the old ref back with them', (t) async {
      final store = FakeStore();
      final h = await TextHarness.pump(
        t,
        store: store,
        data: await textData(store, 'start'),
        raw: withLater(await textData(store, 'start')),
      );
      await h.focusEditor(t);
      await h.type(t, 'X');
      await h.blur(t);
      expect(h.saved.draft, isNull);
      expect(fileJson(h), isNot(contains('later')));
      h.c.undo();
      await h.settle(t);
      expect(fileJson(h)['later'], 1);
    });

    codeTest('reload equivalence after a keystroke', (t) async {
      final store = FakeStore();
      final h = await TextHarness.pump(
        t,
        store: store,
        data: await textData(store, 'start'),
        raw: withLater(await textData(store, 'start')),
      );
      await h.focusEditor(t);
      await h.type(t, 'X');
      final written = writePage(h.c.page);
      final reloaded = readPage(written);
      expect(writePage(reloaded), written);
      expect(
        jsonEncode((reloaded.node(h.id)! as BoxRecord).data!.decode()),
        jsonEncode((h.c.page.node(h.id)! as BoxRecord).data!.decode()),
      );
      expect(((reloaded.node(h.id)! as BoxRecord).data!.decode()! as Map)['file'], containsPair('later', 1));
    });
  });

  group('R-4: the file\'s own line breaks', () {
    /// The file in [store] holding [raw], opened; selects [line]'s characters
    /// [from] to [to] when given.
    Future<(TextHarness, FakeStore)> open(WidgetTester t, List<int> raw) async {
      final store = FakeStore();
      final ref = await storeIncoming(IncomingFile('f.txt', Uint8List.fromList(raw)), store);
      final h = await TextHarness.pump(t, store: store, data: TextFileData(file: ref, preview: 'p'));
      await h.focusEditor(t);
      return (h, store);
    }

    void select(TextHarness h, WidgetTester t, int line, int from, int to) {
      h.controllerIn(t).selection = CodeLineSelection(
        baseIndex: line,
        baseOffset: from,
        extentIndex: line,
        extentOffset: to,
      );
    }

    String savedText(TextHarness h, FakeStore s) => utf8.decode(s.folder[h.saved.file.file!]!);

    codeTest('editing line 3 of a mixed file changes only that line', (t) async {
      final (h, store) = await open(t, utf8.encode('a\r\nb\nc\rd'));
      select(h, t, 2, 0, 1);
      await h.type(t, 'X');
      await h.blur(t);
      expect(savedText(h, store), 'a\r\nb\nX\rd');
    });

    codeTest('emptying a line after a CR break keeps the blank line (R-3)', (t) async {
      final (h, store) = await open(t, utf8.encode('a\rb\nc'));
      select(h, t, 1, 0, 1);
      await h.type(t, '');
      await h.blur(t);
      expect(h.saved.draft, isNull);
      expect(savedText(h, store), 'a\r\r\nc');
      final read = await t.runAsync(() => readAttachment(h.saved.file, store));
      expect(decodeTextFile(read!.bytes!)!.text, 'a\n\nc');
    });

    // A guard, not a regression test: it passed before R-3. A file without a
    // final break, saved with a new empty last line, reads back with that
    // line's break as the final one, so the read-back check must accept it.
    codeTest('guard: a new empty last line in a file without a final break still saves', (t) async {
      final (h, store) = await open(t, utf8.encode('a\nb'));
      select(h, t, 1, 1, 1);
      await h.type(t, '\n');
      await h.blur(t);
      expect(h.saved.draft, isNull);
      expect(savedText(h, store), 'a\nb\n');
    });

    // Reproduction (fails without the fix): the repair of the emptied line's
    // break added a byte the edit cap did not count; the save went over 1 MiB
    // and the box turned read-only.
    codeTest('R-4: a save that would pass 1 MiB once a CRLF repair is added keeps the draft and warns', (t) async {
      final raw = 'a\rb\nc${'x' * (textFileEditMaxBytes - 5)}';
      final (h, store) = await open(t, utf8.encode(raw));
      final first = h.saved.file.file;
      select(h, t, 1, 0, 1);
      await h.type(t, '');
      select(h, t, 2, 1, 1);
      await h.type(t, 'y');
      expect(find.text(textFileCapNotice), findsNothing, reason: 'the draft itself fits');
      await h.blur(t);
      expect(h.saved.draft, isNotNull, reason: 'the draft is kept');
      expect(h.saved.file.file, first);
      expect(store.folder.length, 1, reason: 'no file over the limit is written');
      expect(find.text(textFileCapNotice), findsOneWidget);
      expect(find.text('Unsaved'), findsOneWidget);
    });

    // Reproduction (fails without the fix): the read-back accepted the file as
    // `a` with a final break while the editor kept `a\n`, so the next save
    // wrote the editor's empty last line and the stored final break.
    codeTest('R-3: a second save after a first that added the final break writes one break', (t) async {
      final (h, store) = await open(t, utf8.encode('a'));
      select(h, t, 0, 1, 1);
      await h.type(t, '\n');
      await h.blur(t);
      expect(h.saved.draft, isNull);
      expect(savedText(h, store), 'a\n');
      await h.focusEditor(t);
      select(h, t, 0, 1, 1);
      await h.type(t, '!');
      await h.blur(t);
      expect(h.saved.draft, isNull);
      expect(savedText(h, store), 'a!\n');
    });

    // Reproduction (fails without the fix): the pending draft kept the editor's
    // empty last line, which a reload or an export wrote with the stored final
    // break as well (`a!\n\n`).
    codeTest('R-3: a pending draft after a save that added the final break reloads and exports as one break', (t) async {
      final (h, store) = await open(t, utf8.encode('a'));
      select(h, t, 0, 1, 1);
      await h.type(t, '\n');
      await h.blur(t);
      expect(savedText(h, store), 'a\n');
      await h.focusEditor(t);
      select(h, t, 0, 1, 1);
      await h.type(t, '!');
      final pending = h.saved;
      expect(pending.draft, isNotNull);
      final f = await t.runAsync(
        () => TextFileModule().export(
          pending,
          ExportFormat.original,
          ExportContext(attachments: store, size: const Size(520, 320)),
        ),
      );
      expect(utf8.decode(f!.bytes), 'a!\n', reason: 'export');
      // A reload (a page switch): a new widget saves the draft it finds.
      final again = await TextHarness.pump(t, store: store, data: pending);
      expect(again.saved.draft, isNull);
      expect(savedText(again, store), 'a!\n', reason: 'reload');
    });

    // Reproduction (fails without the fix): Ctrl+S took the new empty last line
    // and the caret away at once, so the next typing joined the lines.
    codeTest('a Ctrl+S while focused keeps the new empty last line and the caret; typing goes on a new line', (t) async {
      final (h, store) = await open(t, utf8.encode('a'));
      select(h, t, 0, 1, 1);
      await h.type(t, '\n');
      await sendCtrl(t, LogicalKeyboardKey.keyS);
      await h.settle(t);
      expect(savedText(h, store), 'a\n');
      expect(h.controllerIn(t).text, 'a\n', reason: 'the focused editor is left as typed');
      await h.type(t, 'b');
      await h.blur(t);
      expect(h.saved.draft, isNull);
      expect(savedText(h, store), 'a\nb');
    });

    codeTest('a Ctrl+S then a blur with no more typing: the editor shows the file as it reads', (t) async {
      final (h, store) = await open(t, utf8.encode('a'));
      select(h, t, 0, 1, 1);
      await h.type(t, '\n');
      await sendCtrl(t, LogicalKeyboardKey.keyS);
      await h.settle(t);
      await h.blur(t);
      expect(savedText(h, store), 'a\n');
      expect(h.controllerIn(t).text, 'a');
    });

    codeTest('a blur save shows the file as it reads (one line); Undo brings back `a` without a final break', (t) async {
      final (h, store) = await open(t, utf8.encode('a'));
      select(h, t, 0, 1, 1);
      await h.type(t, '\n');
      await h.blur(t);
      expect(savedText(h, store), 'a\n');
      expect(h.controllerIn(t).text, 'a');
      h.c.undo();
      await h.settle(t);
      expect(h.controllerIn(t).text, 'a');
      expect(savedText(h, store), 'a', reason: 'the file the box points at again');
    });

    codeTest('a draft with CRLF or CR breaks saves once, as LF text', (t) async {
      const drafts = {'a\r\nb!': 'a\nb!', 'a\rb!': 'a\nb!', 'a\r\nb\r!': 'a\nb\n!'};
      for (final MapEntry(key: draft, value: text) in drafts.entries) {
        final store = FakeStore();
        final ref = await storeIncoming(IncomingFile('f.txt', Uint8List.fromList(utf8.encode('a\nb'))), store);
        final h = await TextHarness.pump(
          t,
          store: store,
          data: TextFileData(file: ref, preview: 'p', draft: draft, draftBy: TextHarness.device),
        );
        expect(h.saved.draft, isNull, reason: draft);
        expect(find.text('Unsaved'), findsNothing, reason: draft);
        expect(savedText(h, store), text, reason: draft);
      }
    });

    codeTest('a line added at the end of a file without a final break', (t) async {
      final (h, store) = await open(t, utf8.encode('a\nb'));
      select(h, t, 1, 1, 1);
      await h.type(t, '\nc');
      await h.blur(t);
      expect(savedText(h, store), 'a\nb\nc');
    });

    codeTest('a lone-CR file stays CR', (t) async {
      final (h, store) = await open(t, utf8.encode('a\rb\rc\r'));
      select(h, t, 1, 1, 1);
      await h.type(t, '!');
      await h.blur(t);
      expect(savedText(h, store), 'a\rb!\rc\r');
    });

    codeTest('two saves in a row keep the breaks', (t) async {
      final (h, store) = await open(t, utf8.encode('a\r\nb\nc\rd'));
      select(h, t, 2, 1, 1);
      await h.type(t, '1');
      await h.blur(t);
      final first = h.saved.file.file;
      await h.focusEditor(t);
      select(h, t, 0, 1, 1);
      await h.type(t, '2');
      await h.blur(t);
      expect(h.saved.file.file, isNot(first));
      expect(savedText(h, store), 'a2\r\nb\nc1\rd');
    });

    codeTest('a file with no break defaults to LF for new lines', (t) async {
      final (h, store) = await open(t, utf8.encode('one'));
      select(h, t, 0, 3, 3);
      await h.type(t, '\ntwo\nthree');
      await h.blur(t);
      expect(savedText(h, store), 'one\ntwo\nthree');
    });

    codeTest('the edit cap counts CRLF for every break of a file with any CRLF, even when the first is LF', (t) async {
      // Text 1048570 bytes + 2 LF; the cap counts 2 per break (4) and 2 for the
      // final break: exactly 1 MiB, so one more line is over.
      final raw = '${'a' * 300000}\n${'b' * 300000}\r\n${'c' * 448570}\r\n';
      final (h, _) = await open(t, utf8.encode(raw));
      await h.type(t, '\n');
      expect(h.saved.draft, isNull);
      expect(find.text('A text file can be edited here up to 1 MB.'), findsOneWidget);
    });

    test('the export of a draft equal to the file is the file, byte for byte', () async {
      final store = FakeStore();
      const raw = 'a\r\nb\nc\rd';
      final ref = await storeIncoming(IncomingFile('f.txt', bytesOf(raw)), store);
      final f = await TextFileModule().export(
        TextFileData(file: ref, draft: 'a\nb\nc\nd'),
        ExportFormat.original,
        ExportContext(attachments: store, size: const Size(520, 320)),
      );
      expect(f!.bytes, bytesOf(raw));
    });

    test('the export of a draft that starts with U+FEFF in a file without a BOM is refused', () async {
      final store = FakeStore();
      for (final raw in [<int>[], [0xFF, 0xFE, 0x41], utf8.encode('a')]) {
        final ref = await storeIncoming(IncomingFile('f.txt', Uint8List.fromList(raw)), store);
        await expectLater(
          TextFileModule().export(
            TextFileData(file: ref, draft: '\uFEFF\uFEFFa\r\nb'),
            ExportFormat.original,
            ExportContext(attachments: store, size: const Size(520, 320)),
          ),
          throwsA(
            isA<ExportRefused>().having(
              (e) => e.message,
              'message',
              'Can\'t export: remove the invisible character (U+FEFF) at the start of the text.',
            ),
          ),
          reason: '$raw',
        );
      }
    });

    test('the export of a draft that starts with U+FEFF in a file with a BOM keeps it', () async {
      final store = FakeStore();
      final ref = await storeIncoming(IncomingFile('f.txt', Uint8List.fromList([0xEF, 0xBB, 0xBF, 0x61])), store);
      final f = await TextFileModule().export(
        TextFileData(file: ref, draft: '\uFEFFa'),
        ExportFormat.original,
        ExportContext(attachments: store, size: const Size(520, 320)),
      );
      expect(f!.bytes, [0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF, 0x61]);
    });

    codeTest('reload equivalence: the page and the file are the same after a save and a reload', (t) async {
      final (h, store) = await open(t, utf8.encode('a\r\nb\nc\rd'));
      select(h, t, 2, 0, 1);
      await h.type(t, 'X');
      await h.blur(t);
      final written = writePage(h.c.page);
      final reloaded = readPage(written);
      expect(writePage(reloaded), written);
      final data = textCodec.decode((reloaded.node(h.id)! as BoxRecord).data!.decode(), 1);
      expect(data.file, h.saved.file);
      final read = await t.runAsync(() => readAttachment(data.file, store));
      expect(read!.bytes, bytesOf('a\r\nb\nX\rd'));
      expect(decodeTextFile(read.bytes!)!.lineBreaks, ['\r\n', '\n', '\r', '']);
    });
  });
}
