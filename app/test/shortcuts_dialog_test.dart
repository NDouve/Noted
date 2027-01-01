// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/shell_world.dart';

void main() {
  final list = find.byKey(const ValueKey('shortcuts-list'));

  Future<ShellWorld> open(WidgetTester t) async {
    final w = await ShellWorld.open(t, size: const Size(1400, 700));
    await t.tap(find.byKey(const ValueKey('menu-top-Help')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-app.help.shortcuts')));
    await t.pumpAndSettle();
    expect(list, findsOneWidget);
    return w;
  }

  ScrollPosition position(WidgetTester t) =>
      t.state<ScrollableState>(find.descendant(of: list, matching: find.byType(Scrollable)).first).position;

  testWidgets('the shortcuts list moves with the keyboard and shows that there is more', (t) async {
    final w = await open(t);
    final at = position(t);
    expect(at.maxScrollExtent, greaterThan(0), reason: 'there is more than fits');
    final moved = <String, double>{};
    for (final (name, key) in [
      ('down', LogicalKeyboardKey.arrowDown),
      ('page down', LogicalKeyboardKey.pageDown),
      ('end', LogicalKeyboardKey.end),
      ('page up', LogicalKeyboardKey.pageUp),
      ('home', LogicalKeyboardKey.home),
    ]) {
      await t.sendKeyEvent(key);
      await t.pumpAndSettle();
      moved[name] = position(t).pixels;
    }
    final bars = t.widgetList<Scrollbar>(find.ancestor(of: list, matching: find.byType(Scrollbar)));
    final shown = bars.any((b) => b.thumbVisibility ?? false);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    final closed = list.evaluate().isEmpty;
    await w.close(t);
    expect(moved['down'], greaterThan(0));
    expect(moved['page down'], greaterThan(moved['down']!));
    expect(moved['end'], at.maxScrollExtent);
    expect(moved['page up'], lessThan(moved['end']!));
    expect(moved['home'], 0);
    expect(shown, isTrue);
    expect(closed, isTrue);
  });

  testWidgets('the app\'s own keys come first, then the ones that reach menus and boxes', (t) async {
    final w = await open(t);
    double? top(String label) {
      final found = find.descendant(of: list, matching: find.text(label));
      return found.evaluate().isEmpty ? null : t.getTopLeft(found.first).dy;
    }

    final tops = [for (final l in ['New page', 'Search all pages', 'Menu bar', 'Undo']) top(l)];
    final keys = [
      for (final k in ['F10', 'Shift+F10', 'Enter', 'Ctrl+Shift+Space'])
        if (find.descendant(of: list, matching: find.text(k)).evaluate().isEmpty) k,
    ];
    final searches = find.descendant(of: list, matching: find.text('Search all pages')).evaluate().length;
    await w.close(t);
    expect(tops, everyElement(isNotNull));
    expect(tops.cast<double>(), orderedEquals([...tops.cast<double>()]..sort()));
    expect(keys, isEmpty, reason: 'missing');
    expect(searches, 1);
  });
}
