// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Model box is registered in the app: its settings entry, its Insert
// command, its tools in both toolbars, and a file added through the real window
// into both kinds of page, which then goes with its page: to another folder, a
// template, a .zip, and with the module off.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/binder_zip/binder_zip_flow.dart';
import 'package:noted/src/export/export_flow.dart';
import 'package:noted/src/export/export_write.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/noted_box_model.dart';
import 'package:noted_box_model/src/ui/model_box_view.dart';
import 'package:noted_box_model/src/ui/model_drawing.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';
import 'support/shell_world.dart';

/// One triangle, as a text STL.
const _stl = '''solid wedge
facet normal 0 0 0
outer loop
vertex 0 0 0
vertex 40 0 0
vertex 0 30 15
endloop
endfacet
endsolid wedge
''';

final Uint8List _bytes = Uint8List.fromList(utf8.encode(_stl));

BoxRecord _box(NotedPage page) => page.nodes.whereType<BoxRecord>().single;
ModelData _saved(NotedPage page) => const ModelCodec().decode(_box(page).data!.decode(), 1);

Finder _tab(ToolbarStyle style) =>
    find.byKey(style == ToolbarStyle.tabs ? CommandToolbar.tabKey('model') : CommandToolbar.sectionKey('model'));

/// Pumps frames and real time until [done].
Future<void> _until(WidgetTester t, bool Function() done, String what) async {
  for (var i = 0; i < 300 && !done(); i++) {
    await t.pump(const Duration(milliseconds: 50));
    // no-fixed-wait: a bounded poll of the condition.
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  expect(done(), isTrue, reason: 'waited too long for $what');
}

/// What the system's file dialog answers.
void _answerPicker(List<String> paths) {
  const channel = MethodChannel('plugins.flutter.io/file_selector');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async => paths);
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}

/// Adds the wedge through Insert, the file dialog and the question of its unit.
Future<void> _addWedge(WidgetTester t, ShellWorld w) async {
  File('${w.dir.path}/wedge.stl').writeAsBytesSync(_bytes);
  _answerPicker(['${w.dir.path}/wedge.stl']);
  w.canvas(t).commands[ModelCommandIds.insert]!.run();
  final add = find.widgetWithText(FilledButton, 'Add');
  await _until(t, () => add.evaluate().isNotEmpty, 'the question of the unit');
  await t.tap(add);
  await _until(t, () => _saved(w.nb.current!.page).picture != null, 'the file and its picture');
  await w.settle(t);
}

