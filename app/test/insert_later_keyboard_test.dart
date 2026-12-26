// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An insert that ends later hands the keyboard over only if the user is still
// where they were when it started. A paste and an import stand for the ones
// that wait.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';
import 'support/typing.dart';

final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

IncomingFile _file(String name, [List<int> bytes = const [97]]) => IncomingFile(name, Uint8List.fromList(bytes));

// The open window.
class _World {
  _World(this.w);

  final ShellWorld w;

  CanvasController get c => w.nb.current!;
  Set<String?> get ids => {for (final n in c.page.nodes) n.id};
  String saved(String id) => (c.page.node(id) as BoxRecord).snapshotText;

  // Runs [command] as its button does.
  Future<void> start(WidgetTester t, String command) async {
    unawaited(w.canvas(t).commands.invoke(command));
    await t.pump();
  }
}

Future<_World> _open(WidgetTester t, {bool note = true}) async {
  final w = await ShellWorld.open(t);
  final world = _World(w);
  if (note) {
    await w.addNote(t, 'n', 'NOTE');
    await w.editNote(t, 'n');
    expect(world.c.editingId, 'n');
    await pumpFrames(t);
  }
  return world;
}

// Gives [paste] real time and frames until it has ended. Awaiting it alone hangs when the disk
// takes longer than the frames pumped before: nothing pumps any more.
Future<void> _ended(WidgetTester t, Future<void> paste) async {
  var ended = false;
  unawaited(paste.whenComplete(() => ended = true));
  for (var i = 0; !ended && i < 100; i++) {
    await pumpFrames(t);
  }
  expect(ended, isTrue, reason: 'the paste ends');
  await pumpFrames(t);
}

final Finder _title = find.byKey(const ValueKey('page-title-field'));

String _fieldText(WidgetTester t, Finder field) =>
    t.widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText))).controller.text;

String? _keyboardBox() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<BoxHost>()?.node.id;

void main() {
  testWidgets('a paste that ends while the page title is typed leaves the title the keyboard', (t) async {
    final s = await _open(t, note: false);
    await t.tap(_title);
    await t.pump();
    final before = s.ids;
    // Real time doesn't pass until the pump below: the paste waits meanwhile.
    final paste = s.w.canvas(t).insertFiles([_file('a.txt')]);
    await typeText(t, 'Gro');
    final typed = _fieldText(t, _title);
    expect(s.ids, before);
    await _ended(t, paste);
    expect(s.ids.difference(before), hasLength(1));
    await typeText(t, 'e');
    expect(_fieldText(t, _title).length, typed.length + 1);
    expect(s.c.page.meta.title, 'Alpha', reason: 'a half typed title was committed');
    await s.w.close(t);
  });

  testWidgets('a paste that ends while the find bar is typed in leaves it the keyboard', (t) async {
    final s = await _open(t, note: false);
    s.w.canvas(t).openFind();
    await pumpFrames(t);
    final field = find.byKey(const ValueKey('find-field'));
    final before = s.ids;
    final paste = s.w.canvas(t).insertFiles([_file('a.txt')]);
    await typeText(t, 'ab');
    expect(s.ids, before);
    await _ended(t, paste);
    expect(s.ids.difference(before), hasLength(1));
    await typeText(t, 'c');
    expect(_fieldText(t, field), 'abc');
    await s.w.close(t);
  });

  testWidgets('an import whose last file gives no box still takes the keyboard', (t) async {
    final s = await _open(t);
    final target = s.w.canvas(t).captureImportTarget(null)!;
    await t.runAsync(
      () => s.w.canvas(t).insertImportInto(target, [_file('a.png', _png), _file('b.png', [1, 2, 3])], module: 'noted.image'),
    );
    await pumpFrames(t);
    expect(s.c.editingId, isNull, reason: 'the new box is selected, the note still has the keys');
    expect(_keyboardBox(), isNot('n'));
    await s.w.close(t);
  });

  testWidgets('a paste whose last file cannot be stored still takes the keyboard', (t) async {
    final s = await _open(t);
    final before = s.ids;
    await t.runAsync(() => s.w.canvas(t).insertFiles([_file('a.png', _png), _file('b.png', [1, 2, 3])]));
    await pumpFrames(t);
    expect(s.ids.difference(before), isNotEmpty);
    expect(s.c.editingId, isNull);
    expect(_keyboardBox(), isNot('n'));
    await s.w.close(t);
  });

  testWidgets('each new editor gets what is typed next', (t) async {
    final s = await _open(t);
    for (final command in ['noted.textfile.new', 'noted.code.insert']) {
      final before = s.ids;
      await s.start(t, command);
      for (var i = 0; i < 40 && s.ids.length == before.length; i++) {
        await pumpFrames(t, 2);
      }
      await pumpFrames(t);
      final id = s.ids.difference(before).single!;
      expect(_keyboardBox(), id);
      await typeText(t, 'KEYS');
      // A text file saves when its editor is left.
      FocusManager.instance.primaryFocus!.unfocus();
      await pumpFrames(t);
      expect(s.saved(id), contains('KEYS'), reason: command);
      expect(s.saved('n'), 'NOTE');
    }
    await s.w.close(t);
  });

  testWidgets('the title typed in before a new text file has its editor keeps the keyboard', (t) async {
    final s = await _open(t);
    final before = s.ids;
    await s.start(t, 'noted.textfile.new');
    await t.tap(_title);
    await t.pump();
    await typeText(t, 'Gro');
    final typed = _fieldText(t, _title);
    for (var i = 0; i < 40 && s.ids.length == before.length; i++) {
      await pumpFrames(t, 2);
    }
    await pumpFrames(t);
    expect(s.ids.length, before.length + 1);
    await typeText(t, 'w');
    expect(_fieldText(t, _title).length, typed.length + 1);
    expect(s.c.page.meta.title, 'Alpha', reason: 'a half typed title was committed');
    await s.w.close(t);
  });

  testWidgets('the title typed in while a new text file is read keeps the keyboard', (t) async {
    final s = await _open(t);
    final before = s.ids;
    await s.start(t, 'noted.textfile.new');
    // Up to the insert and no further: its editor is built after the file.
    for (var i = 0; i < 400 && s.ids.length == before.length; i++) {
      // no-fixed-wait: one turn of a poll on the insert, which must not be pumped past.
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      if (s.ids.length == before.length) await t.pump();
    }
    expect(s.ids.length, before.length + 1);
    await t.tap(_title);
    await t.pump();
    await typeText(t, 'Gro');
    final typed = _fieldText(t, _title);
    await pumpFrames(t, 20);
    await typeText(t, 'w');
    expect(_fieldText(t, _title).length, typed.length + 1);
    expect(s.c.page.meta.title, 'Alpha', reason: 'a half typed title was committed');
    await s.w.close(t);
  });

  testWidgets('with a pen active an insert still gives the new editor the keyboard', (t) async {
    final s = await _open(t);
    await s.start(t, 'noted.drawing.pen');
    await pumpFrames(t);
    expect(s.w.canvas(t).widget.tools?.active, isNotNull);
    final before = s.ids;
    await s.start(t, 'noted.code.insert');
    await pumpFrames(t);
    final id = s.ids.difference(before).single!;
    expect(_keyboardBox(), id);
    await typeText(t, 'KEYS');
    expect(s.saved(id), contains('KEYS'));
    expect(s.saved('n'), 'NOTE');
    await s.w.close(t);
  });
}
