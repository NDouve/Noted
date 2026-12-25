// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Collection box is registered in the app: its settings entry, its Insert
// command, its tools in both toolbars and the shortcut list, and the opener of
// its web addresses.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_box_note/noted_box_note.dart' show linkOpener, pickPage;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

void main() {
  late CanvasController c;

  Future<CommandRegistry> pump(WidgetTester t, {Set<String> off = const {}, NotedPage? page}) async {
    c = CanvasController(page ?? NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)), buildModules());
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
    await t.pump();
    return key.currentState!.commands;
  }

  test('it is on and can be switched off', () {
    final modules = buildModules();
    expect(modules.moduleFor(CollectionCodec.id), isA<CollectionModule>());
    expect((modules.codecs.isEnabled(CollectionCodec.id), modules.isSwitchable(CollectionCodec.id)), (true, true));
  });

  test('its pages are picked as a plan\'s, and its addresses open as a note\'s links (0135)', () async {
    final module = buildModules().moduleFor(CollectionCodec.id)! as CollectionModule;
    expect(module.pickPage, same(pickPage));
    final before = linkOpener, opened = <String>[];
    addTearDown(() => linkOpener = before);
    linkOpener = (url) async => opened.add(url);
    await module.openAddress!('https://example.com');
    expect(opened, ['https://example.com']);
  });

  testWidgets('the Insert command makes a box; a page that disallows the type has it off', (t) async {
    var commands = await pump(t);
    commands[CollectionCommandIds.insert]!.run();
    await t.pump();
    await t.pump();
    expect((c.page.nodes.single as BoxRecord).typeId, CollectionCodec.id);
    expect(find.byKey(const ValueKey('collection-start-empty')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('collection-start-empty')));
    await t.pump();
    await t.pump();
    final page = c.page;
    await t.pumpWidget(const SizedBox());
    commands = await pump(t, off: {CollectionCodec.id}, page: page);
    final insert = commands[CollectionCommandIds.insert]!;
    expect(insert.enabled, isFalse);
    expect(insert.tooltip, contains('not allowed on this page'));
    expect(find.byKey(const ValueKey('collection-count')), findsNothing, reason: 'the snapshot shows');
    expect(c.page.nodes.single, page.nodes.single);
  });

  testWidgets('the toolbars and the context menu have the commands of cells and records, not of the box\'s menus', (
    t,
  ) async {
    final commands = await pump(t);
    Set<String> collection(Iterable<String> ids) => {
      for (final id in ids)
        if (id.startsWith('noted.collection.')) id,
    };
    final registered = collection(commands.commands.map((command) => command.id));
    expect(registered.difference(collectionTools.expand((g) => g).toSet()), {
      CollectionCommandIds.insert,
      for (final tool in const [
        // A heading's menu.
        CollectionTool.sortAscending,
        CollectionTool.sortDescending,
        CollectionTool.clearSort,
        CollectionTool.renameField,
        CollectionTool.moveFieldLeft,
        CollectionTool.moveFieldRight,
        CollectionTool.hideField,
        CollectionTool.deleteField,
        // The menus of the views.
        CollectionTool.addView,
        CollectionTool.addCardsView,
        CollectionTool.addFormView,
        CollectionTool.renameView,
        CollectionTool.moveViewLeft,
        CollectionTool.moveViewRight,
        CollectionTool.deleteView,
      ])
        tool.id,
    });
    expect(registered, containsAll(collectionTools.expand((g) => g)));
    expect(collection(boxTools.expand((g) => g)), collectionTools.expand((g) => g).toSet());
    for (final insert in [
      tabbedToolbarLayout.tabs.firstWhere((tab) => tab.id == 'insert').groups,
      contextualToolbarLayout.sections.firstWhere((section) => section.id == 'insert').groups,
    ]) {
      expect(insert.expand((g) => g), contains(CollectionCommandIds.insert));
    }
    // What the shortcut list shows: every command with a shortcut.
    expect(
      {
        for (final tool in CollectionTool.values)
          if (commands[tool.id]!.shortcut case final key?) tool: shortcutLabel(key),
      },
      {
        CollectionTool.cut: 'Ctrl+X',
        CollectionTool.copyCells: 'Ctrl+C',
        CollectionTool.paste: 'Ctrl+V',
        CollectionTool.addRecord: 'Ctrl+Shift+N',
        CollectionTool.openRecord: 'Ctrl+Enter',
        CollectionTool.search: 'Ctrl+Shift+L',
        CollectionTool.moveRecordUp: 'Alt+Arrow Up',
        CollectionTool.moveRecordDown: 'Alt+Arrow Down',
      },
    );
  });

  group('settings', () {
    late Directory root;
    late Notebook nb;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('noted_collection_reg');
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
          home: Scaffold(
            body: SettingsPanel.page(notebook: nb, pageId: nb.currentId!),
          ),
        ),
      );
      await t.pump();
      final row = find.byKey(const ValueKey('settings-type-noted.collection'));
      expect(find.descendant(of: row, matching: find.text('Collections')), findsOneWidget);
      expect(find.text('Search finds only the first part of a large collection.'), findsOneWidget);
      expect(boxTypeSingularName(CollectionCodec.id), 'Collection');
    });
  });
}
