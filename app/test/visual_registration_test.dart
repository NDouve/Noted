// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Visual box is registered in the app: its settings entry, its commands in
// both toolbars, its export, and the whole way through the real window, from
// inserting a chart to opening the saved page again.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/export/export_flow.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted_box_report/noted_box_report.dart';
import 'package:noted_box_report/src/visual/source_picker.dart';
import 'package:noted_box_report/src/visual/visual_box_view.dart';
import 'package:noted_box_report/src/visual/visual_setup.dart';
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

BoxRecord _box(ShellWorld w) =>
    w.nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((box) => box.typeId == VisualCodec.id);
VisualData _saved(ShellWorld w) => const VisualCodec().decode(_box(w).data!.decode(), 1);

Future<void> _until(WidgetTester t, bool Function() done) async {
  for (var i = 0; i < 300 && !done(); i++) {
    await t.pump(const Duration(milliseconds: 50));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  if (!done()) fail('waited too long');
}

/// A Sheet, and a chart picked from it by pointer.
Future<void> _chart(WidgetTester t, ShellWorld w) async {
  w.nb.current!.insertBox(_sheet());
  await w.settle(t);
  w.canvas(t).commands[VisualCommandIds.insert]!.run();
  await w.settle(t);
  final offer = find.descendant(of: find.byType(SourcePicker), matching: find.byIcon(Icons.table_chart_outlined));
  await t.tap(offer.evaluate().isEmpty ? find.textContaining('Main · Sheet') : offer);
  await _until(t, () => _saved(w).source != null);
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
    expect(modules.moduleFor(VisualCodec.id), isA<VisualModule>());
    expect((modules.codecs.isEnabled(VisualCodec.id), modules.isSwitchable(VisualCodec.id)), (true, true));
  });

  testWidgets('the Insert command makes a box; a page that disallows the type has it off', (t) async {
    var commands = await pump(t);
    commands[VisualCommandIds.insert]!.run();
    await t.pump();
    await t.pump();
    expect((c.page.nodes.single as BoxRecord).typeId, VisualCodec.id);
    final page = c.page;
    await t.pumpWidget(const SizedBox());
    commands = await pump(t, off: {VisualCodec.id}, page: page);
    final insert = commands[VisualCommandIds.insert]!;
    expect(insert.enabled, isFalse);
    expect(insert.tooltip, contains('not allowed on this page'));
    expect(find.byType(VisualBoxView), findsNothing, reason: 'the snapshot shows');
    expect(c.page.nodes.single, page.nodes.single);
  });

  testWidgets('both toolbars have its commands, in Insert', (t) async {
    final commands = await pump(t);
    final own = {
      for (final command in commands.commands)
        if (command.id.startsWith('noted.visual.')) command.id,
    };
    expect(own, {VisualCommandIds.insert, VisualCommandIds.setup});
    for (final insert in [
      tabbedToolbarLayout.tabs.firstWhere((tab) => tab.id == 'insert').groups,
      contextualToolbarLayout.sections.firstWhere((section) => section.id == 'insert').groups,
    ]) {
      expect(insert.expand((group) => group), containsAll(own));
    }
  });

  group('settings', () {
    late Directory root;
    late Notebook nb;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('noted_visual_reg');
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
      final row = find.byKey(const ValueKey('settings-type-noted.visual'));
      expect(find.descendant(of: row, matching: find.text('Charts')), findsOneWidget);
      expect(find.textContaining('of a chart'), findsOneWidget);
      expect((boxTypeName(VisualCodec.id), boxTypeSingularName(VisualCodec.id)), ('Charts', 'Chart'));
    });
  });

  for (final style in ToolbarStyle.values) {
    testWidgets('a chart is made, set up, undone and opened again in the app, ${style.value}', (t) async {
      final w = await ShellWorld.open(t, toolbar: style);
      final page = w.nb.currentId!;
      await _chart(t, w);
      expect(_saved(w).chart.kind, ChartKind.column);
      expect(_box(w).snapshotText, contains('North\t4,711'));

      w.nb.current!.select(_box(w).id);
      await w.settle(t);
      w.canvas(t).commands[VisualCommandIds.setup]!.run();
      await w.settle(t);
      expect(find.byKey(visualSetupKey), findsOneWidget);
      await t.tap(find.bySemanticsLabel('Bar chart').first);
      await w.settle(t);
      expect(_saved(w).chart.kind, ChartKind.bar);
      w.nb.current!.leaveFocusView();
      await w.settle(t);
      w.canvas(t).commands['canvas.undo']!.run();
      await w.settle(t);
      expect(_saved(w).chart.kind, ChartKind.column);
      w.canvas(t).commands['canvas.redo']!.run();
      await w.settle(t);

      final text = _box(w).data!.text, snapshot = _box(w).snapshotText;
      expect(snapshot, startsWith('Bar chart'));
      await settleSaves(t, w.nb);
      late Notebook again;
      await t.runAsync(() async {
        again = Notebook(PageStore(Directory('${w.dir.path}/pages')), buildModules(), saveDelay: Duration.zero);
        await again.load();
        await again.open(page);
      });
      final box = again.current!.page.nodes.whereType<BoxRecord>().firstWhere((box) => box.typeId == VisualCodec.id);
      expect((box.data!.text, box.snapshotText), (text, snapshot));
      again.dispose();
      expect(t.takeException(), isNull);
      await w.close(t);
    });
  }

  testWidgets('a chart is exported as a light picture, JPEG, PDF and CSV; one without a source is refused', (t) async {
    final out = Directory.systemTemp.createTempSync('noted_visual_export');
    final notices = <String>[];
    var format = ExportFormat.png;
    var offered = const <ExportFormat>[];
    final picker = exportFormatPicker, save = exportSavePicker;
    exportFormatPicker = (context, label, formats) async {
      offered = formats;
      return format;
    };
    exportSavePicker = (name, format) async => '${out.path}${Platform.pathSeparator}${notices.length} $name';
    addTearDown(() {
      exportFormatPicker = picker;
      exportSavePicker = save;
      out.deleteSync(recursive: true);
    });
    final w = await ShellWorld.open(t);
    final sub = w.nb.attachmentNotices.listen(notices.add);
    addTearDown(sub.cancel);
    await _chart(t, w);
    w.settings.theme = ThemeSetting.dark;
    w.nb.current!.select(_box(w).id);
    await w.settle(t);

    Future<Uint8List> export(ExportFormat as) async {
      format = as;
      final said = notices.length;
      w.canvas(t).commands[CanvasCommands.exportBox]!.run();
      await _until(t, () => notices.length > said);
      final files = out.listSync().whereType<File>().where((f) => f.uri.pathSegments.last.startsWith('$said '));
      return files.isEmpty ? Uint8List(0) : files.single.readAsBytesSync();
    }

    final png = await export(ExportFormat.png);
    expect(offered, [ExportFormat.png, ExportFormat.jpeg, ExportFormat.pdf, ExportFormat.csv]);
    final picture = (await t.runAsync(() => decodeToRgba(png, 'x')))!;
    expect((picture.width, picture.height), (960, 720));
    expect(picture.rgba.sublist(0, 4), [255, 255, 255, 255]);
    // The columns are there, not the sentence of a chart that is worked out.
    var blue = 0;
    for (var i = 0; i < picture.rgba.length; i += 4) {
      if (picture.rgba[i + 2] > picture.rgba[i] + 80) blue++;
    }
    expect(blue, greaterThan(20000));
    expect(await export(ExportFormat.jpeg), isNotEmpty);
    expect(String.fromCharCodes(await export(ExportFormat.pdf)), startsWith('%PDF-1.4'));
    expect(utf8.decode(await export(ExportFormat.csv)), allOf(contains('North'), contains('4711')));

    final sheet = w.nb.current!.page.nodes.whereType<BoxRecord>().firstWhere((box) => box.typeId == SheetCodec.id);
    w.nb.current!.delete(sheet.id);
    w.nb.current!.select(_box(w).id);
    await w.settle(t);
    expect(await export(ExportFormat.png), isEmpty);
    expect(notices.last, contains('The Sheet isn\'t on this page any more.'));
    await w.close(t);
  });
}
