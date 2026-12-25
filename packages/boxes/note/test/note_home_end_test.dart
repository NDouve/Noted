// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Home and End stay in the caret's line.

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'note_editor_support.dart';

void main() {
  const home = LogicalKeyboardKey.home;
  const end = LogicalKeyboardKey.end;

  Future<NotePage> note(WidgetTester t) async {
    final p = NotePage(t);
    await p.pump([
      block('paragraph', text: 'one'),
      block('bulleted_list', text: 'two'),
      block('divider'),
      tableBlock([
        ['Tap', 'Sink'],
      ]),
      block('paragraph', text: 'last'),
    ]);
    await p.edit();
    return p;
  }

  for (final (key, from, to) in [
    (end, ([0], 3), ([0], 3)),
    (end, ([0], 1), ([0], 3)),
    (home, ([1], 0), ([1], 0)),
    (home, ([1], 2), ([1], 0)),
    (end, ([1], 3), ([1], 3)),
    (home, ([2], 0), ([2], 0)),
    (end, ([2], 1), ([2], 1)),
    (end, ([3, 0, 0], 3), ([3, 0, 0], 3)),
    (home, ([3, 1, 0], 0), ([3, 1, 0], 0)),
    (home, ([4], 0), ([4], 0)),
  ]) {
    testWidgets('${key.keyLabel} at ${from.$1} ${from.$2} stays in the line', (t) async {
      final p = await note(t);
      await p.caret(from.$1, from.$2);
      await p.key(key);
      expect(p.editor.selection, Selection.collapsed(Position(path: to.$1, offset: to.$2)));
    }, variant: onWindows);
  }

  testWidgets('with text selected Home and End go to the ends of the line the caret is in', (t) async {
    final p = await note(t);
    p.editor.selection = Selection(start: Position(path: [0], offset: 1), end: Position(path: [1], offset: 1));
    await p.frames();
    await p.key(end);
    expect(p.editor.selection, Selection.collapsed(Position(path: [1], offset: 3)));
    p.editor.selection = Selection(start: Position(path: [1], offset: 1), end: Position(path: [0], offset: 1));
    await p.frames();
    await p.key(home);
    expect(p.editor.selection, Selection.collapsed(Position(path: [0])));
  }, variant: onWindows);
}
