// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A toolbar menu that leaves the focus in the box takes Escape first: the box
// would drop what is half typed in it.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';

void main() {
  late FocusNode editor;
  late List<KeyEvent> seen;

  setUp(() {
    seen = [];
    editor = FocusNode(
      onKeyEvent: (_, event) {
        if (event.logicalKey == LogicalKeyboardKey.escape) seen.add(event);
        return KeyEventResult.handled;
      },
    );
    addTearDown(editor.dispose);
  });

  Future<void> pump(WidgetTester t, CommandRegistry registry, ToolbarArrangement layout, {double width = 700}) async {
    addTearDown(registry.dispose);
    t.view.physicalSize = Size(width, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        home: Scaffold(
          body: Column(
            children: [
              CommandToolbar(registry: registry, layout: layout),
              Focus(focusNode: editor, child: const SizedBox(width: 50, height: 50)),
            ],
          ),
        ),
      ),
    );
    editor.requestFocus();
    await t.pump();
  }

  final entries = find.byWidgetPredicate((w) => w is PopupMenuEntry);

  // Escape held for a moment: the box sees none of it.
  Future<void> closesOnEscape(WidgetTester t) async {
    expect(entries, findsWidgets);
    expect(editor.hasPrimaryFocus, isTrue);
    await t.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(entries, findsNothing);
    await t.sendKeyRepeatEvent(LogicalKeyboardKey.escape);
    await t.sendKeyUpEvent(LogicalKeyboardKey.escape);
    expect(seen, isEmpty, reason: 'the editor must not see the Escape');
    expect(editor.hasPrimaryFocus, isTrue);

    // The next one is the box's.
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(seen.whereType<KeyDownEvent>(), hasLength(1));
  }

  CommandRegistry standIns(Iterable<String> ids) {
    final registry = CommandRegistry()
      ..registerAll([
        for (final id in ids.toSet())
          if (!toolbarPlaceholders.containsKey(id)) Command(id: id, label: id, icon: Icons.circle, invoke: () {}),
      ]);
    return registry..registerAll(placeholderCommands(registry));
  }

  testWidgets('Escape closes More in the Contextual toolbar', (t) async {
    const l = contextualToolbarLayout;
    final ids = [...l.leading, for (final s in l.sections) ...s.groups, ...l.trailing].expand((g) => g);
    await pump(t, standIns(ids), l);
    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    await closesOnEscape(t);
  });

  testWidgets('Escape closes More in the Tabs toolbar', (t) async {
    const l = tabbedToolbarLayout;
    final ids = [...l.leading, for (final s in l.tabs) ...s.groups, ...l.trailing].expand((g) => g);
    await pump(t, standIns(ids), l, width: 640);
    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    await closesOnEscape(t);
  });

  testWidgets("Escape closes a dropdown of the editor's own commands", (t) async {
    final registry = CommandRegistry()
      ..register(Command(id: 'a', label: 'Bold', icon: Icons.circle, invoke: () {}))
      ..register(Command(id: 'menu', label: 'Format', icon: Icons.numbers, whileEditing: true, menu: const ['a'], invoke: () {}));
    await pump(
      t,
      registry,
      const ContextualToolbarLayout(
        leading: [
          ['menu'],
        ],
        sections: [],
        trailing: [],
      ),
    );
    await t.tap(find.byTooltip('Format'));
    await t.pumpAndSettle();
    await closesOnEscape(t);
  });

  testWidgets('a choice in More leaves the focus in the box', (t) async {
    const l = contextualToolbarLayout;
    final ids = [...l.leading, for (final s in l.sections) ...s.groups, ...l.trailing].expand((g) => g);
    await pump(t, standIns(ids), l);
    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    await t.tap(find.byType(NotedMenuItem<String>).last);
    await t.pumpAndSettle();
    expect(entries, findsNothing);
    expect(editor.hasPrimaryFocus, isTrue);
  });

  testWidgets('a menu closed by a click leaves Escape to the box', (t) async {
    const l = contextualToolbarLayout;
    final ids = [...l.leading, for (final s in l.sections) ...s.groups, ...l.trailing].expand((g) => g);
    await pump(t, standIns(ids), l);
    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    await t.tapAt(const Offset(5, 850));
    await t.pumpAndSettle();
    expect(entries, findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(seen.whereType<KeyDownEvent>(), hasLength(1));
  });
}
