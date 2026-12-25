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

  setUp(() {
    debugSealCounters.reset();
    debugAllowWeakKdf = true;
    key = GlobalKey<PageCanvasState>();
    access = FakeEncryptedAccess(context: () => key.currentContext)..labels['binder:b1'] = 'Work';
    module = EncryptedModule(access: access, derive: fakeDerive);
    saved = [];
  });

  Finder k(String id) => find.byKey(ValueKey(id));

  Future<CanvasController> pump(WidgetTester t, NotedPage page) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(module);
    final c = CanvasController(page, modules, onChanged: saved.add);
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
      await editor.insertTextAtCurrentSelection('ONE');
      await editor.insertTextAtCurrentSelection('TWO');
      access.lockAllNow();
      await frames(t);
      final again = reread().node('e')! as BoxRecord;
      expect(await textOf(again, _here), contains('mineONETWO'));
      expect(again.conflicts, hasLength(1));
      expect(recorded(again).data!.text, theirs.data!.text);
      for (final page in saved) {
        expect(writePage(page), isNot(anyOf(contains('mine'), contains('ONE'), contains('theirs'))));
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
