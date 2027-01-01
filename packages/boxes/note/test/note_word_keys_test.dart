// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Ctrl+Left, Ctrl+Shift+Left and Ctrl+Backspace go by words.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'note_editor_support.dart';

void main() {
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);

  testWidgets('Ctrl+Left goes to the start of the word before, past the spaces', (t) async {
    final p = NotePage(t);
    await p.pumpLines(['  alpha beta  gamma ']);
    for (final shift in [false, true]) {
      await p.edit([0], 20);
      for (final at in [14, 8, 2, 0]) {
        await p.key(LogicalKeyboardKey.arrowLeft, ctrl: true, shift: shift);
        expect(p.editor.selection!.end.offset, at);
        expect(p.editor.selection!.start.offset, shift ? 20 : at);
      }
    }
  }, variant: windows);

  testWidgets('two words selected with Ctrl+Shift+Left, or taken with Ctrl+Backspace', (t) async {
    final p = NotePage(t);
    await p.pumpLines(['alpha beta gamma']);
    await p.edit([0], 16);
    await p.key(LogicalKeyboardKey.arrowLeft, ctrl: true, shift: true);
    await p.key(LogicalKeyboardKey.arrowLeft, ctrl: true, shift: true);
    await p.key(LogicalKeyboardKey.backspace);
    expect(p.blocks.single.delta!.toPlainText(), 'alpha ');
    await p.key(LogicalKeyboardKey.backspace, ctrl: true);
    expect(p.blocks.single.delta!.toPlainText(), '');
  }, variant: windows);
}
