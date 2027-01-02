// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Text that couldn't be saved is dropped when the box locks or goes away: the user
// is told, and the notice holds nothing of it.

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/encrypted_module.dart' show debugFailSealing, encryptedBoxDebugState;
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'support.dart';

const _passphrase = 'first passphrase';

void main() {
  late FakeEncryptedAccess access;
  late EncryptedModule module;
  late CanvasController c;
  late EncryptedBoxData stored;
  VoidCallback? onSave;

  setUp(() {
    debugAllowWeakKdf = true;
    addTearDown(() => debugAllowWeakKdf = debugFailSealing = false);
    onSave = null;
    access = FakeEncryptedAccess();
    module = EncryptedModule(access: access, derive: fakeDerive);
  });

  Finder k(String id) => find.byKey(ValueKey(id));
  final notice = find.text(encryptedTextLostNotice);

  Future<void> show(WidgetTester t, Widget body) async {
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        builder: (context, child) => NotedMessenger(child: child!),
        home: Scaffold(body: body),
      ),
    );
    await t.pumpAndSettle();
  }

  // An unlocked box with the caret in it.
  Future<EditorState> open(WidgetTester t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    (stored, _) = await sealedData(passphrase: _passphrase, inner: noteInner('mine'));
    module.session.put(stored.scope, stored.kdf, await fakeKek(_passphrase, stored.kdf));
    c = CanvasController(
      pageOf([encryptedRecord('e', stored)]),
      ModuleRegistry()
        ..register(const NoteModule(), alwaysOn: true, isDefault: true)
        ..register(module),
      onChanged: (_) => onSave?.call(),
    );
    await show(t, PageCanvas(controller: c));
    await t.tap(find.byType(NoteEditorView));
    await t.pumpAndSettle();
    final editor = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
    editor.selection = Selection.collapsed(Position(path: [0], offset: 4));
    await t.pump();
    return editor;
  }

  Future<void> type(WidgetTester t, EditorState editor, {required bool fails}) async {
    debugFailSealing = fails;
    await editor.insertTextAtCurrentSelection(marker);
    await t.pump(const Duration(milliseconds: 100));
    debugFailSealing = false;
    expect(t.takeException(), fails ? 'Sealing failed: SealException' : isNull);
  }

  final ways = <String, Future<void> Function(WidgetTester)>{
    'Lock': (t) => t.tap(k('enc-lock')),
    'Lock in the notice of refused ink': (t) async => c.privateEditor('e')!.lock(),
    'Lock all, or auto-lock': (t) async => access.lockAllNow(),
    'closing the page': (t) => show(t, const SizedBox.expand()),
    'deleting the box': (t) async => c.delete('e'),
    'a sync that replaces the box': (t) async {
      final (other, _) = await sealedData(passphrase: 'another', inner: noteInner('theirs'));
      c.applyExternal(c.page.removeNode('e').insertNode(encryptedRecord('e', other)), save: false);
    },
  };
  ways.forEach((name, lock) {
    testWidgets('text that could not be sealed, then $name: the user is told, once', (t) async {
      await type(t, await open(t), fails: true);
      expect(storedData(c.page, 'e').body, stored.body);
      expect(notice, findsNothing);
      await lock(t);
      await t.pumpAndSettle();
      expect(notice, findsOneWidget);
      expect(find.textContaining(marker, findRichText: true), findsNothing);
      expect(encryptedBoxDebugState('e')?.plain ?? false, isFalse);
      // It stays until it is closed.
      await t.pump(const Duration(minutes: 1));
      expect(notice, findsOneWidget);
      await t.tap(find.byIcon(Icons.close));
      await t.pumpAndSettle();
      expect(notice, findsNothing);
    });

    testWidgets('text that was saved, then $name: nothing to tell', (t) async {
      final editor = await open(t);
      await type(t, editor, fails: true);
      await type(t, editor, fails: false); // the next edit saves all of it
      expect(storedData(c.page, 'e').body, isNot(stored.body));
      await lock(t);
      await t.pumpAndSettle();
      expect(notice, findsNothing);
    });
  });

  testWidgets('a note that does not encode: handled as a failed seal', (t) async {
    final editor = await open(t);
    // An attribute JSON doesn't take: the encode fails, not the seal.
    await editor.apply(editor.transaction..insertText(editor.document.root.children.first, 0, marker, attributes: {'x': Object()}));
    await t.pump(const Duration(milliseconds: 100));
    expect(t.takeException(), 'Sealing failed: JsonUnsupportedObjectError');
    expect(storedData(c.page, 'e').body, stored.body);
    access.lockAllNow();
    await t.pumpAndSettle();
    expect((notice.evaluate().length, encryptedBoxDebugState('e')?.plain), (1, false));
  });

  testWidgets('text the page refused, then a lock: the user is told', (t) async {
    final editor = await open(t);
    c.readOnly = true;
    await editor.insertTextAtCurrentSelection(marker);
    access.lockAllNow();
    c.readOnly = false;
    await t.pumpAndSettle();
    expect(storedData(c.page, 'e').body, stored.body);
    expect(notice, findsOneWidget);
  });

  testWidgets('a lock that the commit itself causes: the text is saved, nothing to tell', (t) async {
    final editor = await open(t);
    onSave = access.lockAllNow;
    await editor.insertTextAtCurrentSelection(marker);
    onSave = null;
    await t.pumpAndSettle();
    expect(storedData(c.page, 'e').body, isNot(stored.body));
    expect((k('enc-unlock').evaluate().length, notice.evaluate().length), (1, 0));
  });
}
