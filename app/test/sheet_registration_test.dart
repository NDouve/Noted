// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Sheet box is registered in the app: its settings entry, its Insert
// command, and its tools in both toolbars and the shortcut list.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

void main() {
  late CanvasController c;

  Future<CommandRegistry> pump(WidgetTester t, {Set<String> off = const {}}) async {
    c = CanvasController(NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)), buildModules());
    addTearDown(c.dispose);
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    c.disallowedTypes = off;
    final key = GlobalKey<PageCanvasState>();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageCanvas(key: key, controller: c, disallowedTypes: off),
        ),
      ),
    );
    return key.currentState!.commands;
  }

  test('it is on and can be switched off', () {
    final modules = buildModules();
    expect(modules.moduleFor(SheetCodec.id), isA<SheetModule>());
    expect((modules.codecs.isEnabled(SheetCodec.id), modules.isSwitchable(SheetCodec.id)), (true, true));
  });

  testWidgets('the Insert command makes a box; a page that disallows the type has it off', (t) async {
    var commands = await pump(t);
    commands[SheetCommandIds.insert]!.run();
    await t.pump();
    await t.pump();
    expect((c.page.nodes.single as BoxRecord).typeId, SheetCodec.id);
    await t.pumpWidget(const SizedBox());
    commands = await pump(t, off: {SheetCodec.id});
    final insert = commands[SheetCommandIds.insert]!;
    expect(insert.enabled, isFalse);
    expect(insert.tooltip, contains('not allowed on this page'));
  });

  testWidgets('the toolbars and the context menu name exactly the commands there are', (t) async {
    final commands = await pump(t);
    Set<String> sheet(Iterable<String> ids) => {
      for (final id in ids)
        if (id.startsWith('noted.sheet.')) id,
    };
    final registered = sheet(commands.commands.map((command) => command.id));
    final formats = {for (final format in SheetTool.formats) format.id};
    expect(sheet(sheetTools.expand((g) => g)), registered.difference({...formats, SheetCommandIds.insert}));
    for (final insert in [
      tabbedToolbarLayout.tabs.firstWhere((tab) => tab.id == 'insert').groups,
      contextualToolbarLayout.sections.firstWhere((section) => section.id == 'insert').groups,
    ]) {
      expect(insert.expand((g) => g), contains(SheetCommandIds.insert));
    }
    expect(commands[SheetCommandIds.format]!.menu.toSet(), formats);
    // What the shortcut list shows: every command with a shortcut.
    expect(
      {
        for (final tool in SheetTool.values)
          if (commands[tool.id]!.shortcut != null) tool,
      },
      {
        SheetTool.cut,
        SheetTool.copyCells,
        SheetTool.paste,
        SheetTool.bold,
        SheetTool.fillDown,
        SheetTool.fillRight,
      },
    );
  });

  group('settings', () {
    late Directory root;
    late Notebook nb;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('noted_sheet_reg');
      nb = Notebook(
        PageStore(await Directory('${root.path}/pages').create()),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/binders.json'),
      );
      await nb.load();
    });

    tearDown(() async {
      await nb.flush();
      nb.dispose();
      await deleteTestFolder(root);
    });

    testWidgets('list it, with what search finds of it', (t) async {
      t.view.physicalSize = const Size(900, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SettingsPanel.page(notebook: nb, pageId: nb.currentId!)),
        ),
      );
      await t.pump();
      final row = find.byKey(const ValueKey('settings-type-noted.sheet'));
      expect(find.descendant(of: row, matching: find.text('Sheet')), findsOneWidget);
      expect(find.text('Search finds only the first 60 rows and 20 columns of a sheet.'), findsOneWidget);
    });
  });
}
