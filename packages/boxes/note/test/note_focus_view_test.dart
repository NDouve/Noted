// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A note in Focus view: the same editor with its caret, commits and Undo as on
// the page, and a height that waits until Focus view ends.

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  const codec = NoteCodec();
  late CanvasController c;
  // The note's own State, above its editor.
  final noteState = find
      .ancestor(of: find.byType(AppFlowyEditor), matching: find.byWidgetPredicate((w) => '${w.runtimeType}' == '_NoteEditor'))
      .first;

  BoxRecord note(String id, String text, Bounds at) => commitBox(
    createBox(codec, at).withId(id),
    codec,
    NoteData({
      'document': {
        'type': 'page',
        'children': [
          {
            'type': 'paragraph',
            'data': {
              'delta': [
                {'insert': text},
              ],
            },
          },
        ],
      },
    }),
  );

  Future<void> frames(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  // The caret after the text of note `n`.
  Future<EditorState> pump(WidgetTester t) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0))
        .insertNode(note('n', 'alpha', const Bounds(100, 100, 300, 40)))
        .insertNode(note('m', 'other', const Bounds(500, 100, 300, 40)));
    c = CanvasController(page, ModuleRegistry()..register(const NoteModule(), alwaysOn: true, isDefault: true));
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    await frames(t);
    await t.tap(find.textContaining('alpha', findRichText: true));
    await frames(t);
    final e = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
    e.selection = Selection.collapsed(Position(path: [0], offset: 5));
    await frames(t);
    return e;
  }

  EditorState editor(WidgetTester t) => t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
  String text() => (c.page.node('n')! as BoxRecord).snapshotText;

  testWidgets('the editor, its caret and its focus are the same on entering and leaving', (t) async {
    final e = await pump(t);
    final state = t.state(noteState);
    final page = c.page;
    c.enterFocusView('n');
    await frames(t);
    expect(editor(t), same(e));
    expect(t.state(noteState), same(state));
    expect(e.selection, Selection.collapsed(Position(path: [0], offset: 5)));
    expect(c.editingId, 'n');
    expect(identical(c.page, page), isTrue, reason: 'the bigger layout writes nothing');
    c.leaveFocusView();
    await frames(t);
    expect(editor(t), same(e));
    expect(e.selection, Selection.collapsed(Position(path: [0], offset: 5)));
    expect(c.editingId, 'n');
    expect(identical(c.page, page), isTrue);
  });

  testWidgets('typing commits as usual; the box grows when Focus view ends', (t) async {
    final e = await pump(t);
    final before = c.page.node('n')!.bounds!;
    c.enterFocusView('n');
    await frames(t);
    await e.insertTextAtCurrentSelection(' typed');
    for (var i = 0; i < 6; i++) {
      await e.insertNewLine();
      await e.insertTextAtCurrentSelection('line $i');
    }
    await frames(t);
    expect(text(), startsWith('alpha typed'));
    expect(c.page.node('n')!.bounds, before, reason: 'the page keeps the box\'s size');
    c.leaveFocusView();
    await frames(t);
    expect(c.page.node('n')!.bounds!.height, greaterThan(before.height));
    expect(text(), contains('line 5'));
  });

  testWidgets('what was typed in one go in Focus view is one Ctrl+Z', (t) async {
    final e = await pump(t);
    c.enterFocusView('n');
    await frames(t);
    await e.insertTextAtCurrentSelection(' typed');
    await frames(t);
    expect(text(), 'alpha typed');
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await frames(t);
    expect(text(), 'alpha');
    expect(e.undoManager.undoStack.isEmpty, isTrue);
    expect(c.focusViewId, 'n');
  });

  testWidgets('Escape clears a text selection first, then leaves Focus view, then the editor', (t) async {
    final e = await pump(t);
    c.enterFocusView('n');
    await frames(t);
    e.selection = Selection(start: Position(path: [0]), end: Position(path: [0], offset: 3));
    await frames(t);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await frames(t);
    expect(e.selection, isNull);
    expect(c.focusViewId, 'n');
    e.selection = Selection.collapsed(Position(path: [0], offset: 2));
    await frames(t);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await frames(t);
    expect(c.focusViewId, isNull);
    expect(c.editingId, 'n');
    expect(e.selection, Selection.collapsed(Position(path: [0], offset: 2)));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await frames(t);
    expect(c.editingId, isNull);
  });
}
