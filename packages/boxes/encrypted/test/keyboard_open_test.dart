// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Enter on the strip of an encrypted box, and Focus view: a locked box stays
// locked, as after a click on it, also while this run holds its key. An
// unlocked one gets the caret in its text, never the focus on its Lock button.

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'support.dart';

const _pass = 'first passphrase';

void main() {
  late GlobalKey<PageCanvasState> key;

  setUp(() {
    debugAllowWeakKdf = true;
    key = GlobalKey<PageCanvasState>();
  });

  Finder k(String id) => find.byKey(ValueKey(id));

  Future<CanvasController> pump(WidgetTester t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(
        EncryptedModule(
          access: FakeEncryptedAccess(context: () => key.currentContext),
          derive: fakeDerive,
        ),
      );
    final (data, _) = await sealedData(passphrase: _pass, inner: noteInner('plain words'));
    final c = CanvasController(pageOf([encryptedRecord('e', data)]), modules, onChanged: (_) {});
    await t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(key: key, controller: c)),
      ),
    );
    await t.pumpAndSettle();
    return c;
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  }

  Future<void> unlock(WidgetTester t) async {
    await t.tap(k('enc-unlock'));
    await t.pumpAndSettle();
    await t.enterText(k('enc-passphrase'), _pass);
    await t.tap(k('enc-ok'));
    await t.pumpAndSettle();
  }

  Future<void> enterOnStrip(WidgetTester t) async {
    key.currentState!.focusCanvas();
    await t.pumpAndSettle();
    for (var i = 0; i < 12; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      if (FocusManager.instance.primaryFocus?.debugLabel == 'BoxHost chrome') break;
    }
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'BoxHost chrome');
    // Held down: it repeats once the box has answered.
    await t.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    await t.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    await t.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
  }

  testWidgets('Enter only selects a locked box, with and without its key at hand', (t) async {
    final c = await pump(t);
    await enterOnStrip(t);
    expect(k('enc-locked'), findsOneWidget);
    expect(k('enc-passphrase'), findsNothing, reason: 'no question either');
    expect(c.selectedId, 'e');
    expect(c.editingId, isNull);

    // Unlocked once and locked again: a click on Unlock would open it now.
    await unlock(t);
    expect(find.byType(NoteEditorView), findsOneWidget);
    await t.tap(k('enc-lock'));
    await t.pumpAndSettle();
    await enterOnStrip(t);
    expect(k('enc-locked'), findsOneWidget);
    expect(find.byType(NoteEditorView), findsNothing);
    expect(c.selectedId, 'e');
    await close(t);
  });

  testWidgets('Focus view on a locked box unlocks nothing', (t) async {
    final c = await pump(t);
    c.select('e');
    key.currentState!.focusCanvas();
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.f11);
    await t.pumpAndSettle();
    expect(c.focusViewId, 'e');
    expect(k('enc-locked'), findsOneWidget);
    expect(k('enc-passphrase'), findsNothing);
    await close(t);
  });

  testWidgets('Enter puts the caret in the text of an unlocked box', (t) async {
    final c = await pump(t);
    await unlock(t);
    key.currentState!.focusCanvas();
    await t.pumpAndSettle();
    expect(c.editingId, isNull);
    for (var i = 0; i < 12; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      if (FocusManager.instance.primaryFocus?.debugLabel == 'BoxHost chrome') break;
    }
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(k('enc-locked'), findsNothing);
    expect(c.editingId, 'e');
    final editor = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
    expect(editor.selection, Selection.collapsed(Position(path: [0], offset: 'plain words'.length)));
    await close(t);
  });
}
