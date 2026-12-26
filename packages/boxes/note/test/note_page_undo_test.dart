// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Undo in note boxes: an editing session is one page undo step (N-7, 0282 and
// 0285), undoing past a new note keeps what was typed (N-15), and the
// toolbar's Undo and Redo do what Ctrl+Z and Ctrl+Y do while a note is edited
// (N-16).

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

const _codec = NoteCodec();
const _edited = 'was changed elsewhere';

NoteData _note(String text, {Object? settings}) => NoteData({
  'document': {
    'type': 'page',
    'children': [
      {
        'type': 'paragraph',
        'data': {
          'delta': [
            if (text.isNotEmpty) {'insert': text},
          ],
        },
      },
    ],
  },
  'settings': ?settings,
});

BoxRecord _record(String id, NoteData data, {double x = 100}) => BoxRecord.create(
  id: id,
  typeId: NoteCodec.id,
  dataVersion: 1,
  bounds: Bounds(x, 100, 300, 40),
  data: RawJson.encode(_codec.encode(data)),
  snapshotText: _codec.snapshotText(data),
  rev: 'r-$id',
);

void main() {
  late CanvasController c;
  late int saves;
  late List<bool> refused;
  late FocusNode field; // a text field outside the canvas

  Future<void> frames(WidgetTester t, [int n = 6]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pump(WidgetTester t, Map<String, String> notes) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final modules = ModuleRegistry()..register(const NoteModule(), alwaysOn: true, isDefault: true);
    var page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    var x = 100.0;
    notes.forEach((id, text) {
      page = page.insertNode(_record(id, _note(text), x: x));
      x += 400;
    });
    saves = 0;
    refused = [];
    field = FocusNode();
    addTearDown(field.dispose);
    c = CanvasController(page, modules, onChanged: (_) => saves++)..onHistoryRefused = refused.add;
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(
          body: Column(
            children: [
              Expanded(child: PageCanvas(controller: c)),
              TextField(focusNode: field),
            ],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  PageCanvasState canvas(WidgetTester t) => t.state<PageCanvasState>(find.byType(PageCanvas));

  Offset at(WidgetTester t, String id, double dx, double dy) {
    final b = c.page.node(id)!.bounds!;
    return canvas(t).view!.toScreen(Offset(b.x + dx, b.y + dy)) + const Offset(0, CommandToolbar.height);
  }

  EditorState editorOf(WidgetTester t) => t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;

  Future<EditorState> edit(WidgetTester t, [String id = 'n']) async {
    await t.tapAt(at(t, id, 280, 14));
    await frames(t);
    expect(c.editingId, id);
    return editorOf(t);
  }

  Future<void> leave(WidgetTester t) async {
    canvas(t).focusCanvas();
    await frames(t);
    expect(c.editingId, isNull);
  }

  String text([String id = 'n']) => (c.page.node(id)! as BoxRecord).snapshotText;

  // Types [s] at the end of the first line, a history step of its own.
  Future<void> type(WidgetTester t, String s) async {
    final e = editorOf(t);
    final node = e.getNodeAtPath([0])!;
    await e.apply(e.transaction..insertText(node, node.delta!.length, s), skipHistoryDebounce: true);
    await t.pump();
  }

  Future<void> erase(WidgetTester t) async {
    final e = editorOf(t);
    final node = e.getNodeAtPath([0])!;
    await e.apply(e.transaction..deleteText(node, 0, node.delta!.length), skipHistoryDebounce: true);
    await t.pump();
  }

  Future<void> ctrl(WidgetTester t, LogicalKeyboardKey k) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(k);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await frames(t);
  }

  Future<void> undoKey(WidgetTester t) => ctrl(t, LogicalKeyboardKey.keyZ);
  Future<void> redoKey(WidgetTester t) => ctrl(t, LogicalKeyboardKey.keyY);

  void noteTest(String name, Future<void> Function(WidgetTester t) body) =>
      testWidgets(name, body, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  // The note as another writer left it.
  void outside(String id, String s) {
    final data = _note(s);
    c.applyExternal(c.page.replaceNode(commitBox(c.page.node(id)! as BoxRecord, _codec, data)));
  }

  group('N-7: a session is one page undo step', () {
    noteTest('an edit made in a note that was left is undone and redone from the page', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' EDIT');
      await type(t, ' MORE');
      await leave(t);
      expect(text(), 'keep EDIT MORE');
      expect(c.canUndo, isTrue, reason: 'the session is an undo step');
      await undoKey(t);
      expect(text(), 'keep');
      expect(c.canUndo, isFalse, reason: 'one step for the whole session');
      await redoKey(t);
      expect(text(), 'keep EDIT MORE');
    });

    noteTest('typing and undoing all of it leaves no step', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' a');
      await type(t, ' b');
      await undoKey(t);
      await undoKey(t);
      expect(text(), 'keep');
      await leave(t);
      expect(c.canUndo, isFalse);
      expect(c.hasOpenEditorCommits, isFalse);
    });

    noteTest('leave, undo, redo, come back, undo', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' one');
      await leave(t);
      c.undo();
      await frames(t);
      expect(text(), 'keep');
      c.redo();
      await frames(t);
      expect(text(), 'keep one');
      await edit(t);
      await undoKey(t);
      expect(text(), 'keep');
      expect(c.editingId, 'n', reason: 'the caret stays in the note');
      expect(editorOf(t).selection, isNotNull);
      await redoKey(t);
      expect(text(), 'keep one');
      await type(t, ' two');
      expect(text(), 'keep one two');
    });

    noteTest('coming back and undoing never brings a later text back', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' one');
      await leave(t);
      await edit(t);
      await type(t, ' two');
      final seen = <String>[];
      for (var i = 0; i < 4; i++) {
        await undoKey(t);
        seen.add(text());
      }
      expect(seen, ['keep one', 'keep', 'keep', 'keep']);
    });

    noteTest('two notes edited in turn are undone in turn', (t) async {
      await pump(t, {'a': 'A', 'b': 'B'});
      await edit(t, 'a');
      await type(t, '1');
      await edit(t, 'b');
      await type(t, '1');
      await edit(t, 'a');
      await type(t, '2');
      await leave(t);
      final seen = <String>[];
      while (c.canUndo) {
        c.undo();
        await frames(t);
        seen.add('${text('a')} ${text('b')}');
      }
      expect(seen, ['A1 B1', 'A1 B', 'A B']);
      while (c.canRedo) {
        c.redo();
        await frames(t);
      }
      expect('${text('a')} ${text('b')}', 'A12 B1');
    });

    noteTest('a move made while the note is edited is undone before the edit', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' one');
      final b = c.page.node('n')!.bounds!;
      c.beginGesture('n');
      c.updateGesture('n', Bounds(b.x + 50, b.y, b.width, b.height));
      c.endGesture('n');
      await frames(t);
      expect(c.page.node('n')!.bounds!.x, b.x + 50);
      c.undo();
      await frames(t);
      expect((c.page.node('n')!.bounds!.x, text()), (b.x, 'keep one'));
      c.undo();
      await frames(t);
      expect(text(), 'keep');
    });

    noteTest('deleting the box while it is edited, then undo twice', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' one');
      c.delete('n');
      await frames(t);
      expect(t.takeException(), isNull);
      c.undo();
      await frames(t);
      expect(text(), 'keep one');
      c.undo();
      await frames(t);
      expect(text(), 'keep');
      expect(c.canUndo, isFalse);
    });

    noteTest('a filled note that is emptied and left comes back whole with one undo', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await erase(t);
      await leave(t);
      expect(c.page.nodes, isEmpty, reason: 'an empty note is dropped on leaving');
      c.undo();
      await frames(t);
      expect(text(), 'keep');
      expect(c.canUndo, isFalse);
      c.redo();
      await frames(t);
      expect(c.page.nodes, isEmpty);
    });

    void drag(String id) {
      final b = c.page.node(id)!.bounds!;
      c.beginGesture(id);
      c.updateGesture(id, Bounds(b.x + 50, b.y, b.width, b.height));
      c.endGesture(id);
    }

    void background(String id) {
      c.commitOpenEditors();
      c.setBackground(PageBackground.graph);
    }

    for (final (name, change) in [('dragged', drag), ('left for a page background', background)]) {
      noteTest('erased, then $name, then left: undo brings the note and its text back', (t) async {
        await pump(t, {'n': 'keep'});
        await edit(t);
        await erase(t);
        change('n');
        await frames(t);
        await leave(t);
        expect(c.page.nodes, isEmpty);
        for (var round = 0; round < 2; round++) {
          c.undo();
          await frames(t);
          expect(text(), 'keep');
          c.undo();
          await frames(t);
          expect((text(), c.page.node('n')!.bounds!.x), ('keep', 100));
          expect((c.page.meta.background, c.canUndo), (PageBackground.plain, false));
          c.redo();
          await frames(t);
          c.redo();
          await frames(t);
          expect(c.page.nodes, isEmpty);
        }
      });
    }

    noteTest('a note made here, filled, left, then erased, dragged and left keeps its text in undo', (t) async {
      await pump(t, {});
      await t.tapAt(const Offset(400, 400));
      await frames(t);
      final id = c.page.nodes.single.id;
      await type(t, 'text');
      await leave(t);
      await edit(t, id);
      await erase(t);
      drag(id);
      await frames(t);
      await leave(t);
      expect(c.page.nodes, isEmpty);
      c.undo();
      await frames(t);
      expect(text(id), 'text');
      while (c.canUndo) {
        c.undo();
        await frames(t);
      }
      expect(c.page.nodes, isEmpty, reason: 'its creation is undone last');
      while (c.canRedo) {
        c.redo();
        await frames(t);
        if (text(id) == 'text') break;
      }
      expect(text(id), 'text');
    });

    for (final moved in [false, true]) {
      noteTest('typed and erased in one go in a new note${moved ? ', then dragged' : ''}: undo has the text', (t) async {
        await pump(t, {});
        await t.tapAt(const Offset(400, 400));
        await frames(t);
        final id = c.page.nodes.single.id;
        await type(t, 'whole');
        await type(t, ' text');
        // Erased bit by bit: the fullest version is the one to have back.
        final e = editorOf(t);
        await e.apply(e.transaction..deleteText(e.getNodeAtPath([0])!, 4, 6), skipHistoryDebounce: true);
        await erase(t);
        if (moved) drag(id);
        await frames(t);
        await leave(t);
        expect(c.page.nodes, isEmpty);
        c.undo();
        await frames(t);
        expect(text(id), 'whole text');
      });
    }

    noteTest('an empty new note dropped on leaving leaves nothing to undo or redo', (t) async {
      await pump(t, {});
      await t.tapAt(const Offset(400, 400));
      await frames(t);
      expect(c.page.nodes, hasLength(1));
      await leave(t);
      expect(c.page.nodes, isEmpty);
      expect((c.canUndo, c.canRedo), (false, false));
    });

    noteTest('a to-do ticked in the light view is a step', (t) async {
      await pump(t, {});
      final data = NoteData({
        'document': {
          'type': 'page',
          'children': [
            {
              'type': 'todo_list',
              'data': {
                'checked': false,
                'delta': [
                  {'insert': 'buy'},
                ],
              },
            },
          ],
        },
      });
      c.insertBox(_record('n', data));
      await frames(t);
      String stored() => (c.page.node('n')! as BoxRecord).data!.text;
      expect(stored(), contains('"checked":false'));
      await t.tapAt(at(t, 'n', 18, 18));
      await frames(t);
      expect(stored(), contains('"checked":true'));
      expect(c.editingId, isNull);
      c.undo();
      await frames(t);
      expect(c.page.nodes, hasLength(1), reason: 'the tick is undone, not the note');
      expect(stored(), contains('"checked":false'));
    });
  });

  group('N-15: undo past a new note', () {
    Future<void> create(WidgetTester t, List<String> steps) async {
      await pump(t, {});
      await t.tapAt(const Offset(400, 400));
      await frames(t);
      for (final s in steps) {
        await type(t, s);
      }
    }

    String only() => (c.page.nodes.single as BoxRecord).snapshotText;

    noteTest('Ctrl+Z until the note is gone, then Ctrl+Y brings its text back', (t) async {
      await create(t, ['one', ' two']);
      for (var i = 0; i < 6 && c.page.nodes.isNotEmpty; i++) {
        await undoKey(t);
      }
      expect(c.page.nodes, isEmpty);
      for (var i = 0; i < 4; i++) {
        await redoKey(t);
      }
      expect(only(), 'one two');
      expect(c.canRedo, isFalse);
      while (c.canUndo) {
        await undoKey(t);
      }
      expect(c.page.nodes, isEmpty, reason: 'and back again');
    });

    noteTest('typing undone and the empty note left: redo brings note and text', (t) async {
      await create(t, ['one']);
      await undoKey(t);
      await leave(t);
      expect(c.page.nodes, isEmpty);
      while (c.canRedo) {
        c.redo();
        await frames(t);
      }
      expect(only(), 'one');
    });

    noteTest('undone in the editor, then left: the page redoes it', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' a');
      await type(t, ' b');
      await undoKey(t);
      await leave(t);
      expect((text(), c.canRedo), ('keep a', true));
      c.redo();
      await frames(t);
      expect(text(), 'keep a b');
      c.undo();
      await frames(t);
      c.undo();
      await frames(t);
      expect(text(), 'keep');
    });

    noteTest('typing after undoing everything drops the old redo', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' a');
      await undoKey(t);
      await type(t, '!');
      await redoKey(t);
      expect(text(), 'keep!');
      await leave(t);
      expect(c.canRedo, isFalse);
    });

    noteTest('a removed note does not take the keyboard from another field', (t) async {
      await pump(t, {'n': 'A'});
      await edit(t);
      field.requestFocus();
      c.applyExternal(c.page.removeNode('n'));
      await frames(t);
      expect(field.hasPrimaryFocus, isTrue);
    });
  });

  group('N-16: the toolbar while a note is edited', () {
    Command command(WidgetTester t, String id) => canvas(t).commands[id]!;
    Future<void> press(WidgetTester t, String tooltip) async {
      await t.tap(find.byTooltip(tooltip));
      await frames(t);
    }

    Future<void> undoButton(WidgetTester t) => press(t, 'Undo (Ctrl+Z)');
    Future<void> redoButton(WidgetTester t) => press(t, 'Redo (Ctrl+Y)');

    noteTest('Undo in a new note takes back typing step by step, then the note', (t) async {
      await pump(t, {});
      await t.tapAt(const Offset(400, 400));
      await frames(t);
      await type(t, 'one');
      await type(t, ' two');
      final id = c.page.nodes.single.id;
      await undoButton(t);
      expect(text(id), 'one');
      expect(c.editingId, id, reason: 'the note is still being edited');
      await redoButton(t);
      expect(text(id), 'one two');
      await undoButton(t);
      await undoButton(t);
      expect((c.page.nodes.length, text(id)), (1, ''));
      await undoButton(t);
      expect(c.page.nodes, isEmpty);
    });

    noteTest('the buttons follow the editor and do what the keys do', (t) async {
      await pump(t, {'n': 'keep'});
      bool canUndo() => command(t, CanvasCommands.undo).enabled;
      bool canRedo() => command(t, CanvasCommands.redo).enabled;
      await edit(t);
      expect((canUndo(), canRedo()), (false, false));
      await type(t, ' a');
      await type(t, ' b');
      expect((canUndo(), canRedo()), (true, false));
      await undoButton(t);
      expect(text(), 'keep a');
      await undoKey(t);
      expect(text(), 'keep');
      expect(canRedo(), isTrue, reason: 'the editor can redo');
      await redoButton(t);
      expect(text(), 'keep a');
      await redoKey(t);
      expect(text(), 'keep a b');
      expect(canRedo(), isFalse);
      await undoKey(t);
      expect(canRedo(), isTrue);
      await type(t, '!');
      expect(canRedo(), isFalse, reason: 'typing drops what could be redone');
    });

    noteTest('from one note into another: each button press goes to the one edited', (t) async {
      await pump(t, {'a': 'A', 'b': 'B'});
      await edit(t, 'a');
      await type(t, '1');
      await edit(t, 'b');
      await type(t, '2');
      await type(t, '3');
      await undoButton(t);
      expect((text('a'), text('b')), ('A1', 'B2'));
      await undoButton(t);
      expect((text('a'), text('b')), ('A1', 'B'));
      await undoButton(t);
      expect((text('a'), text('b')), ('A', 'B'));
    });

    noteTest('removed while it is edited, the note leaves no history behind', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' a');
      expect(c.editorHistory.canUndo, isTrue);
      c.applyExternal(c.page.removeNode('n'));
      await frames(t);
      expect(t.takeException(), isNull);
      expect(c.editorHistory.canUndo, isFalse);
    });

    noteTest('a read-only page offers no undo of the editor', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' a');
      c.readOnly = true;
      await frames(t);
      expect(command(t, CanvasCommands.undo).enabled, isFalse);
      expect(c.editorHistory.canUndo, isFalse);
      expect(text(), 'keep a');
    });
  });

  group('N-7: the page around a session', () {
    noteTest('an outside change during a session: both stay, and undo takes neither back', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' mine');
      outside('n', 'keep mine theirs');
      await frames(t);
      expect(c.hasOpenEditorCommits, isFalse);
      await type(t, '!');
      await leave(t);
      expect(text(), 'keep mine theirs!');
      c.undo();
      await frames(t);
      expect(text(), 'keep mine theirs');
      expect(c.canUndo, isFalse);
    });

    noteTest('an outside change after a session: undo is refused with a message', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' mine');
      await leave(t);
      outside('n', 'keep mine theirs');
      await frames(t);
      c.undo();
      await frames(t);
      expect(text(), 'keep mine theirs', reason: _edited);
      expect(refused, [false]);
    });

    noteTest('an outside change and read-only before a frame record no step', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' mine');
      outside('n', 'theirs');
      c.readOnly = true;
      expect(c.canUndo, isFalse);
      await frames(t);
      expect(text(), 'theirs');
    });

    noteTest('a conflict recorded in the box during a session stays through undo', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' mine');
      final box = c.page.node('n')! as BoxRecord;
      final other = BoxConflict.other(node: _record('n', _note('theirs')).toRaw(), at: 5);
      c.applyExternal(c.page.replaceNode(box.withConflict(other)));
      await frames(t);
      await leave(t);
      expect(text(), 'keep mine');
      c.undo();
      await frames(t);
      final now = c.page.node('n')! as BoxRecord;
      expect(now.snapshotText, 'keep');
      expect(now.isConflicted, isTrue, reason: 'the other version is still there');
    });

    noteTest('a session open when the page turns read-only is a step', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' one');
      c.readOnly = true;
      expect(c.canUndo, isTrue);
      await frames(t);
      c.readOnly = false;
      await frames(t);
      c.undo();
      await frames(t);
      expect(text(), 'keep');
    });

    noteTest('another page in the canvas mid-session: its box of the same id gets no step', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' one');
      final first = c;
      first.commitOpenEditors(); // as the notebook does before it leaves a page
      c = CanvasController(
        NotedPage.create(PageMeta.create(id: 'q', title: '', order: 0)).insertNode(_record('n', _note('other'))),
        first.modules,
      );
      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: noteLocalizationsDelegates,
          home: Scaffold(body: PageCanvas(controller: c)),
        ),
      );
      await frames(t);
      expect(t.takeException(), isNull);
      expect((c.canUndo, c.hasOpenEditorCommits, text()), (false, false, 'other'));
      expect((first.canUndo, first.hasOpenEditorCommits), (true, false));
    });

    noteTest('the box keeps its settings through undo', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      await type(t, ' one');
      expect(c.commitBoxSettings('n', {'owner': 'x'}), isNotNull);
      await frames(t);
      await leave(t);
      c.undo();
      await frames(t);
      expect(text(), 'keep');
      expect(c.boxSettingsOf('n'), {'owner': 'x'});
    });

    noteTest('a session saves once per change and nothing when it ends', (t) async {
      await pump(t, {'n': 'keep'});
      await edit(t);
      saves = 0;
      // Short enough to stay on one line: a new height is a save too.
      for (var i = 0; i < 10; i++) {
        await type(t, 'x');
      }
      expect(saves, 10);
      final e = editorOf(t);
      await leave(t);
      expect(saves, 10, reason: 'the page already holds it');
      expect(e.undoManager.undoStack.isEmpty, isTrue, reason: 'the page step is all that is kept');
      c.undo();
      await frames(t);
      expect(text(), 'keep');
      expect(c.canUndo, isFalse, reason: '10 keystrokes are one step');
    });
  });
}