void main() {
  test('it is on, can be switched off, and picks a file', () {
    final modules = buildModules();
    final module = modules.moduleFor(ModelCodec.id);
    expect(module, isA<ModelModule>());
    expect((modules.codecs.isEnabled(ModelCodec.id), modules.isSwitchable(ModelCodec.id)), (true, true));
    expect((module! as ModelModule).pickFile, isNotNull);
    expect(modelFileExtensions, ['stl', '3mf']);
  });

  test('a new box starts in the units of the app', () {
    for (final (system, units) in [(UnitSystem.imperial, ModelUnits.inch), (UnitSystem.metric, ModelUnits.mm)]) {
      final module = buildModules(newBoxUnits: () => system).moduleFor(ModelCodec.id)! as ModelModule;
      expect(module.newUnits!(), units);
    }
  });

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

  testWidgets('a page that disallows the type has Insert off', (t) async {
    final insert = (await pump(t, off: {ModelCodec.id}))[ModelCommandIds.insert]!;
    expect(insert.enabled, isFalse);
    expect(insert.tooltip, contains('not allowed on this page'));
  });

  group('settings', () {
    late Directory root;
    late Notebook nb;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('noted_model_reg');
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

    testWidgets('list it, with what search does not find of it', (t) async {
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
      final row = find.byKey(const ValueKey('settings-type-noted.model'));
      expect(find.descendant(of: row, matching: find.text('3D models')), findsOneWidget);
      expect(find.text('Search finds only the first 50 part names of a model.'), findsOneWidget);
      expect((boxTypeName(ModelCodec.id), boxTypeSingularName(ModelCodec.id)), ('3D models', '3D model'));
    });
  });

  for (final style in ToolbarStyle.values) {
    testWidgets('the model tools are in the toolbar only in Focus view, ${style.value}', (t) async {
      _answerPicker(const []);
      final w = await ShellWorld.open(t, toolbar: style);
      w.canvas(t).commands[ModelCommandIds.insert]!.run();
      await w.settle(t);
      expect(_tab(style), findsNothing);
      expect(w.nb.current!.enterFocusView(_box(w.nb.current!.page).id), isTrue);
      await w.settle(t);
      expect(_tab(style), findsOneWidget);
      w.nb.current!.leaveFocusView();
      await w.settle(t);
      expect(_tab(style), findsNothing);
      await w.close(t);
    });
  }

  for (final storage in [AttachmentStorage.folder, AttachmentStorage.embedded]) {
    testWidgets('a picked file is kept, shown again and goes with its page, ${storage.name}', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1440, 900), picker: ({required imagesOnly}) async => []);
      final page = w.nb.currentId!;
      await w.run(t, () => w.nb.setAttachmentStorage(page, storage));
      await _addWedge(t, w);

      final data = _saved(w.nb.current!.page), ref = data.file!;
      expect((data.fileName, data.fileUnit, data.summary.triangles), ('wedge.stl', ModelFileUnit.mm, 1));
      expect(_box(w.nb.current!.page).picture, isNotNull);
      final assets = Directory('${w.dir.path}/pages/$page.assets');
      if (storage == AttachmentStorage.folder) {
        expect(File('${assets.path}/${ref['file']}').readAsBytesSync(), _bytes);
      } else {
        expect(base64Decode(ref['data']! as String), _bytes);
      }

      // Saved, closed and opened again.
      final text = _box(w.nb.current!.page).data!.text;
      await settleSaves(t, w.nb);
      await w.openPage(t, w.second);
      await w.openPage(t, page);
      expect(_box(w.nb.current!.page).data!.text, text);
      await t.tapAt(t.getCenter(find.byType(ModelBoxView)));
      await _until(t, () => find.byKey(modelFrameKey).evaluate().isNotEmpty, 'the model to be drawn again');
      expect(_box(w.nb.current!.page).data!.text, text, reason: 'looking changes nothing');

      /// The model of [of], on the page at [path], with its bytes where the
      /// page keeps them.
      void same(String path) {
        final made = readPage(File(path).readAsStringSync());
        expect(_box(made).data!.text, text);
        if (storage == AttachmentStorage.folder) {
          final folder = path.substring(0, path.length - '.canvas'.length);
          expect(File('$folder.assets/${ref['file']}').readAsBytesSync(), _bytes, reason: path);
        }
      }

      // A template of the page, and a page made from it.
      late NotedTemplate template;
      await w.run(t, () async => template = await w.nb.savePageAsTemplate(page, name: 'With a model'));
      late String fromTemplate;
      await w.run(t, () async => fromTemplate = await w.nb.createPageFromTemplate(template));
      await settleSaves(t, w.nb);
      same(PageStore(Directory('${w.dir.path}/pages')).pathFor(fromTemplate));

      // Moved to another folder.
      final extra = Directory('${w.dir.path}/Elsewhere')..createSync();
      await w.run(t, () => w.nb.moveToFolder(page, extra.path));
      await settleSaves(t, w.nb);
      same('${extra.path}/$page.canvas');
      await w.close(t);
    });
  }

  test('a binder saved as a .zip opens with the model and its file', () async {
    final root = await Directory.systemTemp.createTemp('noted_model_zip');
    Directory('${root.path}/app/pages').createSync(recursive: true);
    final source = Directory('${root.path}/Work')..createSync();
    final sep = Platform.pathSeparator;
    final nb = Notebook(
      PageStore(Directory('${root.path}/app/pages')),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}/app/binders.json'),
      pickFolder: () async => '${root.path}${sep}into',
    );
    addTearDown(() async {
      await nb.flush();
      nb.dispose();
      await deleteTestFolder(root);
    });
    await nb.load();
    final binder = await nb.addBinder(source.path);
    final id = await nb.createPage(binderPath: binder.path);
    await nb.open(id);
    const codec = ModelCodec();
    final hash = contentHash(_bytes), name = attachmentFileName(hash, 'stl');
    File('${source.path}/$id.assets/$name')
      ..createSync(recursive: true)
      ..writeAsBytesSync(_bytes);
    final data = codec.decode({
      'v': 1,
      'file': {'name': 'wedge.stl', 'size': _bytes.length, 'hash': hash, 'file': name},
      'format': 'stl',
      'fileUnit': 'mm',
    }, 1);
    nb.current!.insertBox(commitBox(createBox(codec, const Bounds(10, 10, 480, 360)), codec, data));
    await nb.flush();
    final text = _box(nb.current!.page).data!.text;

    final target = '${root.path}${sep}out${sep}Work.zip';
    Directory('${root.path}/out').createSync();
    binderZipSavePicker = (_) async => target;
    final writer = ExportWriter(askReplace: (_) async => true, askPutBack: (_, _) async => false);
    expect(await saveBinderZip(nb, binder, roots: () => nb.exportRefusedFolders, writer: writer), 'Saved Work.zip.');
    await nb.removeBinder(binder.path);
    source.renameSync('${root.path}${sep}moved');
    Directory('${root.path}/into').createSync();
    binderZipOpenPicker = () async => target;
    expect(await openBinderZip(nb, roots: () => nb.exportRefusedFolders), startsWith('Opened "'));

    final opened = '${root.path}${sep}into${sep}Work';
    final made = readPage(File('$opened$sep$id.canvas').readAsStringSync());
    expect(_box(made).data!.text, text);
    expect(File('$opened$sep$id.assets$sep$name').readAsBytesSync(), _bytes);
  });

  testWidgets('a page copied to another place keeps the model and its file, and the original', (t) async {
    final w = await ShellWorld.open(t, size: const Size(1440, 900), picker: ({required imagesOnly}) async => []);
    final page = w.nb.currentId!;
    await _addWedge(t, w);
    final text = _box(w.nb.current!.page).data!.text, name = _saved(w.nb.current!.page).file!['file']! as String;
    await settleSaves(t, w.nb);
    // A folder a rename can't reach, as another drive is.
    Notebook.forceCopyMoveForTest = true;
    addTearDown(() => Notebook.forceCopyMoveForTest = false);
    final extra = Directory('${w.dir.path}/Elsewhere')..createSync();
    // It was copied, and says that the original is still there.
    Object? said;
    unawaited(w.nb.moveToFolder(page, extra.path).then<void>((_) => said = 'moved', onError: (Object e) => said = e));
    await _until(t, () => said != null, 'the copy');
    expect('$said', contains('was copied'));
    await settleSaves(t, w.nb);
    for (final folder in ['${w.dir.path}/pages', extra.path]) {
      expect(_box(readPage(File('$folder/$page.canvas').readAsStringSync())).data!.text, text, reason: folder);
      expect(File('$folder/$page.assets/$name').readAsBytesSync(), _bytes, reason: folder);
    }
    await w.close(t);
  });

  testWidgets('switched off on the page the model shows its picture, and comes back as it was', (t) async {
    final w = await ShellWorld.open(t, size: const Size(1440, 900), picker: ({required imagesOnly}) async => []);
    final page = w.nb.currentId!;
    await _addWedge(t, w);
    await settleSaves(t, w.nb);
    final before = _box(w.nb.current!.page).toRaw().text;
    final file = File('${w.dir.path}/pages/$page.canvas');
    await w.run(t, () => w.nb.setBoxType(page, ModelCodec.id, false));
    await w.settle(t);
    expect(find.byType(ModelBoxView), findsNothing);
    expect(find.descendant(of: find.byType(PageCanvas), matching: find.byType(Image)), findsOneWidget);
    expect(w.canvas(t).commands[ModelCommandIds.insert]!.enabled, isFalse);
    await settleSaves(t, w.nb);
    expect(_box(readPage(file.readAsStringSync())).toRaw().text, before);
    await w.run(t, () => w.nb.setBoxType(page, ModelCodec.id, null));
    await w.settle(t);
    expect(find.byType(ModelBoxView), findsOneWidget);
    expect(_box(w.nb.current!.page).toRaw().text, before);
    await w.close(t);
  });

  testWidgets('with the module off the saved picture shows, and the box is as it was, byte for byte', (t) async {
    const codec = ModelCodec();
    final data = codec.decode({
      'v': 1,
      'title': 'Bracket',
      'other': {'kept': true},
    }, 1);
    final box = commitBox(createBox(codec, const Bounds(40, 40, 480, 360)), codec, data);
    await pump(
      t,
      page: NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)).insertNode(box),
      off: {ModelCodec.id},
    );
    await t.pump();
    expect(find.byType(ModelBoxView), findsNothing);
    expect(find.textContaining('Bracket'), findsWidgets);
    expect(_box(c.page).toRaw().text, box.toRaw().text);
  });

  testWidgets('a link is opened by the app: a page, a web address, and a page that is not there', (t) async {
    final launched = <String>[];
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'launch') launched.add((call.arguments as Map)['url'] as String);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final w = await ShellWorld.open(t, size: const Size(1440, 900), picker: ({required imagesOnly}) async => []);
    final page = w.nb.currentId!, other = w.first == page ? w.second : w.first;
    await _addWedge(t, w);
    final box = _box(w.nb.current!.page).id;
    expect(w.nb.current!.enterFocusView(box), isTrue);
    await w.settle(t);

    Future<void> press(String words) async {
      await t.ensureVisible(find.text(words));
      await t.tap(find.text(words));
      await w.settle(t);
    }

    Future<void> link(String address) async {
      await press(find.text('Add link').evaluate().isEmpty ? 'Change' : 'Add link');
      await t.enterText(find.widgetWithText(TextField, 'Web address'), address);
      await press('Save link');
      expect(_saved(w.nb.current!.page).linkText, address);
    }

    await link('https://example.org/rack');
    await press('Open');
    expect(launched, ['https://example.org/rack']);

    await link('noted:page/ffffffffffffffff');
    await press('Open');
    expect(find.text(pageGoneNotice), findsOneWidget);
    expect(w.nb.currentId, page);

    await press('Change');
    await t.enterText(find.widgetWithText(TextField, 'Web address'), 'file:///c/run.exe');
    await press('Save link');
    expect(find.text('Type an address that starts with http:// or https://, or pick a page.'), findsOneWidget);
    expect(_saved(w.nb.current!.page).linkText, 'noted:page/ffffffffffffffff');
    await press('Cancel');

    await press('Change');
    await press('Choose page');
    await t.tap(find.byKey(ValueKey('link-picker-item-$other')));
    await w.settle(t);
    expect(_saved(w.nb.current!.page).linkText, 'noted:page/$other');
    await press('Open');
    await _until(t, () => w.nb.currentId == other, 'the linked page');
    await w.settle(t);
    expect(launched, hasLength(1));
    await w.close(t);
  });

  testWidgets('Export writes the original byte for byte and a picture of the chosen size', (t) async {
    final out = Directory.systemTemp.createTempSync('noted_model_export');
    final picker = exportFormatPicker, save = exportSavePicker;
    var format = ExportFormat.original;
    final offered = <ExportFormat>[], names = <String>[];
    exportFormatPicker = (context, label, formats) async {
      offered
        ..clear()
        ..addAll(formats);
      return format;
    };
    exportSavePicker = (name, format) async {
      names.add(name);
      return '${out.path}/$name';
    };
    addTearDown(() {
      exportFormatPicker = picker;
      exportSavePicker = save;
      out.deleteSync(recursive: true);
    });
    final w = await ShellWorld.open(t, size: const Size(1440, 900), picker: ({required imagesOnly}) async => []);
    await _addWedge(t, w);
    w.nb.current!.select(_box(w.nb.current!.page).id);
    await w.settle(t);

    Future<Uint8List> export(ExportFormat as) async {
      format = as;
      final before = names.length;
      w.canvas(t).commands[CanvasCommands.exportBox]!.run();
      await _until(t, () => names.length > before && File('${out.path}/${names.last}').existsSync(), 'the file');
      await w.settle(t);
      return File('${out.path}/${names.last}').readAsBytesSync();
    }

    expect(await export(ExportFormat.original), _bytes);
    expect(offered, [ExportFormat.png, ExportFormat.jpeg, ExportFormat.pdf, ExportFormat.original]);
    expect(names.last, 'wedge.stl');

    final png = await export(ExportFormat.png);
    expect(names.last, endsWith('.png'));
    final image = (await t.runAsync(() => decodeToRgba(png, 'x')))!;
    final view = t.getSize(find.byKey(modelSurfaceKey));
    expect((image.width, image.height), (2048, (2048 * view.height / view.width).round()), reason: 'as shown');
    await w.close(t);
  });
}

