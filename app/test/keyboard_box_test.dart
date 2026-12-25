// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Writing on a page without a pointer: adding a box from the menu bar, opening
// one with Enter, and Focus view.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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
