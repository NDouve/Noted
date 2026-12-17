// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart' show TextButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:re_editor/re_editor.dart';

import 'code_test_support.dart';

void main() {
  codeTest('every keystroke commits to the page, with no undo step', (t) async {
    final h = await CodeHarness.pump(t);
    await h.focusEditor(t);
    await h.type(t, 'a');
    expect(h.saved.text, 'a');
    await h.type(t, 'b');
    expect(h.saved.text, 'ab');
    expect(h.c.canUndo, isFalse, reason: 'the session has not ended');
  });

  codeTest('typing then blur is one canvas undo step; undo restores the start', (t) async {
    final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
    await h.focusEditor(t);
    await h.type(t, 'a');
    await h.type(t, 'b');
    await h.type(t, 'c');
    await h.blur(t);
    expect(h.c.canUndo, isTrue);
    expect(h.saved.text, contains('abc'));
    h.c.undo();
    await t.pump();
    expect(h.saved.text, 'start');
    expect(h.c.canUndo, isFalse, reason: 'one step, not one per keystroke');
    expect(h.controllerIn(t).text, 'start', reason: 'the editor shows the restored text');
    h.c.redo();
    await t.pump();
    expect(h.saved.text, contains('abc'));
  });

  codeTest('a session that changed nothing records no step', (t) async {
    final h = await CodeHarness.pump(t, data: const CodeData(text: 'x'));
    await h.focusEditor(t);
    await h.blur(t);
    expect(h.c.canUndo, isFalse);
    // Typed and typed back: the data at the end is the data at the start.
    await h.focusEditor(t);
    await h.type(t, 'y');
    expect(h.saved.text, contains('y'));
    h.controllerIn(t).deleteBackward();
    await t.pump();
    expect(h.saved.text, 'x');
    await h.blur(t);
    expect(h.c.canUndo, isFalse);
  });

  codeTest('a language change while typing keeps the text and is its own step', (t) async {
    final h = await CodeHarness.pump(t, data: const CodeData(extra: {'x-keep': 1}));
    await h.focusEditor(t);
    await h.type(t, 'abc');
    expect(h.c.canUndo, isFalse);
    await t.tap(find.byTooltip('Language'));
    await t.pumpAndSettle();
    await t.tap(find.text('Dart').last);
    await t.pumpAndSettle();
    expect(h.saved.language, 'dart');
    expect(h.saved.text, 'abc');
    expect(h.saved.extra, {'x-keep': 1});
    expect(h.controllerIn(t).text, 'abc', reason: 'the typed text is not lost');
    // Two steps: the typing, then the language.
    h.c.undo();
    await t.pump();
    expect(h.saved.language, 'plain');
    expect(h.saved.text, 'abc');
    h.c.undo();
    await t.pump();
    expect(h.saved.text, '');
    expect(h.c.canUndo, isFalse);
  });

  codeTest('a language change with the editor still focused ends the typing session first', (t) async {
    final h = await CodeHarness.pump(t);
    await h.focusEditor(t);
    await h.type(t, 'abc');
    expect(h.c.canUndo, isFalse);
    h.editor(t).editData((d) => d.copyWith(language: 'dart'));
    await t.pump();
    expect(h.c.canUndo, isTrue);
    h.c.undo();
    await t.pump();
    expect(h.saved.language, 'plain', reason: 'the language is its own, last step');
    expect(h.saved.text, 'abc');
    h.c.undo();
    await t.pump();
    expect(h.saved.text, '');
    expect(h.c.canUndo, isFalse);
  });

  codeTest('an outside change during typing loads without losing what was committed', (t) async {
    final h = await CodeHarness.pump(t);
    await h.focusEditor(t);
    await h.type(t, 'abc');
    expect(h.saved.text, 'abc', reason: 'committed before the outside change');
    // A merge, reload or sync brings other data for the box.
    h.c.editBox(h.id, const CodeData(text: 'abc and theirs'));
    await t.pump();
    expect(h.controllerIn(t).text, 'abc and theirs');
    expect(h.saved.text, 'abc and theirs');
    await h.blur(t);
    expect(h.c.canUndo, isFalse, reason: 'the outside change is no undo step of the session');
  });

  codeTest('the module\'s own editBox is not an outside change', (t) async {
    final h = await CodeHarness.pump(t);
    await h.focusEditor(t);
    await h.type(t, 'abc');
    await h.blur(t); // ends the session: editBox
    expect(h.c.canUndo, isTrue);
    expect(h.controllerIn(t).canUndo, isTrue, reason: 'the editor\'s own history was not cleared');
    expect(h.editor(t).text, 'abc');
  });

  codeTest('Ctrl+Z after an outside load keeps the change', (t) async {
    final h = await CodeHarness.pump(t, data: const CodeData(text: 'old'));
    await h.focusEditor(t);
    await h.type(t, 'X');
    h.c.editBox(h.id, const CodeData(text: 'new text'));
    await t.pump();
    expect(h.controllerIn(t).canUndo, isFalse);
    await h.focusEditor(t);
    await sendCtrl(t, LogicalKeyboardKey.keyZ);
    expect(h.controllerIn(t).text, 'new text', reason: 'the editor\'s history cannot bring back older text');
    expect(h.saved.text, 'new text');
  });

  codeTest('typing after a cancelled leave opens a new session', (t) async {
    final h = await CodeHarness.pump(t);
    await h.focusEditor(t);
    await h.type(t, 'a');
    h.c.commitOpenEditors(); // a page switch that was then cancelled
    expect(h.c.canUndo, isTrue);
    await h.type(t, 'b'); // focus never left the editor
    expect(h.saved.text, 'ab');
    h.c.commitOpenEditors();
    h.c.undo();
    await t.pump();
    expect(h.saved.text, 'a', reason: 'the second session is its own step');
    h.c.undo();
    await t.pump();
    expect(h.saved.text, '');
  });

  codeTest('commitOpenEditors ends the session synchronously', (t) async {
    final h = await CodeHarness.pump(t);
    await h.focusEditor(t);
    await h.type(t, 'a');
    expect(h.c.canUndo, isFalse);
    h.c.commitOpenEditors();
    expect(h.c.canUndo, isTrue);
  });

  group('keys', () {
    codeTest('Tab indents with two spaces, Shift+Tab takes them off', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'a\nb'));
      await h.focusEditor(t);
      final ctl = h.controllerIn(t);
      ctl.selectAll();
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      expect(ctl.text, '  a\n  b');
      expect(h.saved.text, '  a\n  b');
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pump();
      expect(ctl.text, 'a\nb');
    });

    codeTest('Tab at the caret inserts the indent', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'ab'));
      await h.focusEditor(t);
      final ctl = h.controllerIn(t);
      ctl.selection = const CodeLineSelection.collapsed(index: 0, offset: 0);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      expect(ctl.text, '  ab');
    });

    codeTest('text that indents with tabs gets tabs', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: '\tx\ny'));
      await h.focusEditor(t);
      final ctl = h.controllerIn(t);
      ctl.selectAll();
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      expect(ctl.text, '\t\tx\n\ty');
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pump();
      expect(ctl.text, '\tx\ny');
      expect(h.saved.text, '\tx\ny');
    });

    codeTest('Escape leaves the editor, even with a selection, and ends the session', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'ab'));
      await h.focusEditor(t);
      await h.type(t, 'c');
      h.controllerIn(t).selectAll();
      await t.pump();
      expect(find.byType(CodeEditor), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      expect(h.c.editingId, isNull);
      expect(h.c.canUndo, isTrue, reason: 'the session ended');
      expect(h.c.selectedId, h.id, reason: 'the box stays selected');
    });
  });

  group('the cap', () {
    final full = 'a' * codeBlockMaxBytes;

    codeTest('an edit over 256 KiB is refused with the notice', (t) async {
      final h = await CodeHarness.pump(t, data: CodeData(text: full));
      await h.focusEditor(t);
      await h.type(t, 'b');
      expect(h.controllerIn(t).text, full, reason: 'the edit is taken back');
      expect(h.saved.text, full);
      expect(find.text(codeBlockCapNotice), findsOneWidget);
      expect(codeBlockCapNotice, 'A code block holds up to 256 KB. Use a text file for more.');
    });

    codeTest('a block already over the cap can be trimmed but not grown', (t) async {
      final over = 'a' * (codeBlockMaxBytes + 10);
      final h = await CodeHarness.pump(t, data: CodeData(text: over));
      await h.focusEditor(t);
      await h.type(t, 'b');
      expect(h.saved.text, over, reason: 'growing is refused');
      final ctl = h.controllerIn(t);
      ctl.selection = const CodeLineSelection(baseIndex: 0, baseOffset: 0, extentIndex: 0, extentOffset: 5);
      await t.pump();
      ctl.deleteSelection();
      await t.pump();
      expect(h.saved.text.length, codeBlockMaxBytes + 5, reason: 'trimming is taken');
      await h.type(t, 'c');
      expect(h.saved.text.length, codeBlockMaxBytes + 5, reason: 'still over: growing is refused');
    });

    codeTest('a paste over the cap is refused, and counts UTF-8 bytes', (t) async {
      final h = await CodeHarness.pump(t, data: CodeData(text: 'a' * (codeBlockMaxBytes - 1)));
      await h.focusEditor(t);
      await h.type(t, 'é'); // two bytes: one over
      expect(h.saved.text.length, codeBlockMaxBytes - 1);
      expect(find.text(codeBlockCapNotice), findsOneWidget);
      await h.type(t, 'b'); // exactly the cap
      expect(h.saved.text.length, codeBlockMaxBytes);
      expect(find.text(codeBlockCapNotice), findsNothing, reason: 'the notice goes with the next accepted edit');
    });
  });

  codeTest('Copy puts the whole text on the clipboard', (t) async {
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final h = await CodeHarness.pump(t, data: const CodeData(text: 'one\ntwo'));
    await t.tap(find.text('Copy'));
    await t.pump();
    expect(copied, 'one\ntwo');
    expect(h.saved.text, 'one\ntwo');
  });

  codeTest('a refused write makes the editor read-only and the page keeps the last commit', (t) async {
    final h = await CodeHarness.pump(t);
    await h.focusEditor(t);
    await h.type(t, 'a');
    h.c.readOnly = true; // the page stops taking writes between two keystrokes
    h.controllerIn(t).replaceSelection('b'); // no frame yet: the editor is still mounted
    expect(h.saved.text, 'a', reason: 'the page keeps what the last commit left');
    expect(h.editor(t).blocked, isTrue);
    h.c.commitOpenEditors(); // a read-only page ends nothing
    expect(h.c.canUndo, isTrue, reason: 'the session open at the flip was recorded then (task 4)');
  });

  codeTest('a page that goes read-only mid-typing shows the read-only view; the typed text is in the page', (t) async {
    final h = await CodeHarness.pump(t, data: const CodeData(language: 'dart'));
    await h.focusEditor(t);
    await h.type(t, 'abc');
    h.c.readOnly = true;
    await t.pump();
    expect(find.byType(CodeEditorBox<CodeData>), findsNothing);
    final view = t.widget<CodeEditor>(find.byType(CodeEditor));
    expect(view.readOnly, isTrue);
    expect(view.controller!.text, 'abc');
    expect(h.saved.text, 'abc', reason: 'committed on every change');
    expect(find.text('Dart'), findsOneWidget);
    expect(find.text('Copy'), findsOneWidget);
  });

  codeTest('the read-only view shows line numbers like the editor', (t) async {
    final h = await CodeHarness.pump(t, data: const CodeData(text: 'a\nb'));
    final editorNumbers = find.byType(DefaultCodeLineNumber);
    expect(editorNumbers, findsOneWidget);
    h.c.readOnly = true;
    await t.pump();
    expect(find.byType(CodeEditorBox<CodeData>), findsNothing);
    expect(editorNumbers, findsOneWidget);
  });

  codeTest('the header controls are one control (36 px) high', (t) async {
    await CodeHarness.pump(t);
    expect(t.getSize(find.byTooltip('Language')).height, 36);
    expect(t.getSize(find.widgetWithText(TextButton, 'Copy')).height, 36);
  });

  codeTest('Insert code block adds a 480 x 240 box and selects it', (t) async {
    final h = await CodeHarness.pump(t);
    final canvas = t.state<PageCanvasState>(find.byType(PageCanvas));
    final cmd = canvas.commands['noted.code.insert']!;
    expect(cmd.label, 'Insert code block');
    expect(cmd.text!(), 'Code block');
    await canvas.commands.invoke('noted.code.insert');
    await t.pump();
    final added = h.c.page.nodes.whereType<BoxRecord>().where((b) => b.id != h.id).single;
    expect(added.typeId, 'noted.code');
    expect(added.bounds.width, 480);
    expect(added.bounds.height, 240);
    expect(h.c.selectedId, added.id);
  });
}
