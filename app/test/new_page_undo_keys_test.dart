// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart' show BoxRecord;

import 'support/shell_world.dart';

// A new page starts with its title focused, so when the first note is removed
// under the keyboard the focus had no canvas to go back to (N-15).
void main() {
  testWidgets('on a new page, Ctrl+Z until the first note is gone and then Ctrl+Y bring its content back', (t) async {
    final w = await ShellWorld.open(t);
    await w.run(t, () => w.nb.createPage(focusTitle: true));
    await w.settle(t);
    final c = w.nb.current!;
    Future<void> frames() async {
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> ctrl(LogicalKeyboardKey k) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(k);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await frames();
    }

    await t.tapAt(w.canvasOrigin(t) + const Offset(300, 300));
    await frames();
    final editor = (t.widget(noteEditorFinder) as dynamic).editorState;
    final change = editor.transaction;
    change.insertNode([0], editor.getNodeAtPath([0]).deepCopy());
    await (editor.apply(change) as Future<void>);
    await frames();
    final written = (c.page.nodes.single as BoxRecord).data!.text;

    for (var i = 0; i < 4 && c.page.nodes.isNotEmpty; i++) {
      await ctrl(LogicalKeyboardKey.keyZ);
    }
    expect(c.page.nodes, isEmpty);
    await ctrl(LogicalKeyboardKey.keyY);
    expect(c.page.nodes, hasLength(1), reason: 'the canvas has the keyboard');
    await ctrl(LogicalKeyboardKey.keyY);
    expect((c.page.nodes.single as BoxRecord).data!.text, written);
    await w.close(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
