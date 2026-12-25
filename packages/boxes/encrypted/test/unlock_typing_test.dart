// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A box that was unlocked takes what is typed next.

import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'support.dart';

const _pass = 'first passphrase';

void main() {
  late GlobalKey<PageCanvasState> key;
  late FakeEncryptedAccess access;
  late FocusNode field;
  Completer<void>? gate;

  setUp(() {
    debugAllowWeakKdf = true;
    key = GlobalKey<PageCanvasState>();
    access = FakeEncryptedAccess(context: () => key.currentContext);
    field = FocusNode();
    gate = null;
  });
  tearDown(() => field.dispose());

  Finder k(String id) => find.byKey(ValueKey(id));

  Future<void> frames(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<CanvasController> pump(WidgetTester t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(
        EncryptedModule(
          access: access,
          derive: (request) async {
            await gate?.future;
            return fakeDerive(request);
          },
        ),
      );
    final (data, _) = await sealedData(passphrase: _pass, inner: noteInner('plain words'));
    final c = CanvasController(pageOf([encryptedRecord('e', data)]), modules, onChanged: (_) {});
    await t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(
          body: Column(
            children: [
              TextField(focusNode: field),
              Expanded(
                child: PageCanvas(key: key, controller: c),
              ),
            ],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return c;
  }

  Future<void> answer(WidgetTester t) async {
    await t.tap(k('enc-unlock'));
    await t.pumpAndSettle();
    await t.enterText(k('enc-passphrase'), _pass);
    await t.tap(k('enc-ok'));
    await frames(t);
  }

  void expectNoCaret(WidgetTester t, CanvasController c) {
    expect(c.editingId, isNull);
    for (final e in t.widgetList<AppFlowyEditor>(find.byType(AppFlowyEditor))) {
      expect(e.editorState.selection, isNull);
    }
  }

  testWidgets('typing goes on in a box that was unlocked, with a passphrase and with the key at hand', (t) async {
    final c = await pump(t);
    await answer(t);
    Future<void> type(String letter, String all) async {
      expect(c.editingId, 'e');
      expect(t.testTextInput.hasAnyClients, isTrue);
      final e = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
      expect(e.selection, Selection.collapsed(Position(path: [0], offset: all.length - 1)));
      // What the platform has of the line, with the letter.
      final sent = TextEditingValue.fromJSON(t.testTextInput.editingState!.cast<String, dynamic>());
      t.testTextInput.updateEditingValue(
        TextEditingValue(
          text: sent.text + letter,
          selection: TextSelection.collapsed(offset: sent.text.length + 1),
        ),
      );
      await frames(t);
      expect(e.document.root.children.single.delta!.toPlainText(), all);
    }

    await type('X', 'plain wordsX');
    await t.tap(k('enc-lock'));
    await frames(t);
    expect(find.byType(NoteEditorView), findsNothing);
    await t.tap(k('enc-unlock'));
    await frames(t);
    expect(k('enc-passphrase'), findsNothing);
    await type('Y', 'plain wordsXY');
  });

  final elsewhere = <String, void Function(CanvasController c)>{
    'selected nothing': (c) => c.select(null),
    'is in a text field': (c) => field.requestFocus(),
  };
  elsewhere.forEach((what, go) {
    testWidgets('no caret for a user who $what while the key was derived', (t) async {
      final c = await pump(t);
      c.select('e');
      await t.pump();
      gate = Completer();
      await answer(t);
      expect(find.byType(NoteEditorView), findsNothing);
      go(c);
      await frames(t);
      gate!.complete();
      await frames(t);
      expect(find.byType(NoteEditorView), findsOneWidget, reason: 'unlocked');
      expectNoCaret(t, c);
    });
  });

  testWidgets('a lock in the frame of the unlock: no editor and no caret', (t) async {
    await pump(t);
    await answer(t);
    await t.tap(k('enc-lock'));
    await frames(t);
    await t.tap(k('enc-unlock'));
    access.lockAllNow();
    await frames(t);
    expect(find.byType(NoteEditorView), findsNothing);
    expect(k('enc-locked'), findsOneWidget);
    expect(t.testTextInput.hasAnyClients, isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('a box on a read-only page is shown and takes no typing', (t) async {
    final c = await pump(t);
    c.readOnly = true;
    await t.pump();
    await answer(t);
    expectNoCaret(t, c);
  });
}
