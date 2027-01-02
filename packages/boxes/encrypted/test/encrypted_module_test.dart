// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/encrypted_module.dart' show encryptedBoxDebugState;
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/math_blocks.dart' show MathView;
import 'package:noted_box_note/src/math_input.dart' show blockMathShortcut, mathMenuItem;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support.dart';

const _p1 = 'first passphrase';

void main() {
  late FakeEncryptedAccess access;
  late EncryptedModule module;
  late ModuleRegistry modules;
  late GlobalKey<PageCanvasState> key;
  late List<NotedPage> saved;
  late List<MethodCall> platform;

  setUp(() {
    debugSealCounters.reset();
    // The fixtures derive with a tiny cost; one test checks the floor itself.
    debugAllowWeakKdf = true;
    key = GlobalKey<PageCanvasState>();
    access = FakeEncryptedAccess(context: () => key.currentContext);
    module = EncryptedModule(access: access, derive: fakeDerive);
    modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(module);
    saved = [];
    platform = [];
  });

  Future<CanvasController> pump(
    WidgetTester t,
    NotedPage page, {
    bool readOnly = false,
    AttachmentStore? attachments,
    bool keepGate = false,
  }) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platform.add(call);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final c = CanvasController(page, modules, onChanged: saved.add);
    await t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(
          body: PageCanvas(
            key: key,
            controller: c,
            readOnly: readOnly,
            attachments: attachments,
            unlockToKeep: keepGate
                ? ConflictUnlock(blocker: module.keepBlocker, unlock: module.unlockToKeep)
                : null,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return c;
  }

  Finder k(String id) => find.byKey(ValueKey(id));

  Future<void> frames(WidgetTester t, [int n = 5]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  // Answers the open passphrase dialog.
  Future<void> answer(WidgetTester t, String passphrase, {bool twice = false, bool remember = false}) async {
    await t.enterText(k('enc-passphrase'), passphrase);
    if (twice) await t.enterText(k('enc-passphrase-confirm'), passphrase);
    if (remember) await t.tap(k('enc-remember'));
    await t.tap(k('enc-ok'));
    await t.pumpAndSettle();
  }

  Future<void> runInsert(WidgetTester t) async {
    unawaited(key.currentState!.commands[EncryptedCommands.insert]!.run());
    await t.pumpAndSettle();
  }

  // Creates a box with [passphrase], set twice when the scope is new.
  Future<String> create(WidgetTester t, CanvasController c, {String passphrase = _p1, bool newScope = true}) async {
    final before = c.page.nodes.map((n) => n.id).toSet();
    await runInsert(t);
    if (find.byKey(const ValueKey('enc-passphrase-dialog')).evaluate().isNotEmpty) {
      await answer(t, passphrase, twice: newScope);
    }
    await frames(t);
    return c.page.nodes.map((n) => n.id).firstWhere((id) => !before.contains(id));
  }

  Future<void> unlock(WidgetTester t, {String? passphrase, int index = 0}) async {
    await t.tap(k('enc-unlock').at(index));
    await t.pumpAndSettle();
    if (passphrase != null) await answer(t, passphrase);
  }

  EditorState editorOf(WidgetTester t) => t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;

  // Puts the caret at the end of the first block of the only unlocked box.
  Future<EditorState> edit(WidgetTester t, {int index = 0}) async {
    if (find.byType(AppFlowyEditor).evaluate().isEmpty) {
      await t.tap(find.byType(NoteEditorView).at(index));
      await frames(t);
    }
    final editor = editorOf(t);
    final node = editor.getNodeAtPath([0])!;
    editor.selection = Selection.collapsed(Position(path: [0], offset: node.delta?.length ?? 0));
    await t.pump();
    return editor;
  }

  Future<void> type(WidgetTester t, EditorState editor, String text) async {
    await editor.insertTextAtCurrentSelection(text);
    await frames(t, 2);
  }

  String rawOf(CanvasController c, String id) => (c.page.node(id)! as BoxRecord).data!.text;

  // The box data of [id] in every saved page. A box that sizes itself to its
  // content saves its new bounds too (requestBounds), so "nothing committed"
  // means every save still holds the same data.
  Set<String> savedData(String id) => {for (final p in saved) (p.node(id)! as BoxRecord).data!.text};

  String pageJson(CanvasController c) => jsonEncode(c.page.nodes.map((n) => n.toRaw().decode()).toList());

  group('create', () {
    testWidgets('sets a passphrase twice, inserts a body-less box, unlocked and focused', (t) async {
      final c = await pump(t, pageOf([]));
      await runInsert(t);
      expect(find.text('Set a passphrase'), findsOneWidget);
      await answer(t, _p1, twice: true);
      await frames(t);
      final box = c.page.nodes.single as BoxRecord;
      expect(box.typeId, encryptedBoxTypeId);
      expect(box.snapshotText, 'Encrypted box');
      final data = storedData(c.page, box.id);
      expect(data.body, isNull);
      expect(data.scope, appScope);
      expect(data.kdf.memory, KdfParams.defaultMemory);
      expect(data.kdf.iterations, KdfParams.defaultIterations);
      expect(debugSealCounters.derivations, 1);
      expect(noteLiveCount(box.id), 1);
      expect(access.anyUnlocked.last, isTrue);
      expect(module.session.length, 1);
    });

    testWidgets('a new passphrase needs $minPassphraseLength characters and the same twice', (t) async {
      final c = await pump(t, pageOf([]));
      await runInsert(t);
      await t.enterText(k('enc-passphrase'), 'short');
      await t.enterText(k('enc-passphrase-confirm'), 'short');
      await t.tap(k('enc-ok'));
      await t.pump();
      expect(find.text('Use at least $minPassphraseLength characters.'), findsOneWidget);
      await t.enterText(k('enc-passphrase'), 'long enough one');
      await t.enterText(k('enc-passphrase-confirm'), 'long enough two');
      await t.tap(k('enc-ok'));
      await t.pump();
      expect(find.text('The passphrases don’t match.'), findsOneWidget);
      await t.tap(k('enc-cancel'));
      await t.pumpAndSettle();
      expect(c.page.nodes, isEmpty, reason: 'nothing is written before the box is inserted');
      expect(debugSealCounters.derivations, 0);
    });

    testWidgets('a stray new box is removed when it loses focus', (t) async {
      final c = await pump(t, pageOf([]));
      final id = await create(t, c);
      expect(c.page.node(id), isNotNull);
      c.setEditing(id, false);
      await t.pump();
      expect(c.page.node(id), isNull);
    });

    testWidgets('a box created in a binder has binder:<id>', (t) async {
      access.scope = 'binder:b1';
      access.labels['binder:b1'] = 'Work';
      final c = await pump(t, pageOf([]));
      final id = await create(t, c);
      expect(storedData(c.page, id).scope, 'binder:b1');
    });
  });

  group('typing', () {
    testWidgets('every edit is sealed: the page never holds the plaintext', (t) async {
      final c = await pump(t, pageOf([]));
      final id = await create(t, c);
      final editor = await edit(t);
      await type(t, editor, marker);
      final data = storedData(c.page, id);
      expect(data.body, isNotNull);
      expect(pageJson(c), isNot(contains(marker)));
      for (final p in saved) {
        expect(jsonEncode(p.nodes.map((n) => n.toRaw().decode()).toList()), isNot(contains(marker)));
      }
      // The ciphertext opens to what was typed.
      final kek = module.session.kek(data.scope, data.kdf)!;
      final inner = openBody(unwrapDataKey(kek, data), data.body!, data.kid);
      expect(jsonEncode(inner['data']), contains(marker));
      // Find on page and the snapshot see nothing.
      expect((c.page.node(id)! as BoxRecord).snapshotText, 'Encrypted box');
    });

    testWidgets('the lock button\'s node has its tooltip and its tap', (t) async {
      final handle = t.ensureSemantics();
      final c = await pump(t, pageOf([]));
      await create(t, c);
      expect(t.getSemantics(k('enc-lock')), isSemantics(tooltip: 'Lock this box', isButton: true, hasTapAction: true));
      handle.dispose();
    });

    testWidgets('unlocking and mounting never re-encrypt', (t) async {
      final c = await pump(t, pageOf([]));
      final id = await create(t, c);
      await type(t, await edit(t), 'hello');
      await t.tap(k('enc-lock'));
      await t.pumpAndSettle();
      final raw = rawOf(c, id);
      final rev = (c.page.node(id)! as BoxRecord).rev;
      final commits = saved.length;
      await unlock(t);
      await frames(t);
      expect(rawOf(c, id), raw);
      expect((c.page.node(id)! as BoxRecord).rev, rev);
      expect(saved.length, commits);
    });
  });

  group('relock', () {
    testWidgets('Lock drops the editor, the plaintext and the key; nothing is written', (t) async {
      final c = await pump(t, pageOf([]));
      final id = await create(t, c);
      await type(t, await edit(t), marker);
      final commits = saved.length;
      expect(encryptedBoxDebugState(id), (plain: true, lastJson: true, dataKey: true));
      await t.tap(k('enc-lock'));
      await t.pumpAndSettle();
      expect(noteLiveCount(id), 0);
      expect(encryptedBoxDebugState(id), (plain: false, lastJson: false, dataKey: false));
      expect(find.byType(AppFlowyEditor), findsNothing);
      expect(saved.length, commits);
      expect(access.anyUnlocked.last, isFalse);
      // The scope's KEK stays until lock all (N2).
      expect(module.session.isEmpty, isFalse);
    });

    testWidgets('Focus view keeps the unlocked editor, and a lock closes it with nothing left', (t) async {
      final c = await pump(t, pageOf([]));
      final id = await create(t, c);
      final editor = await edit(t);
      await type(t, editor, marker);
      final raw = rawOf(c, id);
      final commits = saved.length;
      for (final lock in [() => access.lockAllNow(), () => t.widget<IconButton>(k('enc-lock')).onPressed!()]) {
        final now = find.byType(AppFlowyEditor).evaluate().isEmpty ? await edit(t) : editorOf(t);
        expect(c.enterFocusView(id), isTrue);
        await frames(t);
        expect(editorOf(t), same(now), reason: 'entering asks for no passphrase and rebuilds no editor');
        lock();
        expect(encryptedBoxDebugState(id), (plain: false, lastJson: false, dataKey: false));
        await t.pumpAndSettle();
        expect(c.focusViewId, isNull);
        expect(find.byType(AppFlowyEditor), findsNothing);
        expect(noteLiveCount(id), 0);
        expect(rawOf(c, id), raw);
        await unlock(t, passphrase: module.session.isEmpty ? _p1 : null);
      }
      expect({...savedData(id)}.contains(raw), isTrue);
      expect(saved.skip(commits).every((p) => (p.node(id)! as BoxRecord).data!.text == raw), isTrue);
      expect(pageJson(c), isNot(contains(marker)));
    });

    // R-1 of the review of 2026-12-29: the other boxes stay mounted offstage.
    testWidgets('Focus view on one box closes every other one, and leaving it opens them again', (t) async {
      final (a, _) = await sealedData(passphrase: _p1, inner: noteInner('alpha'));
      final (b, _) = await sealedData(passphrase: _p1, kdf: a.kdf, inner: noteInner('beta'));
      final c = await pump(t, pageOf([encryptedRecord('a', a), encryptedRecord('b', b, y: 400)]));
      await unlock(t, passphrase: _p1);
      await unlock(t);
      // Unlocking put the caret in 'b'.
      await t.tap(find.byType(NoteEditorView).first);
      await frames(t);
      await type(t, await edit(t), marker);
      // Typed and entered with no frame in between.
      await editorOf(t).insertTextAtCurrentSelection('LAST');
      expect(c.enterFocusView('b'), isTrue);
      expect(encryptedBoxDebugState('a'), (plain: false, lastJson: false, dataKey: false));
      expect(encryptedBoxDebugState('b'), (plain: true, lastJson: true, dataKey: true));
      await t.pumpAndSettle();
      expect(noteLiveCount('a'), 0);
      // Focus view gives the note it shows the caret: the one editor is that of 'b'.
      final shown = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor, skipOffstage: false)).editorState;
      expect(shown.getNodeAtPath([0])!.delta!.toPlainText(), 'beta');
      expect(find.textContaining(marker, findRichText: true, skipOffstage: false), findsNothing);
      expect(pageJson(c), isNot(contains(marker)));
      final raw = rawOf(c, 'a');
      final rev = (c.page.node('a')! as BoxRecord).rev;
      c.leaveFocusView();
      await t.pumpAndSettle();
      expect(encryptedBoxDebugState('a')!.dataKey, isTrue);
      expect(find.textContaining('${marker}LAST', findRichText: true), findsOneWidget);
      expect(debugSealCounters.derivations, 1);
      expect(rawOf(c, 'a'), raw);
      expect((c.page.node('a')! as BoxRecord).rev, rev);
    });

    testWidgets('a locked box can be shown in Focus view, and unlocking stays in it', (t) async {
      final c = await pump(t, pageOf([]));
      final id = await create(t, c);
      await type(t, await edit(t), marker);
      await t.tap(k('enc-lock'));
      await t.pumpAndSettle();
      expect(c.enterFocusView(id), isTrue);
      await t.pumpAndSettle();
      await unlock(t);
      expect(c.focusViewId, id);
      expect(encryptedBoxDebugState(id)!.plain, isTrue);
    });

    testWidgets('committing the open editors while the box locks writes no plaintext and nothing at all', (t) async {
      final c = await pump(t, pageOf([]));
      final id = await create(t, c);
      await type(t, await edit(t), marker);
      final raw = rawOf(c, id);
      final rev = (c.page.node(id)! as BoxRecord).rev;
      // The host asks for the open editors' drafts while the box locks: a
      // lock all, then the page is left.
      access.lockAllNow();
      c.commitOpenEditors();
      await t.pumpAndSettle();
      expect(rawOf(c, id), raw);
      expect((c.page.node(id)! as BoxRecord).rev, rev);
      expect(pageJson(c), isNot(contains(marker)));
      expect(encryptedBoxDebugState(id), (plain: false, lastJson: false, dataKey: false));
    });

    testWidgets('committing the open editors of an unlocked box adds no commit: its edits are sealed as typed', (t) async {
      final c = await pump(t, pageOf([]));
      final id = await create(t, c);
      await type(t, await edit(t), marker);
      final raw = rawOf(c, id);
      final commits = saved.length;
      c.commitOpenEditors();
      await t.pump();
      expect(rawOf(c, id), raw);
      expect(saved.length, commits);
      expect(pageJson(c), isNot(contains(marker)));
    });

    testWidgets('an editing session is never a page undo step: the page history holds nothing of it', (t) async {
      final (data, _) = await sealedData(inner: noteInner('secret'));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, passphrase: 'correct horse battery');
      void nothing(String when) =>
          expect((c.canUndo, c.canRedo, c.hasOpenEditorCommits), (false, false, false), reason: when);
      final editor = await edit(t);
      await type(t, editor, marker);
      nothing('while typing');
      c.commitOpenEditors();
      nothing('at a page switch');
      editor.undoManager.undo();
      await frames(t);
      nothing('after the editor undo');
      editor.undoManager.redo();
      await frames(t);
      key.currentState!.focusCanvas();
      await frames(t);
      nothing('after leaving');
      access.lockAllNow();
      await t.pumpAndSettle();
      nothing('after the lock');
      expect(pageJson(c), isNot(contains(marker)));
    });

    testWidgets('the toolbar has the editor history while the box is edited only', (t) async {
      final (data, _) = await sealedData(inner: noteInner('secret'));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, passphrase: 'correct horse battery');
      await type(t, await edit(t), marker);
      expect(c.editorHistory.canUndo, isTrue);
      key.currentState!.focusCanvas();
      await frames(t);
      expect(c.editorHistory.canUndo, isFalse, reason: 'the box was left');
      await type(t, await edit(t), marker);
      expect(c.editorHistory.canUndo, isTrue);
      c.readOnly = true;
      await frames(t);
      expect(c.editorHistory.canUndo, isFalse, reason: 'the page is read-only');
    });

    testWidgets('a lock takes the editor history from the toolbar at once', (t) async {
      final c = await pump(t, pageOf([]));
      await create(t, c);
      await type(t, await edit(t), marker);
      expect(c.editorHistory.canUndo, isTrue);
      var told = 0;
      c.editorHistory.addListener(() => told++);
      access.lockAllNow();
      expect((c.editorHistory.canUndo, c.editorHistory.canRedo, told), (false, false, 1), reason: 'before any frame');
      await t.pumpAndSettle();
      expect(c.editorHistory.canUndo, isFalse);
    });

    testWidgets('leaving the page reports the held KEK, so the auto-lock can still lock all (R-3)', (t) async {
      final c = await pump(t, pageOf([]));
      await create(t, c);
      expect(access.keysHeld.last, isTrue);
      // The page goes away: the box unmounts, the scope's KEK stays.
      await t.pumpWidget(const SizedBox());
      expect(access.anyUnlocked.last, isFalse);
      expect(module.session.isEmpty, isFalse);
      expect(access.keysHeld.last, isTrue, reason: 'the auto-lock keeps running');
      access.lockAllNow();
      expect(module.session.isEmpty, isTrue);
      expect(access.keysHeld.last, isFalse);
    });

    testWidgets('Lock on box A leaves box B unlocked and committing', (t) async {
      final c = await pump(t, pageOf([]));
      final a = await create(t, c);
      // A body, so A isn't removed as empty when B takes the focus.
      await type(t, await edit(t), 'A text');
      // Out of the way of B, which is placed in the middle of the view too.
      final at = c.page.node(a)!.bounds!;
      c.beginGesture(a);
      c.updateGesture(a, Bounds(at.x, at.y + 300, at.width, at.height));
      c.endGesture(a);
      await t.pump();
      final b = await create(t, c, newScope: false);
      expect(find.byKey(const ValueKey('enc-passphrase-dialog')), findsNothing, reason: 'the KEK of this run');
      expect(storedData(c.page, b).kdf, storedData(c.page, a).kdf);
      await type(t, await edit(t, index: 1), 'B text');
      await t.tap(k('enc-lock').first);
      await t.pumpAndSettle();
      expect(encryptedBoxDebugState(a)!.dataKey, isFalse);
      expect(encryptedBoxDebugState(b)!.dataKey, isTrue);
      final before = rawOf(c, b);
      await type(t, await edit(t), ' more');
      expect(rawOf(c, b), isNot(before));
    });

    testWidgets('lock all locks every box, a preview canvas too, and empties the session', (t) async {
      final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('preview'));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]), readOnly: true);
      expect(k('enc-locked'), findsOneWidget, reason: 'a view never opens by itself');
      await unlock(t, passphrase: _p1);
      expect(encryptedBoxDebugState('e')!.dataKey, isTrue);
      access.lockAllNow();
      await t.pumpAndSettle();
      expect(encryptedBoxDebugState('e'), (plain: false, lastJson: false, dataKey: false));
      expect(module.session.isEmpty, isTrue);
      expect(k('enc-locked'), findsOneWidget);
      expect(c.page.nodes, hasLength(1));
    });

    testWidgets('an offscreen build shows the locked face, even with the KEK at hand', (t) async {
      final (data, _) = await sealedData(passphrase: _p1, inner: noteInner(marker));
      module.session.put(data.scope, data.kdf, await fakeKek(_p1, data.kdf));
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => module.hostBuild(
                context,
                BoxBinding(
                  boxId: 'e',
                  data: data,
                  bounds: const Rect.fromLTWH(0, 0, 360, 120),
                  readOnly: true,
                  autoHeight: false,
                  autofocus: false,
                  commit: (_) => fail('an offscreen view never commits'),
                  requestBounds: (_) {},
                  offscreen: true,
                ),
              ),
            ),
          ),
        ),
      );
      await t.pump();
      expect(k('enc-locked'), findsOneWidget);
      expect(k('enc-unlock'), findsNothing);
      expect(find.textContaining(marker, findRichText: true), findsNothing);
    });
  });

  group('scope', () {
    testWidgets('a box on another page joins the scope: the same kdf, and it needs the same passphrase', (t) async {
      final c1 = await pump(t, pageOf([], id: 'p1'));
      final a = await create(t, c1);
      final aKdf = storedData(c1.page, a).kdf;
      access.lockAllNow();
      await t.pumpAndSettle();
      // Another page; search was never opened.
      final c2 = await pump(t, pageOf([], id: 'p2'));
      await runInsert(t);
      expect(find.text('Add an encrypted box'), findsOneWidget);
      expect(k('enc-passphrase-confirm'), findsNothing);
      await answer(t, 'some other passphrase');
      expect(find.text('Wrong passphrase'), findsOneWidget);
      await answer(t, _p1);
      await frames(t);
      final b = c2.page.nodes.single.id;
      expect(storedData(c2.page, b).kdf, aKdf);
    });

    testWidgets('in a new run the reference is read from the scope\'s pages', (t) async {
      final (a, _) = await sealedData(passphrase: _p1);
      access.pages[appScope] = [pageOf([encryptedRecord('a', a)], id: 'p1')];
      final c = await pump(t, pageOf([], id: 'p2'));
      await runInsert(t);
      expect(find.text('Add an encrypted box'), findsOneWidget);
      await answer(t, _p1);
      await frames(t);
      expect(storedData(c.page, c.page.nodes.single.id).kdf, a.kdf);
    });

    testWidgets('a page that disallows encrypted boxes is not read for the reference', (t) async {
      final (a, _) = await sealedData(passphrase: _p1);
      access.pages[appScope] = [pageOf([encryptedRecord('a', a)], id: 'p1')];
      access.disallowedPages.add('p1');
      await pump(t, pageOf([], id: 'p2'));
      await runInsert(t);
      expect(find.text('Set a passphrase'), findsOneWidget);
    });

    testWidgets('nor one whose own header disallows them, whatever the access says', (t) async {
      final (a, _) = await sealedData(passphrase: _p1);
      final off = pageOf([encryptedRecord('a', a)], id: 'p1').withMeta(
        PageMeta.create(id: 'p1', title: '', order: 0).withBoxType(encryptedBoxTypeId, false),
      );
      access.pages[appScope] = [off];
      await pump(t, pageOf([], id: 'p2'));
      await runInsert(t);
      expect(find.text('Set a passphrase'), findsOneWidget);
    });

    testWidgets('a reference seen before its page disallowed the type is not used', (t) async {
      final (a, _) = await sealedData(passphrase: _p1);
      await pump(t, pageOf([encryptedRecord('a', a)], id: 'pa'));
      expect(module.references.candidates(appScope), hasLength(1));
      access.disallowedPages.add('pa');
      expect(module.references.candidates(appScope), isEmpty);
      // The box goes with its page; the module keeps the reference it saw.
      await pump(t, pageOf([], id: 'pb'));
      await runInsert(t);
      expect(find.text('Set a passphrase'), findsOneWidget);
    });

    test('a reference with no known page is not used (fail closed)', () async {
      final (a, _) = await sealedData(passphrase: _p1);
      module.references.feed(a);
      module.references.verify(a);
      expect(module.references.candidates(appScope), isEmpty);
      expect(module.references[appScope], isNull);
      // With nothing to ask, as in a bare ScopeReferences, it is kept.
      final bare = ScopeReferences()..feed(a);
      expect(bare.candidates(appScope), hasLength(1));
    });

    testWidgets('and is used again once the page allows the type', (t) async {
      final (a, _) = await sealedData(passphrase: _p1);
      await pump(t, pageOf([encryptedRecord('a', a)], id: 'pa'));
      access.disallowedPages.add('pa');
      await pump(t, pageOf([], id: 'pb'));
      access.disallowedPages.clear();
      await runInsert(t);
      expect(find.text('Add an encrypted box'), findsOneWidget);
    });

    testWidgets('unlocking two boxes of a scope takes one derivation', (t) async {
      final (a, _) = await sealedData(passphrase: _p1, inner: noteInner('one'));
      final (b, _) = await sealedData(passphrase: _p1, kdf: a.kdf, inner: noteInner('two'));
      await pump(t, pageOf([encryptedRecord('a', a), encryptedRecord('b', b, y: 400)]));
      await unlock(t, passphrase: _p1);
      expect(debugSealCounters.derivations, 1);
      await unlock(t);
      expect(find.byKey(const ValueKey('enc-passphrase-dialog')), findsNothing);
      expect(debugSealCounters.derivations, 1);
      expect(encryptedBoxDebugState('a')!.dataKey, isTrue);
      expect(encryptedBoxDebugState('b')!.dataKey, isTrue);
    });

    testWidgets('with unreadable pages the set-passphrase dialog warns', (t) async {
      access.skipped = true;
      await pump(t, pageOf([]));
      await runInsert(t);
      expect(
        find.text('Some pages couldn’t be read. If they hold encrypted boxes, use the same passphrase.'),
        findsOneWidget,
      );
    });

    testWidgets('a moved box asks for its recorded scope\'s passphrase, labelled', (t) async {
      access.labels['binder:b1'] = 'Work';
      final (data, _) = await sealedData(passphrase: _p1, scope: 'binder:b1', inner: noteInner('x'));
      await pump(t, pageOf([encryptedRecord('e', data)]));
      expect(find.text('Passphrase of Work'), findsOneWidget);
      await unlock(t);
      expect(find.text('Enter the passphrase for “Work”.'), findsOneWidget);
    });

    testWidgets('a rewrap changes only scope, kdf and wrap', (t) async {
      access.labels['binder:b1'] = 'Work';
      final (here, _) = await sealedData(passphrase: _p1, inner: noteInner('here'));
      final (moved, _) = await sealedData(passphrase: 'work passphrase', scope: 'binder:b1', inner: noteInner('moved'));
      final c = await pump(t, pageOf([encryptedRecord('h', here), encryptedRecord('m', moved, y: 400)]));
      await unlock(t, passphrase: _p1);
      // The app-scope box is open; the moved one asks for Work's passphrase.
      await unlock(t, passphrase: 'work passphrase');
      await t.tap(k('enc-rewrap'));
      await t.pumpAndSettle();
      final after = storedData(c.page, 'm');
      expect(after.scope, appScope);
      expect(after.kdf, here.kdf);
      expect(after.kid, moved.kid);
      expect(after.body, moved.body, reason: 'content is never re-encrypted');
      final a = after.json, b = moved.json;
      for (final key in {...a.keys, ...b.keys}) {
        if (const {'scope', 'kdf', 'wrap'}.contains(key)) continue;
        expect(jsonEncode(a[key]), jsonEncode(b[key]), reason: key);
      }
      final kek = await fakeKek(_p1, here.kdf);
      expect(openBody(unwrapDataKey(kek, after), after.body!, after.kid)['type'], 'noted.note');
    });
  });

  group('Redo of the page\'s steps on the box', () {
    Future<CanvasController> undone(WidgetTester t, String id, EncryptedBoxData data, NotedPage page) async {
      final c = await pump(t, page);
      c.replaceBoxData({id: data});
      c.undo();
      await t.pumpAndSettle();
      expect(c.canRedo, isTrue);
      return c;
    }

    testWidgets('stays after a measurement of the note, not after typing', (t) async {
      final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('mine'));
      final c = await undone(t, 'e', data, pageOf([encryptedRecord('e', data)]));
      await unlock(t, passphrase: _p1);
      final editor = await edit(t);
      final raw = rawOf(c, 'e');
      await editor.apply(
        editor.transaction..updateNode(editor.getNodeAtPath([0])!, {'measured': 1}),
        options: const ApplyOptions(source: TransactionSource.none),
      );
      expect(rawOf(c, 'e'), isNot(raw));
      expect(c.canRedo, isTrue);
      editor.selection = Selection.collapsed(Position(path: [0], offset: 0));
      await type(t, editor, 'x');
      expect(c.canRedo, isFalse);
    });

    testWidgets('a passphrase change ends Undo and Redo of it: a settled conflict\'s old passphrase can\'t come back', (t) async {
      access.labels['binder:b1'] = 'Work';
      const work = 'work passphrase';
      final (here, _) = await sealedData(passphrase: _p1, inner: noteInner('here'));
      final (moved, dataKey) = await sealedData(passphrase: work, scope: 'binder:b1', inner: noteInner('moved'));
      final theirs = encryptedRecord('m', moved.withBody(sealBodyFor(dataKey, moved, 'theirs')), y: 400, rev: 'r-theirs');
      final c = await pump(
        t,
        pageOf([
          encryptedRecord('h', here),
          encryptedRecord('m', moved, y: 400).withConflict(BoxConflict.other(node: theirs.toRaw(), at: 5, device: 'Laptop')),
        ]),
      );
      c.resolveKeepTheirs('m');
      c.undo();
      await t.pumpAndSettle();
      expect(c.canRedo, isTrue);
      await unlock(t, passphrase: _p1);
      await unlock(t, passphrase: work);
      await t.tap(k('enc-rewrap'));
      await t.pumpAndSettle();
      for (final step in [c.redo, c.undo]) {
        step();
        await t.pumpAndSettle();
        final now = storedData(c.page, 'm');
        expect(now.scope, appScope);
        expect(() async => unwrapDataKey(await fakeKek(work, now.kdf), now), throwsA(isA<SealException>()));
        expect(openBody(unwrapDataKey(await fakeKek(_p1, now.kdf), now), now.body!, now.kid)['type'], 'noted.note');
      }
      expect((c.canUndo, c.canRedo), (false, false));
    });
  });

  group('bodies this build can\'t edit (B3)', () {
    Future<void> neverCommits(WidgetTester t, String inner, Finder shows) async {
      final (data, _) = await sealedData(passphrase: _p1, inner: inner);
      final c = await pump(t, pageOf([encryptedRecord('e', data)]));
      final raw = rawOf(c, 'e');
      await unlock(t, passphrase: _p1);
      expect(shows, findsOneWidget);
      expect(k('enc-rewrap'), findsNothing);
      if (find.byType(NoteEditorView).evaluate().isNotEmpty) {
        await t.tap(find.byType(NoteEditorView));
        await frames(t);
        if (find.byType(AppFlowyEditor).evaluate().isNotEmpty) {
          final editor = editorOf(t);
          editor.selection = Selection.collapsed(Position(path: [0]));
          await editor.insertTextAtCurrentSelection('typed');
          await frames(t, 2);
        }
      }
      expect(savedData('e'), everyElement(raw));
      expect(rawOf(c, 'e'), raw);
    }

    testWidgets('an unknown inner type: Editable on other devices, never committed', (t) async {
      await neverCommits(t, bodyPlaintext('noted.future', 1, '{"x":1}'), k('enc-other-type'));
    });

    // A note newer than the installed codec never reaches its decode (0035):
    // the box is "Editable on other devices", with no plaintext note held.
    testWidgets('a newer inner note version: Editable on other devices, not decoded, never committed', (t) async {
      await neverCommits(
        t,
        noteInner('newer', dataVersion: const NoteCodec().dataVersion + 1),
        k('enc-other-type'),
      );
      expect(find.textContaining('newer', findRichText: true), findsNothing);
      expect(encryptedBoxDebugState('e'), (plain: false, lastJson: false, dataKey: true));
    });

    testWidgets('a flipped tag in an outside change locks the box, with nothing committed', (t) async {
      final (data, dataKey) = await sealedData(passphrase: _p1, inner: noteInner('mine'));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, passphrase: _p1);
      final good = sealBodyFor(dataKey, data, 'theirs');
      final bytes = unb64(good.cipherText);
      bytes[bytes.length - 1] ^= 1;
      final bad = SealedField.read({...good.json, 'c': b64(bytes)});
      final changed = encryptedRecord('e', data.withBody(bad));
      saved.clear();
      c.applyExternal(c.page.replaceNode(changed), save: false);
      await t.pumpAndSettle();
      expect(k('enc-damaged'), findsOneWidget);
      expect(encryptedBoxDebugState('e'), (plain: false, lastJson: false, dataKey: false));
      expect(savedData('e'), everyElement(changed.data!.text));
      expect(rawOf(c, 'e'), changed.data!.text);
    });

    testWidgets('a good outside change replaces the content on screen', (t) async {
      final (data, dataKey) = await sealedData(passphrase: _p1, inner: noteInner('mine'));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, passphrase: _p1);
      final changed = encryptedRecord('e', data.withBody(sealBodyFor(dataKey, data, 'theirs')));
      saved.clear();
      c.applyExternal(c.page.replaceNode(changed), save: false);
      await t.pumpAndSettle();
      expect(find.textContaining('theirs', findRichText: true), findsOneWidget);
      expect(savedData('e'), everyElement(changed.data!.text), reason: 'shown, never sealed again');
    });

    testWidgets('typing before the frame that shows an outside change keeps both, sealed', (t) async {
      final (data, dataKey) = await sealedData(passphrase: _p1, inner: noteInner('mine'));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, passphrase: _p1);
      final editor = await edit(t);
      final changed = encryptedRecord('e', data.withBody(sealBodyFor(dataKey, data, 'theirs')));
      saved.clear();
      c.applyExternal(c.page.replaceNode(changed), save: false);
      await editor.insertTextAtCurrentSelection('TYPED');
      final live = c.page.node('e')! as BoxRecord;
      expect(live.conflicts, hasLength(1), reason: 'the replacement is kept');
      expect((readNode(live.conflicts.single.node!, fallbackId: 'e') as BoxRecord).data!.text, changed.data!.text);
      expect(live.data!.text, isNot(changed.data!.text));
      await frames(t);
      expect(identical(editorOf(t), editor), isTrue);
      expect(find.textContaining('mineTYPED', findRichText: true), findsOneWidget);
      expect((c.page.node('e')! as BoxRecord).conflicts, hasLength(1));
      for (final page in saved) {
        expect(writePage(page), isNot(anyOf(contains('TYPED'), contains('theirs'))));
      }
      expect(t.takeException(), isNull);
    });
  });

  group('the caret of the inner note', () {
    Selection at(int offset) => Selection.collapsed(Position(path: [0], offset: offset));

    // The controller, and the box as another device would save it with a text.
    Future<(CanvasController, BoxRecord Function(String))> open(WidgetTester t) async {
      final (data, dataKey) = await sealedData(passphrase: _p1, inner: noteInner('mine'));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, passphrase: _p1);
      final editor = await edit(t);
      editor.updateSelectionWithReason(at(2), reason: SelectionUpdateReason.uiEvent);
      await frames(t);
      expect(c.editingId, 'e');
      return (c, (String text) => encryptedRecord('e', data.withBody(sealBodyFor(dataKey, data, text))));
    }

    testWidgets('stays with its text over an outside change', (t) async {
      final (c, saved) = await open(t);
      c.applyExternal(c.page.replaceNode(saved('now mine too')), save: false);
      await frames(t);
      expect(c.editingId, 'e');
      expect(editorOf(t).selection, at(6));
      await type(t, editorOf(t), 'X');
      expect(find.textContaining('now miXne too', findRichText: true), findsOneWidget);
      expect(pageJson(c), isNot(contains('miXne')));
    });

    testWidgets('comes back after the page was read-only for a moment; the box was locked then', (t) async {
      final (c, _) = await open(t);
      c.readOnly = true;
      await frames(t);
      expect(encryptedBoxDebugState('e'), (plain: false, lastJson: false, dataKey: false));
      c.readOnly = false;
      await frames(t);
      expect(c.editingId, 'e');
      expect(editorOf(t).selection, at(2));
    });

    testWidgets('a lock leaves nothing to come back to: unlocked again, the caret is at the end', (t) async {
      await open(t);
      access.lockAllNow();
      await frames(t);
      await unlock(t, passphrase: _p1);
      await frames(t);
      expect(editorOf(t).selection, at(4), reason: 'not at 2, where it was');
    });
  });

  group('lock all during an unlock or create (review B1)', () {
    // The module of this test, with a derivation that waits for [gate].
    Completer<void> gated() {
      final gate = Completer<void>();
      module = EncryptedModule(
        access: access,
        derive: (r) async {
          await gate.future;
          return fakeDerive(r);
        },
      );
      modules = ModuleRegistry()
        ..register(const NoteModule(), alwaysOn: true, isDefault: true)
        ..register(module);
      return gate;
    }

    testWidgets('an unlock whose derivation ends after a lock all stays locked and keeps no key', (t) async {
      final gate = gated();
      final (data, _) = await sealedData(passphrase: _p1, inner: noteInner(marker));
      await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, passphrase: _p1);
      expect(k('enc-unlocking'), findsOneWidget, reason: 'the derivation is still running');
      access.lockAllNow();
      gate.complete();
      await t.pumpAndSettle();
      expect(k('enc-locked'), findsOneWidget);
      expect(encryptedBoxDebugState('e'), (plain: false, lastJson: false, dataKey: false));
      expect(module.session.isEmpty, isTrue);
      expect(access.anyUnlocked, isNot(contains(true)));
      expect(find.textContaining(marker, findRichText: true), findsNothing);
    });

    testWidgets('a create whose derivation ends after a lock all inserts nothing and keeps no key', (t) async {
      final gate = gated();
      final c = await pump(t, pageOf([]));
      await runInsert(t);
      await answer(t, _p1, twice: true);
      access.lockAllNow();
      gate.complete();
      await t.pumpAndSettle();
      expect(c.page.nodes, isEmpty);
      expect(module.session.isEmpty, isTrue);
      expect(access.anyUnlocked, isNot(contains(true)));
    });

    testWidgets('a lock all while the passphrase dialog is open ends the unlock', (t) async {
      final (data, _) = await sealedData(passphrase: _p1, inner: noteInner(marker));
      await pump(t, pageOf([encryptedRecord('e', data)]));
      await t.tap(k('enc-unlock'));
      await t.pumpAndSettle();
      access.lockAllNow();
      await answer(t, _p1);
      expect(k('enc-locked'), findsOneWidget);
      expect(module.session.isEmpty, isTrue);
      expect(debugSealCounters.derivations, 0);
    });
  });

  group('where this build won\'t open a box', () {
    testWidgets('the web (no checked Argon2id): locked, no unlock, no create, why is shown (B3)', (t) async {
      access.openAvailable = false;
      final (data, _) = await sealedData(passphrase: _p1, inner: noteInner(marker));
      module.session.put(data.scope, data.kdf, await fakeKek(_p1, data.kdf));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]));
      expect(find.text('Open this box in the desktop or mobile app'), findsOneWidget);
      expect(k('enc-unlock'), findsNothing);
      expect(encryptedBoxDebugState('e')!.dataKey, isFalse, reason: 'never opened, even with the KEK at hand');
      final insert = key.currentState!.commands[EncryptedCommands.insert]!;
      expect(insert.enabled, isFalse);
      await insert.run();
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('enc-passphrase-dialog')), findsNothing);
      expect(c.page.nodes, hasLength(1));
      expect(debugSealCounters.derivations, 0);
    });

    testWidgets('key settings below the floor: can\'t be opened here, nothing derived (N3)', (t) async {
      debugAllowWeakKdf = false;
      final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('x'));
      expect(data.kdf.memory, lessThan(19456));
      await pump(t, pageOf([encryptedRecord('e', data)]));
      expect(k('enc-not-here'), findsOneWidget);
      expect(k('enc-unlock'), findsNothing);
      expect(debugSealCounters.derivations, 0);
    });

    testWidgets('key settings above the ceiling: can\'t be opened here (N3)', (t) async {
      final huge = KdfParams.read({
        'alg': 'argon2id',
        'v': 19,
        'm': KdfParams.maxMemory * 4,
        't': 3,
        'p': 1,
        'salt': b64(newSalt()),
      });
      expect(huge.withinBounds, isFalse);
      final (data, _) = await sealedData(passphrase: _p1, kdf: huge, inner: noteInner('x'));
      await pump(t, pageOf([encryptedRecord('e', data)]));
      expect(k('enc-not-here'), findsOneWidget);
      expect(k('enc-unlock'), findsNothing);
    });

    testWidgets('a foreign box seen first doesn\'t block the scope: a new box joins the one the passphrase opens (N3)', (t) async {
      final (foreign, _) = await sealedData(passphrase: 'someone else entirely');
      final (own, _) = await sealedData(passphrase: _p1);
      access.pages[appScope] = [
        pageOf([encryptedRecord('f', foreign)], id: 'p1'),
        pageOf([encryptedRecord('o', own)], id: 'p2'),
      ];
      final c = await pump(t, pageOf([], id: 'p3'));
      await runInsert(t);
      expect(find.text('Add an encrypted box'), findsOneWidget);
      await answer(t, _p1);
      await frames(t);
      expect(storedData(c.page, c.page.nodes.single.id).kdf, own.kdf);
    });

    testWidgets('a damage message goes when a good version arrives (N6)', (t) async {
      final (data, dataKey) = await sealedData(passphrase: _p1, inner: noteInner('mine'));
      final good = sealBodyFor(dataKey, data, 'good');
      final bytes = unb64(good.cipherText);
      bytes[0] ^= 1;
      final damaged = data.withBody(SealedField.read({...good.json, 'c': b64(bytes)}));
      final c = await pump(t, pageOf([encryptedRecord('e', damaged)]));
      await unlock(t, passphrase: _p1);
      expect(k('enc-damaged'), findsOneWidget);
      c.applyExternal(c.page.replaceNode(encryptedRecord('e', data.withBody(good))), save: false);
      await t.pumpAndSettle();
      expect(k('enc-damaged'), findsNothing);
      expect(k('enc-face-scope'), findsOneWidget);
    });
  });

  group('copy, files and links', () {
    testWidgets('copy and cut go to the secure copy, never to the clipboard', (t) async {
      final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('secret words'));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, passphrase: _p1);
      final editor = await edit(t);
      editor.selection = Selection(start: Position(path: [0]), end: Position(path: [0], offset: 6));
      await t.pump();
      Future<void> press(LogicalKeyboardKey key) async {
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.sendKeyEvent(key);
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await frames(t, 2);
      }

      await press(LogicalKeyboardKey.keyC);
      expect(access.copies, ['secret']);
      editor.selection = Selection(start: Position(path: [0]), end: Position(path: [0], offset: 6));
      await t.pump();
      await press(LogicalKeyboardKey.keyX);
      expect(access.copies, ['secret', 'secret']);
      expect(platform.where((m) => m.method == 'Clipboard.setData'), isEmpty);
      expect(pageJson(c), isNot(contains('secret')));
    });

    testWidgets('a box\'s own Lock clears a live secure copy (0010, R-4)', (t) async {
      final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('secret words'));
      await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, passphrase: _p1);
      final editor = await edit(t);
      editor.selection = Selection(start: Position(path: [0]), end: Position(path: [0], offset: 6));
      await t.pump();
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyC);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await frames(t, 2);
      expect(access.copies, ['secret']);
      expect(access.secureCopyClears, 0);
      await t.tap(k('enc-lock'));
      await t.pumpAndSettle();
      expect(encryptedBoxDebugState('e')!.dataKey, isFalse);
      expect(access.secureCopyClears, 1);
    });

    testWidgets('where copy is off, it says so and copies nothing', (t) async {
      access.copyAvailable = false;
      final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('secret words'));
      await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, passphrase: _p1);
      final editor = await edit(t);
      editor.selection = Selection(start: Position(path: [0]), end: Position(path: [0], offset: 6));
      await t.pump();
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyC);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      expect(access.copies, isEmpty);
      expect(find.text('Copying from an encrypted box isn’t available on this device'), findsOneWidget);
      expect(platform.where((m) => m.method == 'Clipboard.setData'), isEmpty);
    });

    Future<void> selectSecret(WidgetTester t, EditorState editor) async {
      editor.selection = Selection(start: Position(path: [0]), end: Position(path: [0], offset: 6));
      await t.pump();
    }

    Future<void> ctrl(WidgetTester t, LogicalKeyboardKey key) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(key);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await frames(t, 2);
    }

    testWidgets('cut where copy is off keeps the text (R-2)', (t) async {
      access.copyAvailable = false;
      final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('secret words'));
      await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, passphrase: _p1);
      final editor = await edit(t);
      await selectSecret(t, editor);
      await ctrl(t, LogicalKeyboardKey.keyX);
      expect(editor.getNodeAtPath([0])!.delta!.toPlainText(), 'secret words');
      expect(access.copies, isEmpty);
    });

    testWidgets('cut when the secure copy fails keeps the text (R-2)', (t) async {
      access.copySucceeds = false;
      final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('secret words'));
      await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, passphrase: _p1);
      final editor = await edit(t);
      await selectSecret(t, editor);
      await ctrl(t, LogicalKeyboardKey.keyX);
      expect(editor.getNodeAtPath([0])!.delta!.toPlainText(), 'secret words');
      expect(access.copies, isEmpty);
    });

    testWidgets('cut that copies deletes the selection', (t) async {
      final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('secret words'));
      await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, passphrase: _p1);
      final editor = await edit(t);
      await selectSecret(t, editor);
      await ctrl(t, LogicalKeyboardKey.keyX);
      expect(access.copies, ['secret']);
      expect(editor.getNodeAtPath([0])!.delta!.toPlainText(), ' words');
    });

    group('the link dialog of an unlocked box (R-1)', () {
      late CanvasController canvas;

      Future<void> openDialog(WidgetTester t) async {
        final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('secret words'));
        canvas = await pump(t, pageOf([encryptedRecord('e', data)]));
        await unlock(t, passphrase: _p1);
        final editor = await edit(t);
        await selectSecret(t, editor);
        await ctrl(t, LogicalKeyboardKey.keyK);
        expect(k('link-address'), findsOneWidget);
        await t.enterText(k('link-address'), 'https://decrypted.example/addr');
        await t.pump();
      }

      void expectGone(WidgetTester t) {
        expect(k('link-address'), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.textContaining('decrypted.example', findRichText: true), findsNothing);
        expect(find.byType(EditableText), findsNothing);
      }

      EditableText field(WidgetTester t) =>
          t.widget<EditableText>(find.descendant(of: k('link-address'), matching: find.byType(EditableText)));

      testWidgets('offers no page or box picker, even with a link host set', (t) async {
        notedLinkHost = _LinkHost();
        addTearDown(() => notedLinkHost = null);
        await openDialog(t);
        expect(k('link-address'), findsOneWidget);
        expect(k('link-to-page'), findsNothing);
        expect(k('link-to-box'), findsNothing);
      });

      testWidgets('closes on lockAll', (t) async {
        await openDialog(t);
        access.lockAllNow();
        await t.pumpAndSettle();
        expectGone(t);
        expect(k('enc-locked'), findsOneWidget);
      });

      testWidgets('closes on the box\'s own Lock', (t) async {
        await openDialog(t);
        // The dialog's barrier covers the header, so call the button's handler.
        t.widget<IconButton>(k('enc-lock')).onPressed!();
        await t.pumpAndSettle();
        expectGone(t);
        expect(k('enc-locked'), findsOneWidget);
      });

      testWidgets('closes when the box goes away (page switch)', (t) async {
        await openDialog(t);
        // Only the box goes (the app and its navigator stay), as on a page switch.
        canvas.delete(canvas.page.nodes.single.id);
        await t.pumpAndSettle();
        expect(k('enc-locked'), findsNothing);
        expectGone(t);
      });

      testWidgets('copy and cut in it go through the secure copy', (t) async {
        await openDialog(t);
        final controller = field(t).controller;
        controller.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
        await ctrl(t, LogicalKeyboardKey.keyC);
        expect(access.copies, ['https']);
        await ctrl(t, LogicalKeyboardKey.keyX);
        expect(access.copies, ['https', 'https']);
        expect(controller.text, '://decrypted.example/addr');
        expect(platform.where((m) => m.method == 'Clipboard.setData'), isEmpty);
      });

      testWidgets('cut where copy is off keeps the address', (t) async {
        await openDialog(t);
        access.copyAvailable = false;
        final controller = field(t).controller;
        controller.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
        await ctrl(t, LogicalKeyboardKey.keyX);
        expect(controller.text, 'https://decrypted.example/addr');
        expect(access.copies, isEmpty);
        expect(platform.where((m) => m.method == 'Clipboard.setData'), isEmpty);
      });
    });

    group('the open confirmation of an unlocked box (invariant 3)', () {
      final launched = <String>[];
      const target = r'C:\private\secretname.jar';

      setUp(() {
        launched.clear();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          (call) async {
            if (call.method == 'launch') launched.add((call.arguments as Map)['url'] as String);
            return true;
          },
        );
      });
      tearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          null,
        );
      });

      Future<void> openConfirm(WidgetTester t) async {
        final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('secret words'));
        await pump(t, pageOf([encryptedRecord('e', data)]));
        await unlock(t, passphrase: _p1);
        await edit(t);
        unawaited(linkOpener(target));
        await frames(t);
        expect(k('open-confirm-dialog'), findsOneWidget);
        expect(find.textContaining('secretname', findRichText: true), findsOneWidget);
      }

      void expectGone(WidgetTester t) {
        expect(k('open-confirm-dialog'), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.textContaining('secretname', findRichText: true), findsNothing);
      }

      testWidgets('closes on lockAll and opens nothing', (t) async {
        await openConfirm(t);
        access.lockAllNow();
        await t.pumpAndSettle();
        expectGone(t);
        expect(k('enc-locked'), findsOneWidget);
        expect(launched, isEmpty);
      });

      testWidgets('closes on the box\'s own Lock', (t) async {
        await openConfirm(t);
        t.widget<IconButton>(k('enc-lock')).onPressed!();
        await t.pumpAndSettle();
        expectGone(t);
        expect(launched, isEmpty);
      });

      testWidgets('a lock drops a launch already past the dialog', (t) async {
        await openConfirm(t);
        // Open is pressed and the box locks in the same turn: the dialog's
        // answer is true but still on its way to the launch step.
        t.widget<TextButton>(k('open-confirm-open')).onPressed!();
        access.lockAllNow();
        await t.pumpAndSettle();
        expect(launched, isEmpty);
      });

      testWidgets('without a lock Open still launches', (t) async {
        await openConfirm(t);
        await t.tap(k('open-confirm-open'));
        await t.pumpAndSettle();
        expect(launched, hasLength(1));
      });
    });

    group('the link-scheme confirmation of an unlocked box (invariant 3)', () {
      final launched = <String>[];
      const target = 'ms-msdt:/id keys';

      setUp(() {
        launched.clear();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          (call) async {
            if (call.method == 'launch') launched.add((call.arguments as Map)['url'] as String);
            return true;
          },
        );
      });
      tearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          null,
        );
      });

      Future<void> openConfirm(WidgetTester t) async {
        final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('secret words'));
        await pump(t, pageOf([encryptedRecord('e', data)]));
        await unlock(t, passphrase: _p1);
        await edit(t);
        unawaited(linkOpener(target));
        await frames(t);
        expect(find.text('Open this link?'), findsOneWidget);
        expect(k('open-confirm-scheme'), findsOneWidget);
      }

      testWidgets('closes on lockAll and opens nothing', (t) async {
        await openConfirm(t);
        access.lockAllNow();
        await t.pumpAndSettle();
        expect(k('open-confirm-dialog'), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(k('enc-locked'), findsOneWidget);
        expect(launched, isEmpty);
      });

      testWidgets('a lock in the turn Open is pressed launches nothing', (t) async {
        await openConfirm(t);
        t.widget<TextButton>(k('open-confirm-open')).onPressed!();
        access.lockAllNow();
        await t.pumpAndSettle();
        expect(launched, isEmpty);
      });

      testWidgets('without a lock Open still launches', (t) async {
        await openConfirm(t);
        await t.tap(k('open-confirm-open'));
        await t.pumpAndSettle();
        expect(launched, hasLength(1));
      });
    });

    group('the equation dialog of an unlocked box (R-1)', () {
      String equations() => bodyPlaintext(
        'noted.note',
        1,
        jsonEncode({
          'document': {
            'type': 'page',
            'children': [
              {
                'type': 'math_equation',
                'data': {'formula': 'SECRETX'},
              },
              {
                'type': 'paragraph',
                'data': {
                  'delta': [
                    {'insert': 'a '},
                    {
                      'insert': NoteFormat.inlineMathChar,
                      'attributes': {'formula': 'SECRETY'},
                    },
                  ],
                },
              },
            ],
          },
        }),
      );

      late CanvasController canvas;

      Future<void> openUnlocked(WidgetTester t) async {
        final (data, _) = await sealedData(passphrase: _p1, inner: equations());
        canvas = await pump(t, pageOf([encryptedRecord('e', data)]));
        await unlock(t, passphrase: _p1);
      }

      Future<void> openBlock(WidgetTester t) async {
        await openUnlocked(t);
        await t.tap(find.byType(MathView).first);
        await frames(t, 6);
        expect(k('math-source'), findsOneWidget);
        expect(t.widget<TextField>(k('math-source')).controller!.text, 'SECRETX');
      }

      void expectGone(WidgetTester t) {
        expect(k('math-source'), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(EditableText), findsNothing);
        expect(find.textContaining('SECRET', findRichText: true), findsNothing);
        expect(k('enc-locked'), findsOneWidget);
      }

      TextEditingController controller(WidgetTester t) => t.widget<TextField>(k('math-source')).controller!;

      testWidgets('a block equation (tap) closes on lockAll', (t) async {
        await openBlock(t);
        access.lockAllNow();
        await t.pumpAndSettle();
        expectGone(t);
      });

      testWidgets('closes on the box\'s own Lock', (t) async {
        await openBlock(t);
        t.widget<IconButton>(k('enc-lock')).onPressed!();
        await t.pumpAndSettle();
        expectGone(t);
      });

      testWidgets('closes when the box goes away (page switch)', (t) async {
        await openBlock(t);
        // Only the box goes (the app and its navigator stay), as on a page switch.
        canvas.delete(canvas.page.nodes.single.id);
        await t.pumpAndSettle();
        expect(k('enc-locked'), findsNothing);
        expect(k('math-source'), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(EditableText), findsNothing);
        expect(find.textContaining('SECRET', findRichText: true), findsNothing);
      });

      testWidgets('an inline equation (tap) closes on lockAll', (t) async {
        await openUnlocked(t);
        await t.tap(find.byType(MathView).last);
        await frames(t, 6);
        expect(controller(t).text, 'SECRETY');
        access.lockAllNow();
        await t.pumpAndSettle();
        expectGone(t);
      });

      testWidgets(r'a new block equation ("$$ ") closes on lockAll', (t) async {
        final (data, _) = await sealedData(passphrase: _p1, inner: noteInner(r'$$'));
        await pump(t, pageOf([encryptedRecord('e', data)]));
        await unlock(t, passphrase: _p1);
        final editor = await edit(t);
        editor.selection = Selection.collapsed(Position(path: [0], offset: 2));
        expect(await blockMathShortcut.execute(editor), isTrue);
        await frames(t, 10);
        expect(k('math-source'), findsOneWidget);
        await t.enterText(k('math-source'), 'SECRETZ');
        await t.pump();
        access.lockAllNow();
        await t.pumpAndSettle();
        expectGone(t);
      });

      testWidgets('a new inline equation (the slash menu in a cell with text) closes on lockAll', (t) async {
        final inner = bodyPlaintext(
          'noted.note',
          1,
          jsonEncode({
            'document': {
              'type': 'page',
              'children': [
                {
                  'type': 'table',
                  'data': {
                    'colsLen': 1,
                    'rowsLen': 1,
                    'colDefaultWidth': 80.0,
                    'rowDefaultHeight': 40.0,
                    'colMinimumWidth': 40.0,
                    'borderWidth': 2.0,
                  },
                  'children': [
                    {
                      'type': 'table/cell',
                      'data': {'colPosition': 0, 'rowPosition': 0},
                      'children': [
                        {
                          'type': 'paragraph',
                          'data': {
                            'delta': [
                              {'insert': 'ab'},
                            ],
                          },
                        },
                      ],
                    },
                  ],
                },
              ],
            },
          }),
        );
        final (data, _) = await sealedData(passphrase: _p1, inner: inner);
        await pump(t, pageOf([encryptedRecord('e', data)]));
        await unlock(t, passphrase: _p1);
        final editor = await edit(t);
        final cellLine = editor.getNodeAtPath([0])!.children.first.children.first;
        editor.selection = Selection.collapsed(Position(path: cellLine.path, offset: 1));
        unawaited(mathMenuItem.handler(editor, _FakeMenu(), t.element(find.byType(AppFlowyEditor))));
        await frames(t, 10);
        expect(k('math-source'), findsOneWidget);
        await t.enterText(k('math-source'), 'SECRETW');
        await t.pump();
        access.lockAllNow();
        await t.pumpAndSettle();
        expectGone(t);
      });

      testWidgets('copy and cut in it go through the secure copy, never the clipboard', (t) async {
        await openBlock(t);
        controller(t).selection = const TextSelection(baseOffset: 0, extentOffset: 6);
        await ctrl(t, LogicalKeyboardKey.keyC);
        expect(access.copies, ['SECRET']);
        await ctrl(t, LogicalKeyboardKey.keyX);
        expect(access.copies, ['SECRET', 'SECRET']);
        expect(controller(t).text, 'X');
        expect(platform.where((m) => m.method == 'Clipboard.setData'), isEmpty);
      });

      testWidgets('cut where the secure copy fails keeps the formula', (t) async {
        await openBlock(t);
        access.copySucceeds = false;
        controller(t).selection = const TextSelection(baseOffset: 0, extentOffset: 6);
        await ctrl(t, LogicalKeyboardKey.keyX);
        expect(controller(t).text, 'SECRETX');
        expect(platform.where((m) => m.method == 'Clipboard.setData'), isEmpty);
      });
    });

    group('the slash menu', () {
      // The menu service and the shared items (appflowy's and the equation
      // item) are globals: none may keep the editor state after the menu
      // closes or the box locks (invariant 3).
      void expectCleared() {
        expect(debugSlashMenuService, isNull);
        expect(mathMenuItem.onSelected, isNull);
        for (final item in standardSelectionMenuItems) {
          expect(item.onSelected, isNull);
        }
      }

      Future<EditorState> openMenu(WidgetTester t) async {
        final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('SECRET'));
        await pump(t, pageOf([encryptedRecord('e', data)]));
        await unlock(t, passphrase: _p1);
        final editor = await edit(t);
        final slash = t
            .widget<AppFlowyEditor>(find.byType(AppFlowyEditor))
            .characterShortcutEvents
            .singleWhere((e) => e.character == '/');
        await slash.execute(editor);
        await frames(t, 10);
        return editor;
      }

      testWidgets('opens in an unlocked box', (t) async {
        await openMenu(t);
        expect(find.byType(SelectionMenuWidget), findsOneWidget);
        expect(debugSlashMenuService, isNotNull);
        expect(mathMenuItem.onSelected, isNotNull);
      });

      testWidgets('keeps no reference to the editor after dismiss and lock', (t) async {
        await openMenu(t);
        debugSlashMenuService!.dismiss();
        await frames(t, 2);
        expect(find.byType(SelectionMenuWidget), findsNothing);
        expectCleared();
        access.lockAllNow();
        await t.pumpAndSettle();
        expectCleared();
      });

      testWidgets('closes and is cleared when the box locks while it is open', (t) async {
        await openMenu(t);
        access.lockAllNow();
        await t.pumpAndSettle();
        expect(find.byType(SelectionMenuWidget), findsNothing);
        expect(find.textContaining('SECRET', findRichText: true), findsNothing);
        expectCleared();
      });

      testWidgets('a lock before the menu is shown leaves no menu and no reference', (t) async {
        final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('SECRET'));
        await pump(t, pageOf([encryptedRecord('e', data)]));
        await unlock(t, passphrase: _p1);
        final editor = await edit(t);
        final slash = t
            .widget<AppFlowyEditor>(find.byType(AppFlowyEditor))
            .characterShortcutEvents
            .singleWhere((e) => e.character == '/');
        await slash.execute(editor);
        access.lockAllNow();
        await t.pumpAndSettle();
        expect(find.byType(SelectionMenuWidget), findsNothing);
        expectCleared();
      });

      testWidgets('a second / before the frame leaves one menu, with its items wired', (t) async {
        final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('SECRET'));
        await pump(t, pageOf([encryptedRecord('e', data)]));
        await unlock(t, passphrase: _p1);
        final editor = await edit(t);
        final slash = t
            .widget<AppFlowyEditor>(find.byType(AppFlowyEditor))
            .characterShortcutEvents
            .singleWhere((e) => e.character == '/');
        await slash.execute(editor);
        await slash.execute(editor);
        await frames(t, 10);
        expect(find.byType(SelectionMenuWidget), findsOneWidget);
        expect(debugSlashMenuService, isNotNull);
        expect(mathMenuItem.onSelected, isNotNull);
      });

      testWidgets('a plain note\'s menu works after an encrypted one was released', (t) async {
        final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('SECRET'));
        final note = BoxRecord.create(
          id: 'n',
          typeId: 'noted.note',
          dataVersion: 1,
          bounds: const Bounds(600, 100, 360, 120),
          data: RawJson.encode(noteDoc('plain words')),
          snapshotText: 'plain words',
          rev: 'r-n',
        );
        await pump(t, pageOf([encryptedRecord('e', data), note]));
        await unlock(t, passphrase: _p1);
        final enc = await edit(t);
        final encSlash = t
            .widget<AppFlowyEditor>(find.byType(AppFlowyEditor))
            .characterShortcutEvents
            .singleWhere((e) => e.character == '/');
        await encSlash.execute(enc);
        await frames(t, 10);
        access.lockAllNow();
        await t.pumpAndSettle();
        expectCleared();

        await t.tap(find.textContaining('plain words', findRichText: true));
        await frames(t);
        final plain = editorOf(t);
        plain.selection = Selection.collapsed(Position(path: [0], offset: 11));
        await t.pump();
        final slash = t
            .widget<AppFlowyEditor>(find.byType(AppFlowyEditor))
            .characterShortcutEvents
            .singleWhere((e) => e.character == '/');
        await slash.execute(plain);
        await frames(t, 10);
        expect(find.byType(SelectionMenuWidget), findsOneWidget);
        await t.tap(find.byType(SelectionMenuItemWidget).first);
        await frames(t, 10);
        expect(find.byType(SelectionMenuWidget), findsNothing);
        expect(debugSlashMenuService, isNull);
      });
    });

    testWidgets('a pasted image adds no file and no box, and says why', (t) async {
      modules.register(_Images());
      final store = _Store();
      FileClipboard.read = () async => [IncomingFile('Pasted image.png', Uint8List.fromList([1, 2, 3]))];
      addTearDown(() => FileClipboard.read = () async => const []);
      final (data, _) = await sealedData(passphrase: _p1, inner: noteInner('caption'));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]), attachments: store);
      await unlock(t, passphrase: _p1);
      await edit(t);
      await t.runAsync(() async {
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.keyV);
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await frames(t, 4);
      expect(c.page.nodes, hasLength(1));
      expect(store.puts, 0);
      expect(find.text('Images and files can’t go in an encrypted box'), findsOneWidget);
    });

    testWidgets('a link in an unlocked box is a link to the canvas (linkAt forwards)', (t) async {
      final link = bodyPlaintext(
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
                    {'insert': 'see '},
                    {
                      'insert': 'example.org',
                      'attributes': {'href': 'https://example.org'},
                    },
                  ],
                },
              },
            ],
          },
        }),
      );
      final (data, _) = await sealedData(passphrase: _p1, inner: link);
      await pump(t, pageOf([encryptedRecord('e', data)]));
      expect(module.linkAt('e', t.getCenter(k('enc-locked'))), isFalse, reason: 'locked: nothing to follow');
      await unlock(t, passphrase: _p1);
      final at = t.getTopLeft(find.textContaining('example.org', findRichText: true));
      final text = t.getSize(find.textContaining('example.org', findRichText: true));
      // The right end of the line is the link.
      expect(module.linkAt('e', at + Offset(text.width - 8, text.height / 2)), isTrue);
    });
  });

  group('merge', () {
    testWidgets('Keep this version is not offered without the unlock (fail closed)', (t) async {
      final (base, dataKey) = await sealedData(passphrase: _p1, inner: noteInner('base'));
      final mine = encryptedRecord('e', base.withBody(sealBodyFor(dataKey, base, 'mine')));
      final theirs = encryptedRecord('e', base.withBody(sealBodyFor(dataKey, base, 'theirs')));
      final conflicted = mine.withConflict(BoxConflict.other(node: theirs.toRaw(), at: 5, device: 'Laptop'));
      final c = await pump(t, pageOf([conflicted]));
      await t.tap(k('conflict-keep-mine'), warnIfMissed: false);
      await t.pumpAndSettle();
      expect(c.hasConflicts, isTrue);
      await t.tap(k('conflict-keep-theirs'), warnIfMissed: false);
      await t.pumpAndSettle();
      expect(c.hasConflicts, isTrue);
    });

    // A conflicted encrypted box sealed with _p1.
    Future<(BoxRecord, BoxRecord, EncryptedBoxData)> conflict() async {
      final (base, dataKey) = await sealedData(passphrase: _p1, inner: noteInner('base'));
      final mine = encryptedRecord('e', base.withBody(sealBodyFor(dataKey, base, 'mine')));
      final theirs = encryptedRecord('e', base.withBody(sealBodyFor(dataKey, base, 'theirs')));
      return (
        mine.withConflict(BoxConflict.other(node: theirs.toRaw(), at: 5, device: 'Laptop')),
        theirs,
        base,
      );
    }

    final passphraseDialog = find.byKey(const ValueKey('enc-passphrase-dialog'));

    for (final button in ['conflict-keep-mine', 'conflict-keep-theirs']) {
      testWidgets('$button asks for the passphrase; cancel changes nothing; the answer settles it', (t) async {
        final (conflicted, _, _) = await conflict();
        final c = await pump(t, pageOf([conflicted]), keepGate: true);
        await t.tap(k(button));
        await t.pumpAndSettle();
        expect(passphraseDialog, findsOneWidget);
        expect(c.hasConflicts, isTrue);
        await t.tap(k('enc-cancel'));
        await t.pumpAndSettle();
        expect(c.hasConflicts, isTrue);
        expect(find.byKey(const ValueKey('issues-dialog')), findsOneWidget);
        expect(module.session.isEmpty, isTrue);
        saved.clear();
        await t.tap(k(button));
        await t.pumpAndSettle();
        await answer(t, _p1);
        expect(c.hasConflicts, isFalse);
        expect(module.session.length, 1);
      });
    }

    testWidgets('a held key proceeds without asking', (t) async {
      final (conflicted, _, base) = await conflict();
      final c = await pump(t, pageOf([conflicted]), keepGate: true);
      module.session.put(base.scope, base.kdf, await fakeKek(_p1, base.kdf));
      await t.tap(k('conflict-keep-mine'));
      await t.pumpAndSettle();
      expect(passphraseDialog, findsNothing);
      expect(access.authentications, 0);
      expect(c.hasConflicts, isFalse);
    });

    testWidgets('a wrong passphrase asks again and keeps nothing', (t) async {
      final (conflicted, _, _) = await conflict();
      final c = await pump(t, pageOf([conflicted]), keepGate: true);
      await t.tap(k('conflict-keep-theirs'));
      await t.pumpAndSettle();
      await answer(t, 'not the passphrase');
      expect(passphraseDialog, findsOneWidget);
      expect(find.text('Wrong passphrase'), findsOneWidget);
      expect(module.session.isEmpty, isTrue);
      expect(c.hasConflicts, isTrue);
      await answer(t, _p1);
      expect(c.hasConflicts, isFalse);
      expect(module.session.length, 1);
    });

    testWidgets('a lock all during the question settles nothing and keeps no key', (t) async {
      final (conflicted, _, _) = await conflict();
      final c = await pump(t, pageOf([conflicted]), keepGate: true);
      await t.tap(k('conflict-keep-mine'));
      await t.pumpAndSettle();
      access.lockAllNow();
      await t.pumpAndSettle();
      await answer(t, _p1);
      expect(c.hasConflicts, isTrue);
      expect(module.session.isEmpty, isTrue);
    });

    testWidgets('a remembered key is used after biometrics; refused biometrics fall back to the passphrase', (
      t,
    ) async {
      final (conflicted, _, base) = await conflict();
      access.remember = true;
      access.stored[rememberKeyName(base.scope, base.kdf)] = List<int>.of((await fakeKek(_p1, base.kdf)).bytes);
      final c = await pump(t, pageOf([conflicted]), keepGate: true);
      access.authResult = false;
      await t.tap(k('conflict-keep-mine'));
      await t.pumpAndSettle();
      expect(access.authentications, 1);
      expect(passphraseDialog, findsOneWidget);
      await t.tap(k('enc-cancel'));
      await t.pumpAndSettle();
      expect(c.hasConflicts, isTrue);
      access.authResult = true;
      await t.tap(k('conflict-keep-mine'));
      await t.pumpAndSettle();
      expect(passphraseDialog, findsNothing);
      expect(c.hasConflicts, isFalse);
      expect(module.session.length, 1);
    });

    // Theirs rewrapped into another scope with its own passphrase (a move
    // rewraps only the data key, 0029): the same body, a different wrap.
    Future<(BoxRecord, Object, EncryptedBoxData)> rewrappedTheirs() async {
      final (base, dataKey) = await sealedData(passphrase: _p1, inner: noteInner('base'));
      final kdf2 = KdfParams.create(salt: newSalt(), memory: 64, iterations: 1);
      final kek2 = await fakeKek('second passphrase', kdf2);
      final wrap2 = wrapDataKey(kek2, dataKey.bytes, scope: 'binder:other', kid: base.kid, kdf: kdf2);
      final theirsData = base
          .withBody(sealBodyFor(dataKey, base, 'theirs'))
          .withWrap(scope: 'binder:other', kdf: kdf2, wrap: wrap2);
      final mine = encryptedRecord('e', base.withBody(sealBodyFor(dataKey, base, 'mine')));
      return (
        mine.withConflict(BoxConflict.other(node: encryptedRecord('e', theirsData).toRaw(), at: 5, device: 'L')),
        dataKey,
        base,
      );
    }

    testWidgets('keeping a rewrapped other version asks for its scope; mine\'s key or passphrase is not enough', (
      t,
    ) async {
      final (conflicted, _, base) = await rewrappedTheirs();
      final c = await pump(t, pageOf([conflicted]), keepGate: true);
      // Mine's scope is already unlocked in this run.
      module.session.put(base.scope, base.kdf, await fakeKek(_p1, base.kdf));
      await t.tap(k('conflict-keep-theirs'));
      await t.pumpAndSettle();
      expect(passphraseDialog, findsOneWidget);
      await answer(t, _p1);
      expect(find.text('Wrong passphrase'), findsOneWidget);
      expect(c.hasConflicts, isTrue);
      await answer(t, 'second passphrase');
      expect(c.hasConflicts, isFalse);
      expect(module.session.length, 2);
    });

    testWidgets('keeping this version of a rewrapped conflict asks for mine\'s scope only', (t) async {
      final (conflicted, _, _) = await rewrappedTheirs();
      final c = await pump(t, pageOf([conflicted]), keepGate: true);
      await t.tap(k('conflict-keep-mine'));
      await t.pumpAndSettle();
      await answer(t, 'second passphrase');
      expect(find.text('Wrong passphrase'), findsOneWidget);
      await answer(t, _p1);
      expect(c.hasConflicts, isFalse);
    });

    testWidgets('a forged wrap on the other version never opens; the held key stays; Keep this version works', (
      t,
    ) async {
      final (base, dataKey) = await sealedData(passphrase: _p1, inner: noteInner('base'));
      // A wrap that opens under the same passphrase but for another kid.
      final (other, _) = await sealedData(passphrase: _p1, kdf: base.kdf, inner: noteInner('x'));
      final forged = base.withBody(sealBodyFor(dataKey, base, 'theirs')).withWrap(
        scope: base.scope,
        kdf: base.kdf,
        wrap: other.wrap,
      );
      final mine = encryptedRecord('e', base.withBody(sealBodyFor(dataKey, base, 'mine')));
      final conflicted = mine.withConflict(
        BoxConflict.other(node: encryptedRecord('e', forged).toRaw(), at: 5, device: 'L'),
      );
      final c = await pump(t, pageOf([conflicted]), keepGate: true);
      module.session.put(base.scope, base.kdf, await fakeKek(_p1, base.kdf));
      await t.tap(k('conflict-keep-theirs'));
      await t.pumpAndSettle();
      expect(passphraseDialog, findsOneWidget);
      await answer(t, _p1);
      expect(find.text('Wrong passphrase'), findsOneWidget);
      await t.tap(k('enc-cancel'));
      await t.pumpAndSettle();
      expect(c.hasConflicts, isTrue);
      expect(module.session.length, 1);
      expect(module.session.kek(base.scope, base.kdf), isNotNull);
      await t.tap(k('conflict-keep-mine'));
      await t.pumpAndSettle();
      expect(c.hasConflicts, isFalse);
    });

    testWidgets('a kept side that isn\'t encrypted box data, or a build that can\'t open: disabled with a reason', (
      t,
    ) async {
      final (conflicted, _, _) = await conflict();
      access.openAvailable = false;
      await pump(t, pageOf([conflicted]), keepGate: true);
      expect(t.widget<ButtonStyleButton>(k('conflict-keep-mine')).onPressed, isNull);
      expect(find.text('This device can’t open encrypted boxes.'), findsOneWidget);
      expect(module.keepBlocker(null), isNotNull);
      access.openAvailable = true;
      expect(module.keepBlocker(null), 'That version can’t be unlocked here.');
      expect(await module.unlockToKeep(conflicted, null, keepTheirs: true), ConflictUnlockResult.refused);
    });

    testWidgets('a kept side of a newer data version, or of another type, is not read: no unlock', (t) async {
      final (conflicted, theirs, _) = await conflict();
      BoxRecord at(String type, int v) => BoxRecord.create(
        id: 'e',
        typeId: type,
        dataVersion: v,
        bounds: const Bounds(0, 0, 10, 10),
        data: conflicted.data!,
        snapshotText: '',
        rev: 'r',
      );
      final newer = at(conflicted.typeId, 2);
      expect(module.keepBlocker(at(conflicted.typeId, 1)), isNull, reason: 'the same data at a readable version can be tried');
      expect(module.keepBlocker(newer), 'That version can’t be unlocked here.');
      expect(await module.unlockToKeep(newer, theirs, keepTheirs: false), ConflictUnlockResult.refused);
      final other = at('noted.other', 1);
      expect(module.keepBlocker(other), 'That version can’t be unlocked here.');
    });

    testWidgets('a lock all during the remember write: false, no key held, conflict unchanged', (t) async {
      final (conflicted, _, _) = await conflict();
      access.remember = true;
      access.writeGate = Completer<void>();
      final c = await pump(t, pageOf([conflicted]), keepGate: true);
      await t.tap(k('conflict-keep-mine'));
      await t.pumpAndSettle();
      await t.enterText(k('enc-passphrase'), _p1);
      await t.tap(k('enc-remember'));
      await t.tap(k('enc-ok'));
      await t.pump(const Duration(milliseconds: 100));
      await t.pump(const Duration(milliseconds: 100));
      expect(access.stored, isNotEmpty);
      access.lockAllNow();
      access.writeGate!.complete();
      await t.pumpAndSettle();
      expect(c.hasConflicts, isTrue);
      expect(module.session.isEmpty, isTrue);
    });

    testWidgets('a key that opens only this wrap is neither remembered nor put over a held one', (t) async {
      final (base, dataKey) = await sealedData(passphrase: _p1, inner: noteInner('base'));
      final kek2 = await fakeKek('other passphrase', base.kdf);
      final wrap2 = wrapDataKey(kek2, dataKey.bytes, scope: base.scope, kid: base.kid, kdf: base.kdf);
      final mine = encryptedRecord('e', base.withBody(sealBodyFor(dataKey, base, 'mine')));
      final theirs = encryptedRecord(
        'e',
        base.withBody(sealBodyFor(dataKey, base, 'theirs')).withWrap(scope: base.scope, kdf: base.kdf, wrap: wrap2),
      );
      final conflicted = mine.withConflict(BoxConflict.other(node: theirs.toRaw(), at: 5, device: 'L'));
      access.remember = true;
      final c = await pump(t, pageOf([conflicted]), keepGate: true);
      final held = await fakeKek(_p1, base.kdf);
      module.session.put(base.scope, base.kdf, held);
      await t.tap(k('conflict-keep-theirs'));
      await t.pumpAndSettle();
      await t.enterText(k('enc-passphrase'), 'other passphrase');
      await t.tap(k('enc-remember'));
      await t.tap(k('enc-ok'));
      await t.pumpAndSettle();
      expect(c.hasConflicts, isFalse);
      expect(access.stored, isEmpty);
      expect(module.session.length, 1);
      expect(identical(module.session.kek(base.scope, base.kdf), held), isTrue);
    });

    testWidgets('only the kept side is gated: keeping a plain side asks nothing', (t) async {
      final (base, dataKey) = await sealedData(passphrase: _p1, inner: noteInner('base'));
      final mine = encryptedRecord('e', base.withBody(sealBodyFor(dataKey, base, 'mine')));
      final plain = BoxRecord.create(
        id: 'e',
        typeId: 'noted.note',
        dataVersion: 1,
        bounds: const Bounds(100, 100, 360, 120),
        data: RawJson.encode(noteDoc('plain')),
        snapshotText: 'plain',
        rev: 'r-plain',
      );
      final conflicted = mine.withConflict(BoxConflict.other(node: plain.toRaw(), at: 5, device: 'L'));
      final c = await pump(t, pageOf([conflicted]), keepGate: true);
      await t.tap(k('conflict-keep-theirs'));
      await t.pumpAndSettle();
      expect(passphraseDialog, findsNothing);
      expect(c.hasConflicts, isFalse);
    });

    testWidgets('Place both asks for nothing', (t) async {
      final (conflicted, _, _) = await conflict();
      final c = await pump(t, pageOf([conflicted]), keepGate: true);
      await t.tap(k('conflict-place-both'));
      await t.pumpAndSettle();
      expect(passphraseDialog, findsNothing);
      expect(c.page.nodes, hasLength(2));
    });

    testWidgets('Place both gives two boxes that unlock with one passphrase', (t) async {
      final (base, dataKey) = await sealedData(passphrase: _p1, inner: noteInner('base'));
      final mine = encryptedRecord('e', base.withBody(sealBodyFor(dataKey, base, 'mine')));
      final theirs = encryptedRecord('e', base.withBody(sealBodyFor(dataKey, base, 'theirs')));
      final conflicted = mine.withConflict(BoxConflict.other(node: theirs.toRaw(), at: 5, device: 'Laptop'));
      final c = await pump(t, pageOf([conflicted]));
      expect(k('conflict-ask-ai'), findsNothing);
      await t.tap(k('conflict-place-both'));
      await t.pumpAndSettle();
      expect(c.page.nodes, hasLength(2));
      await unlock(t, passphrase: _p1);
      await unlock(t);
      expect(debugSealCounters.derivations, 1);
      expect(find.textContaining('mine', findRichText: true), findsOneWidget);
      expect(find.textContaining('theirs', findRichText: true), findsOneWidget);
    });
  });

  group('reload', () {
    testWidgets('save, reload in a new run, unlock, lock: the bytes and the rev stay, the document is what was typed', (
      t,
    ) async {
      final c = await pump(t, pageOf([]));
      final id = await create(t, c);
      await type(t, await edit(t), marker);
      final file = writePage(c.page);
      // A new run: a new module with an empty session.
      key = GlobalKey<PageCanvasState>();
      module = EncryptedModule(access: access, derive: fakeDerive);
      modules = ModuleRegistry()
        ..register(const NoteModule(), alwaysOn: true, isDefault: true)
        ..register(module);
      saved.clear();
      final again = await pump(t, readPage(file));
      final rev = (again.page.node(id)! as BoxRecord).rev;
      await unlock(t, passphrase: _p1);
      expect(find.textContaining(marker, findRichText: true), findsOneWidget);
      await t.tap(k('enc-lock'));
      await t.pumpAndSettle();
      expect(writePage(again.page), file);
      expect((again.page.node(id)! as BoxRecord).rev, rev);
      expect(saved, isEmpty);
    });
  });
}

