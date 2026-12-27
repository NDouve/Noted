// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  testWidgets('Ctrl+Z after a key before the frame that shows an outside change gives that change back', (t) async {
    final access = NoAiBoxAccess();
    addTearDown(access.dispose);
    const codec = AiCodec();
    AiBoxData data(String text) => AiBoxData({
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
    });
    final record = commitBox(createBox(codec, const Bounds(50, 50, 360, 96)), codec, data('hello')).withId('a');
    final c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(record),
      ModuleRegistry()
        ..register(const NoteModule(), alwaysOn: true, isDefault: true)
        ..register(AiModule(access: access)),
    );
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('hello', findRichText: true).last);
    await t.pump(const Duration(milliseconds: 300));
    final editor = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
    BoxRecord live() => c.page.node('a')! as BoxRecord;
    final theirs = commitBox(live(), codec, data('THEIRS'));
    c.applyExternal(c.page.replaceNode(theirs), save: false);
    await editor.apply(editor.transaction..insertText(editor.getNodeAtPath([0])!, 5, 'x'));
    await t.pump(const Duration(milliseconds: 300));
    expect(live().conflicts.single.node, theirs.toRaw());
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump(const Duration(milliseconds: 300));
    expect((live().data, live().isConflicted), (theirs.data, false));
    expect(t.takeException(), isNull);
  });

  testWidgets('Ctrl+Z in an AI box with an empty editor history undoes the page', (t) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final access = NoAiBoxAccess();
    addTearDown(access.dispose);
    final modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(AiModule(access: access));
    const codec = AiCodec();
    final record = commitBox(
      createBox(codec, const Bounds(100, 100, 360, 96)),
      codec,
      AiBoxData({
        'document': {
          'type': 'page',
          'children': [
            {
              'type': 'paragraph',
              'data': {
                'delta': [
                  {'insert': 'hello'},
                ],
              },
            },
          ],
        },
      }),
    ).withId('a');
    final c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(record),
      modules,
    );
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    await t.pumpAndSettle();
    c.setBackground(PageBackground.graph);
    await t.tap(find.text('hello', findRichText: true).last);
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(c.editingId, 'a');
    final editor = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
    expect(editor.undoManager.undoStack.isEmpty, isTrue);

    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(c.page.meta.background, PageBackground.plain);
    expect(c.editingId, 'a');
  });

  group('N-7: a session in an AI box is one page undo step', () {
    const codec = AiCodec();
    late CanvasController c;

    Future<void> frames(WidgetTester t) async {
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    AiBoxData data() => codec.decode((c.page.node('a')! as BoxRecord).data!.decode(), 1);
    AiBoxData aiAdds(AiBoxData d, String text) =>
        codec.aiWrite(d, AiWrite(connectionId: 'c1', content: text, mode: AiWriteMode.append))!;

    Future<void> pump(WidgetTester t) async {
      t.view.physicalSize = const Size(1200, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final access = NoAiBoxAccess();
      addTearDown(access.dispose);
      final modules = ModuleRegistry()
        ..register(const NoteModule(), alwaysOn: true, isDefault: true)
        ..register(AiModule(access: access));
      final record = commitBox(
        createBox(codec, const Bounds(100, 100, 360, 96)),
        codec,
        aiAdds(codec.create(), 'by the AI').withOwner('0123456789abcdef'),
      ).withId('a');
      c = CanvasController(
        NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(record),
        modules,
      );
      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: noteLocalizationsDelegates,
          home: Scaffold(body: PageCanvas(controller: c)),
        ),
      );
      await t.pumpAndSettle();
    }

    // Types at the end of the AI's own paragraph, which ends its mark.
    Future<void> type(WidgetTester t, String s) async {
      await t.tap(find.textContaining('by the AI', findRichText: true).last);
      await frames(t);
      final e = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
      final node = e.document.root.children.lastWhere((n) => n.delta!.toPlainText().startsWith('by the AI'));
      await e.apply(e.transaction..insertText(node, node.delta!.length, s));
      await frames(t);
    }

    testWidgets('undo from the page puts back the text, its AI mark, and keeps the owner', (t) async {
      await pump(t);
      final before = codec.snapshotText(data());
      expect(before, contains('<ai-written'));
      await type(t, ' typed');
      t.state<PageCanvasState>(find.byType(PageCanvas)).focusCanvas();
      await frames(t);
      expect(codec.snapshotText(data()), isNot(before));
      c.undo();
      await frames(t);
      expect(codec.snapshotText(data()), before);
      expect(data().owner, '0123456789abcdef');
      c.redo();
      await frames(t);
      expect(codec.snapshotText(data()), contains('by the AI typed'));
    });

    testWidgets('an AI write during a session: undo takes back the AI write, then the typing', (t) async {
      await pump(t);
      final before = codec.snapshotText(data());
      await type(t, ' typed');
      final typed = codec.snapshotText(data());
      c.endEditing('a'); // as the app does before it applies an AI write
      c.replaceBoxData({'a': aiAdds(data(), 'and more')});
      await frames(t);
      expect(codec.snapshotText(data()), allOf(contains('by the AI typed'), contains('and more')));
      c.undo();
      await frames(t);
      expect(codec.snapshotText(data()), typed);
      c.undo();
      await frames(t);
      expect(codec.snapshotText(data()), before);
      expect(c.canUndo, isFalse);
    });
  });
}