// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A right-click on an idle note opens the box's menu (decisions 0168, 0173),
// also when the note stays an editor because the light view can't draw it.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'note_editor_support.dart';

void main() {
  Future<void> rightClick(NotePage p, Offset at) async {
    final g = await p.t.startGesture(at, kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await p.t.pump(const Duration(milliseconds: 150));
    await g.up();
    await p.frames();
  }

  for (final (what, blocks) in [
    ('plain text', [block('paragraph', text: 'outer')]),
    ('a nested list', [
      block('bulleted_list', text: 'outer', children: [block('bulleted_list', text: 'inner')]),
    ]),
    ('a table', [
      block('paragraph', text: 'outer'),
      tableBlock([
        ['Tap', 'Sink'],
      ]),
    ]),
  ]) {
    for (final used in [false, true]) {
      testWidgets('a right-click on an idle note with $what opens its menu${used ? ', after an edit' : ''}', (t) async {
        final p = NotePage(t);
        await p.pump(blocks);
        if (used) {
          await p.edit();
          await LateEngine(t).type('x');
          await p.key(LogicalKeyboardKey.escape);
          expect(p.c.editingId, isNull);
        }
        final before = p.stored;
        await rightClick(p, p.at(40, 14));
        expect(find.text('Delete box'), findsWidgets);
        expect(p.c.editingId, isNull);
        expect(p.stored, before);
      }, variant: onWindows);
    }
  }
}
