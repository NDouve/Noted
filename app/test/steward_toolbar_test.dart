// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/steward_actions.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';

// The steward and PM decision log commands (0239) are reachable from the
// shipped toolbar, in both layouts, built from the real modules.
void main() {
  // Insert → Steward left with the steward box (curator stage 1): the steward
  // is set up in Binder settings.
  const ids = [
    'noted.steward.level.read',
    'noted.steward.level.write',
    'noted.steward.level.organize',
    'noted.steward.replaceOthers',
    'noted.steward.versions',
    'noted.steward.rollover.off',
    'noted.steward.rollover.size',
    'noted.steward.rollover.steward',
    'noted.steward.rollover.limit.64',
    'noted.steward.rollover.limit.256',
    'noted.steward.rollover.limit.1024',
    'noted.ai.insertDecisionLog',
  ];

  Future<void> withApp(WidgetTester t, ToolbarStyle style, Future<void> Function(Notebook nb) body) async {
    t.view.physicalSize = const Size(2400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    late Directory dir;
    late Notebook nb;
    await t.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('noted_steward_toolbar');
      nb = Notebook(
        PageStore(Directory('${dir.path}/pages')..createSync()),
        buildModules(steward: NotebookStewardActions(() => nb)),
        saveDelay: Duration.zero,
      );
      await nb.load();
    });
    final settings = AppSettings(File('${dir.path}/settings.json'))..toolbar = style;
    await t.pumpWidget(NotedApp(notebook: nb, settings: settings));
    await t.pump();
    await body(nb);
    await t.pumpWidget(const SizedBox());
    await settleSaves(t, nb);
    await t.runAsync(() async {
      nb.dispose();
      await deleteTestFolder(dir);
    });
  }

  testWidgets('Tabs: the Insert tab shows every steward and decision log command', (t) async {
    await withApp(t, ToolbarStyle.tabs, (nb) async {
      await t.tap(find.byKey(CommandToolbar.tabKey('insert')));
      await t.pump();
      for (final id in ids) {
        expect(find.byKey(ValueKey(id)), findsOneWidget, reason: id);
      }
    });
  });

  testWidgets('the icon-only steward level choices are named by their labels', (t) async {
    await withApp(t, ToolbarStyle.contextual, (nb) async {
      for (final label in ['Steward: Read', 'Steward: Write', 'Steward: Organize']) {
        expect(find.byTooltip(label), findsOneWidget, reason: label);
      }
    });
  });

  testWidgets('Contextual: the insert section shows every steward and decision log command', (t) async {
    await withApp(t, ToolbarStyle.contextual, (nb) async {
      for (final id in ids) {
        expect(find.byKey(ValueKey(id)), findsOneWidget, reason: id);
      }
    });
  });
}
