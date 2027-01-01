// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A change from outside reaches the page at once and the editor a frame later.
// What is typed in between is merged with it (0051): neither is lost.

import 'dart:ui' show PointerDeviceKind;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

Map<String, Object?> _para(String text) => {
  'type': 'paragraph',
  'data': {
    'delta': [
      {'insert': text},
    ],
  },
};

NoteData _data(List<String> lines) => NoteData({
  'document': {'type': 'page', 'children': [for (final l in lines) _para(l)]},
});

BoxRecord _record(List<String> lines) => commitBox(
  createBox(const NoteCodec(), const Bounds(100, 100, 400, 80)),
  const NoteCodec(),
  _data(lines),
).withId('n');

List<String> _lines(BoxRecord r) => [
  for (final b in ((r.data!.decode()! as Map)['document'] as Map)['children'] as List)
    [for (final op in ((b as Map)['data'] as Map)['delta'] as List) (op as Map)['insert']].join(),
];

void main() {
  late CanvasController c;
  late List<NotedPage> saved;

  BoxRecord live() => c.page.node('n')! as BoxRecord;
  EditorState ed(WidgetTester t) => t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;

  Future<void> frames(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<EditorState> open(WidgetTester t, List<String> lines) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    saved = [];
    final modules = ModuleRegistry()..register(const NoteModule(), alwaysOn: true, isDefault: true);
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(_record(lines)),
      modules,
      onChanged: saved.add,
      deviceName: 'PC',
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
    return ed(t);
  }

  Future<void> type(EditorState editor, int block, int offset, String text) {
    final node = editor.getNodeAtPath([block])!;
    return editor.apply(editor.transaction..insertText(node, offset, text));
  }

  // Another device's edit of the box as the page holds it now.
  void outside(List<String> lines, {Bounds? bounds}) {
    var next = commitBox(live(), const NoteCodec(), _data(lines), device: 'Other');
    if (bounds != null) next = next.withBounds(bounds);
    c.applyExternal(c.page.replaceNode(next), save: false);
  }

  testWidgets('typing before the frame that shows an outside addition keeps both', (t) async {
    final editor = await open(t, ['one', 'two']);
    outside(['one', 'two', 'theirs'], bounds: const Bounds(150, 160, 400, 80));
    await type(editor, 0, 0, 'x');
    expect(_lines(live()), ['xone', 'two', 'theirs']);
    // A second keystroke of the same frame is based on the first.
    await type(editor, 1, 3, 'y');
    expect(_lines(live()), ['xone', 'twoy', 'theirs']);
    expect(live().isConflicted, isFalse);
    expect(live().device, 'PC', reason: 'written here');
    expect(live().editedAt, isNotNull);
    expect(_lines(saved.last.node('n')! as BoxRecord), ['xone', 'twoy', 'theirs'], reason: 'the merge is saved');
    await frames(t);
    expect(_lines(live()), ['xone', 'twoy', 'theirs']);
    expect((live().bounds.x, live().bounds.y), (150, 160), reason: 'moved there, only typed here');
    expect(find.text('theirs', findRichText: true), findsWidgets);

    // The editor goes on from the merged note.
    await type(ed(t), 2, 6, '!');
    expect(_lines(live()), ['xone', 'twoy', 'theirs!']);
    expect(live().isConflicted, isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('typing before the frame that shows an outside rewrite records a conflict', (t) async {
    final editor = await open(t, ['one']);
    outside(['replaced']);
    await type(editor, 0, 3, 'x');
    await type(editor, 0, 4, 'y');
    void both() {
      expect(_lines(live()), ['onexy']);
      expect(live().conflicts, hasLength(1), reason: 'the replacement is kept');
      final conflict = live().conflicts.single;
      expect(_lines(readNode(conflict.node!, fallbackId: 'n') as BoxRecord), ['replaced']);
      expect(conflict.device, 'Other');
    }

    both();
    await frames(t);
    both();
    // The editor shows its own version still: it is not restarted.
    expect(identical(ed(t), editor), isTrue);
    // What was typed over the outside change is not undone (0204); what was
    // typed after it is.
    editor.undoManager.undo();
    await frames(t);
    expect(_lines(live()), ['onex']);
    expect(live().conflicts, hasLength(1));
    expect(t.takeException(), isNull);
  });

  testWidgets('an outside change of only the settings survives typing', (t) async {
    final editor = await open(t, ['one']);
    final settings = {'v': 1, 'x': 'theirs'};
    final next = commitBox(live(), const NoteCodec(), NoteData({..._data(['one']).document, 'other': settings}));
    c.applyExternal(c.page.replaceNode(next), save: false);
    await type(editor, 0, 3, 'x');
    expect(_lines(live()), ['onex']);
    expect((live().data!.decode()! as Map)['other'], settings);
    expect(live().isConflicted, isFalse);
  });

  testWidgets('ordinary typing, a move of the box and a hover rebuild never merge', (t) async {
    final editor = await open(t, ['one']);
    // A merge tells the canvas to rebuild; a plain commit doesn't.
    var told = 0;
    void count() => told++;
    c.addListener(count);
    await type(editor, 0, 3, 'x');
    expect(told, 1, reason: 'the editing session began: its draft is registered');
    c.requestBounds('n', const Bounds(120, 100, 400, 80));
    told = 0;
    await type(editor, 0, 4, 'y');
    expect(told, 0, reason: 'only moved, not replaced');
    await frames(t);
    await type(editor, 0, 5, 'z');
    await frames(t);
    expect(_lines(live()), ['onexyz']);
    expect(live().isConflicted, isFalse);
    expect(identical(ed(t), editor), isTrue);
    editor.undoManager.undo();
    await frames(t);
    expect(_lines(live()), ['onexy']);
  });

  testWidgets('an outside change back to what the editor was built with is shown, not typed over', (t) async {
    final editor = await open(t, ['one']);
    // A commit doesn't rebuild the box, so its last build still has 'one'.
    await type(editor, 0, 3, 'x');
    expect(_lines(live()), ['onex']);
    outside(['one']);
    await frames(t);
    expect(_lines(live()), ['one']);
    final now = ed(t);
    expect(now.getNodeAtPath([0])!.delta!.toPlainText(), 'one');
    await type(now, 0, 3, '!');
    expect(_lines(live()), ['one!']);
    await frames(t);
    expect(_lines(live()), ['one!']);
    expect(live().isConflicted, isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('the pointer entering and leaving the box keeps the editor, its edits and its undo history', (t) async {
    final editor = await open(t, ['one']);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(1100, 700));
    addTearDown(mouse.removePointer);
    await frames(t);
    NoteData shown() => (t
        .widgetList(find.byWidgetPredicate((w) => '${w.runtimeType}' == '_NoteEditor'))
        .single as dynamic).box.data as NoteData;
    final inside = t.getCenter(find.byType(AppFlowyEditor));
    var text = 'one';
    for (final to in [inside, const Offset(1100, 700)]) {
      await type(editor, 0, text.length, 'x');
      text += 'x';
      final before = shown();
      await mouse.moveTo(to);
      await frames(t);
      expect(identical(shown(), before), isFalse, reason: 'the box was built again, with the typed note');
      expect(identical(ed(t), editor), isTrue);
      expect(editor.getNodeAtPath([0])!.delta!.toPlainText(), text);
      expect(_lines(live()), [text]);
    }
    expect(editor.undoManager.undoStack.isNonEmpty, isTrue);
    editor.undoManager.undo();
    await frames(t);
    expect(_lines(live()), isNot([text]));
  });

  testWidgets('a recorded version this build cannot read stays, with the typed note beside it', (t) async {
    final editor = await open(t, ['one']);
    BoxRecord marked(BoxRecord r) {
      final json = r.withoutConflicts().toRaw().text;
      return readNode(RawJson.parse(json.replaceFirst('"noted":{', '"noted":{"conflicts":[{"newer":"entry"}],')), fallbackId: 'n')
          as BoxRecord;
    }

    // The box had the entry before the editor was built, and still has it.
    c.applyExternal(c.page.replaceNode(marked(live())), save: false);
    await frames(t);
    expect(identical(ed(t), editor), isTrue);
    final theirs = marked(commitBox(live(), const NoteCodec(), _data(['replaced'])));
    c.applyExternal(c.page.replaceNode(theirs), save: false);
    await type(editor, 0, 3, 'x');
    expect(c.page.node('n')!.toRaw(), theirs.toRaw());
    expect([for (final n in c.page.nodes) _lines(n as BoxRecord)], [
      ['replaced'],
      ['onex'],
    ]);
    // Later keystrokes of the same frame go into that copy, not into more.
    final copy = c.page.nodes.last.id;
    await type(editor, 0, 4, 'y');
    await type(editor, 0, 5, 'z');
    expect(c.page.node('n')!.toRaw(), theirs.toRaw());
    expect([for (final n in c.page.nodes) _lines(n as BoxRecord)], [
      ['replaced'],
      ['onexyz'],
    ]);
    expect(c.page.nodes.last.id, copy);
    await frames(t);
    expect(find.text('replaced', findRichText: true), findsWidgets);
    expect(t.takeException(), isNull);
  });

  testWidgets('a box sealed by the outside change stays as certified, with the typed version recorded', (t) async {
    final editor = await open(t, ['one']);
    final certified = commitBox(live(), const NoteCodec(), _data(['certified']));
    final sealed = certified.withSeal(
      BoxSeal.tryRead(RawJson.parse('{"box":"n","rev":"${certified.rev}","at":1000,"by":"steward"}'))!,
    );
    expect(sealed.isCertifiedSeal, isTrue);
    c.applyExternal(c.page.replaceNode(sealed), save: false);
    await type(editor, 0, 3, 'x');
    expect(live().isSealed, isTrue);
    expect(_lines(live()), ['certified']);
    expect(live().conflicts, hasLength(1), reason: 'the typed version is kept');
    expect(_lines(readNode(live().conflicts.single.node!, fallbackId: 'n') as BoxRecord), ['onex']);
    await frames(t);
    expect(t.takeException(), isNull);
  });

  testWidgets('a box deleted from the page is not brought back by typing', (t) async {
    final editor = await open(t, ['one']);
    c.applyExternal(c.page.removeNode('n'), save: false);
    await type(editor, 0, 3, 'x');
    expect(c.page.node('n'), isNull);
    await frames(t);
    expect(t.takeException(), isNull);
  });
}
