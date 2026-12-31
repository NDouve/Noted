// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The redesigned sidebar (the sidebar redesign spec, 2026-12-08): color roles,
// depth cap, width, the row states, the collapsed ancestor mark and keyboard
// traversal.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/binder_colors.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/page_tree_view.dart';
import 'package:noted/src/sidebar_geometry.dart';
import 'package:noted/src/sidebar_palette.dart';
import 'package:noted/src/sidebar_tree_rows.dart';
import 'package:noted_canvas/noted_canvas.dart' show DesignColors, DesignMetrics, contrastRatio;
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/settle_saves.dart';

void main() {
  group('color roles', () {
    test('the spec sample: Binder Sync Test in light and dark', () {
      const b = Color(0xFF67C6A1);
      final light = SidebarRoles.compute(SidebarPalette.light, b);
      expect(light.band, const Color(0xFFDFEBE6));
      expect(light.bandHover, const Color(0xFFD9E9E3));
      expect(light.current, const Color(0xFFD2E7DF));
      expect(light.accent, const Color(0xFF498D76));
      expect(light.spine, const Color(0xFF76A897));
      final dark = SidebarRoles.compute(SidebarPalette.dark, b);
      expect(dark.band, const Color(0xFF293E40));
      expect(dark.bandHover, const Color(0xFF2D4747));
      expect(dark.current, const Color(0xFF325350));
      expect(dark.accent, const Color(0xFF83CFB2));
      expect(dark.spine, const Color(0xFF67A18E));
    });

    test('the neutrals are the tokens in both themes', () {
      for (final (palette, c) in [
        (SidebarPalette.light, DesignColors.light),
        (SidebarPalette.dark, DesignColors.dark),
      ]) {
        expect(
          [palette.surface, palette.ink, palette.muted, palette.separator, palette.guide, palette.hover, palette.focusRing],
          [c.bgSidebar, c.text, c.textMuted, c.border, c.border, c.surfaceHover, c.accent],
        );
      }
    });

    test('mix is per-channel and opaque', () {
      expect(sidebarMix(const Color(0xFF000000), const Color(0xFFFFFFFF), 50), const Color(0xFF808080));
      expect(sidebarMix(const Color(0xFF102030), const Color(0xFF102030), 37), const Color(0xFF102030));
    });

    for (final palette in [SidebarPalette.light, SidebarPalette.dark]) {
      final name = identical(palette, SidebarPalette.light) ? 'light' : 'dark';
      for (final (label, b) in [
        ('pale', const Color(0xFFFFFFE0)),
        ('white', const Color(0xFFFFFFFF)),
        ('near-black', const Color(0xFF050505)),
        ('black', const Color(0xFF000000)),
        ('yellow', const Color(0xFFFFFF00)),
        ('mid grey', const Color(0xFF808080)),
        ('blue', const Color(0xFF2563EB)),
      ]) {
        test('the accent of a $label binder has 3:1 in $name', () {
          final r = SidebarRoles.compute(palette, b);
          expect(contrastRatio(r.accent, palette.surface), greaterThanOrEqualTo(3));
          expect(contrastRatio(r.accent, r.bandHover), greaterThanOrEqualTo(3));
          expect(contrastRatio(r.accent, r.current), greaterThanOrEqualTo(3));
        });
      }
    }

    test('a binder-* token is the input in its dark display; other colors are kept', () {
      const token = Color(0xFF2E8B57);
      expect(binderSidebarBase(token, Brightness.light), token);
      expect(binderSidebarBase(token, Brightness.dark), const Color(0xFF5CC28C));
      const odd = Color(0xFF123456);
      expect(binderSidebarBase(odd, Brightness.dark), odd);
    });
  });

  group('width and depth cap', () {
    test('the default is 264 and a width is clamped to 240..320', () {
      expect(DesignMetrics.sidebarWidth, 264);
      expect(clampSidebarWidth(100), 240);
      expect(clampSidebarWidth(239.9), 240);
      expect(clampSidebarWidth(264), 264);
      expect(clampSidebarWidth(500), 320);
    });

    test('the surface S is the bg-sidebar token in both themes', () {
      expect(SidebarPalette.light.surface, DesignColors.light.bgSidebar);
      expect(SidebarPalette.dark.surface, DesignColors.dark.bgSidebar);
    });

    test('the cap is 3, 4 and 8 at 240, 264 and 320', () {
      expect(sidebarDepthCap(240), 3);
      expect(sidebarDepthCap(264), 4);
      expect(sidebarDepthCap(320), 8);
      expect(sidebarDepthCap(100), 0);
      expect(sidebarVisualDepth(10, 264), 4);
      expect(sidebarVisualDepth(2, 264), 2);
    });
  });

  group('the tree', () {
    late Directory root;
    late Notebook nb;
    late String alpha;
    late String beta;
    late BinderSection binder;
    // Inside > Sec > Leaf > D3 > D4 > D5 > D6 (depths 0 to 6).
    final chain = <String>[];

    Future<void> settle(WidgetTester t) async {
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 100));
        await t.runAsync(() => realIoPause(30));
      }
      await t.pumpAndSettle();
    }

    Future<void> start(WidgetTester t, {Size size = const Size(1200, 800), AppSettings? settings, int junk = 0}) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      chain.clear();
      await t.runAsync(() async {
        root = await Directory.systemTemp.createTemp('noted_sidebar_tree');
        final pages = await Directory('${root.path}/pages').create();
        for (var i = 0; i < junk; i++) {
          await File('${pages.path}/bad$i.canvas').writeAsString('not a page');
        }
        final folder = await Directory('${root.path}/Work').create();
        nb = Notebook(
          PageStore(pages),
          buildModules(),
          saveDelay: Duration.zero,
          bindersFile: File('${root.path}/binders.json'),
        );
        await nb.load();
        alpha = nb.currentId!;
        beta = await nb.createPage();
        await nb.rename(alpha, 'Alpha');
        await nb.rename(beta, 'Beta');
        binder = await nb.addBinder(folder.path);
        String? parent;
        for (final name in ['Inside', 'Sec', 'Leaf', 'D3', 'D4', 'D5', 'D6']) {
          final id = await nb.createPage(binderPath: binder.path, parentId: parent);
          await nb.rename(id, name);
          chain.add(id);
          parent = id;
        }
        await nb.open(beta);
      });
      await t.pumpWidget(MaterialApp(home: Home(notebook: nb, settings: settings)));
      await settle(t);
    }

    Future<void> finish(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 100));
        await t.runAsync(() => realIoPause(30));
      }
      await settleSaves(t, nb);
      await t.runAsync(() async {
        nb.dispose();
        await deleteTestFolder(root);
      });
    }

    Finder txt(String s) => find.descendant(of: find.byType(PageTreeView), matching: find.text(s));
    Finder row(String id) => find.byKey(ValueKey('page-row-$id'));
    Finder header() => find.byKey(ValueKey('binder-header-${binder.path}'));

    SidebarPageRow pageRow(WidgetTester t, String id) =>
        t.widget<SidebarPageRow>(find.descendant(of: row(id), matching: find.byType(SidebarPageRow)));

    SidebarBinderHeader binderRow(WidgetTester t) =>
        t.widget<SidebarBinderHeader>(find.descendant(of: header(), matching: find.byType(SidebarBinderHeader)));

    // The title of the row that has the keyboard target.
    String? focused(WidgetTester t) {
      for (final r in t.widgetList<SidebarPageRow>(find.byType(SidebarPageRow))) {
        if (r.focused) return r.title;
      }
      for (final h in t.widgetList<SidebarBinderHeader>(find.byType(SidebarBinderHeader))) {
        if (h.focused) return h.title;
      }
      return null;
    }

    Future<void> key(WidgetTester t, LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await t.pump();
    }

    testWidgets('row geometry: 26 and 30 high, titles at x44, x54 and x60', (t) async {
      await start(t);
      expect(t.getSize(row(alpha)).height, 26);
      expect(t.getSize(header()).height, 30);
      expect(t.getTopLeft(txt('Alpha')).dx, 44);
      expect(t.getTopLeft(txt('Work')).dx, 54);
      expect(t.getTopLeft(txt('Inside')).dx, 44);
      expect(t.getTopLeft(txt('Sec')).dx, 60);
      expect(t.getTopLeft(txt('Leaf')).dx, 76);
      // The user's casing is kept; only the group labels are uppercase.
      expect(txt('PAGES'), findsOneWidget);
      expect(txt('BINDERS'), findsOneWidget);
      expect(txt('Work'), findsOneWidget);
      await finish(t);
    });

    testWidgets('a row grows with the text scale', (t) async {
      await start(t);
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await t.pump();
      expect(t.getSize(row(alpha)).height, greaterThanOrEqualTo(18 * 2 + 8));
      await finish(t);
    });

    testWidgets('selected and keyboard-focused are different states', (t) async {
      await start(t);
      // Beta is open; a mouse click also puts the keyboard target there.
      await t.tap(row(beta), kind: PointerDeviceKind.mouse);
      await settle(t);
      expect(pageRow(t, beta).selected, isTrue);
      expect(pageRow(t, beta).focused, isFalse, reason: 'a click draws no keyboard ring');
      // The keyboard takes over: the ring shows on the row it moves to.
      await key(t, LogicalKeyboardKey.arrowDown);
      await key(t, LogicalKeyboardKey.arrowUp);
      expect(pageRow(t, beta).focused, isTrue);
      final marked = t.getTopLeft(find.descendant(of: row(beta), matching: find.byKey(const ValueKey('sidebar-current-mark')))).dx;
      expect(marked, 14 + 3, reason: 'the mark steps in so the focus ring stays whole');

      await key(t, LogicalKeyboardKey.arrowUp);
      expect(focused(t), 'Alpha');
      expect(pageRow(t, beta).selected, isTrue, reason: 'selection stays on the open page');
      expect(pageRow(t, beta).focused, isFalse);
      expect(pageRow(t, alpha).selected, isFalse);
      expect(nb.currentId, beta, reason: 'moving the keyboard target opens nothing');
      expect(
        t.getTopLeft(find.descendant(of: row(beta), matching: find.byKey(const ValueKey('sidebar-current-mark')))).dx,
        14,
      );
      await finish(t);
    });

    testWidgets('hover fills the row and shows the menu without moving the title', (t) async {
      await start(t);
      Opacity menu() => t.widget<Opacity>(
        find.descendant(of: row(alpha), matching: find.byType(Opacity)).first,
      );
      final before = t.getTopLeft(txt('Alpha'));
      expect(menu().opacity, 0);
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: t.getCenter(row(alpha)));
      await t.pump();
      expect(menu().opacity, 1);
      expect(t.getTopLeft(txt('Alpha')), before);
      final fill = t
          .widgetList<DecoratedBox>(find.descendant(of: row(alpha), matching: find.byType(DecoratedBox)))
          .map((d) => d.decoration)
          .whereType<BoxDecoration>()
          .map((d) => d.color)
          .whereType<Color>();
      expect(fill, contains(SidebarPalette.light.hover));
      // Hover never overrides the current-page fill.
      await mouse.moveTo(t.getCenter(row(beta)));
      await t.pump();
      final current = t
          .widgetList<DecoratedBox>(find.descendant(of: row(beta), matching: find.byType(DecoratedBox)))
          .map((d) => d.decoration)
          .whereType<BoxDecoration>()
          .map((d) => d.color)
          .whereType<Color>();
      expect(current, isNot(contains(SidebarPalette.light.hover)));
      await finish(t);
    });

    testWidgets('a collapsed ancestor of the open page is marked and the page stays open', (t) async {
      await start(t);
      await t.runAsync(() => nb.open(chain[2])); // Leaf
      await settle(t);
      expect(find.byKey(ValueKey('binder-contains-current-${binder.path}')), findsNothing);
      // Collapse the Sec divider: it holds the open page.
      await t.tap(find.descendant(of: row(chain[1]), matching: find.byIcon(Icons.expand_more_rounded)));
      await t.pump(const Duration(milliseconds: 400));
      expect(find.byKey(ValueKey('page-contains-current-${chain[1]}')), findsOneWidget);
      expect(pageRow(t, chain[1]).selected, isFalse, reason: 'no selection fill on the ancestor');
      expect(nb.currentId, chain[2]);
      // Collapse the binder: the mark moves to the outermost collapsed ancestor.
      await t.tap(find.descendant(of: header(), matching: find.byIcon(Icons.expand_more_rounded)));
      await t.pump(const Duration(milliseconds: 400));
      expect(find.byKey(ValueKey('binder-contains-current-${binder.path}')), findsOneWidget);
      expect(find.byKey(ValueKey('page-contains-current-${chain[1]}')), findsNothing);
      expect(binderRow(t).containsCurrent, isTrue);
      expect(nb.currentId, chain[2], reason: 'collapsing never changes the open page');
      expect(nb.cover, isNull);
      // Expanding shows the page again, still open.
      await t.tap(find.descendant(of: header(), matching: find.byIcon(Icons.chevron_right_rounded)));
      await t.pump(const Duration(milliseconds: 400));
      expect(nb.currentId, chain[2]);
      await finish(t);
    });

    testWidgets('the binder header leaves room for a badge and keeps its menu at rest', (t) async {
      await start(t);
      final menu = find.byKey(ValueKey('binder-menu-${binder.path}'));
      expect(t.widget<Opacity>(find.descendant(of: header(), matching: find.byType(Opacity)).first).opacity, 1);
      expect(menu, findsOneWidget);
      await finish(t);
    });

    testWidgets('keyboard: up, down, home, end, right and left walk the visible rows', (t) async {
      await start(t);
      await t.tap(row(beta));
      await settle(t);
      await key(t, LogicalKeyboardKey.arrowDown);
      expect(focused(t), 'Work');
      await key(t, LogicalKeyboardKey.arrowDown);
      expect(focused(t), 'Inside');
      // Right on an open divider enters its first child.
      await key(t, LogicalKeyboardKey.arrowRight);
      expect(focused(t), 'Sec');
      // Left on an open divider closes it, and the focus stays.
      await key(t, LogicalKeyboardKey.arrowLeft);
      expect(focused(t), 'Sec');
      expect(txt('Leaf'), findsNothing);
      // Left on a closed divider goes to its parent.
      await key(t, LogicalKeyboardKey.arrowLeft);
      expect(focused(t), 'Inside');
      // Right on a closed divider opens it and stays.
      await key(t, LogicalKeyboardKey.arrowLeft);
      expect(focused(t), 'Inside');
      expect(txt('Sec'), findsNothing);
      await key(t, LogicalKeyboardKey.arrowRight);
      expect(focused(t), 'Inside');
      expect(txt('Sec'), findsOneWidget);
      // Left on a closed top-level page of a binder goes to the binder.
      await key(t, LogicalKeyboardKey.arrowLeft);
      await key(t, LogicalKeyboardKey.arrowLeft);
      expect(focused(t), 'Work');
      await key(t, LogicalKeyboardKey.arrowLeft); // closes the open binder
      expect(txt('Inside'), findsNothing);
      await key(t, LogicalKeyboardKey.arrowDown);
      expect(focused(t), 'Work', reason: 'nothing below a closed last binder');
      await key(t, LogicalKeyboardKey.arrowRight);
      expect(txt('Inside'), findsOneWidget);
      await key(t, LogicalKeyboardKey.arrowRight);
      expect(focused(t), 'Inside');
      await key(t, LogicalKeyboardKey.home);
      expect(focused(t), 'Alpha');
      await key(t, LogicalKeyboardKey.end);
      expect(focused(t), 'Inside');
      expect(nb.currentId, beta, reason: 'the arrows never open a page');
      await finish(t);
    });

    testWidgets('keyboard: Enter opens a page and toggles a binder', (t) async {
      await start(t);
      await t.tap(row(beta));
      await settle(t);
      await key(t, LogicalKeyboardKey.arrowUp);
      await key(t, LogicalKeyboardKey.enter);
      await settle(t);
      expect(nb.currentId, alpha);
      await key(t, LogicalKeyboardKey.arrowDown);
      await key(t, LogicalKeyboardKey.arrowDown);
      expect(focused(t), 'Work');
      await key(t, LogicalKeyboardKey.enter);
      expect(txt('Inside'), findsNothing);
      expect(nb.currentId, alpha, reason: 'toggling a binder opens nothing');
      await key(t, LogicalKeyboardKey.enter);
      expect(txt('Inside'), findsOneWidget);
      await finish(t);
    });

    testWidgets('moving to a row already in view does not scroll the tree', (t) async {
      await start(t, size: const Size(1200, 300));
      final scroll = find.descendant(of: find.byType(PageTreeView), matching: find.byType(Scrollable)).first;
      double offset() => t.state<ScrollableState>(scroll).position.pixels;
      await t.tap(row(alpha), kind: PointerDeviceKind.mouse);
      await settle(t);
      expect(t.state<ScrollableState>(scroll).position.maxScrollExtent, greaterThan(0), reason: 'the tree must overflow');
      final before = offset();
      await key(t, LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
      expect(offset(), before);
      // A row out of view is scrolled to, and only as far as needed.
      await key(t, LogicalKeyboardKey.end);
      await t.pumpAndSettle();
      expect(offset(), greaterThan(before));
      final atEnd = offset();
      await key(t, LogicalKeyboardKey.arrowUp);
      await t.pumpAndSettle();
      expect(offset(), atEnd);
      await finish(t);
    });

    testWidgets('End and Home reach rows outside the build cache of a long tree (R-3)', (t) async {
      await start(t, size: const Size(1200, 400));
      final extra = <String>[];
      await t.runAsync(() async {
        for (var i = 0; i < 160; i++) {
          final id = await nb.createPage(binderPath: binder.path);
          await nb.rename(id, 'Long ${i.toString().padLeft(3, '0')}');
          extra.add(id);
        }
        await nb.open(beta);
      });
      await settle(t);
      final scroll = find.descendant(of: find.byType(PageTreeView), matching: find.byType(Scrollable)).first;
      ScrollPosition pos() => t.state<ScrollableState>(scroll).position;
      expect(pos().maxScrollExtent, greaterThan(3000), reason: 'the tree must be far longer than the cache');
      final lastId = extra.last;
      expect(row(lastId), findsNothing, reason: 'the last row starts outside the build cache');
      await t.tap(row(alpha), kind: PointerDeviceKind.mouse);
      await settle(t);
      await key(t, LogicalKeyboardKey.end);
      await t.pumpAndSettle();
      expect(row(lastId), findsOneWidget);
      final view = t.getRect(find.byType(PageTreeView));
      final r = t.getRect(row(lastId));
      expect(r.top, greaterThanOrEqualTo(view.top));
      expect(r.bottom, lessThanOrEqualTo(view.bottom));
      await key(t, LogicalKeyboardKey.enter);
      await settle(t);
      expect(nb.currentId, lastId);
      // Arrow keys still walk the rows.
      await key(t, LogicalKeyboardKey.arrowUp);
      await t.pumpAndSettle();
      expect(focused(t), 'Long 158');
      await key(t, LogicalKeyboardKey.home);
      await t.pumpAndSettle();
      expect(row(alpha), findsOneWidget);
      expect(t.getRect(row(alpha)).top, greaterThanOrEqualTo(view.top));
      expect(pos().pixels, 0);
      await finish(t);
    });

    testWidgets('End reaches the last of 400 rows at a 2x text scale (tall rows)', (t) async {
      await start(t, size: const Size(1200, 400));
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      late String lastId;
      await t.runAsync(() async {
        for (var i = 0; i < 400; i++) {
          lastId = await nb.createPage(binderPath: binder.path);
          await nb.rename(lastId, 'Tall ${i.toString().padLeft(3, '0')}');
        }
        await nb.open(beta);
      });
      await settle(t);
      await t.tap(row(alpha), kind: PointerDeviceKind.mouse);
      await settle(t);
      expect(row(lastId), findsNothing);
      await key(t, LogicalKeyboardKey.end);
      await t.pumpAndSettle();
      expect(row(lastId), findsOneWidget);
      final view = t.getRect(find.byType(PageTreeView));
      expect(t.getRect(row(lastId)).bottom, lessThanOrEqualTo(view.bottom));
      expect(t.getRect(row(lastId)).top, greaterThanOrEqualTo(view.top));
      await finish(t);
    });

    testWidgets("End reaches the last page row when a long \"Can't open\" list follows it", (t) async {
      await start(t, size: const Size(1200, 400), junk: 200);
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      late String lastId;
      await t.runAsync(() async {
        for (var i = 0; i < 150; i++) {
          lastId = await nb.createPage(binderPath: binder.path);
          await nb.rename(lastId, 'Row ${i.toString().padLeft(3, '0')}');
        }
        await nb.open(beta);
      });
      await settle(t);
      expect(nb.unreadable.length, 200, reason: 'the list after the tree');
      await t.tap(row(alpha), kind: PointerDeviceKind.mouse);
      await settle(t);
      expect(row(lastId), findsNothing);
      await key(t, LogicalKeyboardKey.end);
      await t.pumpAndSettle();
      expect(focused(t), 'Row 149');
      expect(row(lastId), findsOneWidget);
      final view = t.getRect(find.byType(PageTreeView));
      expect(t.getRect(row(lastId)).top, greaterThanOrEqualTo(view.top));
      expect(t.getRect(row(lastId)).bottom, lessThanOrEqualTo(view.bottom));
      await finish(t);
    });

    testWidgets("an estimate stuck past the row steps up to it through the \"Can't open\" list", (t) async {
      await start(t, size: const Size(1200, 400), junk: 200);
      late String lastId;
      await t.runAsync(() async {
        for (var i = 0; i < 150; i++) {
          lastId = await nb.createPage(binderPath: binder.path);
          await nb.rename(lastId, 'Row ${i.toString().padLeft(3, '0')}');
        }
        await nb.open(beta);
      });
      await settle(t);
      // The fixed point: the estimate always lies at the very end of the lists.
      t.state<PageTreeViewState>(find.byType(PageTreeView)).revealEstimate = (total, at, count) => total * 2;
      await t.tap(row(alpha), kind: PointerDeviceKind.mouse);
      await settle(t);
      expect(row(lastId), findsNothing);
      await key(t, LogicalKeyboardKey.end);
      await t.pumpAndSettle();
      expect(focused(t), 'Row 149');
      expect(row(lastId), findsOneWidget);
      final view = t.getRect(find.byType(PageTreeView));
      expect(t.getRect(row(lastId)).top, greaterThanOrEqualTo(view.top));
      expect(t.getRect(row(lastId)).bottom, lessThanOrEqualTo(view.bottom));
      await finish(t);
    });

    testWidgets('Left from the last of many children reaches the far-off parent', (t) async {
      await start(t, size: const Size(1200, 400));
      late String parent;
      late String lastId;
      await t.runAsync(() async {
        parent = await nb.createPage(binderPath: binder.path);
        await nb.rename(parent, 'Parent');
        for (var i = 0; i < 160; i++) {
          lastId = await nb.createPage(binderPath: binder.path, parentId: parent);
          await nb.rename(lastId, 'Kid ${i.toString().padLeft(3, '0')}');
        }
        await nb.open(beta);
      });
      await settle(t);
      await t.tap(row(alpha), kind: PointerDeviceKind.mouse);
      await settle(t);
      await key(t, LogicalKeyboardKey.end);
      await t.pumpAndSettle();
      expect(focused(t), 'Kid 159');
      expect(row(parent), findsNothing, reason: 'the parent is far above the cache');
      await key(t, LogicalKeyboardKey.arrowLeft);
      await t.pumpAndSettle();
      expect(focused(t), 'Parent');
      expect(row(parent), findsOneWidget);
      final view = t.getRect(find.byType(PageTreeView));
      expect(t.getRect(row(parent)).top, greaterThanOrEqualTo(view.top));
      expect(t.getRect(row(parent)).bottom, lessThanOrEqualTo(view.bottom));
      await finish(t);
    });

    testWidgets('a focused row that gets hidden hands the focus to its collapsed ancestor', (t) async {
      await start(t);
      await t.tap(row(beta));
      await settle(t);
      await key(t, LogicalKeyboardKey.end);
      expect(focused(t), 'D6');
      await t.tap(find.descendant(of: row(chain[1]), matching: find.byIcon(Icons.expand_more_rounded)));
      await t.pump(const Duration(milliseconds: 400));
      // The click hid the ring; the next key shows where the target is.
      await key(t, LogicalKeyboardKey.arrowDown);
      expect(focused(t), 'Sec');
      expect(nb.currentId, beta);
      await finish(t);
    });

    testWidgets('Shift+F10 opens the menu of the focused row', (t) async {
      await start(t);
      await t.tap(row(beta));
      await settle(t);
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.f10);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pumpAndSettle();
      expect(find.text('Rename'), findsOneWidget);
      await finish(t);
    });

    testWidgets('past the cap the indent stops, the true depth and path stay', (t) async {
      await start(t);
      // 264 wide: cap 4. D4 is depth 4, D5 depth 5, D6 depth 6.
      final d4 = pageRow(t, chain[4]);
      final d5 = pageRow(t, chain[5]);
      final d6 = pageRow(t, chain[6]);
      expect((d4.actualDepth, d4.visualDepth), (4, 4));
      expect((d5.actualDepth, d5.visualDepth), (5, 4));
      expect((d6.actualDepth, d6.visualDepth), (6, 4));
      expect(d4.path, isNull);
      expect(d5.path, 'Inside › Sec › Leaf › D3 › D4 › D5');
      expect(t.getTopLeft(txt('D6')).dx, t.getTopLeft(txt('D4')).dx);
      expect(t.getTopLeft(txt('D4')).dx, 44 + 16 * 4);
      // The true level is announced.
      final handle = t.ensureSemantics();
      final sem = t.getSemantics(find.descendant(of: row(chain[6]), matching: find.byType(SidebarPageRow)));
      expect(sem.label, contains('D6'));
      expect(sem.hint, 'Level 8');
      handle.dispose();
      // No new guide where a child shares its parent's lane.
      final guides5 = (t.widget<CustomPaint>(find.descendant(of: row(chain[5]), matching: find.byType(CustomPaint)).first).painter!
              as SidebarBranchPainter)
          .guides;
      expect(guides5.map((g) => g.x), isNot(contains(sidebarDisclosureX(4))));
      // The lane of D3 (depth 3) runs down to the center of its only child D4.
      final guides4 = (t.widget<CustomPaint>(find.descendant(of: row(chain[4]), matching: find.byType(CustomPaint)).first).painter!
              as SidebarBranchPainter)
          .guides;
      expect(guides4.last.x, sidebarDisclosureX(3));
      expect(guides4.last.toCenter, isTrue);
      await finish(t);
    });

    testWidgets('a stored width is applied, and a drag end saves the new one', (t) async {
      final f = File('${Directory.systemTemp.createTempSync('noted_sidebar_w').path}/settings.json')
        ..writeAsStringSync('{"theme":"light","sidebarWidth":1000}');
      addTearDown(() => f.parent.deleteSync(recursive: true));
      final settings = AppSettings(f);
      await start(t, settings: settings);
      expect(t.getSize(find.byType(PageTreeView)).width, 320);
      final edge = find.byKey(const ValueKey('sidebar-edge'));
      final gesture = await t.startGesture(t.getCenter(edge));
      await gesture.moveBy(const Offset(-30, 0));
      await gesture.moveBy(const Offset(-30, 0));
      await t.pump();
      expect(settings.sidebarWidth, 320, reason: 'nothing is saved while the drag goes on');
      await gesture.up();
      await t.pump();
      expect(t.getSize(find.byType(PageTreeView)).width, 260);
      expect(settings.sidebarWidth, 260);
      expect((jsonDecode(f.readAsStringSync()) as Map)['sidebarWidth'], 260);
      await finish(t);
    });

    testWidgets('the sidebar is 264 wide and its edge resizes it within 240 to 320', (t) async {
      await start(t);
      expect(t.getSize(find.byType(PageTreeView)).width, 264);
      final edge = find.byKey(const ValueKey('sidebar-edge'));
      await t.drag(edge, const Offset(-200, 0));
      await t.pump();
      expect(t.getSize(find.byType(PageTreeView)).width, 240);
      expect(pageRow(t, chain[5]).visualDepth, 3, reason: 'the cap follows the width');
      await t.drag(edge, const Offset(500, 0));
      await t.pump();
      expect(t.getSize(find.byType(PageTreeView)).width, 320);
      expect(pageRow(t, chain[5]).visualDepth, 5);
      await finish(t);
    });
  });

  group('the stored width', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('noted_sidebar_width'));
    tearDown(() => dir.deleteSync(recursive: true));

    File settingsWith(String body) =>
        File('${dir.path}/settings.json')..writeAsStringSync(body);

    test('is read clamped to 240..320, and 264 when absent or invalid', () {
      expect(AppSettings(settingsWith('{"theme":"light","sidebarWidth":300}')).sidebarWidth, 300);
      expect(AppSettings(settingsWith('{"theme":"light","sidebarWidth":100}')).sidebarWidth, 240);
      expect(AppSettings(settingsWith('{"theme":"light","sidebarWidth":900}')).sidebarWidth, 320);
      expect(AppSettings(settingsWith('{"theme":"light","sidebarWidth":"wide"}')).sidebarWidth, 264);
      expect(AppSettings(settingsWith('{"theme":"light"}')).sidebarWidth, 264);
    });

    test('is saved, clamped, with the other settings kept', () {
      final f = settingsWith('{"theme":"light","other":1}');
      AppSettings(f).sidebarWidth = 500;
      final json = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      expect(json['sidebarWidth'], 320);
      expect(json['other'], 1);
    });
  });
}
