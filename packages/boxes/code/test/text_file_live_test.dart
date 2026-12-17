// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The text file against stale writes, late reads and untrusted writers
// (run-diff-2 R-1, R-2, R-5; area-data-integrity R-6): the live-record guard on
// the save, reads tied to the request, and the read-back after a save.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart' show MaterialApp, Scaffold, SizedBox, StatefulElement, TextButton, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'code_test_support.dart';
import 'fake_store.dart';
import 'text_test_support.dart';

/// A store whose `put` throws once [failing], counting those calls.
class _CountingFailStore extends FakeStore {
  bool failing = false;
  int failedPuts = 0;

  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) async {
    if (failing) {
      failedPuts++;
      throw StateError('the folder went away');
    }
    return super.put(bytes, extension: extension, storage: storage);
  }
}

/// A store whose reads of chosen files wait.
class _SlowReadStore extends FakeStore {
  final Map<String, Completer<void>> readGates = {};

  /// How many reads each file had.
  final Map<String, int> reads = {};

  @override
  Future<Uint8List?> read(String fileName) async {
    reads[fileName] = (reads[fileName] ?? 0) + 1;
    await readGates[fileName]?.future;
    return super.read(fileName);
  }
}

/// A store whose `put` can answer with a name it did not keep: that name reads
/// as a file still syncing.
class _LyingStore extends FakeStore {
  bool lie = false;

  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) async {
    final s = await super.put(bytes, extension: extension, storage: storage);
    if (lie) folder.remove(s.fileName);
    return s;
  }
}

/// A store whose reads of every file but [keep] wait for [gate] and then
/// answer [answer] (null: a missing file), and whose `put` can fail after the
/// gate.
class _LateStore extends FakeStore {
  String? keep;
  Completer<void>? gate;
  Uint8List? answer;
  bool failPutAfterGate = false;

  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) async {
    if (failPutAfterGate) {
      await gate?.future;
      throw StateError('the folder went away');
    }
    return super.put(bytes, extension: extension, storage: storage);
  }

  @override
  Future<Uint8List?> read(String fileName) async {
    if (fileName != keep && gate != null) {
      await gate!.future;
      return answer;
    }
    return super.read(fileName);
  }
}

const _bomNotice = 'Can\'t save: remove the invisible character (U+FEFF) at the start of the text.';
const _readBackNotice = 'Not saved to the file yet: the saved file can\'t be read back. Your text is kept in the page.';

/// The box's record with [data], as another device's version of it.
NotedPage _withData(TextHarness h, TextFileData data) =>
    h.c.page.replaceNode(commitBox(h.c.page.node(h.id)! as BoxRecord, textCodec, data));

String _rawOf(CanvasController c, String id) => (c.page.node(id)! as BoxRecord).data!.text;

/// A box that was saved on load, so it has no undo step, then typed into.
Future<(TextHarness, FakeStore)> _typedIn(WidgetTester t, {FakeStore? store}) async {
  final s = store ?? FakeStore();
  final base = await textData(s, 'start');
  final h = await TextHarness.pump(
    t,
    store: s,
    data: base.copyWith(draft: 'start edited', draftBy: TextHarness.device),
  );
  expect(h.saved.draft, isNull, reason: 'the draft was saved on load');
  expect(h.c.canUndo, isFalse);
  await h.focusEditor(t);
  await h.type(t, 'B');
  expect(h.saved.draft, contains('B'));
  return (h, s);
}

/// The Save command's call on the open text file widget, before it rebuilt for
/// what changed under it.
void _saveBeforeRebuild() {
  final f = find.byWidgetPredicate((w) => w.runtimeType.toString() == '_TextFileBox');
  final state = (f.evaluate().single as StatefulElement).state as dynamic;
  unawaited(state.save(force: true) as Future<void>);
}

