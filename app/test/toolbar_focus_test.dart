// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The keyboard after the toolbar and its More menu were used. The page title had
// the focus before: a click on the toolbar ends it, and the keys must go on
// reaching the page and the app.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/shell_world.dart';

void main() {
  final desktop = TargetPlatformVariant.only(TargetPlatform.windows);
  final more = find.byKey(const ValueKey('toolbar-more'));

  // A mouse: after a touch the toolbar wraps and has no More menu.
  Future<void> click(WidgetTester t, Finder f) async {
    await t.tap(f, kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
  }

  Future<ShellWorld> open(WidgetTester t, {bool title = true}) async {
    final w = await ShellWorld.open(t, size: const Size(900, 800));
    if (title) await click(t, find.byKey(const ValueKey('page-title-field')));
    await click(t, find.text('Insert'));
    return w;
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await t.pumpAndSettle();
  }

  for (final title in [true, false]) {
    final from = title ? 'the title' : 'the canvas';

    testWidgets('from $from: a box chosen in More is deleted by Delete', (t) async {
      final w = await open(t, title: title);
      await click(t, more);
      await click(t, find.byKey(const ValueKey('menu-noted.plan.insert')));
      final made = w.nb.current!.page.nodes.length;
      await press(t, LogicalKeyboardKey.delete);
      final left = w.nb.current!.page.nodes.length;
      await w.close(t);
      expect(made, 1);
      expect(left, 0);
    }, variant: desktop);

    testWidgets('from $from: a box with its own editor chosen in More has the caret', (t) async {
      final w = await open(t, title: title);
      await click(t, more);
      await click(t, find.byKey(const ValueKey('menu-noted.ai.insert')));
      final (made, editing) = (w.nb.current!.page.nodes.single.id, w.nb.current!.editingId);
      await w.close(t);
      expect(editing, made);
    }, variant: desktop);

    testWidgets('from $from: More closed without a choice leaves the keys working', (t) async {
      final w = await open(t, title: title);
      await click(t, more);
      await t.tapAt(const Offset(500, 700), kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      final closed = find.byKey(const ValueKey('menu-noted.plan.insert')).evaluate().isEmpty;
      // The canvas has the keyboard, but it came by itself: P picks the pen only
      // once the page was pressed (W-1).
      final focus = FocusManager.instance.primaryFocus?.debugLabel;
      await press(t, LogicalKeyboardKey.keyP);
      final unpressed = w.nb.tools.active?.id;
      await t.tapAt(const Offset(700, 600), kind: PointerDeviceKind.mouse, buttons: kMiddleMouseButton);
      await press(t, LogicalKeyboardKey.keyP);
      final tool = w.nb.tools.active?.id;
      await w.close(t);
      expect(closed, isTrue);
      expect(focus, 'PageCanvas');
      expect(unpressed, isNull);
      expect(tool, 'noted.drawing.pen');
    }, variant: desktop);
  }

  testWidgets('from the title: a box from a plain toolbar button is deleted by Delete', (t) async {
    final w = await open(t);
    await click(t, find.text('Draw'));
    await click(t, find.text('Insert'));
    w.canvas(t).commands.invoke('noted.flow.insert');
    await t.pumpAndSettle();
    await press(t, LogicalKeyboardKey.delete);
    final left = w.nb.current!.page.nodes.length;
    await w.close(t);
    expect(left, 0);
  }, variant: desktop);
}
