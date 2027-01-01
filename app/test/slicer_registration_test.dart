// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Slicer box ("Chart filter" on the screen) is registered in the app: its
// settings entry, its commands in both toolbars and the box menu, and the whole
// way through the real window, from a Sheet to a filtered chart that is saved
// and opened again.

import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted_box_report/noted_box_report.dart';
import 'package:noted_box_report/src/slicer/slicer_view.dart';
import 'package:noted_box_report/src/visual/source_picker.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';
import 'support/shell_world.dart';

BoxRecord _sheet() {
  const codec = SheetCodec();
  final data = codec.decode({
    'v': 1,
    'sheets': [
      {
        'id': 'main',
        'name': 'Main',
        'header': true,
        'rows': [
          ['Region', 'Amount'],
          ['North', 4711],
          ['South', 815],
        ],
      },
    ],
  }, 1);
  return commitBox(createBox(codec, const Bounds(40, 440, 480, 200)), codec, data);
}

BoxRecord _of(NotedPage page, String typeId) =>
    page.nodes.whereType<BoxRecord>().firstWhere((box) => box.typeId == typeId);

SlicerData _filter(ShellWorld w) =>
    const SlicerCodec().decode(_of(w.nb.current!.page, SlicerCodec.id).data!.decode(), 1);

