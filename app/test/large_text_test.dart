// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Details and the menu bar at twice the text size (a system setting): every
// label whole. At the usual size nothing changes its height.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/menu_bar.dart';

import 'support/shell_world.dart';

const _pageButtons = ['panel-background-dropdown', 'panel-app.page.settings', 'panel-canvas.fitAll'];
const _boxButtons = [
  'panel-canvas.bringToFront',
  'panel-canvas.bringForward',
  'panel-canvas.sendToBack',
  'panel-canvas.sendBackward',
  'panel-canvas.delete',
];
const _bar = ['menu-top-File', 'menu-top-Edit', 'menu-top-View', 'menu-top-Help', 'details-toggle'];

/// The labels of the widgets [keys] that are cut, in height or in width. A
/// label clipped by its button counts too.
List<String> _cut(WidgetTester t, List<String> keys) {
  final out = <String>[];
  for (final key in keys) {
    final button = find.byKey(ValueKey(key));
    expect(button, findsOneWidget, reason: key);
    final p = t.renderObject<RenderParagraph>(find.descendant(of: button, matching: find.byType(RichText)).first);
    final whole =
        !p.didExceedMaxLines &&
        p.size.height >= p.getMaxIntrinsicHeight(p.size.width) &&
        p.size.width >= p.getMinIntrinsicWidth(double.infinity).floorToDouble() &&
        (p.overflow != TextOverflow.ellipsis ||
            p.size.width >= p.getMaxIntrinsicWidth(double.infinity).floorToDouble()) &&
        t.getRect(button).height >= p.size.height;
    if (!whole) out.add('${p.text.toPlainText()} ${p.size}');
  }
  return out;
}

void main() {
  // The app's own font: the test font's letters are twice as wide.
  setUpAll(() async {
    final inter = FontLoader('Inter');
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      inter.addFont(rootBundle.load('assets/fonts/Inter/Inter-$weight.ttf'));
    }
    await inter.load();
  });

  Future<ShellWorld> open(WidgetTester t, double scale) async {
    t.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    return ShellWorld.open(t);
  }

  testWidgets('Details shows its labels whole at twice the text size', (t) async {
    final w = await open(t, 2);
    final page = _cut(t, _pageButtons);
    await w.addNote(t, 'n', 'note');
    w.nb.current!.select('n');
    await t.pumpAndSettle();
    final box = _cut(t, _boxButtons);
    await w.close(t);
    expect(page, isEmpty);
    expect(box, isEmpty);
  });

  testWidgets('the menu bar shows its words whole at twice the text size', (t) async {
    final w = await open(t, 2);
    final words = _cut(t, _bar);
    final bar = t.getRect(find.byType(AppMenuBar));
    final outside = [
      for (final key in _bar)
        if (!bar.contains(t.getRect(find.byKey(ValueKey(key))).topLeft) ||
            t.getRect(find.byKey(ValueKey(key))).bottom > bar.bottom)
          key,
    ];
    await w.close(t);
    expect(words, isEmpty);
    expect(outside, isEmpty);
  });

  testWidgets('menus and shortcuts stay inside a narrow window at twice the text size', (t) async {
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final w = await ShellWorld.open(t, size: const Size(390, 900));
    await t.tap(find.byKey(const ValueKey('menu-top-File')));
    await t.pumpAndSettle();
    List<String> outside(Finder texts) => [
      for (final e in texts.evaluate())
        if (e.renderObject case final RenderParagraph p)
          if (p.localToGlobal(Offset.zero) & p.size case final r)
            if (r.left < 0 || r.right > 390) '${p.text.toPlainText()} $r',
    ];
    final menu = outside(find.descendant(of: find.byType(MenuItemButton), matching: find.byType(RichText)));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-top-Help')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-app.help.shortcuts')));
    await t.pumpAndSettle();
    final list = find.byKey(const ValueKey('shortcuts-list'));
    final broken = [
      for (final e in find.descendant(of: list, matching: find.byType(RichText)).evaluate())
        if (e.renderObject case final RenderParagraph p)
          if (p.size.width + 0.5 < p.getMinIntrinsicWidth(double.infinity)) p.text.toPlainText(),
    ];
    final keys = outside(find.descendant(of: list, matching: find.byType(RichText)));
    await w.close(t);
    expect(menu, isEmpty);
    expect(keys, isEmpty);
    expect(broken, isEmpty, reason: 'words broken in two');
  });

  testWidgets('at the usual text size the bar and the buttons keep their height', (t) async {
    final w = await open(t, 1);
    double height(String key) => t.getSize(find.byKey(ValueKey(key))).height;
    final bar = t.getSize(find.byType(AppMenuBar)).height;
    final bars = {for (final k in _bar) k: height(k)};
    final page = {for (final k in _pageButtons) k: height(k)};
    await w.addNote(t, 'n', 'note');
    w.nb.current!.select('n');
    await t.pumpAndSettle();
    final box = {for (final k in _boxButtons.take(4)) k: height(k)};
    final front = t.getRect(find.byKey(ValueKey(_boxButtons[0])));
    final forward = t.getRect(find.byKey(ValueKey(_boxButtons[1])));
    await w.close(t);
    expect(bar, menuBarHeight);
    expect(bars.values, everyElement(menuBarHeight - 8), reason: '$bars');
    expect({...page, ...box}.values, everyElement(32.0), reason: '$page $box');
    expect(forward.top, front.top, reason: 'two columns');
  });
}
