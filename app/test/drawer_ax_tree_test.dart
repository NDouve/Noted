// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ax_tree_model.dart';
import 'support/shell_world.dart';

/// The page drawer of a narrow window hides what is behind it from screen
/// readers, but an open menu or a shown tooltip floats above the drawer. It is
/// then a child of nothing, the Windows engine refuses the next update of it,
/// and a screen reader that reads the tree it kept can crash the app.
void main() {
  final binding = AxModelBinding.ensureInitialized();
  final edit = find.byKey(const ValueKey('menu-top-Edit'));
  final pages = find.byKey(const ValueKey('sidebar-menu'));

  Future<void> narrow(WidgetTester t, Future<void> Function(TestGesture mouse) steps) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    binding.model = AxTreeModel();
    final handle = t.ensureSemantics();
    final w = await ShellWorld.open(t);
    t.view.physicalSize = const Size(600, 700) * t.view.devicePixelRatio;
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await steps(mouse);
    await t.pumpAndSettle();
    final drawer = find.byType(Drawer).evaluate().length;
    // Something in the menu or tooltip changes, if it is still there.
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    final menu = find.text('Undo').evaluate().length;
    final refused = [...binding.model.refused];
    await mouse.removePointer();
    await w.close(t);
    handle.dispose();
    debugDefaultTargetPlatformOverride = null;
    expect(refused, isEmpty);
    expect((drawer, menu), anyOf((1, 0), (0, 1)), reason: 'the drawer or the menu, never both');
  }

  Future<void> press(WidgetTester t, TestGesture mouse, Finder at) async {
    await mouse.moveTo(t.getCenter(at));
    await mouse.down(t.getCenter(at));
    await mouse.up();
  }

  testWidgets('Edit and Pages clicked in one frame: the drawer opens, the menu is gone', (t) async {
    await narrow(t, (mouse) async {
      await press(t, mouse, edit);
      await press(t, mouse, pages);
    });
  });

  testWidgets('Pages and Edit clicked in one frame: the drawer opens, no menu does', (t) async {
    await narrow(t, (mouse) async {
      await press(t, mouse, pages);
      await press(t, mouse, edit);
    });
  });

  testWidgets('the drawer opened by a command while a menu is open closes the menu', (t) async {
    await narrow(t, (mouse) async {
      await press(t, mouse, edit);
      await t.pumpAndSettle();
      t.state<ScaffoldState>(find.byWidgetPredicate((x) => x is Scaffold && x.drawer != null)).openDrawer();
    });
  });

  testWidgets('a menu opened by its key while the drawer is open', (t) async {
    await narrow(t, (mouse) async {
      await press(t, mouse, pages);
      await t.pumpAndSettle();
      await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyE);
      await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    });
  });

  testWidgets('a window widened with the drawer open: the menu keys work again', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final w = await ShellWorld.open(t);
    t.view.physicalSize = const Size(600, 700) * t.view.devicePixelRatio;
    await t.pumpAndSettle();
    await t.tap(pages);
    await t.pumpAndSettle();
    expect(find.byType(Drawer), findsOneWidget);
    t.view.physicalSize = const Size(1280, 800) * t.view.devicePixelRatio;
    await t.pumpAndSettle();
    expect(find.byType(Drawer), findsNothing);
    await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyE);
    await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await t.pumpAndSettle();
    final menu = find.text('Undo').evaluate().length;
    await w.close(t);
    debugDefaultTargetPlatformOverride = null;
    expect(menu, 1);
  });

  testWidgets('a drawer that comes back open with the narrow layout takes the keys from the menu bar', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final w = await ShellWorld.open(t);
    Future<void> size(double width) async {
      t.view.physicalSize = Size(width, 700) * t.view.devicePixelRatio;
      await t.pumpAndSettle();
    }

    await size(600);
    await t.tap(pages);
    await t.pumpAndSettle();
    await size(1280);
    await t.sendKeyEvent(LogicalKeyboardKey.altLeft);
    await t.pumpAndSettle();
    final held = w.bar(t).holding;
    await size(600);
    final drawer = find.byType(Drawer).evaluate().length;
    final after = w.bar(t).holding;
    await w.close(t);
    debugDefaultTargetPlatformOverride = null;
    expect((held, drawer, after), (true, 1, false));
  });

  Future<void> altE(WidgetTester t) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyE);
    await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  }

  ScaffoldState scaffold(WidgetTester t) =>
      t.state<ScaffoldState>(find.byWidgetPredicate((x) => x is Scaffold && x.drawer != null));

  // The drawer says it is closed when its closing starts, and hides what is
  // behind it until it has gone.
  for (final (how, close) in <(String, Future<void> Function(WidgetTester))>[
    ('by a click beside it', (t) => t.tapAt(const Offset(560, 400), kind: PointerDeviceKind.mouse)),
    ('by a command', (t) async => scaffold(t).closeDrawer()),
  ]) {
    for (final (keys, send) in <(String, Future<void> Function(WidgetTester))>[
      ('Alt+E', altE),
      (
        'F10 and Down',
        (t) async {
          await t.sendKeyEvent(LogicalKeyboardKey.f10);
          await t.pump();
          await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        },
      ),
      (
        'a lone Alt and Down',
        (t) async {
          await t.sendKeyEvent(LogicalKeyboardKey.altLeft);
          await t.pump();
          await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        },
      ),
    ]) {
      testWidgets('$keys while the drawer closes $how open no menu, and do once it has gone', (t) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        binding.model = AxTreeModel();
        final handle = t.ensureSemantics();
        final w = await ShellWorld.open(t);
        t.view.physicalSize = const Size(600, 700) * t.view.devicePixelRatio;
        await t.pumpAndSettle();
        await t.tap(pages);
        await t.pumpAndSettle();
        await close(t);
        await t.pump();
        await t.pump(const Duration(milliseconds: 50));
        final closing = (find.byType(Drawer).evaluate().length, scaffold(t).isDrawerOpen);
        await send(t);
        await t.pump();
        await t.pump();
        final during = w.bar(t).holding;
        await t.pumpAndSettle();
        final refused = [...binding.model.refused];
        final gone = find.byType(Drawer).evaluate().length;
        // The first key once it has gone.
        await send(t);
        await t.pumpAndSettle();
        final menus = find.byType(MenuItemButton).evaluate().length;
        refused.addAll(binding.model.refused);
        await w.close(t);
        handle.dispose();
        debugDefaultTargetPlatformOverride = null;
        expect(closing, (1, false));
        expect(refused, isEmpty);
        expect(during, isFalse);
        expect(gone, 0);
        expect(menus, greaterThan(0));
      });
    }
  }

  testWidgets('a tooltip that shows when the drawer opens goes', (t) async {
    await narrow(t, (mouse) async {
      await mouse.moveTo(t.getCenter(pages));
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(milliseconds: 200));
      t.state<ScaffoldState>(find.byWidgetPredicate((x) => x is Scaffold && x.drawer != null)).openDrawer();
      await t.pump(const Duration(milliseconds: 300));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.ancestor(of: find.text('Pages'), matching: find.byType(FadeTransition)), findsNothing);
    });
  });
}
