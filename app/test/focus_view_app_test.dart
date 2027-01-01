// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Focus view in the app window: the sidebar, the title and the panels go
// offstage and come back as they were, and the menus and keys reach it.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/shortcuts_dialog.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'support/shell_world.dart';

void main() {
  final strip = find.byKey(PageCanvas.focusStripKey);
  final search = find.byKey(const ValueKey('search-field'));

  Finder titleOf(ShellWorld w) => find.descendant(
    of: find.byKey(ValueKey('title-${w.first}'), skipOffstage: false),
    matching: find.byType(EditableText, skipOffstage: false),
    skipOffstage: false,
  );

  Rect area(WidgetTester t) => t.getRect(find.byKey(PageCanvas.overlayKey));

  for (final (name, size) in [
    ('wide', const Size(1280, 800)),
    ('phone', const Size(420, 800)),
  ]) {
    testWidgets(
      'the sidebar and the title go and come back with a half-typed title, $name',
      (t) async {
        final w = await ShellWorld.open(t, size: size);
        await w.addNote(t, 'a', 'alpha');
        await t.pump();
        final before = area(t);
        final title = titleOf(w);
        await t.tap(title);
        await t.pump();
        await t.enterText(title, 'Half ty');
        final state = t.state(title);
        final c = w.nb.current!;
        expect(c.enterFocusView('a'), isTrue);
        await t.pump();
        await t.pump();
        expect(strip, findsOneWidget);
        expect(search, findsNothing);
        expect(titleOf(w).hitTestable(), findsNothing);
        expect(state.mounted, isTrue);
        expect(
          (state as EditableTextState).widget.focusNode.hasFocus,
          isFalse,
          reason: 'a hidden field takes no keys',
        );
        expect(area(t).width, size.width);
        expect(area(t).height, greaterThan(before.height));
        await t.sendKeyEvent(LogicalKeyboardKey.f11);
        await t.pump();
        expect(c.focusViewId, isNull);
        expect(t.state(titleOf(w)), same(state));
        expect(state.currentTextEditingValue.text, 'Half ty');
        expect(area(t), before);
        if (name == 'wide') expect(search, findsOneWidget);
        await w.close(t);
      },
    );
  }

  testWidgets(
    'F11 while typing in a note, the View menu, and the shortcuts list',
    (t) async {
      final w = await ShellWorld.open(t);
      await w.addNote(t, 'a', 'alpha');
      await w.editNote(t, 'a');
      final caret = noteSelection(t);
      final c = w.nb.current!;
      await t.sendKeyEvent(LogicalKeyboardKey.f11);
      await t.pump();
      expect(c.focusViewId, 'a');
      expect(noteSelection(t), caret);
      expect(c.editingId, 'a');

      await t.tap(find.byKey(const ValueKey('menu-top-View')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('menu-canvas.focusView')));
      await t.pumpAndSettle();
      expect(c.focusViewId, isNull, reason: 'the checked item leaves it');
      expect(noteSelection(t), caret);

      expect(
        shortcutRows([w.canvas(t).commands]),
        contains(('Focus view', 'F11')),
      );
      await w.close(t);
    },
  );

  testWidgets('Ctrl+Shift+F shows the search field: it leaves Focus view', (
    t,
  ) async {
    final w = await ShellWorld.open(t);
    await w.addNote(t, 'a', 'alpha');
    final c = w.nb.current!..enterFocusView('a');
    await t.pump();
    expect(search, findsNothing);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await w.settle(t);
    expect(c.focusViewId, isNull);
    expect(t.widget<TextField>(search).focusNode!.hasFocus, isTrue);
    await w.close(t);
  });

  testWidgets(
    'another page ends it, and the page comes back in the normal view',
    (t) async {
      final w = await ShellWorld.open(t);
      await w.addNote(t, 'a', 'alpha');
      w.nb.current!.enterFocusView('a');
      await t.pump();
      await w.openPage(t, w.second);
      expect(strip, findsNothing);
      expect(search, findsOneWidget);
      await w.openPage(t, w.first);
      expect(w.nb.current!.focusViewId, isNull);
      expect(strip, findsNothing);
      await w.close(t);
    },
  );
}
