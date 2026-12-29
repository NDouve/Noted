// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/steward_actions.dart';
import 'package:noted/src/steward_history.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';
import 'support/shell_world.dart' show shellNote;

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
        stewardHistory: StewardHistoryFiles(Directory('${dir.path}/steward-history')),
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

  // R-14: where docs/mcp.md says they are. The box isn't selected first.
  testWidgets("a note box's right-click menu has the replace right and Previous versions", (t) async {
    await withApp(t, ToolbarStyle.tabs, (nb) async {
      final c = nb.current!;
      c.insertBox(shellNote('n', 'zinnia', at: const Bounds(100, 100, 300, 40)));
      c.commitBoxSettings('n', boxSettingsWithReplaceOthers(null, const StewardRef(id: 'gone'), on: true));
      c.select(null);
      await t.pump();
      final at = t.getCenter(find.textContaining('zinnia', findRichText: true).first);
      final g = await t.startGesture(at, kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
      await g.up();
      await g.removePointer();
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }      expect(find.byKey(const ValueKey('context-noted.steward.versions')), findsOneWidget);
      final stop = find.byKey(const ValueKey('context-noted.steward.replaceOthers.stop.gone'));
      expect(find.descendant(of: stop, matching: find.text('Stop a steward not approved here replacing text I wrote')), findsOneWidget);
      await t.tap(stop);
      bool stored() => '${c.boxSettingsOf('n')}'.contains('gone');
      for (var i = 0; i < 40 && stored(); i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(stored(), isFalse);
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
