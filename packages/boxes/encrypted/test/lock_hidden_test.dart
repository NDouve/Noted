// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A lock while the window is hidden or paused (no frames are drawn): the
// editor must not stay in the tree until the window is shown, so a frame is
// asked for, and what holds the text (the undo history) is emptied at once
// (invariant 3). The last keystrokes were sealed as they were made and are
// there after the next unlock.

import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'support.dart';

const _pass = 'first passphrase';

void main() {
  late FakeEncryptedAccess access;
  late GlobalKey<PageCanvasState> key;
  late ModuleRegistry modules;

  setUp(() {
    debugAllowWeakKdf = true;
    key = GlobalKey<PageCanvasState>();
    access = FakeEncryptedAccess(context: () => key.currentContext);
    modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(EncryptedModule(access: access, derive: fakeDerive));
  });

  Finder k(String id) => find.byKey(ValueKey(id));

  Future<void> frames(WidgetTester t, [int n = 8]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> unlock(WidgetTester t) async {
    await t.tap(k('enc-unlock'));
    await t.pumpAndSettle();
    await t.enterText(k('enc-passphrase'), _pass);
    await t.tap(k('enc-ok'));
    await t.pumpAndSettle();
  }

  for (final state in [AppLifecycleState.hidden, AppLifecycleState.paused]) {
    testWidgets('a lock while the window is ${state.name} removes the editor and keeps the typing', (t) async {
      t.view.physicalSize = const Size(1400, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final (data, _) = await sealedData(
        passphrase: _pass,
        inner: bodyPlaintext(
          'noted.note',
          1,
          jsonEncode({
            'document': {
              'type': 'page',
              'children': [
                {
                  'type': 'paragraph',
                  'data': {
                    'delta': [
                      {'insert': 'plain words here'},
                    ],
                  },
                },
              ],
            },
          }),
        ),
      );
      final c = CanvasController(pageOf([encryptedRecord('e', data)]), modules, onChanged: (_) {});
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light),
          localizationsDelegates: noteLocalizationsDelegates,
          home: Scaffold(body: PageCanvas(key: key, controller: c)),
        ),
      );
      await t.pumpAndSettle();
      await unlock(t);
      await t.tapAt(t.getTopLeft(find.textContaining('plain words', findRichText: true)) + const Offset(40, 8));
      await frames(t);
      final editor = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
      final text = t.testTextInput.editingState!['text'] as String;
      t.testTextInput.updateEditingValue(
        TextEditingValue(text: '${text}LASTKEYS', selection: TextSelection.collapsed(offset: text.length + 8)),
      );
      await t.pump();
      expect(editor.undoManager.undoStack.isEmpty, isFalse, reason: 'there is history to drop');

      // Long enough for the toolbar's Undo to finish lighting up.
      await frames(t);
      t.binding.handleAppLifecycleStateChanged(state);
      addTearDown(() => t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      expect(WidgetsBinding.instance.framesEnabled, isFalse);
      expect(WidgetsBinding.instance.hasScheduledFrame, isFalse, reason: 'nothing waits for a frame yet');

      access.lockAllNow();

      // With no frame drawn: the history is gone and a frame is asked for.
      expect(editor.undoManager.undoStack, isEmpty);
      expect(editor.undoManager.redoStack, isEmpty);
      expect(WidgetsBinding.instance.hasScheduledFrame, isTrue, reason: 'a frame was asked for');

      await t.pump();
      expect(find.byType(AppFlowyEditor), findsNothing);
      expect(k('enc-unlock'), findsOneWidget);

      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      await unlock(t);
      expect(find.textContaining('LASTKEYS', findRichText: true), findsOneWidget);
    });
  }
}
