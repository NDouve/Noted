// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'fake_store.dart';
import 'image_page.dart';

void main() {
  late CanvasController c;
  var saves = 0;
  var refused = 0;
  final alt = find.byKey(const ValueKey('image-alt-text'));

  BoxRecord image(String text, {String rev = 'r-1'}) => imageRecord(
    AttachmentRef(name: 'red.png', size: redPng.length, hash: contentHash(redPng), bytes: redPng),
    alt: text,
    rev: rev,
  );

  BoxRecord now() => c.page.node('img')! as BoxRecord;
  String stored() => ((c.modules.codecs.resolve(now()) as LiveBox).data! as ImageData).alt;
  String field(WidgetTester t) => t.widget<TextField>(alt).controller!.text;

  Future<void> focus(WidgetTester t) async {
    await t.tap(alt);
    await t.pump();
  }

  Future<void> type(WidgetTester t, String text) async {
    t.testTextInput.enterText(text);
    await t.pump();
  }

  Future<void> blur(WidgetTester t) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pump();
    await t.pump();
  }

  Future<void> undo(WidgetTester t) async {
    c.undo();
    await t.pump();
  }

  Future<void> open(WidgetTester t) async {
    saves = 0;
    refused = 0;
    c = CanvasController(pageOf([image('A')]), attachmentModules(), onChanged: (_) => saves++)
      ..onHistoryRefused = (_) => refused++;
    await pumpPage(t, c, PageFolderFakeStore());
    await focus(t);
  }

  void external(BoxRecord box) => c.applyExternal(c.page.replaceNode(box), save: false);

  group('typed alt text is one undo step a session (0299, run-diff R-2)', () {
    testWidgets('page Undo with the field focused takes the session back, Redo brings it again', (t) async {
      await open(t);
      await type(t, 'A2');
      await type(t, 'A23');
      await undo(t);
      expect(stored(), 'A');
      expect(field(t), 'A');
      c.redo();
      await t.pump();
      expect(stored(), 'A23');
      expect(field(t), 'A23');
    });

    testWidgets('typing after an undo ends Redo, its button and its shortcut', (t) async {
      await open(t);
      await type(t, 'A2');
      await undo(t);
      final redo = t.state<PageCanvasState>(find.byType(PageCanvas)).commands[CanvasCommands.redo]!;
      expect(redo.enabled, isTrue);
      await type(t, 'A3');
      expect(c.canRedo, isFalse);
      expect(redo.enabled, isFalse);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyY);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      expect(stored(), 'A3');
    });

    testWidgets('a word that a tap marked, deleted: Ctrl+Z in the field brings it back', (t) async {
      await open(t);
      await type(t, 'A one');
      await t.pump(const Duration(seconds: 1));
      t.testTextInput.updateEditingValue(
        const TextEditingValue(text: 'A one', selection: TextSelection.collapsed(offset: 5), composing: TextRange(start: 2, end: 5)),
      );
      await t.pump(const Duration(seconds: 1));
      await type(t, 'A');
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      expect((stored(), field(t)), ('A one', 'A one'));
    });

    testWidgets('two sessions are two steps', (t) async {
      await open(t);
      await type(t, 'A2');
      await blur(t);
      await focus(t);
      await type(t, 'A23');
      await blur(t);
      await undo(t);
      expect(stored(), 'A2');
      await undo(t);
      expect(stored(), 'A');
    });

    final ends = <String, Future<void> Function(WidgetTester)>{
      'blur': blur,
      'Enter': (t) => t.testTextInput.receiveAction(TextInputAction.done),
      'Escape': (t) => t.sendKeyEvent(LogicalKeyboardKey.escape),
      'commitOpenEditors': (t) async => c.commitOpenEditors(),
    };
    for (final end in ends.entries) {
      testWidgets('${end.key} ends the session: its step is recorded, nothing more is saved', (t) async {
        await open(t);
        await type(t, 'A2');
        expect(c.hasOpenEditorCommits, isTrue);
        final rev = now().rev;
        final before = saves;
        await end.value(t);
        await t.pump();
        await t.pump();
        expect(c.hasOpenEditorCommits, isFalse);
        expect(c.canUndo, isTrue);
        expect(now().rev, rev);
        expect(saves, before);
        await undo(t);
        expect(stored(), 'A');
      });
    }

    testWidgets('text typed back to what it was records nothing', (t) async {
      await open(t);
      await type(t, 'A2');
      await type(t, 'A');
      await blur(t);
      expect(c.canUndo, isFalse);
    });

    testWidgets('an outside change while the session is open drops it; typing on starts over from that change', (t) async {
      await open(t);
      await type(t, 'A2');
      external(image('B', rev: 'r-9'));
      await t.pump();
      expect(field(t), 'B');
      await type(t, 'B2');
      await undo(t);
      expect(stored(), 'B');
      await undo(t);
      expect(stored(), 'B');
      expect(refused, 0);
    });

    testWidgets('an outside change before the blur: no step, the change stays', (t) async {
      await open(t);
      await type(t, 'A2');
      external(image('B', rev: 'r-9'));
      await blur(t);
      expect(c.canUndo, isFalse);
      expect(stored(), 'B');
    });

    testWidgets('an outside change after the session refuses its step (0204)', (t) async {
      await open(t);
      await type(t, 'A2');
      await blur(t);
      external(image('B', rev: 'r-9'));
      await undo(t);
      expect(refused, 1);
      expect(stored(), 'B');
    });

    testWidgets('a page turned read-only mid-session keeps the step in its history', (t) async {
      await open(t);
      await type(t, 'A2');
      final before = saves;
      c.readOnly = true;
      await t.pump();
      expect(stored(), 'A2');
      expect(saves, before);
      c.readOnly = false;
      await t.pump();
      await undo(t);
      expect(stored(), 'A');
    });

    testWidgets('a page turned read-only after an outside change records no step', (t) async {
      await open(t);
      await type(t, 'A2');
      external(image('B', rev: 'r-9'));
      c.readOnly = true;
      await t.pump();
      c.readOnly = false;
      expect(c.canUndo, isFalse);
      expect(stored(), 'B');
    });

    testWidgets('a canvas removed mid-session records nothing and leaves no registration', (t) async {
      await open(t);
      await type(t, 'A2');
      expect(c.hasOpenEditorCommits, isTrue);
      await t.pumpWidget(const SizedBox());
      expect(t.takeException(), isNull);
      expect(c.hasOpenEditorCommits, isFalse);
      expect(c.canUndo, isFalse);
      expect(stored(), 'A2');
    });

    testWidgets('Undo after an edit merged into a changed box gives back the box as received', (t) async {
      await open(t);
      final theirs = image('B', rev: 'r-9');
      external(theirs);
      await type(t, 'A2');
      expect(now().isConflicted, isTrue);
      final merged = c.page;
      await undo(t);
      expectPutBack(c.page, merged.replaceNode(theirs), over: merged);
      final undone = c.page;
      expect(field(t), 'B');
      c.redo();
      await t.pump();
      expectPutBack(c.page, merged, over: undone);
      expect(field(t), 'A2');
    });

    testWidgets('a later outside change refuses the step of a merged edit (0204)', (t) async {
      await open(t);
      external(image('B', rev: 'r-9'));
      await type(t, 'A2');
      external(image('C', rev: 'r-10'));
      await undo(t);
      expect(refused, 1);
      expect(stored(), 'C');
    });
  });
}