/// Stands in for the image box: takes .png files.
final class _Images extends BoxModule<String> {
  @override
  BoxCodec<String> get codec => const _ImageCodec();
  @override
  int fileAffinity(IncomingFile file) => file.extension == 'png' ? 10 : 0;
  @override
  Future<(String, Size)?> createFromFile(IncomingFile file, AttachmentStore store) async =>
      (file.name, const Size(80, 60));
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => Text(box.data);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => Text(box.data);
}

final class _ImageCodec extends BoxCodec<String> {
  const _ImageCodec();
  @override
  String get typeId => 'test.image';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json is String ? json : '';
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

class _Store extends ChangeNotifier implements AttachmentStore {
  int puts = 0;
  @override
  AttachmentStorage get storage => AttachmentStorage.folder;
  @override
  Listenable get changes => this;
  @override
  Directory get cacheDirectory => Directory.systemTemp;
  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) async {
    puts++;
    return StoredAttachment(hash: contentHash(bytes), fileName: attachmentFileName(contentHash(bytes), extension));
  }

  @override
  Future<Uint8List?> read(String fileName) async => null;
  @override
  bool exists(String fileName) => false;
  @override
  void notify(String message) {}
  @override
  Future<void> open(String name, {String? fileName, Uint8List? bytes}) async {}
  @override
  Future<List<IncomingFile>> pick({required bool imagesOnly}) async => const [];
}

/// The equation menu item does not use the menu service.
class _FakeMenu implements SelectionMenuService {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _LinkHost implements NotedLinkHost {
  @override
  Future<NotedLinkResult> open(NotedLink link) async => NotedLinkResult.opened;
  @override
  Future<List<LinkablePage>> pages() async => const [LinkablePage('1111111111111111', ['Pages', 'Other'])];
  @override
  Future<List<LinkableBox>> boxesOn(String pageId) async => const [];
}
