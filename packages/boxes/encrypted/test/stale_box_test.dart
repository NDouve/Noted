// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An encrypted box that changes underneath an action on it (a sync): the
// action never writes the older version over the newer one, and a conflict is
// settled only by keeping a version that was checked as it is.

import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/encrypted_module.dart' show encryptedBoxDebugState;
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support.dart';

const _here = 'first passphrase';
const _work = 'work passphrase';

void main() {
  late FakeEncryptedAccess access;
  late EncryptedModule module;
  late GlobalKey<PageCanvasState> key;
  late List<NotedPage> saved;

  // Run by each save.
  VoidCallback? onSave;

  setUp(() {
    debugSealCounters.reset();
    debugAllowWeakKdf = true;
    key = GlobalKey<PageCanvasState>();
    access = FakeEncryptedAccess(context: () => key.currentContext)..labels['binder:b1'] = 'Work';
    module = EncryptedModule(access: access, derive: fakeDerive);
    saved = [];
    onSave = null;
  });

  Finder k(String id) => find.byKey(ValueKey(id));

  Future<CanvasController> pump(WidgetTester t, NotedPage page) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(module);
    final c = CanvasController(
      page,
      modules,
      onChanged: (page) {
        saved.add(page);
        onSave?.call();
      },
    );
    await t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(
          body: PageCanvas(
            key: key,
            controller: c,
            unlockToKeep: ConflictUnlock(blocker: module.keepBlocker, unlock: module.unlockToKeep),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return c;
  }

  Future<void> frames(WidgetTester t, [int n = 5]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> answer(WidgetTester t, String passphrase) async {
    await t.enterText(k('enc-passphrase'), passphrase);
    await t.tap(k('enc-ok'));
    await t.pumpAndSettle();
  }

  Future<void> unlock(WidgetTester t, String passphrase) async {
    await t.tap(k('enc-unlock').first);
    await t.pumpAndSettle();
    await answer(t, passphrase);
  }

  // The editor of the last unlocked box, with the caret after its first block.
  Future<EditorState> edit(WidgetTester t) async {
    final view = find.byType(NoteEditorView).last;
    final inner = find.descendant(of: view, matching: find.byType(AppFlowyEditor));
    if (inner.evaluate().isEmpty) {
      await t.tap(view);
      await frames(t);
    }
    final editor = t.widget<AppFlowyEditor>(inner).editorState;
    editor.selection = Selection.collapsed(
      Position(path: [0], offset: editor.getNodeAtPath([0])!.delta?.length ?? 0),
    );
    await t.pump();
    return editor;
  }

  BoxRecord live(CanvasController c, [String id = 'e']) => c.page.node(id)! as BoxRecord;

  void sync(CanvasController c, BoxRecord theirs) =>
      c.applyExternal(c.page.replaceNode(theirs), save: false);

  // The page as a new run reads it from the last save.
  NotedPage reread() => readPage(writePage(saved.last));

  // The note text of [box], opened as a new run would: with the passphrase.
  Future<String> textOf(BoxRecord box, String passphrase) async {
    final d = const EncryptedCodec().decode(box.data!.decode(), 1);
    final kek = await fakeKek(passphrase, d.kdf);
    return jsonEncode(openBody(unwrapDataKey(kek, d), d.body!, d.kid));
  }

  BoxRecord recorded(BoxRecord box, [int i = 0]) =>
      readNode(box.conflicts[i].node!, fallbackId: box.id) as BoxRecord;

  // [field] with its last byte flipped: the lengths stay, the tag fails.
  SealedField damaged(SealedField field) {
    final bytes = unb64(field.cipherText);
    bytes[bytes.length - 1] ^= 1;
    return SealedField.read({...field.json, 'c': b64(bytes)});
  }

  group('a rewrap over a synced version (area-2 R-1)', () {
    late CanvasController c;
    late EncryptedBoxData moved;
    late SecretKeyData dataKey;

    // Both scopes unlocked; 'e' belongs to Work and offers the rewrap.
    Future<void Function()> ready(WidgetTester t) async {
      final (here, _) = await sealedData(passphrase: _here, inner: noteInner('here'));
      (moved, dataKey) = await sealedData(passphrase: _work, scope: 'binder:b1', inner: noteInner('mine'));
      c = await pump(t, pageOf([encryptedRecord('h', here), encryptedRecord('e', moved, y: 400)]));
      await unlock(t, _here);
      await unlock(t, _work);
      saved.clear();
      return t.widget<TextButton>(k('enc-rewrap')).onPressed!;
    }

    testWidgets('a newer body under the same key id: kept, under the new passphrase, after a restart too', (t) async {
      final rewrap = await ready(t);
      final theirs = encryptedRecord('e', moved.withBody(sealBodyFor(dataKey, moved, 'theirs')), y: 400, rev: 'r-2');
      sync(c, theirs);
      rewrap();
      final again = reread().node('e')! as BoxRecord;
      expect(storedData(c.page, 'e').scope, appScope);
      expect(await textOf(again, _here), contains('theirs'));
      expect(again.conflicts, isEmpty);
      await frames(t);
      expect(find.textContaining('theirs', findRichText: true), findsOneWidget);
      expect(await textOf(live(c), _here), contains('theirs'));
    });

    testWidgets('a version rewrapped elsewhere with a newer body: recorded as it is', (t) async {
      final rewrap = await ready(t);
      final kdf = KdfParams.create(salt: newSalt(), memory: 64, iterations: 1);
      final wrap = wrapDataKey(
        await fakeKek('third passphrase', kdf),
        dataKey.bytes,
        scope: 'binder:b2',
        kid: moved.kid,
        kdf: kdf,
      );
      final theirs = encryptedRecord(
        'e',
        moved.withBody(sealBodyFor(dataKey, moved, 'theirs')).withWrap(scope: 'binder:b2', kdf: kdf, wrap: wrap),
        y: 400,
        rev: 'r-2',
      );
      sync(c, theirs);
      rewrap();
      final again = reread().node('e')! as BoxRecord;
      expect(await textOf(again, _here), contains('mine'));
      expect(recorded(again).data!.text, theirs.data!.text);
      expect(await textOf(recorded(again), 'third passphrase'), contains('theirs'));
    });

    testWidgets('another box under the id (its own key id): recorded as it is', (t) async {
      final rewrap = await ready(t);
      final (other, _) = await sealedData(passphrase: 'other passphrase', inner: noteInner('other'));
      sync(c, encryptedRecord('e', other, y: 400, rev: 'r-2'));
      rewrap();
      final again = reread().node('e')! as BoxRecord;
      expect(await textOf(again, _here), contains('mine'));
      expect(await textOf(recorded(again), 'other passphrase'), contains('other'));
    });

    testWidgets('then typing before the frame: both bodies are kept', (t) async {
      final rewrap = await ready(t);
      final editor = await edit(t);
      sync(c, encryptedRecord('e', moved.withBody(sealBodyFor(dataKey, moved, 'theirs')), y: 400, rev: 'r-2'));
      rewrap();
      await editor.insertTextAtCurrentSelection('TYPED');
      final again = reread().node('e')! as BoxRecord;
      expect(await textOf(again, _here), contains('mineTYPED'));
      expect(await textOf(recorded(again), _here), contains('theirs'));
    });

    // The editor still shows the older document, so a Cut is refused (R1 of
    // the Cut rules), as it is without the rewrap.
    testWidgets('then a Cut before the frame is refused: the document on screen is the older one', (t) async {
      final rewrap = await ready(t);
      final editor = await edit(t);
      editor.selection = Selection(start: Position(path: [0]), end: Position(path: [0], offset: 4));
      await t.pump();
      sync(c, encryptedRecord('e', moved.withBody(sealBodyFor(dataKey, moved, 'theirs')), y: 400, rev: 'r-2'));
      rewrap();
      final cut = t
          .widget<AppFlowyEditor>(
            find.descendant(of: find.byType(NoteEditorView).last, matching: find.byType(AppFlowyEditor)),
          )
          .commandShortcutEvents
          .firstWhere((e) => e.key == cutCommand.key);
      cut.handler(editor);
      await t.idle();
      expect(access.copies, isEmpty, reason: 'refused before it copies');
      expect(live(c).conflicts, isEmpty);
    });

    // 'e' with a page step on its content behind it, unlocked.
    Future<void Function()> stepped(WidgetTester t) async {
      await ready(t);
      c.replaceBoxData({'e': moved.withBody(sealBodyFor(dataKey, moved, 'second'))});
      await t.pumpAndSettle();
      expect(c.canUndo, isTrue);
      return t.widget<TextButton>(k('enc-rewrap')).onPressed!;
    }

    EncryptedBoxData wrappedBy(EncryptedBoxData data, SecretKeyData kek, KdfParams kdf) => data.withWrap(
      scope: 'binder:b2',
      kdf: kdf,
      wrap: wrapDataKey(kek, dataKey.bytes, scope: 'binder:b2', kid: data.kid, kdf: kdf),
    );

    testWidgets('merged in the same frame, it ends Undo and Redo of the content as a direct one does, and says so', (t) async {
      final rewrap = await stepped(t);
      sync(c, encryptedRecord('e', moved.withBody(sealBodyFor(dataKey, moved, 'theirs')), y: 400, rev: 'r-2'));
      rewrap();
      expect((c.canUndo, c.canRedo), (false, false));
      await frames(t);
      expect(find.text(encryptedHistoryEndedNotice), findsOneWidget);
      expect(await textOf(reread().node('e')! as BoxRecord, _here), contains('theirs'));
    });

    // The sync alone decides about the deletion: what came was never seen here.
    for (final rewrapped in [false, true]) {
      testWidgets('the box\'s own deletion, undone, then a synced version${rewrapped ? ' and a passphrase change' : ''}: still on Redo, which refuses', (t) async {
        await ready(t);
        c.delete('e');
        await frames(t);
        c.undo();
        await t.pumpAndSettle();
        final rewrap = t.widget<TextButton>(k('enc-rewrap')).onPressed!;
        sync(c, encryptedRecord('e', moved.withBody(sealBodyFor(dataKey, moved, 'theirs')), y: 400, rev: 'r-2'));
        if (rewrapped) rewrap();
        await frames(t);
        expect(c.canRedo, isTrue);
        expect(find.text(encryptedHistoryEndedNotice), findsNothing, reason: 'nothing was lost');
        c.redo();
        expect(await textOf(live(c), rewrapped ? _here : _work), contains('theirs'));
        await t.pumpAndSettle();
      });
    }

    testWidgets('over a version rewrapped elsewhere: no step goes back over it, and the choice between the two is undone', (t) async {
      final rewrap = await stepped(t);
      final kdf = KdfParams.create(salt: newSalt(), memory: 64, iterations: 1);
      final theirs = wrappedBy(moved.withBody(sealBodyFor(dataKey, moved, 'theirs')), await fakeKek('third passphrase', kdf), kdf);
      sync(c, encryptedRecord('e', theirs, y: 400, rev: 'r-2'));
      rewrap();
      await frames(t);
      expect((c.canUndo, c.canRedo), (false, false));
      expect(live(c).conflicts, hasLength(1));
      c.resolveKeepTheirs('e');
      expect(await textOf(live(c), 'third passphrase'), contains('theirs'));
      c.undo();
      expect(await textOf(live(c), _here), contains('second'));
      expect(c.canUndo, isFalse);
      await t.pumpAndSettle();
    });

    testWidgets('typed in the same frame: the typed text is saved under the new passphrase, with no step back', (t) async {
      final rewrap = await stepped(t);
      final editor = await edit(t);
      await editor.insertTextAtCurrentSelection('TYPED');
      rewrap();
      expect((c.canUndo, c.canRedo), (false, false));
      expect(await textOf(reread().node('e')! as BoxRecord, _here), contains('secondTYPED'));
      await frames(t);
    });

    // Text typed in the box, with a step to undo, to redo, or both.
    Future<EditorState> typed(WidgetTester t, {bool undone = false}) async {
      final editor = await edit(t);
      await editor.insertTextAtCurrentSelection('ONE');
      await t.pump(const Duration(seconds: 2));
      if (undone) editor.undoManager.undo();
      await frames(t);
      return editor;
    }

    // The notice is on screen [times] (0 or 1) with none waiting behind it.
    Future<void> said(WidgetTester t, int times) async {
      await frames(t);
      final notice = find.text(encryptedHistoryEndedNotice);
      expect(notice, findsNWidgets(times));
      if (times == 0) return;
      final bar = t.widget<SnackBar>(find.ancestor(of: notice, matching: find.byType(SnackBar)));
      expect((bar.duration, bar.showCloseIcon), (const Duration(seconds: 20), true));
      ScaffoldMessenger.of(key.currentContext!).removeCurrentSnackBar();
      await t.pumpAndSettle();
      expect(notice, findsNothing, reason: 'said once');
    }

    Future<BoxRecord> rewrappedElsewhere(CanvasController c, {String? body}) async {
      final kdf = KdfParams.create(salt: newSalt(), memory: 64, iterations: 1);
      var data = storedData(c.page, 'e');
      if (body != null) data = data.withBody(sealBodyFor(dataKey, data, body));
      return encryptedRecord('e', wrappedBy(data, await fakeKek('third passphrase', kdf), kdf), y: 400, rev: 'r-2');
    }

    for (final undone in [false, true]) {
      testWidgets('only the editor had ${undone ? 'a Redo' : 'an Undo'}: the change says so', (t) async {
        await ready(t);
        await typed(t, undone: undone);
        expect((c.canUndo, c.canRedo), (false, false), reason: 'nothing in the page history');
        await t.tap(k('enc-rewrap'));
        await said(t, 1);
      });
    }

    testWidgets('the page and the editor both had steps: said once', (t) async {
      await stepped(t);
      await typed(t);
      await t.tap(k('enc-rewrap'));
      await said(t, 1);
    });

    testWidgets('neither had a step: nothing is said', (t) async {
      await ready(t);
      await edit(t);
      await t.tap(k('enc-rewrap'));
      await said(t, 0);
    });

    for (final body in [null, 'theirs']) {
      testWidgets('a synced passphrase${body == null ? '' : ' with a new body'} ends the editor\'s steps: said once', (t) async {
        await ready(t);
        await typed(t);
        sync(c, await rewrappedElsewhere(c, body: body));
        await said(t, 1);
      });
    }

    testWidgets('a synced passphrase, then typing before the frame: said once', (t) async {
      await ready(t);
      final editor = await typed(t);
      sync(c, await rewrappedElsewhere(c));
      await editor.insertTextAtCurrentSelection('TWO');
      await said(t, 1);
    });

    testWidgets('a synced passphrase with no step to lose: nothing is said', (t) async {
      await ready(t);
      await edit(t);
      sync(c, await rewrappedElsewhere(c));
      await said(t, 0);
    });

    testWidgets('a synced body under the same passphrase: nothing is said', (t) async {
      await ready(t);
      await typed(t);
      sync(c, encryptedRecord('e', moved.withBody(sealBodyFor(dataKey, moved, 'theirs')), y: 400, rev: 'r-2'));
      await said(t, 0);
    });

    testWidgets('the editor\'s own Undo and Redo end with it; the text, the caret and the next steps don\'t', (t) async {
      for (final elsewhere in [false, true]) {
        final rewrap = await ready(t);
        final editor = await edit(t);
        for (final text in ['ONE', 'TWO']) {
          await editor.insertTextAtCurrentSelection(text);
          await t.pump(const Duration(seconds: 2));
        }
        editor.undoManager.undo();
        await frames(t);
        expect((editor.undoManager.undoStack.isNonEmpty, editor.undoManager.redoStack.isNonEmpty), (true, true));
        final caret = editor.selection;
        if (elsewhere) {
          final kdf = KdfParams.create(salt: newSalt(), memory: 64, iterations: 1);
          sync(c, encryptedRecord('e', wrappedBy(storedData(c.page, 'e'), await fakeKek('third passphrase', kdf), kdf), y: 400, rev: 'r-2'));
        } else {
          rewrap();
        }
        await frames(t);
        expect((editor.undoManager.undoStack.isNonEmpty, editor.undoManager.redoStack.isNonEmpty), (false, false));
        expect(identical(await edit(t), editor), isTrue, reason: 'the same editor');
        expect(editor.selection, caret);
        final pass = elsewhere ? 'third passphrase' : _here;
        final kept = editor.getNodeAtPath([0])!.delta!.toPlainText();
        expect(kept, 'mineONE');
        await editor.insertTextAtCurrentSelection('NEXT');
        await frames(t);
        expect(await textOf(live(c), pass), contains('mineONENEXT'));
        editor.undoManager.undo();
        await frames(t);
        expect(await textOf(live(c), pass), isNot(contains('NEXT')));
        expect(await textOf(live(c), pass), contains(kept));
        await t.pumpWidget(const SizedBox());
        module.session.clear();
      }
    });

    testWidgets('Place both before it: its step goes, and the copy stays under its own passphrase with no Undo', (t) async {
      final (here, _) = await sealedData(passphrase: _here, inner: noteInner('here'));
      (moved, dataKey) = await sealedData(passphrase: _work, scope: 'binder:b1', inner: noteInner('mine'));
      final theirs = encryptedRecord('e', moved.withBody(sealBodyFor(dataKey, moved, 'theirs')), y: 400, rev: 'r-theirs');
      c = await pump(
        t,
        pageOf([
          encryptedRecord('h', here),
          encryptedRecord('e', moved, y: 400).withConflict(BoxConflict.other(node: theirs.toRaw(), at: 5, device: 'Laptop')),
        ]),
      );
      c.resolveKeepBoth('e');
      await t.pumpAndSettle();
      await unlock(t, _here);
      await unlock(t, _work);
      expect(c.canUndo, isTrue);
      await t.tap(k('enc-rewrap').first);
      await frames(t);
      expect(find.text(encryptedHistoryEndedNotice), findsOneWidget);
      expect((c.canUndo, c.canRedo), (false, false));
      final copies = [for (final n in c.page.nodes) if (n.id != 'h') n as BoxRecord];
      expect(copies, hasLength(2));
      final scopes = {for (final b in copies) storedData(c.page, b.id).scope: b};
      expect(scopes.keys, unorderedEquals([appScope, 'binder:b1']));
      expect(await textOf(scopes['binder:b1']!, _work), anyOf(contains('mine'), contains('theirs')));
      await t.pumpAndSettle();
    });
  });

  group('typing over a synced version (discovery-3 R-10)', () {
    testWidgets('two keystrokes before the frame, then a lock: both versions open after a restart', (t) async {
      final (data, dataKey) = await sealedData(passphrase: _here, inner: noteInner('mine'));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, _here);
      final editor = await edit(t);
      final theirs = encryptedRecord('e', data.withBody(sealBodyFor(dataKey, data, 'theirs')), rev: 'r-2');
      saved.clear();
      sync(c, theirs);
      // With a sign that the sealed text can't have: 'ONE' turns up in it by chance.
      await editor.insertTextAtCurrentSelection('ONE!');
      await editor.insertTextAtCurrentSelection('TWO!');
      access.lockAllNow();
      await frames(t);
      final again = reread().node('e')! as BoxRecord;
      expect(await textOf(again, _here), contains('mineONE!TWO!'));
      expect(again.conflicts, hasLength(1));
      expect(recorded(again).data!.text, theirs.data!.text);
      for (final page in saved) {
        expect(writePage(page), isNot(anyOf(contains('mine'), contains('ONE!'), contains('TWO!'), contains('theirs'))));
      }
      expect(k('enc-locked'), findsOneWidget);
    });

    testWidgets('over a version rewrapped elsewhere: the typed body under the new passphrase', (t) async {
      final (data, dataKey) = await sealedData(passphrase: _here, inner: noteInner('mine'));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, _here);
      final editor = await edit(t);
      final kdf = KdfParams.create(salt: newSalt(), memory: 64, iterations: 1);
      final kek = await fakeKek(_work, kdf);
      final wrap = wrapDataKey(kek, dataKey.bytes, scope: 'binder:b1', kid: data.kid, kdf: kdf);
      saved.clear();
      sync(c, encryptedRecord('e', data.withWrap(scope: 'binder:b1', kdf: kdf, wrap: wrap), rev: 'r-2'));
      await editor.insertTextAtCurrentSelection('TYPED');
      final again = reread().node('e')! as BoxRecord;
      expect(await textOf(again, _work), contains('mineTYPED'));
      expect(again.conflicts, isEmpty);
    });

    // A record this build can't read can't be merged: the synced version stays
    // in the box and the typed one goes beside it.
    testWidgets('typed beside a synced version: both kept, and a Cut before the frame is refused', (t) async {
      final (data, dataKey) = await sealedData(passphrase: _here, inner: noteInner('mine'));
      BoxRecord unreadable(BoxRecord box) {
        final json = (box.toRaw().decode()! as Map).cast<String, Object?>();
        (json['noted']! as Map)['conflicts'] = [
          {'newer': 'entry'},
        ];
        return readNode(RawJson.encode(json), fallbackId: 'e') as BoxRecord;
      }

      final c = await pump(t, pageOf([unreadable(encryptedRecord('e', data))]));
      if (k('issues-silence').evaluate().isNotEmpty) {
        await t.tap(k('issues-silence'));
        await t.pumpAndSettle();
      }
      await unlock(t, _here);
      final editor = await edit(t);
      final theirs = unreadable(
        encryptedRecord('e', data.withBody(sealBodyFor(dataKey, data, 'theirs')), rev: 'r-2'),
      );
      sync(c, theirs);
      await editor.insertTextAtCurrentSelection('TYPED');
      editor.selection = Selection(start: Position(path: [0]), end: Position(path: [0], offset: 4));
      t
          .widget<AppFlowyEditor>(find.byType(AppFlowyEditor))
          .commandShortcutEvents
          .firstWhere((e) => e.key == cutCommand.key)
          .handler(editor);
      await t.idle();
      expect(access.copies, isEmpty, reason: 'refused before it copies');
      expect(live(c).data!.text, theirs.data!.text);
      final copy = c.page.nodes.firstWhere((n) => n.id != 'e') as BoxRecord;
      expect(await textOf(copy, _here), contains('mineTYPED'));
      await frames(t);
      expect(live(c).data!.text, theirs.data!.text);
    });

    testWidgets('typed while the page is read-only for a moment: on screen means saved', (t) async {
      final (data, _) = await sealedData(passphrase: _here, inner: noteInner('mine'));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, _here);
      final editor = await edit(t);
      c.readOnly = true;
      await editor.insertTextAtCurrentSelection('TYPED');
      c.readOnly = false;
      await frames(t);
      final shown = find.textContaining('TYPED', findRichText: true).evaluate().isNotEmpty;
      expect((await textOf(live(c), _here)).contains('TYPED'), shown);
    });

    // Typed as the page turned read-only, before the frame that shows it.
    Future<(CanvasController, BoxRecord)> refused(WidgetTester t) async {
      final (data, _) = await sealedData(passphrase: _here, inner: noteInner('mine'));
      final record = encryptedRecord('e', data);
      final c = await pump(t, pageOf([record]));
      await unlock(t, _here);
      final editor = await edit(t);
      saved.clear();
      c.readOnly = true;
      await editor.insertTextAtCurrentSelection('TYPED');
      expect(live(c).data!.text, record.data!.text);
      expect(encryptedBoxDebugState('e')!.dataKey, isTrue);
      return (c, record);
    }

    testWidgets('typed as the page turned read-only: saved once, sealed, when it is writable again', (t) async {
      final (c, _) = await refused(t);
      c.readOnly = false;
      await frames(t);
      expect(find.textContaining('mineTYPED', findRichText: true), findsOneWidget);
      final again = reread().node('e')! as BoxRecord;
      expect(await textOf(again, _here), contains('mineTYPED'));
      expect({for (final p in saved) (p.node('e')! as BoxRecord).data!.text}, hasLength(1), reason: 'one commit');
      for (final page in saved) {
        expect(writePage(page), isNot(contains('TYPED')));
      }
    });

    testWidgets('typed as the page turned read-only, rewrapped elsewhere meanwhile: saved under the new passphrase', (
      t,
    ) async {
      final (data, dataKey) = await sealedData(passphrase: _here, inner: noteInner('mine'));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, _here);
      final editor = await edit(t);
      c.readOnly = true;
      await editor.insertTextAtCurrentSelection('TYPED');
      final kdf = KdfParams.create(salt: newSalt(), memory: 64, iterations: 1);
      final kek = await fakeKek(_work, kdf);
      final wrap = wrapDataKey(kek, dataKey.bytes, scope: 'binder:b1', kid: data.kid, kdf: kdf);
      sync(c, encryptedRecord('e', data.withWrap(scope: 'binder:b1', kdf: kdf, wrap: wrap), rev: 'r-2'));
      c.readOnly = false;
      await frames(t);
      expect(await textOf(live(c), _work), contains('mineTYPED'));
      expect(live(c).conflicts, isEmpty);
    });

    // Invariant 3 wins over the edit: a lock drops the plaintext.
    testWidgets('a lock during the read-only spell: nothing is committed after it', (t) async {
      final (c, record) = await refused(t);
      access.lockAllNow();
      c.readOnly = false;
      await frames(t);
      expect(saved, isEmpty);
      expect(live(c).data!.text, record.data!.text);
      expect(encryptedBoxDebugState('e'), (plain: false, lastJson: false, dataKey: false));
    });

    // A drawn read-only page closes the editor (the host builds the view), so
    // what the page refused is neither on screen nor kept anywhere.
    testWidgets('a read-only page that is drawn locks the box: nothing is committed later', (t) async {
      final (c, record) = await refused(t);
      await frames(t);
      expect(k('enc-locked'), findsOneWidget);
      expect(encryptedBoxDebugState('e'), (plain: false, lastJson: false, dataKey: false));
      c.readOnly = false;
      await frames(t);
      expect(saved, isEmpty);
      expect(live(c).data!.text, record.data!.text);
    });

    testWidgets('a lock in the frame that turns the page writable: nothing is committed after it', (t) async {
      final (c, record) = await refused(t);
      c.readOnly = false;
      access.lockAllNow();
      await frames(t);
      expect(saved, isEmpty);
      expect(live(c).data!.text, record.data!.text);
    });

    testWidgets('a lock that the commit itself causes leaves no plaintext behind', (t) async {
      final (data, _) = await sealedData(passphrase: _here, inner: noteInner('mine'));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, _here);
      final editor = await edit(t);
      onSave = access.lockAllNow;
      await editor.insertTextAtCurrentSelection('TYPED');
      onSave = null;
      expect(encryptedBoxDebugState('e'), (plain: false, lastJson: false, dataKey: false));
      await frames(t);
      expect(await textOf(live(c), _here), contains('mineTYPED'));
    });

    testWidgets('a read-only spell with nothing typed commits nothing', (t) async {
      final (data, _) = await sealedData(passphrase: _here, inner: noteInner('mine'));
      final c = await pump(t, pageOf([encryptedRecord('e', data)]));
      await unlock(t, _here);
      final editor = await edit(t);
      await editor.insertTextAtCurrentSelection('TYPED');
      await frames(t);
      final raw = live(c).data!.text;
      saved.clear();
      // Not drawn, then drawn.
      c.readOnly = true;
      c.readOnly = false;
      await frames(t);
      expect(live(c).data!.text, raw);
      c.readOnly = true;
      await frames(t);
      c.readOnly = false;
      await frames(t);
      expect(live(c).data!.text, raw);
      expect([for (final p in saved) (p.node('e')! as BoxRecord).data!.text], everyElement(raw));
    });

    testWidgets('a rewrap the page refused leaves the box under its passphrase', (t) async {
      final (here, _) = await sealedData(passphrase: _here, inner: noteInner('here'));
      final (moved, key) = await sealedData(passphrase: _work, scope: 'binder:b1', inner: noteInner('mine'));
      final c = await pump(t, pageOf([encryptedRecord('h', here), encryptedRecord('e', moved, y: 400)]));
      await unlock(t, _here);
      await unlock(t, _work);
      c.replaceBoxData({'e': moved.withBody(sealBodyFor(key, moved, 'mine'))});
      await t.pumpAndSettle();
      final editor = await edit(t);
      await editor.insertTextAtCurrentSelection('!');
      final rewrap = t.widget<TextButton>(k('enc-rewrap')).onPressed!;
      c.readOnly = true;
      rewrap();
      c.readOnly = false;
      expect((c.canUndo, editor.undoManager.undoStack.isNonEmpty), (true, true), reason: 'every step stays');
      await editor.insertTextAtCurrentSelection('TYPED');
      expect(storedData(c.page, 'e').scope, 'binder:b1');
      expect(await textOf(live(c), _work), contains('mine!TYPED'));
    });
  });

  group('settling a conflict', () {
    late EncryptedBoxData base;
    late SecretKeyData dataKey;

    // 'e' holds a version of 'mine' and records one of 'theirs'; either body
    // can be damaged.
    Future<BoxRecord> conflict({bool badMine = false, bool badTheirs = false}) async {
      (base, dataKey) = await sealedData(passphrase: _here, inner: noteInner('base'));
      final m = sealBodyFor(dataKey, base, 'mine');
      final o = sealBodyFor(dataKey, base, 'theirs');
      final other = encryptedRecord('e', base.withBody(badTheirs ? damaged(o) : o), rev: 'r-theirs');
      return encryptedRecord('e', base.withBody(badMine ? damaged(m) : m), rev: 'r-mine').withConflict(
        BoxConflict.other(node: other.toRaw(), at: 5, device: 'Laptop'),
      );
    }

    for (final held in [false, true]) {
      final how = held ? 'a held key' : 'the right passphrase';

      testWidgets('Keep the other version, its body damaged, with $how: both versions stay (area R-3)', (t) async {
        final c = await pump(t, pageOf([await conflict(badTheirs: true)]));
        if (held) module.session.put(base.scope, base.kdf, await fakeKek(_here, base.kdf));
        await t.tap(k('conflict-keep-theirs'));
        await t.pumpAndSettle();
        if (!held) await answer(t, _here);
        expect(live(c).conflicts, hasLength(1), reason: 'the readable version survives');
        expect(await textOf(live(c), _here), contains('mine'));
      });

      testWidgets('Keep this version, its body damaged, with $how: both versions stay (area R-3)', (t) async {
        final c = await pump(t, pageOf([await conflict(badMine: true)]));
        if (held) module.session.put(base.scope, base.kdf, await fakeKek(_here, base.kdf));
        await t.tap(k('conflict-keep-mine'));
        await t.pumpAndSettle();
        if (!held) await answer(t, _here);
        expect(live(c).conflicts, hasLength(1), reason: 'the readable version survives');
        expect(await textOf(recorded(live(c)), _here), contains('theirs'));
      });
    }

    for (final button in ['conflict-keep-mine', 'conflict-keep-theirs']) {
      testWidgets('$button: the box replaced under its revision, another wrap, during the question (area R-4)', (
        t,
      ) async {
        final conflicted = await conflict();
        final c = await pump(t, pageOf([conflicted]));
        await t.tap(k(button));
        await t.pumpAndSettle();
        final (other, _) = await sealedData(passphrase: 'unknown passphrase', inner: noteInner('replaced'));
        final replaced = encryptedRecord('e', other, rev: 'r-mine').withConflicts(conflicted.conflicts);
        sync(c, replaced);
        await answer(t, _here);
        expect(live(c).toRaw(), replaced.toRaw(), reason: 'nothing is settled');
      });
    }

    testWidgets('keep-theirs: the recorded version replaced during the question settles nothing (area R-4)', (t) async {
      final conflicted = await conflict();
      final c = await pump(t, pageOf([conflicted]));
      await t.tap(k('conflict-keep-theirs'));
      await t.pumpAndSettle();
      final (other, _) = await sealedData(passphrase: 'unknown passphrase', inner: noteInner('replaced'));
      final replaced = conflicted.withConflicts([
        BoxConflict.other(node: encryptedRecord('e', other, rev: 'r-theirs').toRaw(), at: 5, device: 'Laptop'),
      ]);
      sync(c, replaced);
      await answer(t, _here);
      expect(live(c).toRaw(), replaced.toRaw(), reason: 'nothing is settled');
      expect(t.widget<Text>(k('conflict-keep-note')).data, 'The box changed. Choose again.');
    });

    testWidgets('undo of Keep this version after a synced edit is refused', (t) async {
      final c = await pump(t, pageOf([await conflict()]));
      await t.tap(k('conflict-keep-mine'));
      await t.pumpAndSettle();
      await answer(t, _here);
      final synced = encryptedRecord('e', base.withBody(sealBodyFor(dataKey, base, 'synced')), rev: 'r-3');
      sync(c, synced);
      c.undo();
      expect(live(c).data!.text, synced.data!.text);
    });

    testWidgets('undo of Keep this version after typing: Redo gives the typed version back (0204)', (t) async {
      final c = await pump(t, pageOf([await conflict()]));
      await t.tap(k('conflict-keep-mine'));
      await t.pumpAndSettle();
      await answer(t, _here);
      if (k('enc-unlock').evaluate().isNotEmpty) {
        await t.tap(k('enc-unlock'));
        await t.pumpAndSettle();
      }
      final editor = await edit(t);
      await editor.insertTextAtCurrentSelection('TYPED');
      await frames(t);
      expect(await textOf(live(c), _here), contains('mineTYPED'));
      final typed = live(c).data!.text;
      c.undo();
      await frames(t);
      expect(live(c).conflicts, hasLength(1), reason: 'the box as before the choice');
      c.redo();
      await frames(t);
      expect(live(c).data!.text, typed);
      expect(live(c).conflicts, isEmpty);
    });

    testWidgets('the check decrypts only the wrap, and Place both then keeps the damaged version too', (t) async {
      final conflicted = await conflict(badTheirs: true);
      final c = await pump(t, pageOf([conflicted]));
      await t.tap(k('conflict-keep-theirs'));
      await t.pumpAndSettle();
      debugSealCounters.reset();
      await answer(t, _here);
      expect(debugSealCounters.decryptions, 1, reason: 'the data key, never the body');
      expect(
        t.widget<Text>(k('conflict-keep-note')).data,
        'The other version is damaged. Both versions are kept. Place both to settle this.',
      );
      await t.tap(k('conflict-place-both'));
      await t.pumpAndSettle();
      expect(c.page.nodes, hasLength(2));
      expect({for (final n in c.page.nodes) (n as BoxRecord).data!.text}, {
        conflicted.data!.text,
        recorded(conflicted).data!.text,
      });
    });
  });
}
