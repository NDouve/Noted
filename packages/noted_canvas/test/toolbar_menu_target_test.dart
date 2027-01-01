// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A toolbar menu (More, or a button's dropdown) acts only on the box and page
// it was opened for.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'context_menu_world.dart' show TModule, tbox, tpage;

void main() {
  const at = Bounds(100, 100, 200, 60), other = Bounds(100, 300, 200, 60);
  NotedPage page(List<CanvasNode> nodes, [String id = 'p']) => tpage(nodes, id: id);
  BoxRecord a([String text = 'alpha']) => tbox('a', 'test.text', at, text);
  BoxRecord b() => tbox('b', 'test.text', other, 'bravo');

  final modules = ModuleRegistry()..register(const TModule('test.text'), alwaysOn: true, isDefault: true);
  late List<String?> acted;
  late CanvasController c;
  // Whether the canvas said that a toolbar menu is open, as each entry ran.
  late List<bool> saidOpen;
  PageCanvasState canvas(WidgetTester t) => t.state(find.byType(PageCanvas));

  Future<void> pump(WidgetTester t, List<String> row, double width) async {
    t.view.physicalSize = Size(width, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageCanvas(
            key: const ValueKey('canvas'),
            controller: c,
            toolbar: ContextualToolbarLayout(
              leading: const [],
              sections: [ContextualSection(id: 'insert', groups: [row])],
              trailing: const [],
            ),
            extraCommands: () => [
              for (var i = 0; i < 12; i++)
                Command(id: 't.$i', label: 'Act $i', icon: Icons.star, invoke: () {
                  acted.add(c.selectedId);
                  saidOpen.add(canvas(t).toolbarMenuOpen.value);
                }),
              Command(id: 't.drop', label: 'Drop', icon: Icons.list, menu: const ['t.0'], invoke: () {}),
            ],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  // Each way to open a menu and choose its entry.
  final menus = <String, (List<String>, double, Finder, String)>{
    'More': ([for (var i = 0; i < 12; i++) 't.$i'], 300, find.byTooltip('More'), 'Act 11'),
    'a dropdown': (['t.drop'], 600, find.byTooltip('Drop'), 'Act 0'),
  };

  // What happens while the menu is open, and whether the entry then acts.
  final changes = <String, (Future<void> Function(WidgetTester, List<String>, double), bool)>{
    'nothing changes': ((t, row, w) async {}, true),
    'a sync replaces the selected box': (
      (t, row, w) async => c.applyExternal(page([a('newer'), b()]), save: false),
      true,
    ),
    'a sync deletes the selected box': ((t, row, w) async => c.applyExternal(page([b()]), save: false), false),
    'another box is selected': ((t, row, w) async => c.select('b'), false),
    'another page opens': (
      (t, row, w) async {
        c = CanvasController(page([a(), b()], 'q'), modules)..select('a');
        await pump(t, row, w);
      },
      false,
    ),
  };

  for (final MapEntry(key: menu, value: (row, width, button, entry)) in menus.entries) {
    for (final MapEntry(key: change, value: (run, acts)) in changes.entries) {
      testWidgets('$menu: $change, the entry ${acts ? 'acts' : 'does nothing'}', (t) async {
        acted = [];
        saidOpen = [];
        c = CanvasController(page([a(), b()]), modules)..select('a');
        await pump(t, row, width);
        await t.tap(button);
        await t.pumpAndSettle();
        await run(t, row, width);
        await t.pumpAndSettle();
        await t.tap(find.text(entry));
        await t.pumpAndSettle();
        expect(acted, acts ? ['a'] : <String?>[]);
        expect(saidOpen, acts ? [true] : <bool>[]);
        expect(canvas(t).toolbarMenuOpen.value, isFalse);
        expect(find.text(entry), findsNothing, reason: 'the menu closed');
      });
    }

    for (final (how, close) in <(String, Future<void> Function(WidgetTester t))>[
      ('is closed', (t) => t.tapAt(const Offset(150, 590))),
      ('goes with its button', (t) => pump(t, const [], width)),
      ('goes with the canvas', (t) => t.pumpWidget(const SizedBox())),
    ]) {
      testWidgets('$menu: the canvas says that it is open until it $how', (t) async {
        acted = [];
        saidOpen = [];
        c = CanvasController(page([a(), b()]), modules)..select('a');
        await pump(t, row, width);
        final open = canvas(t).toolbarMenuOpen;
        expect(open.value, isFalse);
        await t.tap(button);
        await t.pumpAndSettle();
        expect(open.value, isTrue);
        await close(t);
        await t.pumpAndSettle();
        expect(open.value, isFalse);
        expect(acted, isEmpty);
      });
    }
  }
}
