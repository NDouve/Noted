// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A box the user inserts takes the keyboard from the box edited before: its
// editor gets it if it opens one, else the canvas with the box selected.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';
import 'support/typing.dart';

Future<void> _frames(WidgetTester t, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 50));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  }
}

// A page with the note "n" being edited.
Future<ShellWorld> _editing(WidgetTester t) async {
  final w = await ShellWorld.open(t);
  await w.addNote(t, 'n', 'NOTE');
  await w.editNote(t, 'n');
  expect(w.nb.current!.editingId, 'n');
  await _frames(t);
  return w;
}

// The box the keyboard is in, null if it is in none.
String? _keyboardBox() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<BoxHost>()?.node.id;

Set<String?> _ids(CanvasController c) => {for (final n in c.page.nodes) n.id};

// The keyboard left the note: it is in box [id], or in no box with the canvas
// (not a bare focus scope) holding it.
void _left(CanvasController c, String id) {
  expect(c.selectedId, id);
  expect(c.editingId, anyOf(isNull, id), reason: 'the note ended its editing');
  expect(_keyboardBox(), anyOf(isNull, id), reason: 'typing does not reach the note');
  expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
}

// Invokes [command] from the toolbar's Insert tab, as a click would.
Future<String?> _insert(WidgetTester t, ShellWorld w, String command) async {
  final c = w.nb.current!;
  final before = _ids(c);
  await t.tap(find.byKey(CommandToolbar.tabKey('insert')));
  await t.pump();
  final button = find.byKey(ValueKey(command));
  if (button.evaluate().isNotEmpty) {
    await t.tap(button);
  } else {
    w.canvas(t).commands.invoke(command);
  }
  await _frames(t);
  // A new file is written, and the encrypted box asks for a first passphrase,
  // before anything is inserted.
  final asks = find.byKey(const ValueKey('enc-passphrase'));
  for (var i = 0; i < 40 && _ids(c).length == before.length && asks.evaluate().isEmpty; i++) {
    await _frames(t, 2);
  }
  if (asks.evaluate().isNotEmpty) {
    await t.enterText(find.byKey(const ValueKey('enc-passphrase')), 'correct horse battery');
    await t.enterText(find.byKey(const ValueKey('enc-passphrase-confirm')), 'correct horse battery');
    await t.tap(find.byKey(const ValueKey('enc-ok')));
    for (var i = 0; i < 40 && _ids(c).length == before.length; i++) {
      await _frames(t, 2);
    }
  }
  // The frames after the insert, in which the editor mounts or does not.
  await _frames(t);
  return _ids(c).difference(before).singleOrNull;
}

String _saved(CanvasController c, String id) => (c.page.node(id) as BoxRecord).snapshotText;

void main() {
  for (final command in [
    'noted.textfile.new',
    'noted.code.insert',
    'noted.sheet.insert',
    'noted.collection.insert',
    'noted.ai.insert',
    'noted.ai.insertDecisionLog',
    'noted.photos.insert',
    'noted.flow.insert',
    'noted.map.insert',
    'noted.plan.insert',
  ]) {
    testWidgets('$command while a note is edited: the keyboard leaves the note', (t) async {
      final w = await _editing(t);
      final c = w.nb.current!;
      // Not every branch has every module.
      if (w.canvas(t).commands[command] == null) {
        markTestSkipped('no $command here');
        await w.close(t);
        return;
      }
      final id = await _insert(t, w, command);
      expect(id, isNotNull);
      _left(c, id!);
      // Typed wherever something takes text: the old note would.
      if (t.testTextInput.hasAnyClients) await typeText(t, 'KEYS');
      expect(_saved(c, 'n'), 'NOTE');
      await w.close(t);
    });
  }

  testWidgets('New text file, then Code block: each new editor has the keyboard', (t) async {
    final w = await _editing(t);
    final c = w.nb.current!;
    for (final command in ['noted.textfile.new', 'noted.code.insert']) {
      final id = (await _insert(t, w, command))!;
      expect(c.editingId, id);
      expect(_keyboardBox(), id);
      expect(t.testTextInput.hasAnyClients, isTrue);
      expect(_saved(c, 'n'), 'NOTE');
    }
    await w.close(t);
  });

  testWidgets('a click on empty canvas still starts a note that takes the keyboard', (t) async {
    final w = await _editing(t);
    final c = w.nb.current!;
    final before = _ids(c);
    await t.tapAt(w.canvasOrigin(t) + w.canvas(t).view!.toScreen(const Offset(150, 400)));
    await _frames(t);
    final id = _ids(c).difference(before).single!;
    expect(c.editingId, id);
    expect(_keyboardBox(), id);
    await w.close(t);
  });

  testWidgets('a pasted file takes the keyboard, and Undo takes it off again', (t) async {
    final w = await _editing(t);
    final c = w.nb.current!;
    final before = _ids(c);
    await t.runAsync(() => w.canvas(t).insertFiles([IncomingFile('a.txt', Uint8List.fromList('a'.codeUnits))]));
    await _frames(t);
    final id = _ids(c).difference(before).single!;
    _left(c, id);
    c.undo();
    await _frames(t);
    expect(c.page.node(id), isNull);
    expect(_saved(c, 'n'), 'NOTE');
    await w.close(t);
  });

  testWidgets('a box a steward or a sync inserts takes no keyboard', (t) async {
    final w = await _editing(t);
    final c = w.nb.current!;
    c.insertBox(shellNote('s', 'steward', at: const Bounds(100, 300, 300, 40)));
    await _frames(t);
    expect(c.editingId, 'n');
    expect(_keyboardBox(), 'n');
    // Selected later by the user's own means, it is no longer new.
    c.applyExternal(c.page.insertNode(shellNote('m', 'synced', at: const Bounds(100, 500, 300, 40))));
    await _frames(t);
    expect(_keyboardBox(), 'n');
    c.select('s');
    await _frames(t);
    expect(_keyboardBox(), 'n');
    await w.close(t);
  });
}