Future<void> _until(WidgetTester t, bool Function() done) async {
  for (var i = 0; i < 300 && !done(); i++) {
    await t.pump(const Duration(milliseconds: 50));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  if (!done()) fail('waited too long');
}

Finder _inFilter(Finder finder) => find.descendant(of: find.byType(SlicerBoxView), matching: finder);

/// The user clicks away from the box that is worked in, onto the empty page.
Future<void> _clickAway(WidgetTester t, ShellWorld w) async {
  await t.tapAt(w.canvasOrigin(t) + const Offset(20, 400));
  await w.settle(t);
}

/// A chart picked from the Sheet by pointer.
Future<void> _chart(WidgetTester t, ShellWorld w) async {
  w.canvas(t).commands[VisualCommandIds.insert]!.run();
  await w.settle(t);
  await t.tap(find.descendant(of: find.byType(SourcePicker), matching: find.text('Main')));
  await _until(t, () => _of(w.nb.current!.page, VisualCodec.id).snapshotText.contains('North'));
  await w.settle(t);
}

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
    return key.currentState!.commands;
  }

  test('it is on and can be switched off', () {
    final modules = buildModules();
    expect(modules.moduleFor(SlicerCodec.id), isA<SlicerModule>());
    expect((modules.codecs.isEnabled(SlicerCodec.id), modules.isSwitchable(SlicerCodec.id)), (true, true));
  });

  testWidgets('the Insert command makes a box; a page that disallows the type has it off', (t) async {
    var commands = await pump(t);
    expect(commands[SlicerCommandIds.insert]!.label, 'Chart filter');
    commands[SlicerCommandIds.insert]!.run();
    await t.pump();
    await t.pump();
    expect((c.page.nodes.single as BoxRecord).typeId, SlicerCodec.id);
    final page = c.page;
    await t.pumpWidget(const SizedBox());
    commands = await pump(t, off: {SlicerCodec.id}, page: page);
    final insert = commands[SlicerCommandIds.insert]!;
    expect(insert.enabled, isFalse);
    expect(insert.tooltip, contains('not allowed on this page'));
    expect(find.byType(SlicerBoxView), findsNothing, reason: 'the snapshot shows');
    expect(c.page.nodes.single, page.nodes.single);
  });

  testWidgets('a binder that disallows the type has it off on its pages', (t) async {
    final w = await ShellWorld.open(t);
    final binder = await w.addBinderWithPage(t, 'Work', open: true);
    await w.settle(t);
    expect(w.canvas(t).commands[SlicerCommandIds.insert]!.enabled, isTrue);
    await w.run(t, () => w.nb.setBinderBoxType(binder.path, SlicerCodec.id, false));
    await w.settle(t);
    expect(w.canvas(t).commands[SlicerCommandIds.insert]!.enabled, isFalse);
    await w.openPage(t, w.first);
    expect(w.canvas(t).commands[SlicerCommandIds.insert]!.enabled, isTrue);
    await w.close(t);
  });

  testWidgets('both toolbars and the box menu have its commands', (t) async {
    final commands = await pump(t);
    final own = {
      for (final command in commands.commands)
        if (command.id.startsWith('noted.slicer.')) command.id,
    };
    expect(own, {SlicerCommandIds.insert, SlicerCommandIds.clear});
    for (final insert in [
      tabbedToolbarLayout.tabs.firstWhere((tab) => tab.id == 'insert').groups,
      contextualToolbarLayout.sections.firstWhere((section) => section.id == 'insert').groups,
    ]) {
      expect(insert.expand((group) => group), containsAll(own));
    }
    expect(boxTools.expand((group) => group), contains(SlicerCommandIds.clear));
  });

  group('settings', () {
    late Directory root;
    late Notebook nb;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('noted_slicer_reg');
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
      t.view.physicalSize = const Size(900, 2600);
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
      final row = find.byKey(const ValueKey('settings-type-noted.slicer'));
      expect(find.descendant(of: row, matching: find.text('Chart filters')), findsOneWidget);
      expect(
        find.textContaining('its title, its field and what is picked, of a long list only the first part.'),
        findsOneWidget,
      );
      expect(find.textContaining('"slicer"'), findsNothing);
      expect((boxTypeName(SlicerCodec.id), boxTypeSingularName(SlicerCodec.id)), ('Chart filters', 'Chart filter'));
    });
  });

  testWidgets('an empty filter stays when the user leaves it to add the chart it asks for', (t) async {
    final w = await ShellWorld.open(t);
    w.nb.current!.insertBox(_sheet());
    await w.settle(t);
    w.canvas(t).commands[SlicerCommandIds.insert]!.run();
    await w.settle(t);
    final id = _of(w.nb.current!.page, SlicerCodec.id).id;
    expect(w.nb.current!.editingId, id);
    expect(_inFilter(find.textContaining('Add a chart first.')), findsOneWidget);

    await _clickAway(t, w);
    // A click on the empty page starts a note there.
    expect(w.nb.current!.editingId, isNot(id));
    expect(w.nb.current!.page.node(id), isNotNull);
    await _chart(t, w);

    expect(w.nb.current!.page.node(id), isNotNull);
    w.nb.current!.select(id);
    w.nb.current!.setEditing(id, true);
    await w.settle(t);
    // The chart's source is the only one: its fields are offered.
    expect(_inFilter(find.text('Filter by')), findsOneWidget);
    expect(_inFilter(find.widgetWithText(TextButton, 'Region')), findsOneWidget);
    await w.close(t);
  });

  testWidgets('Clear in the toolbar gives up what is typed in a range; undo brings the pick back', (t) async {
    final isMouse = defaultTargetPlatform == TargetPlatform.windows;
    final kind = isMouse ? PointerDeviceKind.mouse : PointerDeviceKind.touch;
    // Wide enough for the whole Insert tab.
    final w = await ShellWorld.open(t, size: const Size(3600, 900));
    w.nb.current!.insertBox(_sheet());
    await w.settle(t);
    await _chart(t, w);
    w.canvas(t).commands[SlicerCommandIds.insert]!.run();
    await w.settle(t);
    await t.tap(_inFilter(find.widgetWithText(TextButton, 'Amount')));
    final from = _inFilter(find.byKey(const ValueKey('slicer-from')));
    await _until(t, () => from.evaluate().isNotEmpty);
    await t.enterText(from, '1000');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle(t);
    final picked = _filter(w).json['pick'];
    expect(picked, {'mode': 'range', 'min': 1000});

    await t.tap(find.text('Insert').first, kind: kind);
    await w.settle(t);
    await t.tap(from, kind: kind);
    await t.enterText(from, '2000');
    await w.settle(t);
    expect(find.byTooltip('Clear chart filter').hitTestable(), findsOneWidget, reason: 'not in More');
    await t.tap(find.byTooltip('Clear chart filter'), kind: kind);
    await w.settle(t);
    expect(_filter(w).pick, isA<PickAll>());
    expect(t.widget<TextField>(from).controller!.text, '');
    w.canvas(t).commands['canvas.undo']!.run();
    await w.settle(t);
    expect(_filter(w).json['pick'], picked);
    await w.close(t);
  }, variant: TargetPlatformVariant({TargetPlatform.android, TargetPlatform.windows}));

  for (final style in ToolbarStyle.values) {
    testWidgets('a Sheet, a chart and a filter: pick, save, open again, undo, ${style.value}', (t) async {
      final w = await ShellWorld.open(t, toolbar: style);
      final page = w.nb.currentId!;
      w.nb.current!.insertBox(_sheet());
      await w.settle(t);
      await _chart(t, w);
      w.canvas(t).commands[SlicerCommandIds.insert]!.run();
      await w.settle(t);
      await t.tap(_inFilter(find.widgetWithText(TextButton, 'Region')));
      await _until(t, () => _inFilter(find.text('South')).evaluate().isNotEmpty);
      await w.settle(t);

      String chart(NotedPage page) => _of(page, VisualCodec.id).snapshotText;
      expect(chart(w.nb.current!.page), allOf(contains('North'), contains('South')));
      await t.tap(_inFilter(find.text('North')));
      await _until(t, () => !chart(w.nb.current!.page).contains('South'));
      await w.settle(t);
      expect(chart(w.nb.current!.page), contains('North\t4,711'));
      expect(_filter(w).pick, isNot(isA<PickAll>()));

      final picked = _of(w.nb.current!.page, SlicerCodec.id).data!.text;
      final snapshot = chart(w.nb.current!.page);
      await settleSaves(t, w.nb);
      late Notebook again;
      await t.runAsync(() async {
        again = Notebook(PageStore(Directory('${w.dir.path}/pages')), buildModules(), saveDelay: Duration.zero);
        await again.load();
        await again.open(page);
      });
      final saved = again.current!.page;
      expect((_of(saved, SlicerCodec.id).data!.text, chart(saved)), (picked, snapshot));
      expect(_of(saved, SlicerCodec.id).snapshotText, 'Chart filter\nRegion: North');
      // The saved page on a canvas of its own: the chart is filtered there too.
      final reader = CanvasController(saved, buildModules());
      expect(chart(reader.page), isNot(contains('South')));
      reader.dispose();
      again.dispose();

      w.canvas(t).commands['canvas.undo']!.run();
      await _until(t, () => chart(w.nb.current!.page).contains('South'));
      expect(_filter(w).pick, isA<PickAll>());
      expect(t.takeException(), isNull);
      await w.close(t);
    });
  }
}
