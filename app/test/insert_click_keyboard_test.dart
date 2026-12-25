// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A click on empty canvas starts a note that has the keyboard, wherever the
// keyboard was.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';
import 'support/typing.dart';

// The open window.
class _World {
  _World(this.w);

  final ShellWorld w;

  CanvasController get c => w.nb.current!;
  Set<String?> get ids => {for (final n in c.page.nodes) n.id};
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

final Finder _title = find.byKey(const ValueKey('page-title-field'));

String? _keyboardBox() =>
    FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<BoxHost>()?.node.id;

void main() {
  for (final from in ['title', 'find', 'note', 'nothing']) {
    testWidgets('from $from: a click on empty canvas, the new note gets what is typed', (t) async {
      final s = await _open(t, note: from == 'note');
      if (from == 'title') {
        await t.tap(_title);
        await t.pump();
        await typeText(t, 'Gro');
      }
      if (from == 'find') {
        s.w.canvas(t).openFind();
        await pumpFrames(t);
        await typeText(t, 'ab');
      }
      final before = s.ids;
      await t.tapAt(s.w.canvasOrigin(t) + s.w.canvas(t).view!.toScreen(const Offset(150, 400)));
      await pumpFrames(t);
      final made = s.ids.difference(before);
      expect(made, hasLength(1));
      expect(_keyboardBox(), made.single);
      await typeText(t, 'typed');
      await pumpFrames(t);
      s.c.commitOpenEditors();
      expect((s.c.page.node(made.single!) as BoxRecord).snapshotText, contains('typed'));
      await s.w.close(t);
    });
  }
}
