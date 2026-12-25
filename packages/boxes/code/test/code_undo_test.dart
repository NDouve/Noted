// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Undo gaps (0282 follow-ups, lane text-file-fixes task 4): an editing session
// open when the page turns read-only is recorded as an undo step, and the
// toolbar's Undo and Redo see an open session. Driven through the canvas's
// commands (`enabled` and `run`), as the toolbar does.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'code_test_support.dart';

Command _cmd(WidgetTester t, String id) => t.state<PageCanvasState>(find.byType(PageCanvas)).commands[id]!;

CodeData _other(String text) => CodeData(text: text);

/// The page with box [id] holding [data], as another device's version.
NotedPage _withData(CanvasController c, String id, CodeData data) =>
    c.page.replaceNode(commitBox(c.page.node(id)! as BoxRecord, codec, data));

void main() {
  group('3.8.1: a session open when the page turns read-only', () {
    codeTest('is recorded as a step; Undo after read-only ends undoes it', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      await h.type(t, 'a');
      expect(h.c.canUndo, isFalse, reason: 'the session is open: no step yet');
      h.c.readOnly = true;
      expect(h.c.canUndo, isTrue, reason: 'the session was recorded');
      await t.pump();
      h.c.readOnly = false;
      await t.pump();
      expect(h.saved.text, contains('a'));
      expect(_cmd(t, CanvasCommands.undo).enabled, isTrue);
      await _cmd(t, CanvasCommands.undo).run();
      await t.pump();
      expect(h.saved.text, 'start');
      expect(h.controllerIn(t).text, 'start');
    });

    codeTest('B2: applyExternal then read-only before a frame records no step', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      await h.type(t, 'a');
      h.c.applyExternal(_withData(h.c, h.id, _other('synced')));
      h.c.readOnly = true; // before pumping: the widget has not seen the sync
      expect(h.c.canUndo, isFalse, reason: 'a session over a record that changed under it has no step');
      await t.pump();
      h.c.readOnly = false;
      await t.pump();
      expect(_cmd(t, CanvasCommands.undo).enabled, isFalse);
      await _cmd(t, CanvasCommands.undo).run();
      await t.pump();
      expect(h.saved.text, 'synced', reason: 'Undo keeps the synced version');
      expect(h.controllerIn(t).text, 'synced');
    });
  });

  group('3.8.2: the toolbar\'s Undo and Redo see an open session', () {
    codeTest('Undo is enabled by typing on an empty history and undoes the session', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      expect(h.c.canUndo, isFalse);
      expect(_cmd(t, CanvasCommands.undo).enabled, isFalse);
      await h.focusEditor(t);
      await h.type(t, 'a');
      expect(h.c.canUndo, isFalse);
      expect(_cmd(t, CanvasCommands.undo).enabled, isTrue);
      await _cmd(t, CanvasCommands.undo).run();
      await t.pump();
      expect(h.saved.text, 'start');
      expect(h.controllerIn(t).text, 'start');
      expect(_cmd(t, CanvasCommands.undo).enabled, isFalse);
      expect(_cmd(t, CanvasCommands.redo).enabled, isTrue, reason: 'the session is a step that can be redone');
    });

    codeTest('Redo is disabled while a session is open and the redo history survives', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      await h.type(t, 'a');
      await h.blur(t); // the session ends: one step
      await _cmd(t, CanvasCommands.undo).run();
      await t.pump();
      expect(h.saved.text, 'start');
      expect(_cmd(t, CanvasCommands.redo).enabled, isTrue);

      await h.focusEditor(t);
      await h.type(t, 'b'); // a new session over redo history
      expect(h.c.hasOpenEditorCommits, isTrue);
      expect(_cmd(t, CanvasCommands.redo).enabled, isFalse);
      expect(await _cmd(t, CanvasCommands.redo).run(), isFalse);
      expect(h.c.canRedo, isTrue, reason: 'the redo history is still there');
      expect(h.saved.text, contains('b'));
    });
  });

  group('3.8.1 LiveBlocked: a session over a record the module can no longer write', () {
    codeTest('a box sealed by a sync, then read-only before a frame: no step, nothing written', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      await h.type(t, 'a');
      final record = h.c.page.node(h.id)! as BoxRecord;
      final sealed = record.withSeal(BoxSeal(rev: record.rev, at: 5, by: 'steward'));
      h.c.applyExternal(h.c.page.replaceNode(sealed));
      h.c.readOnly = true;
      expect(h.c.canUndo, isFalse);
      expect(h.c.hasOpenEditorCommits, isFalse);
      h.controllerIn(t).replaceSelection('z');
      expect(identical(h.c.page.node(h.id), sealed), isTrue);
      expect(h.editor(t).blocked, isTrue);
    });
  });

  group('B1: the editor commit registry never notifies mid-unmount', () {
    codeTest('a code block deleted mid-session', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      await h.type(t, 'a');
      expect(h.c.hasOpenEditorCommits, isTrue);
      h.c.delete(h.id);
      await t.pump();
      await t.pump();
      expect(t.takeException(), isNull);
      expect(h.c.hasOpenEditorCommits, isFalse);
      expect(_cmd(t, CanvasCommands.undo).enabled, isTrue, reason: 'the delete is a step');
    });

    codeTest('an outside change mid-session', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      await h.type(t, 'a');
      h.c.applyExternal(_withData(h.c, h.id, _other('other')));
      await t.pump();
      await t.pump();
      expect(t.takeException(), isNull);
      expect(h.c.hasOpenEditorCommits, isFalse);
      expect(_cmd(t, CanvasCommands.undo).enabled, isFalse);
    });

    codeTest('the canvas widget closed mid-session notifies nobody while the tree unmounts', (t) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      // A widget outside the canvas that rebuilds on every notification, as
      // the toolbar does: a notification while the tree unmounts asserts.
      Widget tree({required bool canvas}) => MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              ListenableBuilder(listenable: h.c, builder: (_, _) => const SizedBox.shrink()),
              if (canvas) Expanded(child: PageCanvas(controller: h.c)),
            ],
          ),
        ),
      );
      await t.pumpWidget(tree(canvas: true));
      await t.pump();
      await h.focusEditor(t);
      await h.type(t, 'a');
      expect(h.c.hasOpenEditorCommits, isTrue);
      await t.pumpWidget(tree(canvas: false));
      await t.pump();
      expect(t.takeException(), isNull);
      expect(h.c.hasOpenEditorCommits, isFalse);
    });
  });

  group('a key in the frame of an Undo or Redo', () {
    BoxRecord live(CodeHarness h) => h.c.page.node(h.id)! as BoxRecord;

    // [n] recorded steps, each of one key.
    Future<CodeHarness> typed(WidgetTester t, int n) async {
      final h = await CodeHarness.pump(t, data: const CodeData(text: 'start'));
      await h.focusEditor(t);
      for (var i = 0; i < n; i++) {
        await h.type(t, '$i');
        h.c.commitOpenEditors();
        await t.pump();
      }
      return h;
    }

    for (final redo in [false, true]) {
      codeTest('${redo ? 'Redo' : 'Undo'}: the key and what it gave back are both kept', (t) async {
        final h = await typed(t, 2);
        h.c.undo();
        if (redo) {
          await t.pumpAndSettle();
          h.c.redo();
        }
        final given = live(h);
        final shown = h.controllerIn(t).text;
        h.controllerIn(t).replaceSelection('K');
        final mine = h.controllerIn(t).text;
        await t.pumpAndSettle();
        expect(mine.replaceFirst('K', ''), shown);
        expect(h.saved.text, mine);
        expect(live(h).conflicts.single.node, given.toRaw());
      });

      codeTest('${redo ? 'Redo' : 'Undo'}: a key one frame later is no conflict', (t) async {
        final h = await typed(t, 2);
        h.c.undo();
        await t.pump();
        if (redo) {
          h.c.redo();
          await t.pump();
        }
        await h.type(t, 'K');
        h.c.commitOpenEditors();
        await t.pumpAndSettle();
        expect(h.saved.text.replaceFirst('K', ''), redo ? 'start01' : 'start0');
        expect(live(h).isConflicted, isFalse);
      });
    }

    codeTest('Undo while typing, and Ctrl+Z held down, are no conflict', (t) async {
      final h = await typed(t, 4);
      await h.type(t, 'x');
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyDownEvent(LogicalKeyboardKey.keyZ);
      await t.sendKeyRepeatEvent(LogicalKeyboardKey.keyZ);
      await t.sendKeyRepeatEvent(LogicalKeyboardKey.keyZ);
      await t.sendKeyUpEvent(LogicalKeyboardKey.keyZ);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
      expect((h.saved.text, live(h).isConflicted), ('start01', false));
    });
  });
}
