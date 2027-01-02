// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/material.dart' show Color, Icons, SizedBox, StatefulElement, Text, TextButton, Theme, ValueKey;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_box_code/src/text_file_codec.dart' show debugBase64Encodes;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:re_editor/re_editor.dart';

import 'code_test_support.dart';
import 'fake_store.dart';
import 'text_test_support.dart';

void main() {
  codeTest('every keystroke commits the draft with this device as its owner; one undo step per session', (t) async {
    final store = FakeStore();
    final data = await textData(store, 'start');
    final h = await TextHarness.pump(t, store: store, data: data);
    await h.focusEditor(t);
    expect(h.controllerIn(t).text, 'start');
    await h.type(t, 'a');
    expect(h.saved.draft, contains('a'));
    expect(h.saved.draftBy, TextHarness.device);
    await h.type(t, 'b');
    expect(h.saved.draft, contains('ab'));
    expect(h.c.canUndo, isFalse, reason: 'the session has not ended');
    expect(store.puts, 1, reason: 'only the first put of the file itself');
  });

  codeTest('a save writes a new ref, clears the draft and is one undo step; undo points back at the old file', (t) async {
    final store = FakeStore();
    final data = await textData(store, 'start');
    final h = await TextHarness.pump(t, store: store, data: data);
    await h.focusEditor(t);
    await h.type(t, 'X');
    final typed = h.saved.draft!;
    await h.blur(t);
    final after = h.saved;
    expect(after.draft, isNull);
    expect(after.draftBy, isNull);
    expect(after.file.hash, isNot(data.file.hash));
    expect(after.file.hash, contentHash(bytesOf(typed)));
    expect(store.folder[after.file.file], bytesOf(typed));
    expect(store.folder[data.file.file], bytesOf('start'), reason: 'the old file is never written over');
    expect(after.preview, typed);
    expect(h.c.canUndo, isTrue);
    h.c.undo();
    await h.settle(t);
    expect(h.saved.file, data.file);
    expect(h.saved.draft, isNull);
    expect(h.c.canUndo, isFalse, reason: 'one step, whether or not its save finished');
    expect(h.controllerIn(t).text, 'start');
    h.c.redo();
    await h.settle(t);
    expect(h.saved.file, after.file, reason: 'redo gives the saved data');
  });

  codeTest('typing during the async put: no banner, the next trigger saves the newer text', (t) async {
    final store = FakeStore();
    final h = await TextHarness.pump(t, store: store, data: await textData(store, 'start'));
    await h.focusEditor(t);
    await h.type(t, 'A');
    store.putGate = Completer<void>();
    h.c.commitOpenEditors(); // the session ends; the save's put waits at the gate
    await t.pump();
    await h.type(t, 'B');
    store.putGate!.complete();
    await h.settle(t);
    expect(h.saved.draft, contains('B'), reason: 'the data changed meanwhile: that save is a leftover');
    expect(find.textContaining('Not saved'), findsNothing);
    expect(find.text('Unsaved'), findsNothing);
    await h.blur(t); // the next trigger
    expect(h.saved.draft, isNull);
    final text = utf8.decode(store.folder[h.saved.file.file!]!);
    expect(text, contains('A'));
    expect(text, contains('B'));
  });

  codeTest('commitOpenEditors before the put finishes: the captured page holds the draft', (t) async {
    final store = FakeStore();
    final h = await TextHarness.pump(t, store: store, data: await textData(store, 'start'));
    await h.focusEditor(t);
    await h.type(t, 'A');
    store.putGate = Completer<void>();
    h.c.commitOpenEditors();
    final frozen = h.c.page; // what the host captures when the page closes
    final data = textCodec.decode((frozen.node(h.id)! as BoxRecord).data!.decode(), 1);
    expect(data.draft, contains('A'));
    expect(data.draftBy, TextHarness.device);
    store.putGate!.complete();
    await h.settle(t);
  });

  codeTest('undo and redo around a late save: redo gives the saved data', (t) async {
    final store = FakeStore();
    final data = await textData(store, 'start');
    final h = await TextHarness.pump(t, store: store, data: data);
    await h.focusEditor(t);
    await h.type(t, 'A');
    store.putGate = Completer<void>();
    h.c.commitOpenEditors(); // the step is recorded with the draft
    await t.pump();
    store.putGate!.complete();
    await h.settle(t); // the save lands on top of it
    final savedData = h.saved;
    expect(savedData.draft, isNull);
    expect(savedData.file, isNot(data.file));
    h.c.undo();
    await h.settle(t);
    expect(h.saved.file, data.file);
    h.c.redo();
    await h.settle(t);
    expect(h.saved.file, savedData.file);
    expect(h.saved.draft, isNull);
  });

  codeTest('a failed put keeps the draft, shows the notice and marks the header Unsaved; Save tries again', (t) async {
    final store = PageFolderFakeStore();
    final h = await TextHarness.pump(t, store: store, data: await textData(store, 'start'));
    await h.focusEditor(t);
    store.failPut = true;
    await h.type(t, 'A');
    await h.blur(t);
    expect(h.saved.draft, contains('A'));
    expect(find.textContaining('Not saved to the file yet:'), findsOneWidget);
    expect(find.textContaining('Your text is kept in the page.'), findsOneWidget);
    expect(find.text('Unsaved'), findsOneWidget);
    store.failPut = false;
    await t.tap(find.widgetWithText(TextButton, 'Save'));
    await h.settle(t);
    expect(h.saved.draft, isNull);
    expect(find.text('Unsaved'), findsNothing);
  });

  group('loading a box with a draft', () {
    codeTest('this device\'s draft is saved on load, with exactly one put', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final data = base.copyWith(draft: 'start edited', draftBy: TextHarness.device);
      expect(store.puts, 1);
      final h = await TextHarness.pump(t, store: store, data: data);
      expect(store.puts, 2, reason: 'exactly one save');
      expect(h.saved.draft, isNull);
      expect(utf8.decode(store.folder[h.saved.file.file!]!), 'start edited');
      expect(h.c.canUndo, isFalse, reason: 'a save has no undo step of its own');
    });

    codeTest('another device\'s draft is not saved on load; its Save button saves it', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final data = base.copyWith(draft: 'theirs', draftBy: 'device-b');
      final h = await TextHarness.pump(t, store: store, data: data);
      expect(store.puts, 1);
      expect(h.saved.draft, 'theirs');
      expect(find.text('Unsaved text from another device or an earlier version'), findsOneWidget);
      await t.tap(find.widgetWithText(TextButton, 'Save'));
      await h.settle(t);
      expect(store.puts, 2);
      expect(h.saved.draft, isNull);
      expect(utf8.decode(store.folder[h.saved.file.file!]!), 'theirs');
    });

    codeTest('editing another device\'s draft here makes it this device\'s', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(
        t,
        store: store,
        data: base.copyWith(draft: 'theirs', draftBy: 'device-b'),
      );
      await h.focusEditor(t);
      await h.type(t, 'x');
      expect(h.saved.draftBy, TextHarness.device);
      expect(find.text('Unsaved text from another device or an earlier version'), findsNothing);
    });

    codeTest('a draft whose file is still syncing waits, and saves when the file arrives', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final bytes = store.folder.remove(base.file.file)!;
      final h = await TextHarness.pump(
        t,
        store: store,
        data: base.copyWith(draft: 'start!', draftBy: TextHarness.device),
      );
      expect(store.puts, 1, reason: 'nothing is written while the file is not there');
      expect(find.text('Waiting for the file to finish syncing'), findsOneWidget);
      await t.tap(find.widgetWithText(TextButton, 'Save')); // still waits
      await h.settle(t);
      expect(store.puts, 1);
      expect(h.saved.draft, 'start!');
      store.arrive(base.file.file!, bytes);
      await h.settle(t);
      expect(store.puts, 2);
      expect(h.saved.draft, isNull);
    });

    codeTest('a forced Save waiting for the file is forgotten when the text changes outside', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final bytes = store.folder.remove(base.file.file)!;
      final h = await TextHarness.pump(
        t,
        store: store,
        data: base.copyWith(draft: 'theirs', draftBy: 'device-b'),
      );
      await t.tap(find.widgetWithText(TextButton, 'Save')); // forced; waits for the file
      await h.settle(t);
      h.c.editBox(h.id, base.copyWith(draft: 'theirs again', draftBy: 'device-b'));
      await h.settle(t);
      store.arrive(base.file.file!, bytes);
      await h.settle(t);
      expect(store.puts, 1, reason: 'the force was for the text the button was pressed on');
      expect(h.saved.draft, 'theirs again');
      expect(h.saved.draftBy, 'device-b');
    });

    codeTest('no owner known: a draft with no owner waits for Save, with the neutral notice', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(t, store: store, data: base.copyWith(draft: 'start edited'), owner: null);
      expect(store.puts, 1, reason: 'two nulls are not a match');
      expect(h.saved.draft, 'start edited');
      expect(find.text('Unsaved text from another device or an earlier version'), findsOneWidget);
    });

    codeTest('no owner known: typing writes no draftBy and never saves by itself', (t) async {
      final store = FakeStore();
      final h = await TextHarness.pump(t, store: store, data: await textData(store, 'start'), owner: null);
      await h.focusEditor(t);
      await h.type(t, 'x');
      await h.blur(t);
      expect(h.saved.draft, contains('x'));
      expect(h.saved.draftBy, isNull);
      expect(store.puts, 1);
    });

    codeTest('typing over a draft another writer left replaces draftBy; with no owner it is dropped', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(
        t,
        store: store,
        data: base.copyWith(draft: 'theirs', draftBy: 'device-b'),
        owner: null,
      );
      await h.focusEditor(t);
      await h.type(t, 'x');
      expect(h.saved.draftBy, isNull, reason: 'never kept from another writer');
    });

    codeTest('two installs with the same device name: one\'s draft waits for Save on the other', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final a = 'a' * 32;
      final b = 'b' * 32;
      final h = await TextHarness.pump(t, store: store, data: base, owner: a, deviceName: 'same-name');
      await h.focusEditor(t);
      await h.type(t, 'x');
      final left = h.saved;
      expect(left.draftBy, a);
      await t.pumpWidget(const SizedBox());
      final other = await TextHarness.pump(t, store: store, data: left, owner: b, deviceName: 'same-name');
      expect(store.puts, 1, reason: 'the other install does not save it');
      expect(other.saved.draft, left.draft);
      expect(find.text('Unsaved text from another device or an earlier version'), findsOneWidget);
      await t.tap(find.widgetWithText(TextButton, 'Save'));
      await other.settle(t);
      expect(other.saved.draft, isNull);
      expect(store.puts, 2);
    });

    codeTest('an old draft whose draftBy is this computer\'s device name waits, with the neutral notice', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(
        t,
        store: store,
        data: base.copyWith(draft: 'old', draftBy: TextHarness.device),
        owner: 'c' * 32,
      );
      expect(store.puts, 1);
      expect(h.saved.draft, 'old');
      expect(find.text('Unsaved text from another device or an earlier version'), findsOneWidget);
    });

    codeTest('R-8 reload equivalence: type with an owner, save the page, reload: same draftBy, and it saves', (t) async {
      final store = FakeStore();
      final owner = 'd' * 32;
      final h = await TextHarness.pump(t, store: store, data: await textData(store, 'start'), owner: owner);
      await h.focusEditor(t);
      await h.type(t, 'x');
      expect(h.saved.draftBy, owner);
      final reloaded = readPage(writePage(h.c.page));
      final rec = reloaded.node(h.id)! as BoxRecord;
      final data = textCodec.decode(rec.data!.decode(), 1);
      expect(data.draftBy, owner);
      await t.pumpWidget(const SizedBox());
      final again = await TextHarness.pump(t, store: store, data: data, owner: owner);
      expect(again.saved.draft, isNull, reason: 'the draft saved on load');
      expect(store.puts, 2);
    });

