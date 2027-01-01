// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Another device's change arrives in the note being edited, or the page is
// read-only for a moment: the caret stays with its text and typing goes on, and
// the editor always shows what the page holds.

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

NoteData _data(List<String> lines) => NoteData({
  'document': {
    'type': 'page',
    'children': [
      for (final l in lines)
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              if (l.isNotEmpty) {'insert': l},
            ],
          },
        },
    ],
  },
});

BoxRecord _note(List<String> lines) => commitBox(
  createBox(const NoteCodec(), const Bounds(100, 100, 300, 40)),
  const NoteCodec(),
  _data(lines),
).withId('n');

void main() {
  late CanvasController c;

  Future<void> frames(WidgetTester t, [int n = 6]) async {
    // A focused editor blinks its cursor forever: never pumpAndSettle.
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  BoxRecord box() => c.page.node('n')! as BoxRecord;
  EditorState ed(WidgetTester t) =>
      t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
  List<String> shown(WidgetTester t) => [
    for (final n in ed(t).document.root.children) n.delta!.toPlainText(),
  ];

  // The box as another device saved it.
  void outside(List<String> lines) => c.applyExternal(
    c.page.replaceNode(commitBox(box(), const NoteCodec(), _data(lines))),
    save: false,
  );

  Selection caret(int line, int offset) =>
      Selection.collapsed(Position(path: [line], offset: offset));

  Future<EditorState> open(
    WidgetTester t,
    List<String> lines,
    Selection at, {
    BoxRecord? record,
  }) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true);
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0))
          .insertNode(record ?? _note(lines)),
      modules,
    );
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text(lines.first, findRichText: true).last);
    await frames(t);
    ed(t).updateSelectionWithReason(at, reason: SelectionUpdateReason.uiEvent);
    await frames(t);
    expect(c.editingId, 'n');
    expect(ed(t).selection, at, reason: 'control');
    return ed(t);
  }

  // A key press as the platform sends it, at the caret.
  Future<void> key(WidgetTester t, String text) async {
    final now = t.testTextInput.editingState!;
    final at = now['selectionBase']! as int;
    final value = now['text']! as String;
    t.testTextInput.updateEditingValue(
      TextEditingValue(
        text: value.replaceRange(at, now['selectionExtent']! as int, text),
        selection: TextSelection.collapsed(offset: at + text.length),
      ),
    );
    await frames(t);
  }

  testWidgets(
    'the caret stays with its text when others add before and after it',
    (t) async {
      await open(t, ['one', 'two', 'three'], caret(1, 1));
      outside(['new', 'one', 'two', 'three', 'four']);
      await frames(t);
      expect(ed(t).selection, caret(2, 1));
      expect(c.editingId, 'n');
      await key(t, 'X');
      expect(box().snapshotText, 'new\none\ntXwo\nthree\nfour');
    },
  );

  testWidgets('in a changed line the caret stays between the same characters', (
    t,
  ) async {
    await open(t, ['one two three'], caret(0, 7));
    outside(['zero one two three four']);
    await frames(t);
    expect(ed(t).selection, caret(0, 12));
    // What the caret was in went: it is as near as it can be.
    outside(['zero four']);
    await frames(t);
    expect(ed(t).selection, caret(0, 5));
    outside(['']);
    await frames(t);
    expect(ed(t).selection, caret(0, 0));
    await key(t, 'X');
    expect(box().snapshotText, 'X');
  });

  testWidgets('a selection over two lines is kept, also a backward one', (
    t,
  ) async {
    final s = Selection(
      start: Position(path: [1], offset: 2),
      end: Position(path: [0], offset: 1),
    );
    await open(t, ['one', 'two'], s);
    outside(['new', 'one', 'two']);
    await frames(t);
    expect(
      ed(t).selection,
      Selection(
        start: Position(path: [2], offset: 2),
        end: Position(path: [1], offset: 1),
      ),
    );
  });

  testWidgets('an older version put back leaves the newer text and the caret', (
    t,
  ) async {
    await open(t, ['first', 'second'], caret(0, 5));
    final old = c.page;
    outside(['first', 'second, newer']);
    await frames(t);
    final saved = c.page;
    final memory = ReplacedVersions()..saved(old, saved);
    final merge = memory.merge(
      saved,
      c.page,
      old,
      CodecRegistry()..register(const NoteCodec()),
      theirsTime: 9,
    );
    c.applyExternal(merge.page);
    await frames(t);
    expect(shown(t), ['first', 'second, newer']);
    expect(ed(t).selection, caret(0, 5));
    await key(t, '?');
    expect(box().snapshotText, 'first?\nsecond, newer');
    expect(box().conflicts, hasLength(1));
  });

  testWidgets('a line that arrives inside a selection is not typed over', (
    t,
  ) async {
    await open(
      t,
      ['alpha', 'omega'],
      Selection(
        start: Position(path: [0], offset: 0),
        end: Position(path: [1], offset: 5),
      ),
    );
    outside(['alpha', 'THEIRS', 'omega']);
    await frames(t);
    expect(ed(t).selection, caret(2, 5));
    await key(t, 'X');
    expect(box().snapshotText, 'alpha\nTHEIRS\nomegaX');
  });

  testWidgets('a line that arrives above a blank one being written in is not extended', (
    t,
  ) async {
    await open(t, ['a', '', 'b'], caret(1, 0));
    outside(['a', 'x', '', 'b2']);
    await frames(t);
    await key(t, 'X');
    expect(box().snapshotText, 'a\nx\nX\nb2');
  });

  testWidgets('an outside change back to an earlier state is shown at once', (
    t,
  ) async {
    final e = await open(t, ['first line'], caret(0, 0));
    final original = writePage(c.page);
    await e.insertText(0, 'TYPED ', node: e.document.root.children.first);
    expect(
      box().snapshotText,
      'TYPED first line',
      reason: 'control: committed',
    );
    c.applyExternal(
      readPage(original),
      save: false,
    ); // an older version of the file came back
    await frames(t);
    expect(box().snapshotText, 'first line');
    expect(shown(t), [
      'first line',
    ], reason: 'the editor shows text the page does not hold');
    await key(t, 'X');
    expect(box().snapshotText, 'Xfirst line');
  });

  testWidgets('a rebuild for another reason keeps the editor and its undo', (
    t,
  ) async {
    final e = await open(t, ['one'], caret(0, 3));
    await key(t, 'X');
    c.requestBounds('n', const Bounds(120, 100, 300, 40));
    await frames(t);
    expect(identical(ed(t), e), isTrue);
    e.undoManager.undo();
    await frames(t);
    expect(box().snapshotText, 'one');
  });

  testWidgets('undo never takes back the other change (0204)', (t) async {
    await open(t, ['one', 'two'], caret(0, 3));
    await key(t, 'X');
    outside(['oneX', 'two', 'theirs']);
    await frames(t);
    await key(t, 'Y');
    expect(box().snapshotText, 'oneXY\ntwo\ntheirs');
    ed(t).undoManager.undo();
    await frames(t);
    expect(box().snapshotText, 'oneX\ntwo\ntheirs');
    expect(
      c.editorHistory.canUndo,
      isFalse,
      reason: 'what was typed before the change is no step now',
    );
  });

  testWidgets('a word being composed is kept and typing goes on after it', (
    t,
  ) async {
    await open(t, ['one'], caret(0, 3));
    // As an input method does: the text so far, underlined.
    t.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: ' oneにほ',
        selection: TextSelection.collapsed(offset: 6),
        composing: TextRange(start: 4, end: 6),
      ),
    );
    await frames(t);
    expect(box().snapshotText, 'oneにほ', reason: 'control');
    outside(['new', 'oneにほ']);
    await frames(t);
    expect(ed(t).selection, caret(1, 5));
    final now = t.testTextInput.editingState!;
    expect(now['text'], ' oneにほ');
    expect(
      (now['composingBase'], now['composingExtent']),
      (-1, -1),
      reason: 'the composition ended with its text',
    );
    await key(t, 'ん');
    expect(box().snapshotText, 'new\noneにほん');
  });

  testWidgets('the scroll position of a box with a set height stays', (
    t,
  ) async {
    final lines = [for (var i = 0; i < 40; i++) 'line $i'];
    final record = _note(lines)
        .withBounds(const Bounds(100, 100, 300, 120))
        .withFixedHeight(true);
    await open(t, lines, caret(0, 2), record: record);
    ScrollPosition scroll() => t
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(AppFlowyEditor),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;

    scroll().jumpTo(200);
    await frames(t);
    outside([...lines, 'theirs']);
    await t.pump();
    expect(scroll().pixels, 200, reason: 'in the first frame already');
    await frames(t);
    expect(scroll().pixels, 200);
    expect(ed(t).selection, caret(0, 2));
  });

  group('a page that is read-only for a moment', () {
    testWidgets('the caret comes back, moved by what changed meanwhile', (
      t,
    ) async {
      await open(t, ['one', 'two'], caret(1, 2));
      c.readOnly = true;
      await frames(t);
      expect(c.editingId, isNull, reason: 'control');
      outside(['new', 'one', 'two']);
      await frames(t);
      c.readOnly = false;
      await frames(t);
      expect(ed(t).selection, caret(2, 2));
      expect(c.editingId, 'n');
      await key(t, 'X');
      expect(box().snapshotText, 'new\none\ntwXo');
    });

    testWidgets('what was typed before it can still be undone', (t) async {
      await open(t, ['one'], caret(0, 3));
      await key(t, 'X');
      c.readOnly = true;
      await frames(t);
      c.readOnly = false;
      await frames(t);
      c.undo();
      await frames(t);
      expect(box().snapshotText, 'one');
      expect(shown(t), ['one']);
    });

    testWidgets('a caret the user left stays left', (t) async {
      await open(t, ['one'], caret(0, 3));
      c.readOnly = true;
      await frames(t);
      c.select(null);
      await frames(t);
      c.readOnly = false;
      await frames(t);
      expect(c.editingId, isNull);
      expect(find.byType(AppFlowyEditor), findsNothing);
    });
  });
}