void main() {
  group('R-1: an outside change the widget has not seen yet is never written over', () {
    codeTest('commitOpenEditors; the box then shows the new file, not Loading; reload equivalence', (t) async {
      final (h, store) = await _typedIn(t);
      final other = await textData(store, 'other', name: 'b.txt');
      h.c.applyExternal(_withData(h, other));
      h.c.commitOpenEditors(); // before the host rebuilds the box
      expect(h.saved.file, other.file);
      expect(h.saved.draft, isNull);
      expect(h.c.canUndo, isFalse, reason: 'no undo step for the dropped session');
      await h.settle(t);
      expect(find.text('Loading…'), findsNothing);
      expect(h.controllerIn(t).text, 'other');
      expect(h.saved.file, other.file);
      expect(store.puts, 3, reason: 'the files of the test; nothing was saved for the dropped text');
      // Reload equivalence: the page written and read again is the same box.
      final raw = _rawOf(h.c, h.id);
      final reloaded = readPage(writePage(h.c.page));
      expect((reloaded.node(h.id)! as BoxRecord).data!.text, raw);
      expect(writePage(reloaded), writePage(h.c.page));
    });

    codeTest('a keystroke', (t) async {
      final (h, store) = await _typedIn(t);
      final other = await textData(store, 'other', name: 'b.txt');
      h.c.applyExternal(_withData(h, other));
      h.controllerIn(t).replaceSelection('Z');
      expect(h.saved.file, other.file);
      expect(h.saved.draft, isNull, reason: 'the keystroke was typed over text the box no longer holds');
      await h.settle(t);
      expect(find.text('Loading…'), findsNothing);
      expect(h.controllerIn(t).text, 'other');
    });

    codeTest('the save that finds the file changed does not commit (an editor is on screen)', (t) async {
      final (h, store) = await _typedIn(t);
      final other = await textData(store, 'other', name: 'b.txt');
      store.putGate = Completer<void>();
      h.c.commitOpenEditors(); // the save's put waits at the gate
      await t.pump();
      h.c.applyExternal(_withData(h, other));
      store.putGate!.complete();
      await h.settle(t);
      expect(h.saved.file, other.file);
      expect(h.saved.draft, isNull);
      expect(find.text('Loading…'), findsNothing);
      expect(h.controllerIn(t).text, 'other');
    });
  });

  group('R-2: a record the module can\'t write is not written by a late save', () {
    codeTest('a newer data version is kept byte for byte; saved and reloaded it is the same', (t) async {
      final store = FakeStore();
      final h = await TextHarness.pump(t, store: store, data: await textData(store, 'start'));
      await h.focusEditor(t);
      await h.type(t, 'A');
      store.putGate = Completer<void>();
      h.c.commitOpenEditors(); // the save's put waits at the gate
      await t.pump();
      final old = h.c.page.node(h.id)! as BoxRecord;
      final v2 = BoxRecord.create(
        id: h.id,
        typeId: TextFileCodec.id,
        dataVersion: 2,
        bounds: old.bounds,
        data: old.data!, // the same fields
        snapshotText: old.snapshotText,
        rev: 'v2rev',
      );
      h.c.applyExternal(h.c.page.replaceNode(v2));
      store.putGate!.complete();
      await h.settle(t); // released before the host rebuilds the box
      expect(identical(h.c.page.node(h.id), v2), isTrue, reason: 'the save wrote nothing over v2');
      expect((h.c.page.node(h.id)! as BoxRecord).dataVersion, 2);
      expect(textCodec.decode(old.data!.decode(), 1).draft, contains('A'), reason: 'the draft is in the record');
      // Reload equivalence: the page file holds v2's record byte for byte.
      final reloaded = readPage(writePage(h.c.page));
      expect(reloaded.node(h.id)!.toRaw().text, v2.toRaw().text);
      expect(writePage(reloaded), writePage(h.c.page));
    });

    codeTest('a type disallowed during the write: no commit', (t) async {
      final store = FakeStore();
      final h = await TextHarness.pump(t, store: store, data: await textData(store, 'start'));
      await h.focusEditor(t);
      await h.type(t, 'A');
      store.putGate = Completer<void>();
      h.c.commitOpenEditors();
      await t.pump();
      final raw = (h.c.page.node(h.id)! as BoxRecord).data;
      h.c.disallowedTypes = {TextFileCodec.id};
      final decodes = debugDecodes;
      store.putGate!.complete();
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      expect(debugDecodes, decodes, reason: 'a disallowed record is never decoded (0111)');
      expect(identical((h.c.page.node(h.id)! as BoxRecord).data, raw), isTrue, reason: 'the draft stays as it was');
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PageCanvas(controller: h.c, attachments: store, disallowedTypes: {TextFileCodec.id}),
          ),
        ),
      );
    });

    codeTest('a widget that is gone never commits; the draft stays in the page and is saved on the next load', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(t, store: store, data: base);
      await h.focusEditor(t);
      await h.type(t, 'A');
      store.putGate = Completer<void>();
      h.c.commitOpenEditors();
      await t.pump();
      await t.pumpWidget(const SizedBox()); // a page switch: the widget is gone, the controller is not
      final raw = (h.c.page.node(h.id)! as BoxRecord).data;
      store.putGate!.complete();
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
      expect(identical((h.c.page.node(h.id)! as BoxRecord).data, raw), isTrue, reason: 'no commit');
      expect(h.saved.draft, contains('A'));
      expect(h.saved.file, base.file);
      // Next load: the same content-hash name, so no second file.
      final files = store.folder.length;
      final again = await TextHarness.pump(t, store: store, data: h.saved);
      expect(again.saved.draft, isNull);
      expect(store.folder.length, files, reason: 'the leftover file of the first save is the one saved to');
      expect(utf8.decode(store.folder[again.saved.file.file!]!), contains('A'));
    });
  });

  group('run-diff R-6: a stale Save writes nothing', () {
    codeTest('the record was replaced before Save: put is never called', (t) async {
      final (h, store) = await _typedIn(t);
      final other = await textData(store, 'other', name: 'b.txt');
      final puts = store.puts;
      h.c.applyExternal(_withData(h, other)); // the widget has not rebuilt yet
      _saveBeforeRebuild();
      await h.settle(t);
      expect(store.puts, puts);
      expect(h.saved.file, other.file);
    });

    codeTest('the record was sealed before Save: put is never called', (t) async {
      final (h, store) = await _typedIn(t);
      final puts = store.puts;
      final old = h.c.page.node(h.id)! as BoxRecord;
      h.c.applyExternal(h.c.page.replaceNode(old.withSeal(BoxSeal(rev: old.rev, at: 1, by: 'steward'))));
      _saveBeforeRebuild();
      await h.settle(t);
      expect(store.puts, puts);
    });

    codeTest('the canvas turned read-only before Save: put is never called', (t) async {
      final (h, store) = await _typedIn(t);
      final puts = store.puts;
      h.c.readOnly = true;
      _saveBeforeRebuild();
      await h.settle(t);
      expect(store.puts, puts);
      expect(h.saved.draft, contains('B'));
    });
  });

  group('R-2: a session ending at a read-only switch does not save', () {
    codeTest('commit open editors, then read-only: put is never called; the draft saves on the next writable load', (t) async {
      final (h, store) = await _typedIn(t);
      final puts = store.puts;
      h.c.commitOpenEditors(); // the app commits first ...
      h.c.readOnly = true; // ... then turns the page read-only, in one block
      await h.settle(t);
      expect(store.puts, puts);
      expect(h.saved.draft, contains('B'), reason: 'the draft stays in the page');
      expect(h.c.canUndo, isTrue, reason: 'the session was one undo step');
      // Writable again and the box loads: the draft saves.
      final again = await TextHarness.pump(t, store: store, data: h.saved);
      expect(again.saved.draft, isNull);
      expect(store.puts, greaterThan(puts));
      expect(utf8.decode(store.folder[again.saved.file.file!]!), contains('B'));
    });
  });

  group('R-2: the host turns read-only in the step that commits', () {
    // The module relies on this: the session's end schedules the save as a
    // microtask, and the save's read-only check passes only if the host has
    // already turned the canvas read-only by then. The app commits the open
    // editors and sets read-only in one synchronous step (design revision 3).
    // Guard: passes without the change (the same test as above, with frames
    // pumped and a delay awaited after the switch).
    codeTest('commit and read-only in one step, then an await: put is never called', (t) async {
      final (h, store) = await _typedIn(t);
      final puts = store.puts;
      h.c.commitOpenEditors();
      h.c.readOnly = true;
      await t.pump();
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
      expect(store.puts, puts);
      expect(h.saved.draft, contains('B'));
    });
  });

  group('R-4: an editor made ready by the host\'s status after an outside load', () {
    codeTest('C (with a draft) in flight, back to A with no draft, a keystroke before a frame: A accepts input', (t) async {
      final store = _SlowReadStore();
      final a = await textData(store, 'aye', name: 'a.txt');
      final c = await textData(store, 'sea', name: 'c.txt');
      final h = await TextHarness.pump(t, store: store, data: a);
      await h.focusEditor(t);
      store.readGates[c.file.file!] = Completer<void>();
      h.c.editBox(h.id, c.copyWith(draft: 'sea!', draftBy: 'other'));
      await t.pump(); // the host is reading C
      h.c.editBox(h.id, a); // back to A, no draft
      h.controllerIn(t).replaceSelection('1'); // before a frame: the guard loads A
      expect(h.saved.draft, isNull); // the keystroke is dropped, not written
      await t.pump();
      await h.settle(t);
      expect(h.controllerIn(t).text, 'aye');
      await h.type(t, 'Z');
      expect(h.saved.draft, contains('Z'));
      expect(h.saved.draft, contains('aye'));
      expect(h.saved.draft, isNot(contains('1')));
    });
  });

  group('R-2: a draft left at a read-only switch saves when the box is writable again', () {
    // A sealed record renders through the view while the canvas stays writable,
    // so the widget (and its State) survives the switch back; a read-only
    // canvas rebuilds it (the host wraps an editable box differently).
    codeTest('sealed and unsealed on the same widget: one put, the draft is cleared', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(t, store: store, data: base);
      Object stateNow() =>
          (find.byWidgetPredicate((w) => w.runtimeType.toString() == '_TextFileBox').evaluate().single as StatefulElement).state;
      final before = stateNow();
      final plain = h.c.page.node(h.id)! as BoxRecord;
      // This install's draft arrives with the seal.
      final draft = base.copyWith(draft: 'start edited', draftBy: TextHarness.device);
      final withDraft = commitBox(plain, textCodec, draft);
      h.c.applyExternal(h.c.page.replaceNode(withDraft.withSeal(BoxSeal(rev: withDraft.rev, at: 1, by: 'steward'))));
      await h.settle(t);
      expect(h.saved.draft, 'start edited');
      final puts = store.puts;
      h.c.applyExternal(h.c.page.replaceNode(withDraft)); // unsealed
      await h.settle(t);
      expect(identical(stateNow(), before), isTrue, reason: 'the State survived');
      expect(store.puts, puts + 1);
      expect(h.saved.draft, isNull);
      expect(utf8.decode(store.folder[h.saved.file.file!]!), 'start edited');
    });

    codeTest('unsealed with newer data of this install while a save runs: that data is saved too', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(t, store: store, data: base);
      final plain = h.c.page.node(h.id)! as BoxRecord;
      store.putGate = Completer<void>();
      final r1 = commitBox(plain, textCodec, base.copyWith(draft: 'start one', draftBy: TextHarness.device));
      h.c.applyExternal(h.c.page.replaceNode(r1)); // the save of the first draft waits on its put
      await h.settle(t);
      expect(store.running, 1);
      final r2 = commitBox(r1, textCodec, base.copyWith(draft: 'start two', draftBy: TextHarness.device));
      h.c.applyExternal(h.c.page.replaceNode(r2.withSeal(BoxSeal(rev: r2.rev, at: 1, by: 'steward'))));
      await h.settle(t);
      h.c.applyExternal(h.c.page.replaceNode(r2)); // unsealed while the put runs
      await h.settle(t);
      store.putGate!.complete();
      await h.settle(t);
      expect(h.saved.draft, isNull);
      expect(utf8.decode(store.folder[h.saved.file.file!]!), 'start two');
    });

    codeTest('sealed with a draft, unsealed with changed data, and a put that fails: one put', (t) async {
      final store = _CountingFailStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(t, store: store, data: base);
      final plain = h.c.page.node(h.id)! as BoxRecord;
      final r1 = commitBox(plain, textCodec, base.copyWith(draft: 'start one', draftBy: TextHarness.device));
      h.c.applyExternal(h.c.page.replaceNode(r1.withSeal(BoxSeal(rev: r1.rev, at: 1, by: 'steward'))));
      await h.settle(t);
      store.failing = true;
      final r2 = commitBox(r1, textCodec, base.copyWith(draft: 'start two', draftBy: TextHarness.device));
      h.c.applyExternal(h.c.page.replaceNode(r2)); // unsealed with other data
      await h.settle(t);
      expect(store.failedPuts, 1);
    });
  });

  group('run-diff R-4: no input before the adopted file\'s text loads', () {
    Future<(TextHarness, _SlowReadStore, TextFileData)> held(WidgetTester t) async {
      final store = _SlowReadStore();
      final a = await textData(store, 'aye', name: 'a.txt');
      final b = await textData(store, 'bee', name: 'b.txt');
      final h = await TextHarness.pump(t, store: store, data: a);
      await h.focusEditor(t);
      expect(h.controllerIn(t).text, 'aye');
      store.readGates[b.file.file!] = Completer<void>();
      h.c.editBox(h.id, b); // the record points at B; the editor still shows A
      return (h, store, b);
    }

    codeTest('B\'s read held, two keystrokes before a frame: no draft is written', (t) async {
      final (h, store, b) = await held(t);
      h.controllerIn(t).replaceSelection('1');
      h.controllerIn(t).replaceSelection('2');
      expect(h.saved.draft, isNull, reason: 'A\'s text is not typed into B');
      expect(h.saved.file, b.file);
      store.readGates[b.file.file!]!.complete();
      await h.settle(t);
      expect(h.saved.draft, isNull);
      expect(h.controllerIn(t).text, 'bee');
    });

    codeTest('B\'s read finishing between the keystrokes, before a frame: no draft is written', (t) async {
      final (h, store, b) = await held(t);
      h.controllerIn(t).replaceSelection('1');
      store.readGates[b.file.file!]!.complete();
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      h.controllerIn(t).replaceSelection('2'); // still the editor that was on screen
      expect(h.saved.draft, isNull);
      await h.settle(t);
      expect(h.saved.draft, isNull);
      expect(h.controllerIn(t).text, 'bee');
    });

    codeTest('after B loads, typing works on B\'s text', (t) async {
      final (h, store, _) = await held(t);
      store.readGates.values.single.complete();
      await h.settle(t);
      await h.focusEditor(t);
      await h.type(t, 'Z');
      expect(h.saved.draft, contains('bee'));
      expect(h.saved.draft, contains('Z'));
      expect(h.saved.draft, isNot(contains('aye')));
    });
  });

  group('R-5: a read belongs to its request', () {
    codeTest('back at the loaded file while another one is read: the late read is dropped', (t) async {
      final store = _SlowReadStore();
      final a = await textData(store, 'aye', name: 'a.txt');
      final b = await textData(store, 'bee', name: 'b.txt');
      final h = await TextHarness.pump(t, store: store, data: b);
      expect(h.controllerIn(t).text, 'bee');
      store.readGates[a.file.file!] = Completer<void>();
      h.c.editBox(h.id, a); // undo to A: its read is held
      await t.pump();
      expect(find.text('Loading…'), findsOneWidget);
      h.c.editBox(h.id, b); // redo to B
      await t.pump();
      store.readGates[a.file.file!]!.complete();
      await h.settle(t);
      expect(find.text('Loading…'), findsNothing);
      expect(h.controllerIn(t).text, 'bee');
    });

    codeTest('the same file asked for again while its read is held reads once more, not twice shown', (t) async {
      final store = _SlowReadStore();
      final a = await textData(store, 'aye', name: 'a.txt');
      final b = await textData(store, 'bee', name: 'b.txt');
      final h = await TextHarness.pump(t, store: store, data: b);
      store.readGates[a.file.file!] = Completer<void>();
      h.c.editBox(h.id, a);
      await t.pump();
      h.c.editBox(h.id, a.copyWith(preview: 'changed preview')); // the same file again
      await t.pump();
      store.readGates[a.file.file!]!.complete();
      await h.settle(t);
      expect(h.controllerIn(t).text, 'aye');
      expect(find.text('Loading…'), findsNothing);
      expect(store.reads[a.file.file], 1, reason: 'the read in flight is for this file: no second one');
    });

    codeTest('a re-read of the loaded file runs on when an outside change keeps the file', (t) async {
      final store = _SlowReadStore();
      final a = await textData(store, 'aye', name: 'a.txt');
      final bytes = store.folder.remove(a.file.file)!;
      final h = await TextHarness.pump(t, store: store, data: a);
      expect(find.byKey(const ValueKey('still-syncing')), findsOneWidget);
      store.readGates[a.file.file!] = Completer<void>();
      store.arrive(a.file.file!, bytes); // the store's change starts a re-read, held
      await t.pump();
      h.c.editBox(h.id, a.copyWith(preview: 'another preview')); // the same file
      await t.pump();
      store.readGates[a.file.file!]!.complete();
      await h.settle(t);
      expect(find.byKey(const ValueKey('still-syncing')), findsNothing);
      expect(h.controllerIn(t).text, 'aye');
    });

    // Reproduction (fails without the fix): the guard adopted the record while
    // the file was still unread (empty and read-only); the read then finished
    // and the editor, seeing unchanged data, never loaded the text.
    codeTest('a same-file reread that finishes after the guard adopted the record loads the text and is editable', (t) async {
      final store = _SlowReadStore();
      final a = await textData(store, 'aye', name: 'a.txt');
      final bytes = store.folder.remove(a.file.file)!; // the attachment has not arrived
      final h = await TextHarness.pump(
        t,
        store: store,
        data: a.copyWith(draft: 'from another install', draftBy: 'device-b'),
      );
      expect(h.controllerIn(t).text, 'from another install');
      store.readGates[a.file.file!] = Completer<void>();
      store.arrive(a.file.file!, bytes); // its reread is held
      await t.pump();
      h.c.editBox(h.id, a); // the same file, no draft
      h.controllerIn(t).replaceSelection('Z'); // before a frame: the guard adopts the record
      expect(h.saved.draft, isNull);
      store.readGates[a.file.file!]!.complete();
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await h.settle(t);
      expect(h.controllerIn(t).text, 'aye');
      await h.focusEditor(t);
      await h.type(t, 'Z');
      expect(h.saved.draft, contains('aye'));
      expect(h.saved.draft, contains('Z'));
    });

    codeTest('a save commits while a read of another file is held: the late read is dropped', (t) async {
      final store = _SlowReadStore();
      final a = await textData(store, 'aye', name: 'a.txt');
      final b = await textData(store, 'bee', name: 'b.txt');
      final h = await TextHarness.pump(t, store: store, data: a);
      await h.focusEditor(t);
      await h.type(t, 'X');
      final orig = h.c.page;
      store.putGate = Completer<void>();
      h.c.commitOpenEditors(); // the save A to A' waits at its put
      await t.pump();
      store.readGates[b.file.file!] = Completer<void>();
      h.c.applyExternal(_withData(h, b));
      await t.pump(); // the box reads B; that read is held
      h.c.applyExternal(orig); // back to the page as it was
      store.putGate!.complete();
      await h.settle(t); // the save commits A to A'
      store.readGates[b.file.file!]!.complete();
      await h.settle(t);
      expect(find.text('Loading…'), findsNothing);
      expect(h.saved.draft, isNull);
      expect(utf8.decode(store.folder[h.saved.file.file!]!), contains('X'));
      expect(h.controllerIn(t).text, contains('X'));
    });

    codeTest('a read an undo and redo started during a save is dropped when the save commits', (t) async {
      final store = _SlowReadStore();
      final a0 = await textData(store, 'old', name: 'a.txt', draft: 'xxx', draftBy: 'device-b');
      final a = await textData(store, 'aye', name: 'a.txt');
      final h = await TextHarness.pump(t, store: store, data: a0);
      expect(h.controllerIn(t).text, 'xxx');
      // {A0, draft X} -> {A} -> {A, draft Y}, this device's, which saves.
      final d1 = a;
      final d2 = a.copyWith(draft: 'yyy', draftBy: TextHarness.device);
      final newName = attachmentFileName(contentHash(bytesOf('yyy')), 'txt');
      store.readGates[newName] = Completer<void>(); // the save's read-back waits
      h.c.editBox(h.id, d1, undo: TextFileEdit(a0));
      await h.settle(t);
      h.c.editBox(h.id, d2, undo: TextFileEdit(d1));
      await h.settle(t);
      expect(store.folder, contains(newName), reason: 'the save is at its read-back');
      h.c.undo(); // {A}
      await h.settle(t);
      h.c.undo(); // {A0, draft X}: its file is read and loaded
      await h.settle(t);
      store.readGates[a.file.file!] = Completer<void>(); // the next read of A is held
      h.c.redo(); // {A}: a read of A starts
      await h.settle(t);
      h.c.redo(); // {A, draft Y}: that read is the one running
      await h.settle(t);
      store.readGates[newName]!.complete(); // the save commits A to A'
      await h.settle(t);
      expect(h.saved.draft, isNull);
      expect(h.saved.file.file, newName);
      store.readGates[a.file.file!]!.complete(); // the late read of A
      await h.settle(t);
      expect(find.text('Loading…'), findsNothing);
      await h.focusEditor(t);
      await h.type(t, 'Z');
      await h.blur(t); // the next edit's save goes through
      expect(h.saved.draft, isNull, reason: 'the box is not stuck waiting for a file that was dropped');
      expect(utf8.decode(store.folder[h.saved.file.file!]!), contains('Z'));
    });

    codeTest('a save A to B, then undo to A with a draft: the draft saves (characterisation)', (t) async {
      final store = PageFolderFakeStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(t, store: store, data: base);
      await h.focusEditor(t);
      store.failPut = true;
      await h.type(t, 'X');
      await h.blur(t); // step 1: the save fails, the draft stays
      expect(h.saved.draft, contains('X'));
      store.failPut = false;
      await h.focusEditor(t);
      await h.type(t, 'Y');
      await h.blur(t); // step 2 (before: A with the draft X); the save A to B
      final saved = h.saved;
      expect(saved.draft, isNull);
      expect(saved.file.file, isNot(base.file.file));
      h.c.undo(); // A with the draft that has X
      await h.settle(t);
      expect(h.saved.draft, isNull, reason: 'the draft of this device was saved again');
      final text = utf8.decode(store.folder[h.saved.file.file!]!);
      expect(text, contains('X'));
      expect(text, isNot(contains('Y')), reason: 'the draft the step restored, not the later one');
    });
  });

  group('R-6: a save is read back before the draft goes', () {
    codeTest('a name the store does not hold: the draft stays, the notice and Unsaved show; Save tries again', (t) async {
      final store = _LyingStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(t, store: store, data: base);
      await h.focusEditor(t);
      store.lie = true;
      await h.type(t, 'A');
      await h.blur(t);
      expect(h.saved.draft, contains('A'));
      expect(h.saved.file, base.file, reason: 'the box still points at the file it had');
      expect(find.text(_readBackNotice), findsOneWidget);
      expect(find.text('Unsaved'), findsOneWidget);
      store.lie = false;
      await t.tap(find.widgetWithText(TextButton, 'Save'));
      await h.settle(t);
      expect(h.saved.draft, isNull);
      expect(find.text('Unsaved'), findsNothing);
      expect(find.text(_readBackNotice), findsNothing);
    });

    codeTest('the notice goes when the box no longer holds a draft', (t) async {
      final store = _LyingStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(t, store: store, data: base);
      await h.focusEditor(t);
      store.lie = true;
      await h.type(t, 'A');
      await h.blur(t);
      expect(find.text(_readBackNotice), findsOneWidget);
      h.c.editBox(h.id, base); // an undo, a merge or a conflict choice: no draft
      await h.settle(t);
      expect(find.text(_readBackNotice), findsNothing);
      expect(find.text('Unsaved'), findsNothing);
    });

    codeTest('R-7: an abandoned save whose read-back fails late leaves the restored file without a notice', (t) async {
      final store = _LateStore();
      final base = await textData(store, 'start');
      store.keep = base.file.file;
      final h = await TextHarness.pump(t, store: store, data: base);
      await h.focusEditor(t);
      await h.type(t, 'A');
      store.gate = Completer<void>();
      await h.blur(t); // the save is written; its read-back waits
      h.c.editBox(h.id, base); // an undo to the saved file, no draft
      await h.settle(t);
      store.gate!.complete(); // the abandoned save's file reads as missing
      await h.settle(t);
      expect(find.text(_readBackNotice), findsNothing);
      expect(find.text('Unsaved'), findsNothing);
    });

    codeTest('R-7: an abandoned save whose read-back differs late leaves the restored file without a notice', (t) async {
      final store = _LateStore();
      final base = await textData(store, 'start');
      store.keep = base.file.file;
      store.answer = Uint8List.fromList(utf8.encode('damaged'));
      final h = await TextHarness.pump(t, store: store, data: base);
      await h.focusEditor(t);
      await h.type(t, 'A');
      store.gate = Completer<void>();
      await h.blur(t);
      h.c.editBox(h.id, base);
      await h.settle(t);
      store.gate!.complete();
      await h.settle(t);
      expect(find.text(_readBackNotice), findsNothing);
      expect(find.text('Unsaved'), findsNothing);
    });

    codeTest('R-7: an abandoned save whose put fails late leaves the restored file without a notice', (t) async {
      final store = _LateStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(t, store: store, data: base);
      await h.focusEditor(t);
      await h.type(t, 'A');
      store.failPutAfterGate = true;
      store.gate = Completer<void>();
      await h.blur(t); // the put waits
      h.c.editBox(h.id, base);
      await h.settle(t);
      store.gate!.complete();
      await h.settle(t);
      expect(find.text('Unsaved'), findsNothing);
      expect(find.textContaining('went away'), findsNothing);
    });

    codeTest('R-7: a failed put warns while this install\'s newer draft is in the box', (t) async {
      final store = _LateStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(t, store: store, data: base);
      await h.focusEditor(t);
      await h.type(t, 'A');
      store.failPutAfterGate = true;
      store.gate = Completer<void>();
      await h.blur(t); // the put of the draft with A waits
      await h.focusEditor(t);
      await h.type(t, 'B'); // a newer draft of this install, not yet saved
      expect(h.saved.draft, contains('B'));
      store.gate!.complete(); // the put fails
      await h.settle(t);
      expect(h.saved.draft, contains('B'));
      expect(find.text('Unsaved'), findsOneWidget);
      expect(find.textContaining('went away'), findsOneWidget);
    });

    codeTest('R-7: a read-back that fails late warns while this install\'s newer draft is in the box', (t) async {
      final store = _LateStore();
      final base = await textData(store, 'start');
      store.keep = base.file.file;
      final h = await TextHarness.pump(t, store: store, data: base);
      await h.focusEditor(t);
      await h.type(t, 'A');
      store.gate = Completer<void>();
      await h.blur(t); // the save of A is written; its read-back waits
      await h.focusEditor(t);
      await h.type(t, 'B'); // a newer draft of this install
      expect(h.saved.draft, contains('B'));
      store.gate!.complete(); // A's file reads as missing
      await h.settle(t);
      expect(h.saved.draft, contains('B'));
      expect(find.text(_readBackNotice), findsOneWidget);
      expect(find.text('Unsaved'), findsOneWidget);
    });

    codeTest('R-7: another install\'s draft replaces the record before a put fails: no failure notice', (t) async {
      final store = _LateStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(t, store: store, data: base);
      await h.focusEditor(t);
      await h.type(t, 'A');
      store.failPutAfterGate = true;
      store.gate = Completer<void>();
      await h.blur(t); // the put waits
      h.c.editBox(h.id, base.copyWith(draft: 'start from elsewhere', draftBy: 'device-b'));
      await h.settle(t);
      expect(h.saved.draftBy, 'device-b');
      store.gate!.complete(); // the put fails
      await h.settle(t);
      expect(h.saved.draftBy, 'device-b');
      expect(find.textContaining('went away'), findsNothing);
    });

    codeTest('R-7: a forced Save of another install\'s draft that fails still shows the notice', (t) async {
      final store = _LateStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(
        t,
        store: store,
        data: base.copyWith(draft: 'start from elsewhere', draftBy: 'device-b'),
      );
      expect(h.saved.draft, 'start from elsewhere', reason: 'another install\'s draft waits for Save');
      store.failPutAfterGate = true;
      await t.tap(find.widgetWithText(TextButton, 'Save'));
      await h.settle(t);
      expect(h.saved.draft, 'start from elsewhere');
      expect(find.text('Unsaved'), findsOneWidget);
      expect(find.textContaining('went away'), findsOneWidget);
    });

    codeTest('a draft starting with U+FEFF in a file without a BOM is kept, not saved, with a notice; removing it saves', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(
        t,
        store: store,
        data: base.copyWith(draft: '\uFEFFstart', draftBy: TextHarness.device),
      );
      expect(h.saved.draft, '\uFEFFstart', reason: 'the draft stays: no text is dropped');
      expect(h.saved.file, base.file);
      expect(store.puts, 1, reason: 'only the first file was put');
      expect(find.text(_bomNotice), findsOneWidget);
      expect(find.text('Unsaved'), findsOneWidget);
      h.c.editBox(h.id, h.saved.copyWith(draft: 'start', draftBy: TextHarness.device));
      await h.settle(t);
      expect(h.saved.draft, isNull, reason: 'the draft without the mark saves');
      expect(find.text(_bomNotice), findsNothing);
      expect(find.text('Unsaved'), findsNothing);
      expect(utf8.decode(store.folder[h.saved.file.file!]!), 'start');
    });

    codeTest('two leading U+FEFF in a file without a BOM are kept too: no put, a notice', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(
        t,
        store: store,
        data: base.copyWith(draft: '\uFEFF\uFEFFx', draftBy: TextHarness.device),
      );
      expect(h.saved.draft, '\uFEFF\uFEFFx');
      expect(store.puts, 1);
      expect(find.text(_bomNotice), findsOneWidget);
    });

    // Reproduction (fails without the fix): the notice outlived its draft.
    codeTest('a displayed failure notice goes when another install\'s ordinary draft replaces the record', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(
        t,
        store: store,
        data: base.copyWith(draft: '\uFEFFstart', draftBy: 'device-b'),
      );
      await t.tap(find.widgetWithText(TextButton, 'Save'));
      await h.settle(t);
      expect(find.text(_bomNotice), findsOneWidget);
      h.c.editBox(h.id, base.copyWith(draft: 'plain text', draftBy: 'device-c'));
      await h.settle(t);
      expect(h.saved.draft, 'plain text');
      expect(find.text(_bomNotice), findsNothing);
      expect(find.text('Unsaved'), findsNothing);
    });

    codeTest('a forced Save of a leading U+FEFF with a missing final break keeps the draft and shows the notice', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(
        t,
        store: store,
        data: base.copyWith(draft: '\uFEFFstart\n', draftBy: 'device-b'),
      );
      await t.tap(find.widgetWithText(TextButton, 'Save'));
      await h.settle(t);
      expect(h.saved.draft, '\uFEFFstart\n');
      expect(store.puts, 1);
      expect(find.text(_bomNotice), findsOneWidget);
    });

    // Reproduction (fails without the fix): only the text was compared.
    codeTest('a forced Save that fails after another file and owner took the record with the same text: no notice', (t) async {
      final store = _LateStore();
      final base = await textData(store, 'start');
      final other = await textData(store, 'other', name: 'b.txt');
      final h = await TextHarness.pump(
        t,
        store: store,
        data: base.copyWith(draft: 'from elsewhere', draftBy: 'device-b'),
      );
      store.failPutAfterGate = true;
      store.gate = Completer<void>();
      await t.tap(find.widgetWithText(TextButton, 'Save')); // the put waits
      h.c.editBox(h.id, other.copyWith(draft: 'from elsewhere', draftBy: 'device-c'));
      await h.settle(t);
      expect(h.saved.file, other.file);
      store.gate!.complete(); // the first put fails
      await h.settle(t);
      expect(h.saved.draftBy, 'device-c');
      expect(find.text('Unsaved'), findsNothing);
      expect(find.textContaining('went away'), findsNothing);
    });

    // Guard: the record lost its draft before the forced put failed.
    codeTest('a forced Save that fails after the record lost its draft: no notice', (t) async {
      final store = _LateStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(
        t,
        store: store,
        data: base.copyWith(draft: 'from elsewhere', draftBy: 'device-b'),
      );
      store.failPutAfterGate = true;
      store.gate = Completer<void>();
      await t.tap(find.widgetWithText(TextButton, 'Save'));
      h.c.editBox(h.id, base);
      store.gate!.complete();
      await h.settle(t);
      expect(h.saved.draft, isNull);
      expect(find.text('Unsaved'), findsNothing);
      expect(find.textContaining('went away'), findsNothing);
    });

    codeTest('a leading U+FEFF in a file with a BOM is kept and reads back equal', (t) async {
      final store = FakeStore();
      final ref = await storeText(store, '\uFEFFstart'); // encodes as a BOM and start
      final base = TextFileData(file: ref, preview: 'start');
      final h = await TextHarness.pump(
        t,
        store: store,
        data: base.copyWith(draft: '\uFEFFstart', draftBy: TextHarness.device),
      );
      expect(h.saved.draft, isNull);
      expect(find.text(_readBackNotice), findsNothing);
      expect(store.folder[h.saved.file.file!]!, [0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF, ...utf8.encode('start')]);
    });

    codeTest('reload equivalence: the page saved and read again holds the same box, whose draft saves on load', (t) async {
      final store = _LyingStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(t, store: store, data: base);
      await h.focusEditor(t);
      store.lie = true;
      await h.type(t, 'A');
      await h.blur(t);
      final raw = _rawOf(h.c, h.id);
      final reloaded = readPage(writePage(h.c.page));
      expect((reloaded.node(h.id)! as BoxRecord).data!.text, raw);
      expect(writePage(reloaded), writePage(h.c.page));
      store.lie = false;
      final again = await TextHarness.pump(
        t,
        store: store,
        data: textCodec.decode((reloaded.node(h.id)! as BoxRecord).data!.decode(), 1),
      );
      expect(again.saved.draft, isNull, reason: 'this device\'s draft saves on load');
      expect(utf8.decode(store.folder[again.saved.file.file!]!), contains('A'));
    });

    codeTest('a good save is read back and loaded from the bytes read', (t) async {
      final store = _SlowReadStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(t, store: store, data: base);
      await h.focusEditor(t);
      await h.type(t, 'A');
      await h.blur(t);
      expect(h.saved.draft, isNull);
      expect(find.text('Unsaved'), findsNothing);
      expect(store.reads[h.saved.file.file], 1, reason: 'the saved file was read back once');
      expect(store.reads[base.file.file], 1, reason: 'the first file was read at load only');
    });
  });

  group('§3.8.3: undo of this install\'s draft while its save runs (characterisation)', () {
    codeTest('the undo wins; the late save commits nothing; redo brings the draft back and it saves', (t) async {
      final store = FakeStore();
      final base = await textData(store, 'start');
      final h = await TextHarness.pump(t, store: store, data: base);
      await h.focusEditor(t);
      await h.type(t, 'A');
      store.putGate = Completer<void>();
      h.c.commitOpenEditors(); // the step is recorded; the save's put waits
      await t.pump();
      h.c.undo();
      await t.pump();
      expect(h.saved.draft, isNull);
      store.putGate!.complete();
      await h.settle(t);
      expect(h.saved.file, base.file, reason: 'the late save committed nothing');
      expect(h.saved.draft, isNull);
      h.c.redo();
      await h.settle(t);
      expect(h.saved.draft, isNull, reason: 'the draft came back and saved');
      expect(h.saved.file.file, isNot(base.file.file));
      expect(utf8.decode(store.folder[h.saved.file.file!]!), contains('A'));
    });
  });
}