codeTest('a draft whose file is damaged waits and says why', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      store.folder[base.file.file!] = bytesOf('stort');
      final h = await TextHarness.pump(
        t,
        store: store,
        data: base.copyWith(draft: 'start!', draftBy: TextHarness.device),
      );
      expect(store.puts, 1);
      expect(find.text('Can\'t save: the file can\'t be read'), findsOneWidget);
      expect(h.saved.draft, 'start!');
    });
  });

  codeTest('an outside change while a save runs is not committed over', (t) async {
    final store = FakeStore();
    final h = await TextHarness.pump(t, store: store, data: await textData(store, 'start'));
    await h.focusEditor(t);
    await h.type(t, 'A');
    store.putGate = Completer<void>();
    h.c.commitOpenEditors(); // the save's put waits at the gate
    await t.pump();
    // A change the host has not shown the box yet (commit does not rebuild it).
    h.c.commit(h.id, h.saved.copyWith(draft: 'outside', draftBy: 'device-b'));
    store.putGate!.complete();
    await h.settle(t);
    expect(h.saved.draft, 'outside');
    expect(h.saved.draftBy, 'device-b');
  });

  codeTest('a save the page refuses keeps the draft and its notice', (t) async {
    final store = FakeStore();
    final base = await textData(store, 'start');
    final h = await TextHarness.pump(t, store: store, data: base.copyWith(draft: 'theirs', draftBy: 'device-b'));
    store.putGate = Completer<void>();
    await t.tap(find.widgetWithText(TextButton, 'Save')); // forced; the put waits
    await t.pump();
    // The host swaps the box for its view once the page is read-only, so the
    // editing widget is read after the save ended, not looked at.
    final f = find.byWidgetPredicate((w) => w.runtimeType.toString() == '_TextFileBox');
    final editing = (f.evaluate().single as StatefulElement).state as dynamic;
    h.c.readOnly = true; // the page refuses changes from now on
    store.putGate!.complete();
    await h.settle(t);
    expect((editing.debugData as TextFileData).draft, 'theirs', reason: 'the widget still holds the draft');
    expect(h.saved.draft, 'theirs');
    expect(find.text('Unsaved text from another device or an earlier version'), findsOneWidget);
  });

  codeTest('a Save queued during a save is forgotten when another device\'s draft arrives', (t) async {
    final store = FakeStore();
    final h = await TextHarness.pump(t, store: store, data: await textData(store, 'start'));
    await h.focusEditor(t);
    await h.type(t, 'A');
    store.putGate = Completer<void>();
    h.c.commitOpenEditors(); // the save's put waits at the gate
    await t.pump();
    await sendCtrl(t, LogicalKeyboardKey.keyS); // queued, forced
    h.c.editBox(h.id, h.saved.copyWith(draft: 'theirs', draftBy: 'device-b'));
    await t.pump();
    store.putGate!.complete();
    await h.settle(t);
    expect(store.puts, 2, reason: 'only the first save\'s put; nothing of the other device\'s text');
    expect(h.saved.draft, 'theirs');
    expect(h.saved.draftBy, 'device-b');
  });

  codeTest('a box whose raw data the codec would write differently is still saved', (t) async {
    final store = FakeStore();
    final base = await textData(store, 'start');
    final h = await TextHarness.pump(
      t,
      store: store,
      data: base,
      raw: {
        // No name, size or preview, and a key from a newer writer.
        'file': {'hash': base.file.hash, 'file': base.file.file, 'later': 1},
        'draft': 'start edited',
        'draftBy': TextHarness.device,
      },
    );
    expect(store.puts, 2, reason: 'one save, no orphan files');
    expect(h.saved.draft, isNull);
    expect(utf8.decode(store.folder[h.saved.file.file!]!), 'start edited');
  });

  codeTest('one save at a time per box: a trigger during a save runs another after it', (t) async {
    final store = FakeStore();
    final h = await TextHarness.pump(t, store: store, data: await textData(store, 'start'));
    await h.focusEditor(t);
    await h.type(t, 'A');
    store.putGate = Completer<void>();
    h.c.commitOpenEditors(); // save 1 begins and waits at the gate
    await t.pump();
    await h.type(t, 'B'); // a new session; the data now differs from save 1's
    h.c.commitOpenEditors(); // a trigger during save 1
    await t.pump();
    expect(store.puts, 2, reason: 'the second save has not begun');
    store.putGate!.complete();
    await h.settle(t);
    expect(store.maxRunning, 1);
    expect(store.puts, 3);
    expect(h.saved.draft, isNull);
    final text = utf8.decode(store.folder[h.saved.file.file!]!);
    expect(text, contains('A'));
    expect(text, contains('B'));
  });

  codeTest('Ctrl+S saves while editing', (t) async {
    final store = FakeStore();
    final h = await TextHarness.pump(t, store: store, data: await textData(store, 'start'));
    await h.focusEditor(t);
    await h.type(t, 'A');
    expect(h.saved.draft, isNotNull);
    await sendCtrl(t, LogicalKeyboardKey.keyS);
    await h.settle(t);
    expect(h.saved.draft, isNull);
    expect(utf8.decode(store.folder[h.saved.file.file!]!), contains('A'));
  });

  codeTest('the save keeps the file\'s BOM, line breaks and final break', (t) async {
    final store = FakeStore();
    final raw = [0xEF, 0xBB, 0xBF, ...utf8.encode('one\r\ntwo\r\n')];
    final ref = await storeIncoming(IncomingFile('crlf.txt', Uint8List.fromList(raw)), store);
    final h = await TextHarness.pump(t, store: store, data: TextFileData(file: ref, preview: 'one\ntwo'));
    await h.focusEditor(t);
    expect(h.controllerIn(t).text, 'one\ntwo');
    h.controllerIn(t).selection = const CodeLineSelection.collapsed(index: 1, offset: 3);
    await h.type(t, '!');
    await h.blur(t);
    final out = store.folder[h.saved.file.file!]!;
    expect(out, [0xEF, 0xBB, 0xBF, ...utf8.encode('one\r\ntwo!\r\n')]);
  });

  // Review 2026-12-26, area R-3.
  codeTest('a U+FEFF after the BOM survives an edit of the last character', (t) async {
    final store = FakeStore();
    final raw = [0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF, 0x61, 0x62, 0x63];
    final ref = await storeIncoming(IncomingFile('two.txt', Uint8List.fromList(raw)), store);
    final h = await TextHarness.pump(t, store: store, data: TextFileData(file: ref, preview: 'abc'));
    await h.focusEditor(t);
    expect(h.controllerIn(t).text, '\uFEFFabc');
    h.controllerIn(t).selection = const CodeLineSelection(baseIndex: 0, baseOffset: 3, extentIndex: 0, extentOffset: 4);
    await h.type(t, 'X');
    await h.blur(t);
    expect(store.folder[h.saved.file.file!]!, [0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF, 0x61, 0x62, 0x58]);
  });

  codeTest('an outside change of the file loads the other text into the editor', (t) async {
    final store = FakeStore();
    final data = await textData(store, 'one');
    final h = await TextHarness.pump(t, store: store, data: data);
    expect(h.controllerIn(t).text, 'one');
    final other = await textData(store, 'two');
    h.c.editBox(h.id, other);
    await h.settle(t);
    expect(h.controllerIn(t).text, 'two');
  });

  codeTest('a refused write makes the editor read-only; the page keeps the last draft', (t) async {
    final store = FakeStore();
    final h = await TextHarness.pump(t, store: store, data: await textData(store, 'start'));
    await h.focusEditor(t);
    await h.type(t, 'A');
    final before = h.saved.draft;
    h.c.readOnly = true;
    h.controllerIn(t).replaceSelection('B');
    expect(h.saved.draft, before);
    expect(t.state<CodeEditorBoxState<TextFileData>>(find.byType(CodeEditorBox<TextFileData>)).blocked, isTrue);
  });

  group('the draft cap', () {
    codeTest('an edit that would take the draft over 1 MiB is refused with the notice', (t) async {
      final store = FakeStore();
      final data = await textData(store, 'a' * (1024 * 1024));
      final h = await TextHarness.pump(t, store: store, data: data);
      await h.focusEditor(t);
      await h.type(t, 'b');
      expect(h.saved.draft, isNull);
      expect(find.text('A text file can be edited here up to 1 MB.'), findsOneWidget);
    });

    codeTest('the cap counts the file\'s BOM and line breaks: a saved file never exceeds 1 MiB', (t) async {
      final store = FakeStore();
      // BOM, two CRLF-separated lines and a final CRLF: 3 + 524283 + 2 + 524286 + 2
      // bytes, exactly 1 MiB.
      final raw = [
        0xEF, 0xBB, 0xBF,
        ...utf8.encode('a' * 524283), 0x0D, 0x0A,
        ...utf8.encode('b' * 524286), 0x0D, 0x0A,
      ];
      final ref = await storeIncoming(IncomingFile('edge.txt', Uint8List.fromList(raw)), store);
      expect(ref.size, 1024 * 1024);
      final h = await TextHarness.pump(t, store: store, data: TextFileData(file: ref, preview: 'a'));
      await h.focusEditor(t);
      // A line break adds two bytes in the file, one in the editor's text.
      await h.type(t, '\n');
      expect(h.saved.draft, isNull, reason: 'the saved file would be 1 MiB + 2');
      expect(find.text('A text file can be edited here up to 1 MB.'), findsOneWidget);
    });
  });

  group('limits and states', () {
    codeTest('a file over 1 MiB opens read-only with the notice', (t) async {
      final store = FakeStore();
      final data = await textData(store, 'a' * (2 * 1024 * 1024));
      await TextHarness.pump(t, store: store, data: data);
      expect(find.byType(CodeEditorBox<TextFileData>), findsNothing);
      expect(find.text('Too large to edit here (over 1 MB).'), findsOneWidget);
      expect(find.byType(CodeEditor), findsOneWidget);
    });

    codeTest('the too-large notice is muted; the unreadable file\'s is an error colour', (t) async {
      final store = FakeStore();
      final big = await textData(store, 'a' * (2 * 1024 * 1024));
      await TextHarness.pump(t, store: store, data: big);
      final scheme = Theme.of(t.element(find.byType(CodeEditor))).colorScheme;
      Color? colorOf(String text) => t.widget<Text>(find.text(text)).style?.color;
      expect(colorOf('Too large to edit here (over 1 MB).'), scheme.onSurfaceVariant);
    });

    codeTest('the damaged-file notice is an error colour', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      store.folder[base.file.file!] = bytesOf('stort');
      await TextHarness.pump(t, store: store, data: base);
      final scheme = Theme.of(t.element(find.byType(CodeEditor))).colorScheme;
      expect(t.widget<Text>(find.text(textFileUnreadableNotice)).style?.color, scheme.error);
    });

    codeTest('while the file loads the box says so in the small muted style', (t) async {
      final store = FakeStore();
      final h = await TextHarness.pump(t, store: store, data: await textData(store, 'start'), settle: false);
      final text = t.widget<Text>(find.text('Loading…'));
      final scheme = Theme.of(t.element(find.text('Loading…'))).colorScheme;
      expect(text.style?.color, scheme.onSurfaceVariant);
      expect(text.style?.fontSize, NotedTypography.of(t.element(find.text('Loading…'))).small.fontSize);
      await h.settle(t);
    });

    codeTest('the More button is an icon the size of a control', (t) async {
      final store = FakeStore();
      await TextHarness.pump(t, store: store, data: await textData(store, 'start'));
      final control = NotedMetrics.of(t.element(find.byType(CodeEditor))).control;
      expect(t.getSize(find.byKey(const ValueKey('textfile-more'))), Size(control, control));
      expect(find.byIcon(Icons.more_vert_rounded), findsOneWidget);
    });

    codeTest('a damaged file says so and shows the preview read-only', (t) async {
      final store = FakeStore();
      final data = await textData(store, 'start');
      store.folder[data.file.file!] = bytesOf('stort');
      await TextHarness.pump(t, store: store, data: data);
      expect(find.text('This file can\'t be read: it changed outside Noted or is damaged.'), findsOneWidget);
      expect(find.byType(CodeEditorBox<TextFileData>), findsNothing);
      expect(t.widget<CodeEditor>(find.byType(CodeEditor)).readOnly, isTrue);
      expect(t.widget<CodeEditor>(find.byType(CodeEditor)).controller!.text, 'start');
    });

    codeTest('a file that has not arrived shows Still syncing, and the text when it does', (t) async {
      final store = FakeStore();
      final data = await textData(store, 'start');
      final bytes = store.folder.remove(data.file.file)!;
      final h = await TextHarness.pump(t, store: store, data: data);
      expect(find.byKey(const ValueKey('still-syncing')), findsOneWidget);
      store.arrive(data.file.file!, bytes);
      await h.settle(t);
      expect(h.controllerIn(t).text, 'start');
    });

    codeTest('a file that is not UTF-8 text is not edited', (t) async {
      final store = FakeStore();
      final ref = await storeIncoming(IncomingFile('bad.txt', Uint8List.fromList([0x61, 0xFF, 0xFE])), store);
      await TextHarness.pump(t, store: store, data: TextFileData(file: ref));
      expect(find.text('This file can\'t be shown as text: it is not valid UTF-8.'), findsOneWidget);
      expect(find.byType(CodeEditorBox<TextFileData>), findsNothing);
    });
  });

  group('Open a copy in another app', () {
    Future<void> openMenu(WidgetTester t) async {
      await t.tap(find.byKey(const ValueKey('textfile-more')));
      await t.pumpAndSettle();
      await t.tap(find.text('Open a copy in another app'));
      await t.pump();
    }

    codeTest('passes the bytes, never a folder file name', (t) async {
      final store = FakeStore();
      final data = await textData(store, 'start');
      final h = await TextHarness.pump(t, store: store, data: data);
      await openMenu(t);
      await h.settle(t);
      expect(store.opened, hasLength(1));
      expect(store.opened.single.$1, 'a.txt');
      expect(store.opened.single.$2, isNull);
      expect(store.opened.single.$3, bytesOf('start'));
    });

    codeTest('with a text that is not saved yet: it is in the copy, and nothing is stored', (t) async {
      final store = FakeStore();
      final data = (await textData(store, 'start')).copyWith(draft: 'theirs', draftBy: 'device-b');
      final h = await TextHarness.pump(t, store: store, data: data);
      final stored = store.folder.length;
      await openMenu(t);
      await h.settle(t);
      expect(store.opened.single.$3, bytesOf('theirs'));
      expect((store.folder.length, h.saved.draft), (stored, 'theirs'));
    });

    codeTest('asks first for a file the system would run', (t) async {
      // A name the platform running the test treats as runnable: `sh` is not
      // on Windows' list, `bat` is.
      final name = Platform.isWindows ? 'run.bat' : 'run.sh';
      expect(isRunnableFileName(name), isTrue, reason: 'the test needs a runnable name on this platform');
      final store = FakeStore();
      final data = await textData(store, 'echo hi', name: name);
      final h = await TextHarness.pump(t, store: store, data: data);
      await openMenu(t);
      await h.settle(t);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('open-confirm-dialog')), findsOneWidget);
      expect(store.opened, isEmpty);
      await t.tap(find.text('Open').last);
      await t.pumpAndSettle();
      await h.settle(t);
      expect(store.opened, hasLength(1));
      expect(store.opened.single.$2, isNull);
    });
  });

  test('convertAttachments converts the file and leaves the draft', () async {
    final store = PageFolderFakeStore();
    final data = (await textData(store, 'start')).copyWith(draft: 'd', draftBy: 'x');
    final module = TextFileModule();
    final embedded = await module.convertAttachments(data, AttachmentStorage.embedded, store, []);
    expect(embedded!.file.isEmbedded, isTrue);
    expect(embedded.draft, 'd');
    expect(embedded.draftBy, 'x');
    expect(embedded.preview, data.preview);
    final back = await module.convertAttachments(embedded, AttachmentStorage.folder, store, []);
    expect(back!.file.isEmbedded, isFalse);
    expect(back.file.file, data.file.file);
  });

  test('fileAffinity is 0: files still make file boxes', () {
    expect(TextFileModule().fileAffinity(IncomingFile('a.txt', bytesOf('x'))), 0);
  });

  codeTest('a disallowed type renders its snapshot', (t) async {
    final store = FakeStore();
    final data = await textData(store, 'hello there');
    await TextHarness.pump(t, store: store, data: data, disallowed: {TextFileCodec.id});
    expect(find.byType(CodeEditor), findsNothing);
    expect(find.textContaining('[text file: a.txt]'), findsOneWidget);
    expect(find.textContaining('hello there'), findsOneWidget);
  });

  group('export', () {
    final module = TextFileModule();
    ExportContext ctx(AttachmentStore? s) => ExportContext(attachments: s, size: const Size(520, 320));

    test('the file, under its name', () async {
      final store = FakeStore();
      final data = await textData(store, 'start', name: 'n.md');
      final f = await module.export(data, ExportFormat.original, ctx(store));
      expect(f!.name, 'n.md');
      expect(f.bytes, bytesOf('start'));
      expect(module.exportFormats(data), [ExportFormat.original]);
    });

    test('a pending draft is exported in the file\'s format and never written', () async {
      final store = FakeStore();
      final ref = await storeIncoming(IncomingFile('n.txt', bytesOf('a\r\nb\r\n')), store);
      final data = TextFileData(file: ref, draft: 'a\nb\nc');
      final puts = store.puts;
      final files = Map.of(store.folder);
      final f = await module.export(data, ExportFormat.original, ctx(store));
      expect(f!.name, 'n.txt');
      expect(f.bytes, bytesOf('a\r\nb\r\nc\r\n'));
      expect(store.puts, puts);
      expect(store.folder, files);
    });

    test('a pending draft is exported without a store', () async {
      final store = FakeStore(storage: AttachmentStorage.embedded);
      final ref = await storeIncoming(IncomingFile('n.txt', bytesOf('a\r\nb\r\n')), store);
      expect(ref.isEmbedded, isTrue);
      final f = await module.export(TextFileData(file: ref, draft: 'x\ny'), ExportFormat.original, ctx(null));
      expect(f!.bytes, bytesOf('x\r\ny\r\n'));
    });

    test('a pending draft whose file can not be read is exported in the default format', () async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      store.folder.remove(base.file.file);
      final f = await module.export(base.copyWith(draft: 'one\ntwo'), ExportFormat.original, ctx(store));
      expect(f!.bytes, encodeTextFile('one\ntwo', const TextFileFormat()));
      expect(f.bytes, bytesOf('one\ntwo'));
    });
  });

  group('Insert and New text file', () {
    Future<(TextHarness, FakeStore)> pumpEmpty(WidgetTester t) async {
      final store = FakeStore();
      final h = await TextHarness.pump(t, store: store, data: await textData(store, 'first'));
      return (h, store);
    }

    Iterable<BoxRecord> added(TextHarness h) => h.c.page.nodes.whereType<BoxRecord>().where((b) => b.id != h.id);

    codeTest('Insert text file makes a box for each accepted file and refuses the others', (t) async {
      final (h, store) = await pumpEmpty(t);
      store.toPick = [
        IncomingFile('notes.txt', bytesOf('hello')),
        IncomingFile('tool.exe', bytesOf('MZ')),
        IncomingFile('huge.txt', Uint8List(5 * 1024 * 1024 + 1)),
        IncomingFile('bad.txt', Uint8List.fromList([0x61, 0xFF])),
        IncomingFile('src.dart', bytesOf('void main() {}')),
      ];
      final canvas = t.state<PageCanvasState>(find.byType(PageCanvas));
      final cmd = canvas.commands[TextFileCommands.insert]!;
      expect(cmd.label, 'Insert text file');
      expect(cmd.text!(), 'Text file');
      await canvas.commands.invoke(TextFileCommands.insert);
      await h.settle(t);
      final boxes = added(h).toList();
      expect(boxes, hasLength(2));
      expect(boxes.every((b) => b.typeId == 'noted.textfile'), isTrue);
      final first = textCodec.decode(boxes.first.data!.decode(), 1);
      expect(first.file.name, 'notes.txt');
      expect(first.preview, 'hello');
      expect(store.folder, contains(first.file.file));
      for (final n in ['tool.exe', 'huge.txt', 'bad.txt']) {
        expect(store.notices, contains('"$n" can\'t be opened in place. Use Insert → File.'));
      }
      expect(store.notices, hasLength(3));
    });

    codeTest('text files inserted from Focus view leave it, and the last one is selected', (t) async {
      final (h, store) = await pumpEmpty(t);
      final canvas = t.state<PageCanvasState>(find.byType(PageCanvas));
      store.toPick = [IncomingFile('one.txt', bytesOf('1')), IncomingFile('two.txt', bytesOf('2'))];
      expect(h.c.enterFocusView(h.id), isTrue);
      await t.pump();
      await canvas.commands.invoke(TextFileCommands.insert);
      await h.settle(t);
      expect(added(h), hasLength(2));
      expect(h.c.focusViewId, isNull);
      expect(h.c.selectedId, added(h).last.id);

      expect(h.c.enterFocusView(h.id), isTrue);
      await t.pump();
      await canvas.commands.invoke(TextFileCommands.newFile);
      await h.settle(t);
      expect(added(h), hasLength(3));
      expect(h.c.focusViewId, isNull);
    });

    codeTest('New text file makes an empty untitled.txt', (t) async {
      final (h, store) = await pumpEmpty(t);
      final canvas = t.state<PageCanvasState>(find.byType(PageCanvas));
      expect(canvas.commands[TextFileCommands.newFile]!.label, 'New text file');
      await canvas.commands.invoke(TextFileCommands.newFile);
      await h.settle(t);
      final box = added(h).single;
      final data = textCodec.decode(box.data!.decode(), 1);
      expect(data.file.name, 'untitled.txt');
      expect(data.file.size, 0);
      expect(store.folder[data.file.file], isEmpty);
      expect(data.draft, isNull);
    });
  });

  codeTest('a keystroke on a 1 MiB draft in an embedded 1 MiB file does not encode the file again', (t) async {
    final store = FakeStore(storage: AttachmentStorage.embedded);
    final text = ('line of text\n' * 90000).substring(0, 1024 * 1024);
    final data = await textData(store, text);
    expect(data.file.isEmbedded, isTrue);
    final h = await TextHarness.pump(t, store: store, data: data);
    await h.focusEditor(t);
    final ctl = h.controllerIn(t);
    ctl.selection = const CodeLineSelection.collapsed(index: 0, offset: 0);
    // Taking one character out and putting it back keeps the text at 1 MiB.
    ctl.deleteForward();
    await t.pump();
    final encodes = debugBase64Encodes;
    final times = <int>[];
    for (var i = 0; i < 9; i++) {
      final w = Stopwatch()..start();
      ctl.replaceSelection('x');
      w.stop();
      times.add(w.elapsedMilliseconds);
      ctl.deleteBackward();
    }
    expect(debugBase64Encodes, encodes, reason: 'the embedded file was encoded again');
    // A loose smoke check: the fastest of nine, so a slow frame is not measured.
    times.sort();
    expect(times.first, lessThan(150), reason: 'keystroke times (ms) $times');
    expect(h.saved.draft, isNotNull);
  });
}
