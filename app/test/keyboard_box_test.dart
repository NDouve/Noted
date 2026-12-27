// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Writing on a page without a pointer: adding a box from the menu bar, opening
// one with Enter, and Focus view.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/encrypted_access_service.dart';
import 'package:noted/src/import/import_flow.dart';
import 'package:noted/src/secure_clipboard.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';

/// Tabs until the strip of a box has the focus; false if none is reached.
Future<bool> _tabToStrip(WidgetTester t) async {
  for (var i = 0; i < 40; i++) {
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    if (FocusManager.instance.primaryFocus?.debugLabel == 'BoxHost chrome') return true;
  }
  return false;
}

/// Opens Edit › Insert with keys only, up to the item [id], and presses Enter.
Future<void> _insertByKeys(WidgetTester t, ShellWorld w, String id) async {
  Future<void> press(LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await t.pumpAndSettle();
  }

  bool on(String key) {
    final at = FocusManager.instance.primaryFocus?.context;
    var found = false;
    at?.visitAncestorElements((e) => !(found = e.widget.key == ValueKey(key)));
    return found;
  }

  await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await t.sendKeyEvent(LogicalKeyboardKey.keyE);
  await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  await t.pumpAndSettle();
  for (var i = 0; i < 20 && !on('menu-sub-Insert'); i++) {
    await press(LogicalKeyboardKey.arrowDown);
  }
  expect(on('menu-sub-Insert'), isTrue, reason: 'the arrows reach Insert');
  await press(LogicalKeyboardKey.arrowRight);
  for (var i = 0; i < 20 && !on('menu-$id'); i++) {
    await press(LogicalKeyboardKey.arrowDown);
  }
  expect(on('menu-$id'), isTrue, reason: 'the arrows reach $id');
  await t.sendKeyEvent(LogicalKeyboardKey.enter);
  await w.settle(t);
}

// A fast stand-in for Argon2id.
Future<List<int>> _derive(DeriveRequest r) async {
  final out = List<int>.filled(32, 0);
  final bytes = [...r.passphrase, ...r.salt];
  for (var i = 0; i < bytes.length; i++) {
    out[i % 32] = (out[i % 32] * 31 + bytes[i] + i) & 0xff;
  }
  return out;
}

String _textOf(ShellWorld w, String id) => (w.nb.current!.page.node(id)! as BoxRecord).snapshotText;

