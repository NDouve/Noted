// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/page_tree_view.dart';
import 'package:noted/src/sidebar_tree_rows.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

// The pages of a standalone folder that is away stay listed, greyed, and can't
// be opened or changed (0027, 0064).

const _why = 'Folder not found. It may be on another device.';

void main() {
  late Directory root;
  late Directory pages;
  late Directory extra;
  late Notebook nb;
  // In order: a page, its two subpages and a second page.
  late String a, a1, a2, b, gone;

  Future<void> setUpPages(WidgetTester tester, Directory Function() folder, {Size size = const Size(1200, 800)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_away_rows');
      pages = await Directory('${root.path}/pages').create();
      extra = await Directory('${root.path}/Elsewhere').create();
      nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/app/binders.json'),
        watchFiles: false,
        folderCheckInterval: Duration.zero,
      );
      await nb.load();
      // The page of the default folder shown at first start is not part of this.
      final dir = folder().path == extra.path ? extra.path : null;
      Future<String> make(String title, {String? parent}) async {
        final id = await nb.createPage(parentId: parent, folderPath: parent == null ? dir : null);
        await nb.rename(id, title);
        return id;
      }

      a = await make('Alpha');
      a1 = await make('Alpha one', parent: a);
      a2 = await make('Alpha two', parent: a);
      b = await make('Beta');
      gone = await make('Deleted before');
      await nb.delete(gone);
      await nb.open(a1);
      await nb.flush();
    });
    await tester.pumpWidget(MaterialApp(home: Home(notebook: nb)));
    await tester.pump();
  }

  Future<void> run(WidgetTester tester, Future<void> Function() action) async {
    await tester.runAsync(() async {
      await action();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    await tester.pump();
  }

  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await nb.flush();
      nb.dispose();
      await deleteTestFolder(root);
    });
  }

  Finder row(String id) => find.byKey(ValueKey('page-row-$id'));
  SidebarPageRow shown(WidgetTester tester, String id) =>
      tester.widget<SidebarPageRow>(find.descendant(of: row(id), matching: find.byType(SidebarPageRow)));
  double top(WidgetTester tester, Finder f) => tester.getTopLeft(f).dy;

  // The rows of the folder under [header]: all there, in order, greyed and inert.
  Future<void> checkAway(WidgetTester tester, Finder header) async {
    expect(header, findsOneWidget);
    var above = top(tester, header);
    for (final id in [a, a1, a2, b]) {
      expect(row(id), findsOneWidget);
      expect(top(tester, row(id)), greaterThan(above), reason: 'under the header, in the old order');
      above = top(tester, row(id));
      final r = shown(tester, id);
      expect(r.disabled, isTrue);
      // A screen reader is told, and why.
      final said = tester.getSemantics(find.descendant(of: row(id), matching: find.byType(SidebarPageRow)));
      expect(said.value, contains('Page not available. $_why'));
      expect(r.menuBuilder, isNull);
      expect(r.onDoubleTap, isNull);
      expect(find.descendant(of: row(id), matching: find.byWidgetPredicate((w) => w is Draggable || w is DragTarget)), findsNothing);
    }
    expect(row(gone), findsNothing);
    expect([for (final id in [a, a1, a2, b]) shown(tester, id).actualDepth], [0, 1, 1, 0]);
    expect(find.descendant(of: row(a1), matching: find.byKey(const ValueKey('sidebar-current-mark'))), findsOneWidget);
    expect(nb.currentId, a1);

    // No menu by right click.
    await tester.tap(row(b), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenuItem<String>), findsNothing);

    // A click says why, and opens nothing.
    await tester.tap(row(b));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.descendant(of: find.byType(SnackBar), matching: find.text(_why)), findsOneWidget);
    expect(nb.currentId, a1);

    // Nor a menu by the keyboard, which walks the rows and folds them.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenuItem<String>), findsNothing);
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    }
    await tester.pump();
    expect(shown(tester, a).focused, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(row(a1), findsNothing);
    expect(shown(tester, a).containsCurrent, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(row(a1), findsOneWidget);
  }

  testWidgets('an added folder that goes away keeps its pages listed, and they return once', (tester) async {
    await setUpPages(tester, () => extra);
    final moved = Directory('${root.path}/Away');
    await run(tester, () async {
      await extra.rename(moved.path);
      await nb.checkFolders();
    });
    await checkAway(tester, find.byKey(ValueKey('folder-header-${nb.standaloneFolders.single.path}')));
    expect(extra.existsSync(), isFalse, reason: 'nothing is written');

    await run(tester, () async {
      await moved.rename(extra.path);
      await nb.checkFolders();
    });
    for (final id in [a, a1, a2, b]) {
      expect(row(id), findsOneWidget);
      expect(shown(tester, id).disabled, isFalse);
    }
    expect(row(gone), findsNothing);
    await end(tester);
  });

  testWidgets('the default folder that goes away keeps its pages listed, and they return once', (tester) async {
    await setUpPages(tester, () => pages);
    final moved = Directory('${root.path}/Away');
    await run(tester, () async {
      await pages.rename(moved.path);
      await nb.checkFolders();
    });
    await checkAway(tester, find.byKey(const ValueKey('folder-header-default')));
    expect(pages.existsSync(), isFalse);

    await run(tester, () async {
      await moved.rename(pages.path);
      await nb.checkFolders();
    });
    for (final id in [a, a1, a2, b]) {
      expect(row(id), findsOneWidget);
      expect(shown(tester, id).disabled, isFalse);
    }
    await end(tester);
  });

  testWidgets('pages listed under a folder that is away move to the folder they are next seen in', (tester) async {
    await setUpPages(tester, () => extra);
    final renamed = Directory('${root.path}/Renamed');
    await run(tester, () async {
      await extra.rename(renamed.path);
      await nb.checkFolders();
      await nb.addStandaloneFolder(renamed.path);
    });
    for (final id in [a, a1, a2, b]) {
      expect(row(id), findsOneWidget);
      expect(shown(tester, id).disabled, isFalse);
    }
    await run(tester, () async {
      await renamed.rename('${root.path}/Away');
      await nb.checkFolders();
    });
    expect(tester.takeException(), isNull);
    final header = find.byKey(ValueKey('folder-header-${nb.standaloneFolders.last.path}'));
    for (final id in [a, a1, a2, b]) {
      expect(row(id), findsOneWidget);
      expect(shown(tester, id).disabled, isTrue);
      expect(top(tester, row(id)), greaterThan(top(tester, header)));
    }
    await end(tester);
  });

  testWidgets('on a phone, a click on an away page closes the drawer so its reason is in sight', (tester) async {
    await setUpPages(tester, () => extra, size: const Size(400, 800));
    await run(tester, () async {
      await extra.rename('${root.path}/Away');
      await nb.checkFolders();
    });
    await tester.tap(find.byKey(const ValueKey('sidebar-menu')));
    await tester.pumpAndSettle();
    await tester.tap(row(b));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(PageTreeView), findsNothing);
    expect(find.descendant(of: find.byType(SnackBar), matching: find.text(_why)), findsOneWidget);
    expect(nb.currentId, a1);
    await end(tester);
  });

  testWidgets('removing a folder that is away from Noted removes its rows', (tester) async {
    await setUpPages(tester, () => extra);
    await run(tester, () async {
      await extra.rename('${root.path}/Away');
      await nb.checkFolders();
    });
    expect(row(b), findsOneWidget);
    await run(tester, () => nb.removeStandaloneFolder(nb.standaloneFolders.single.path));
    for (final id in [a, a1, a2, b]) {
      expect(row(id), findsNothing);
    }
    await end(tester);
  });
}
