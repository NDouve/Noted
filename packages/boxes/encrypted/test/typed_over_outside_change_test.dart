// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What is typed in an unlocked box in the frame after another device sealed or
// deleted it is kept, sealed as every edit is (0020, 0051).

import 'dart:async';
import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/math_blocks.dart' show editMathBlock;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support.dart';

const _pass = 'first passphrase';

void main() {
  late CanvasController c;
  late List<NotedPage> saved;
  late EditorState editor;
  late BoxRecord record;

  // The page with one box, unlocked, its caret after 'mine'.
  // [conflicts]: its recorded versions, as written.
  Future<void> open(WidgetTester t, {String? conflicts}) async {
    debugAllowWeakKdf = true;
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final key = GlobalKey<PageCanvasState>();
    final modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(EncryptedModule(access: FakeEncryptedAccess(context: () => key.currentContext), derive: fakeDerive));
    final (data, _) = await sealedData(passphrase: _pass, inner: noteInner('mine'));
    record = encryptedRecord('e', data);
    if (conflicts != null) {
      final fields = record.fields.set('noted', record.noted.set('conflicts', RawJson.trusted(conflicts)).toRaw());
      record = BoxRecord.tryRead(fields, fields.toRaw())!;
    }
    saved = [];
    c = CanvasController(pageOf([record]), modules, onChanged: saved.add);
    await t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(key: key, controller: c)),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('enc-unlock')).first);
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('enc-passphrase')), _pass);
    await t.tap(find.byKey(const ValueKey('enc-ok')));
    await t.pumpAndSettle();
    final inner = find.byType(AppFlowyEditor);
    if (inner.evaluate().isEmpty) {
      await t.tap(find.byType(NoteEditorView));
      await t.pump(const Duration(milliseconds: 250));
    }
    editor = t.widget<AppFlowyEditor>(inner).editorState;
    editor.selection = Selection.collapsed(Position(path: [0], offset: 4));
    await t.pump();
    saved.clear();
  }

  // The note text of [box], opened as a new run would.
  Future<String> textOf(BoxRecord box) async {
    final d = const EncryptedCodec().decode(box.data!.decode(), 1);
    return jsonEncode(openBody(unwrapDataKey(await fakeKek(_pass, d.kdf), d), d.body!, d.kid));
  }

  // The box as a new run reads it from the last save; nothing saved has text.
  BoxRecord reread() {
    for (final page in saved) {
      expect(writePage(page), isNot(anyOf(contains('mine'), contains('TYPED'))));
    }
    return readPage(writePage(saved.last)).node('e')! as BoxRecord;
  }

  testWidgets('over a deletion: the box stays with it, flagged', (t) async {
    await open(t);
    c.applyExternal(c.page.removeNode('e'), save: false);
    await editor.insertTextAtCurrentSelection('TYPED');
    await t.pumpAndSettle();
    expect(reread().conflicts.single.deleted, isTrue);
    expect(await textOf(reread()), contains('mineTYPED'));
  });

  testWidgets('over a deletion, with recorded versions that are no list: flagged, and the box as stored is recorded', (t) async {
    await open(t, conflicts: '{"v":2}');
    final shown = c.page.node('e')!.toRaw();
    c.applyExternal(c.page.removeNode('e'), save: false);
    await editor.insertTextAtCurrentSelection('TYPED');
    await t.pumpAndSettle();
    final box = reread();
    expect(await textOf(box), contains('mineTYPED'));
    expect(box.conflicts.where((k) => k.deleted), hasLength(1), reason: 'the deletion is not lost');
    expect(box.conflicts.singleWhere((k) => !k.deleted).node, shown, reason: 'its field is as stored');
  });

  testWidgets('over the same content sealed: it is recorded beside what was certified', (t) async {
    await open(t);
    c.applyExternal(
      c.page.replaceNode(record.withSeal(BoxSeal(rev: record.rev, at: 5, by: 'steward'))),
      save: false,
    );
    await editor.insertTextAtCurrentSelection('TY');
    await editor.insertTextAtCurrentSelection('PED');
    await t.pumpAndSettle();
    final box = reread();
    expect(box.isCertifiedSeal, isTrue);
    expect(box.data!.text, record.data!.text);
    expect(await textOf(readNode(box.conflicts.single.node!, fallbackId: 'e') as BoxRecord), contains('mineTYPED'));
  });

  testWidgets('over the same content at a newer data version: both versions stay', (t) async {
    await open(t);
    final raw = record.toRaw().text;
    expect(raw, contains('"v":1'));
    final theirs = readNode(RawJson.parse(raw.replaceFirst('"v":1', '"v":2')), fallbackId: 'e') as BoxRecord;
    c.applyExternal(c.page.replaceNode(theirs), save: false);
    await editor.insertTextAtCurrentSelection('TYPED');
    await t.pumpAndSettle();
    final box = reread();
    expect(box.dataVersion, 1);
    expect(await textOf(box), contains('mineTYPED'));
    expect(box.conflicts.single.node, theirs.toRaw());
  });

  // Invariant 3: an open formula never reaches the page but sealed, by Done.
  testWidgets('a formula in the equation dialog is registered nowhere, and a page that locks stores nothing of it', (t) async {
    await open(t);
    await editor.apply(editor.transaction..insertNode([1], Node(type: 'math_equation', attributes: {'formula': 'a'})));
    unawaited(editMathBlock(t.element(find.byType(AppFlowyEditor)), editor, editor.getNodeAtPath([1])!));
    await t.pumpAndSettle();
    final before = c.page;
    await t.enterText(find.byKey(const ValueKey('math-source')), 'TYPED');
    await t.pump();
    expect(c.hasOpenEditorCommits, isFalse);
    c.readOnly = true;
    await t.pump();
    expect(identical(c.page, before), isTrue);
    reread();
  });

  // An outside change or a lock closes the dialog with the box, so the note loses
  // the equation while the box stays unlocked.
  testWidgets('an equation cancelled after the note lost it is never in a notice, nor on the clipboard (invariant 3)', (t) async {
    final copied = <Object?>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add(call.arguments);
      return null;
    });
    await open(t);
    await editor.apply(editor.transaction..insertNode([1], Node(type: 'math_equation', attributes: {'formula': 'a'})));
    unawaited(editMathBlock(t.element(find.byType(AppFlowyEditor)), editor, editor.getNodeAtPath([1])!));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('math-source')), 'TYPED');
    c.commitOpenEditors();
    await t.pumpAndSettle();
    await editor.apply(editor.transaction..deleteNode(editor.getNodeAtPath([1])!));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(find.textContaining('TYPED'), findsNothing);
    expect(copied, isEmpty);
  });
}