void main() {
  testWidgets('Enter on the strip of a note opens it with the caret at its end', (t) async {
    final w = await ShellWorld.open(t);
    await w.addNote(t, 'n1', 'first note', at: const Bounds(60, 60, 300, 40));
    await w.settle(t);
    final reached = await _tabToStrip(t);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await w.settle(t);
    final editing = w.nb.current!.editingId;
    // A key typed now goes to the note.
    await t.sendKeyEvent(LogicalKeyboardKey.backspace);
    await w.settle(t);
    final text = _textOf(w, 'n1');
    await w.close(t);
    expect(reached, isTrue);
    expect(editing, 'n1');
    expect(text, 'first not');
  });

  testWidgets('a box opened with Enter comes into view', (t) async {
    final w = await ShellWorld.open(t);
    await w.addNote(t, 'near', 'near', at: const Bounds(60, 60, 300, 40));
    await w.settle(t);
    await w.addNote(t, 'far', 'far', at: const Bounds(60, 2400, 300, 40));
    await w.settle(t);
    Rect onScreen() {
      final b = w.nb.current!.page.node('far')!.bounds!;
      final v = w.canvas(t).view!;
      return Rect.fromPoints(v.toScreen(Offset(b.x, b.y)), v.toScreen(Offset(b.right, b.bottom)));
    }

    final area = Offset.zero & t.getSize(find.byKey(PageCanvas.overlayKey));
    final scale = w.canvas(t).view!.scale;
    final before = area.overlaps(onScreen());
    await _tabToStrip(t);
    await _tabToStrip(t);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await w.settle(t);
    final editing = w.nb.current!.editingId;
    final after = onScreen();
    final scaleAfter = w.canvas(t).view!.scale;
    await w.close(t);
    expect(before, isFalse);
    expect(editing, 'far');
    expect(area.contains(after.topLeft) && area.contains(after.bottomRight), isTrue, reason: '$after in $area');
    expect(scaleAfter, scale);
  });

  testWidgets('Enter opens a code block, a sheet and a flow box, and selects a plan (edited in Focus view)', (t) async {
    final w = await ShellWorld.open(t);
    final c = w.nb.current!;
    final opened = <String, bool>{};
    for (final id in ['noted.code.insert', 'noted.sheet.insert', 'noted.flow.insert', 'noted.plan.insert']) {
      await w.canvas(t).commands.invoke(id);
      await w.settle(t);
      final box = c.page.nodes.last.id;
      if (id == 'noted.sheet.insert') {
        // An empty one goes when it is left.
        await t.sendKeyEvent(LogicalKeyboardKey.digit5, character: '5');
        await t.pump();
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await w.settle(t);
      }
      c.select(null);
      w.canvas(t).focusCanvas();
      await w.settle(t);
      expect(c.editingId, isNull, reason: '$id: left');
      await _tabToStrip(t);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await w.settle(t);
      opened[id] = c.editingId == box;
      expect(c.selectedId, box, reason: id);
      w.canvas(t).focusCanvas();
      await w.settle(t);
      if (c.page.node(box) != null) c.delete(box);
      await w.settle(t);
    }
    await w.close(t);
    expect(opened, {
      'noted.code.insert': true,
      'noted.sheet.insert': true,
      'noted.flow.insert': true,
      'noted.plan.insert': false,
    });
  });

  testWidgets('a read-only page: no strip to stop on, and nothing in Insert is on', (t) async {
    final w = await ShellWorld.open(t);
    await w.addNote(t, 'n1', 'first note', at: const Bounds(60, 60, 300, 40));
    w.nb.current!.readOnly = true;
    await w.settle(t);
    final reached = await _tabToStrip(t);
    final registry = w.canvas(t).commands;
    final on = [
      for (final id in insertBoxTools)
        if (registry[id]?.enabled ?? false) id,
    ];
    await w.close(t);
    expect(reached, isFalse);
    expect(on, isEmpty);
  });

  // [insertBoxTools] is kept by hand: a new module must not be left out of it.
  test('every box type can be inserted from Edit › Insert', () {
    // Made otherwise: a note by its own command, a drawing by drawing, and the
    // steward's two from the binder's settings.
    const elsewhere = {'noted.note', 'noted.drawing', 'noted.steward', 'noted.steward.inbox'};
    final missing = [
      for (final m in buildModules().enabled)
        if (!elsewhere.contains(m.codec.typeId) && !insertBoxTools.any((id) => id.startsWith('${m.codec.typeId}.')))
          m.codec.typeId,
    ];
    expect(missing, isEmpty);
    expect(insertBoxTools, contains('canvas.insertNote'));
  });

  testWidgets('Edit › Insert has Note and the box commands of the toolbar', (t) async {
    final w = await ShellWorld.open(t);
    await t.tap(find.byKey(const ValueKey('menu-top-Edit')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-sub-Insert')));
    await t.pumpAndSettle();
    final missing = [
      for (final id in insertBoxTools)
        if (!isPlaceholderCommand(w.canvas(t).commands[id]!) && find.byKey(ValueKey('menu-$id')).evaluate().isEmpty) id,
    ];
    final note = find.descendant(of: find.byKey(const ValueKey('menu-canvas.insertNote')), matching: find.text('Note'));
    final notes = note.evaluate().length;
    await w.close(t);
    expect(missing, isEmpty);
    expect(notes, 1);
    final insert = tabbedToolbarLayout.tabs.firstWhere((tab) => tab.id == 'insert').groups.expand((g) => g);
    expect(insert, containsAll(insertBoxTools.skip(1)), reason: 'the toolbar has them all but Note');
  });

  testWidgets('a note added with keys only is open for typing, clear of the others', (t) async {
    final w = await ShellWorld.open(t);
    final c = w.nb.current!;
    await _insertByKeys(t, w, 'canvas.insertNote');
    final first = c.page.nodes.single as BoxRecord;
    final area = t.getSize(find.byKey(PageCanvas.overlayKey));
    final centre = w.canvas(t).view!.toScreen(first.bounds.rect.center);
    expect(c.editingId, first.id);
    expect(noteSelection(t), isNotNull, reason: 'the caret is in it');
    expect((centre - area.center(Offset.zero)).distance, lessThan(30));
    // Kept: an empty note goes when it is left.
    c.commit(first.id, const NoteCodec().decode(shellNote('x', 'one').data!.decode(), 1));
    await w.settle(t);

    // From inside a note: the caret moves to the new one.
    await _insertByKeys(t, w, 'canvas.insertNote');
    expect(c.page.nodes, hasLength(2));
    final second = c.page.nodes.last;
    final editing = c.editingId;
    final overlap = first.bounds.rect.overlaps(second.bounds!.rect);
    await w.close(t);
    expect(editing, second.id);
    expect(overlap, isFalse);
  });

  testWidgets('every box added from Insert is open, as Enter on it opens it', (t) async {
    late IncomingFile file;
    late ShellWorld w;
    final md = utf8.encode('# One\n\ntwo\n');
    importPicker = () async => [ImportSource('a.md', length: () async => md.length, read: () async => md)];
    final runner = importRunner;
    importRunner = <R>(R Function() work) async => work();
    FlutterSecureStorage.setMockInitialValues({});
    final access = appEncryptedAccess = EncryptedAccessService(
      currentPageId: () => w.nb.currentId,
      binderIdOfPage: (_) => null,
      binderTitle: (_) => null,
      searchScope: () => w.nb.searchScope(),
      disallowedBoxTypes: (id) => w.nb.disallowedBoxTypesFor(id),
      setCaptureExcluded: (_) async {},
      clipboard: SecureClipboard(platform: ClipboardPlatform.linux),
      platform: TargetPlatform.windows,
      web: false,
    );
    addTearDown(() {
      importPicker = pickImportSources;
      importRunner = runner;
      appEncryptedAccess = null;
    });
    w = await ShellWorld.open(
      t,
      picker: ({required imagesOnly}) async => [file],
      modules: (_) => buildModules(encryptedAccess: access, encryptedDerive: _derive),
    );
    final c = w.nb.current!;
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
    );
    // What has no editor on the page is selected: a file, and the boxes that are
    // edited in Focus view.
    const selectedOnly = {
      'noted.file.insert',
      'noted.plan.insert',
      'noted.map.insert',
      'noted.model.insert',
      'noted.photos.insert',
    };
    // A new chart gives its first choice of data the keyboard. Later it is edited
    // in Focus view, so Enter selects it.
    const opensOnceOnly = {'noted.visual.insert'};
    final wrong = <String>[];
    // Where the focus is, by the labels from the focused node up to the box.
    String at() {
      final labels = <String>[];
      for (var n = FocusManager.instance.primaryFocus; n != null; n = n.parent) {
        labels.add(n.debugLabel ?? '-');
        if (n.debugLabel == 'BoxHost content') return labels.join(' < ');
      }
      return labels.firstOrNull ?? 'none';
    }

    for (final id in insertBoxTools) {
      file = switch (id) {
        'noted.image.insert' => IncomingFile('a.png', png),
        _ => IncomingFile('a.txt', utf8.encode('alpha')),
      };
      w.canvas(t).focusCanvas();
      await w.settle(t);
      final before = {for (final n in c.page.nodes) n.id};
      await _insertByKeys(t, w, id);
      final ok = find.byKey(const ValueKey('import-ok'));
      final passphrase = find.byKey(const ValueKey('enc-passphrase'));
      for (var i = 0; i < 30 && c.page.nodes.every((n) => before.contains(n.id)); i++) {
        if (ok.evaluate().isNotEmpty) await t.tap(ok);
        if (passphrase.evaluate().isNotEmpty) {
          await t.enterText(passphrase, 'correct horse battery');
          await t.enterText(find.byKey(const ValueKey('enc-passphrase-confirm')), 'correct horse battery');
          await t.tap(find.byKey(const ValueKey('enc-ok')));
        }
        await w.settle(t);
      }
      await w.settle(t);
      final box = c.page.nodes.lastWhere((n) => !before.contains(n.id), orElse: () => fail('$id added nothing')).id;
      // A text file is read first.
      for (var i = 0; i < 20 && c.editingId != box && !selectedOnly.contains(id); i++) {
        await w.settle(t);
      }
      final added = at();
      if (c.selectedId != box) wrong.add('$id: not selected');
      final opens = c.editingId == box && added.endsWith('BoxHost content');
      if (opens == selectedOnly.contains(id)) wrong.add('$id: editing ${c.editingId == box}, focus $added');

      // The same after leaving it and Enter (an empty box goes when it is left).
      c.select(null);
      w.canvas(t).focusCanvas();
      await w.settle(t);
      if (c.page.node(box) == null) continue;
      for (var i = 0; i < 20 && c.selectedId != box; i++) {
        c.select(null);
        w.canvas(t).focusCanvas();
        for (var j = 0; j <= i; j++) {
          await _tabToStrip(t);
        }
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await w.settle(t);
      }
      if (c.selectedId != box) wrong.add('$id: Enter never reached it');
      if (at() != added && !opensOnceOnly.contains(id)) wrong.add('$id: $added, with Enter ${at()}');
      w.canvas(t).focusCanvas();
      await w.settle(t);
      if (c.page.node(box) != null) c.delete(box);
      await w.settle(t);
    }
    access.lockAllNow();
    await w.settle(t);
    await w.close(t);
    await t.pump(const Duration(seconds: 1));
    expect(wrong, isEmpty);
  });

  testWidgets('Edit › Insert › Table puts a table in the open note, and is off without one', (t) async {
    final w = await ShellWorld.open(t);
    await w.addNote(t, 'n1', 'first note', at: const Bounds(60, 60, 300, 40));
    Future<bool> tableItem() async {
      await t.tap(find.byKey(const ValueKey('menu-top-Edit')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('menu-sub-Insert')));
      await t.pumpAndSettle();
      return t.widget<MenuItemButton>(find.byKey(const ValueKey('menu-noted.note.insertTable'))).onPressed != null;
    }

    final without = await tableItem();
    for (var i = 0; i < 2; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
    }
    await w.editNote(t, 'n1');
    // By keys, as without a mouse.
    await _insertByKeys(t, w, 'noted.note.insertTable');
    final data = '${(w.nb.current!.page.node('n1')! as BoxRecord).data!.decode()}';
    final editing = w.nb.current!.editingId;
    await w.close(t);
    expect(without, isFalse);
    expect(data, contains('table'));
    expect(editing, 'n1');
  });

  testWidgets('a code block added with keys only is open for typing', (t) async {
    final w = await ShellWorld.open(t);
    await _insertByKeys(t, w, 'noted.code.insert');
    final c = w.nb.current!;
    final (editing, id) = (c.editingId, c.page.nodes.single.id);
    await w.close(t);
    expect(editing, id);
  });

  testWidgets('F11 on a selected note puts the caret in it, and Escape leads back out', (t) async {
    final w = await ShellWorld.open(t);
    await w.addNote(t, 'n1', 'first note', at: const Bounds(60, 60, 300, 40));
    final c = w.nb.current!..select('n1');
    w.canvas(t).focusCanvas();
    await w.settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.f11);
    await w.settle(t);
    final editing = c.editingId;
    await t.sendKeyEvent(LogicalKeyboardKey.backspace);
    await w.settle(t);
    final text = _textOf(w, 'n1');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await w.settle(t);
    final shown = c.focusViewId;
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await w.settle(t);
    final after = c.editingId;
    await w.close(t);
    expect(editing, 'n1');
    expect(text, 'first not');
    expect(shown, isNull);
    expect(after, isNull);
  });

  testWidgets('Focus view on a read-only page opens no editor', (t) async {
    final w = await ShellWorld.open(t);
    await w.addNote(t, 'n1', 'first note', at: const Bounds(60, 60, 300, 40));
    final c = w.nb.current!..readOnly = true;
    await w.settle(t);
    c.enterFocusView('n1');
    await w.settle(t);
    final editing = c.editingId;
    await w.close(t);
    expect(editing, isNull);
  });
}
