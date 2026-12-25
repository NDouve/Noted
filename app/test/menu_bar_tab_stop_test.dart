// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/shell_world.dart';

void main() {
  for (final back in [false, true]) {
    testWidgets('${back ? 'Shift+Tab' : 'Tab'} goes round the window and never stops on the menu bar', (t) async {
      final w = await ShellWorld.open(t);
      final seen = <FocusNode>[];
      String? stuck;
      var round = false;
      for (var i = 0; i < 40 && !round && stuck == null; i++) {
        if (back) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        if (back) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await t.pumpAndSettle();
        final f = FocusManager.instance.primaryFocus!;
        if (w.bar(t).hasFocus || (seen.isNotEmpty && identical(seen.last, f))) {
          stuck = 'stop ${i + 1}: "${f.debugLabel}"';
        } else if (seen.isNotEmpty && identical(seen.first, f)) {
          round = true;
        }
        seen.add(f);
      }
      await w.close(t);
      expect(stuck, isNull);
      expect(round, isTrue, reason: 'the first stop came round again');
    });
  }

  testWidgets('F10 still enters the bar, and Escape leads back to the page', (t) async {
    final w = await ShellWorld.open(t);
    w.canvas(t).focusCanvas();
    await t.pump();
    final origin = FocusManager.instance.primaryFocus;
    await t.sendKeyEvent(LogicalKeyboardKey.f10);
    await t.pumpAndSettle();
    final entered = w.bar(t).hasFocus;
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    final after = FocusManager.instance.primaryFocus;
    await w.close(t);
    expect(entered, isTrue);
    expect(after, same(origin));
  });
}
