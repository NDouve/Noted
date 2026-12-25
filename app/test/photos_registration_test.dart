// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Photo comparison box is registered in the app: its settings entry, its
// Insert command, its tools in both toolbars, its text in the search, and the
// whole way through the real window, from adding a photo to opening the saved
// page again.

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/notebook_search.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted_box_photos/noted_box_photos.dart';
import 'package:noted_box_photos/src/ui/photos_box_view.dart';
import 'package:noted_box_photos/src/ui/photos_controls.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';
import 'support/shell_world.dart';

BoxRecord _box(ShellWorld w) => w.nb.current!.page.nodes.whereType<BoxRecord>().single;
PhotosData _saved(ShellWorld w) => const PhotosCodec().decode(_box(w).data!.decode(), 1);
PhotosBoxViewState _view(WidgetTester t) => t.state(find.byType(PhotosBoxView));

/// A photo of 400 by 300 pixels as a file.
Future<Uint8List> _photo(WidgetTester t) async => (await t.runAsync(() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(const Rect.fromLTWH(0, 0, 400, 300), Paint()..color = const Color(0xFFB0A890));
  final image = await recorder.endRecording().toImage(400, 300);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return bytes!.buffer.asUint8List();
}))!;

/// Opens [page] in the window, in the test's own zone: a save that began there
/// can't end while `runAsync` waits for the open (`settle_saves.dart`).
Future<void> _open(WidgetTester t, ShellWorld w, String page) async {
  await settleSaves(t, w.nb);
  var isOpen = false;
  unawaited(w.nb.open(page).whenComplete(() => isOpen = true));
  for (var i = 0; i < 100 && !isOpen; i++) {
    await w.settle(t);
  }
  expect((isOpen, w.nb.currentId), (true, page));
  await settleSaves(t, w.nb);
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

  BoxRecord withCaption() {
    const codec = PhotosCodec();
    final data = codec.decode({
      'v': 1,
      'photos': [
        {
          'id': 'a',
          'file': {'name': 'a.jpg', 'size': 1, 'hash': 'h', 'file': 'h.jpg'},
          'width': 40,
          'height': 30,
          'date': '2026-05-01',
          'caption': 'North wall',
        },
      ],
      'other': {'kept': true},
    }, 1);
    return commitBox(createBox(codec, const Bounds(40, 40, 480, 360)), codec, data);
  }

  test('it is on, can be switched off, and starts in the unit of the app', () {
    final modules = buildModules();
    expect(modules.moduleFor(PhotosCodec.id), isA<PhotosModule>());
    expect((modules.codecs.isEnabled(PhotosCodec.id), modules.isSwitchable(PhotosCodec.id)), (true, true));
    PhotosUnit unitOf(ModuleRegistry modules) =>
        (modules.moduleFor(PhotosCodec.id)! as PhotosModule).codec.create().unit;
    expect(unitOf(modules), PhotosUnit.cm);
    expect(unitOf(buildModules(newBoxUnits: () => UnitSystem.metric)), PhotosUnit.cm);
    expect(unitOf(buildModules(newBoxUnits: () => UnitSystem.imperial)), PhotosUnit.inch);
  });

  testWidgets('the Insert command makes a box; a page that disallows the type has it off', (t) async {
    var commands = await pump(t);
    commands[PhotosCommandIds.insert]!.run();
    await t.pump();
    await t.pump();
    expect((c.page.nodes.single as BoxRecord).typeId, PhotosCodec.id);
    final page = c.page;
    await t.pumpWidget(const SizedBox());
    commands = await pump(t, off: {PhotosCodec.id}, page: page);
    final insert = commands[PhotosCommandIds.insert]!;
    expect(insert.enabled, isFalse);
    expect(insert.tooltip, contains('not allowed on this page'));
    expect(find.byType(PhotosBoxView), findsNothing, reason: 'the snapshot shows');
    expect(c.page.nodes.single, page.nodes.single);
  });

  testWidgets('a box shows its snapshot, with its data as it was, when the module is off', (t) async {
    final box = withCaption();
    await pump(
      t,
      page: NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)).insertNode(box),
      off: {PhotosCodec.id},
    );
    await t.pump();
    expect(find.byType(PhotosBoxView), findsNothing);
    expect(find.textContaining('North wall'), findsWidgets);
    expect((c.page.nodes.single as BoxRecord).data!.text, box.data!.text);
  });

  testWidgets('the toolbars name exactly the commands there are', (t) async {
    final commands = await pump(t);
    final photos = [
      for (final command in commands.commands)
        if (command.id.startsWith('noted.photos.')) command,
    ];
    final menus = {for (final command in photos) ...command.menu};
    expect(
      photosTools.expand((g) => g).toSet(),
      {for (final command in photos) command.id}.difference({...menus, PhotosCommandIds.insert}),
    );
    for (final insert in [
      tabbedToolbarLayout.tabs.firstWhere((tab) => tab.id == 'insert').groups,
      contextualToolbarLayout.sections.firstWhere((section) => section.id == 'insert').groups,
    ]) {
      expect(insert.expand((g) => g), contains(PhotosCommandIds.insert));
    }
    // What the shortcut list shows: every command with a shortcut.
    expect(
      {
        for (final command in photos)
          if (command.shortcut != null) command.id,
      },
      {
        for (final tool in PhotosTool.values) PhotosCommandIds.tool(tool),
        PhotosCommandIds.previousPhoto,
        PhotosCommandIds.nextPhoto,
        PhotosCommandIds.selectAll,
        PhotosCommandIds.delete,
      },
    );
  });

  group('a notebook', () {
    late Directory root;
    late Notebook nb;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('noted_photos_reg');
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

    testWidgets('lists it in its settings', (t) async {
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
      final row = find.byKey(const ValueKey('settings-type-noted.photos'));
      expect(find.descendant(of: row, matching: find.text('Photo comparisons')), findsOneWidget);
      expect(find.textContaining('names of a photo comparison'), findsOneWidget);
      expect(
        (boxTypeName(PhotosCodec.id), boxTypeSingularName(PhotosCodec.id)),
        ('Photo comparisons', 'Photo comparison'),
      );
    });

    test('finds a caption by its snapshot', () async {
      nb.current!.insertBox(withCaption());
      await nb.flush();
      final search = NotebookSearch(nb);
      addTearDown(search.dispose);
      await search.setText('north wall');
      expect(search.results.single.boxes.single.snippet.text, contains('North wall'));
    });
  });

  for (final style in ToolbarStyle.values) {
    testWidgets('a photo is added, marked, undone and opened again in the app, ${style.value}', (t) async {
      final bytes = await _photo(t);
      final w = await ShellWorld.open(
        t,
        toolbar: style,
        picker: ({required imagesOnly}) async => [IncomingFile('Wall.png', bytes)],
      );
      final page = w.nb.currentId!;
      w.canvas(t).commands[PhotosCommandIds.insert]!.run();
      await w.settle(t);
      expect(w.nb.current!.enterFocusView(_box(w).id), isTrue);
      await w.settle(t);
      w.canvas(t).commands[PhotosCommandIds.addPhotos]!.run();
      for (var i = 0; i < 50 && _saved(w).photos.isEmpty; i++) {
        await w.settle(t);
      }
      final photo = _saved(w).photos.single;
      expect((photo.width, photo.height, photo.file['name']), (400, 300, 'Wall.png'));
      expect(find.text('When was this taken?'), findsOneWidget);

      w.canvas(t).commands[PhotosCommandIds.tool(PhotosTool.line)]!.run();
      await w.settle(t);
      Offset at(double x, double y) =>
          t.getTopLeft(find.byKey(photosSurfaceKey)) + _view(t).pane!.toScreen(PhotoPoint(x, y));
      await t.tapAt(at(100, 100), kind: PointerDeviceKind.mouse);
      await w.settle(t);
      await t.tapAt(at(300, 100), kind: PointerDeviceKind.mouse);
      await w.settle(t);
      expect(_saved(w).photos.single.marks.single.kind, MarkKind.line);

      w.nb.current!.leaveFocusView();
      await w.settle(t);
      w.canvas(t).commands['canvas.undo']!.run();
      await w.settle(t);
      expect(_saved(w).photos.single.marks, isEmpty);
      w.canvas(t).commands['canvas.redo']!.run();
      await w.settle(t);
      expect(_saved(w).photos.single.marks, hasLength(1));

      final id = _box(w).id, text = _box(w).data!.text;
      await _open(t, w, w.second);
      expect(find.byType(PhotosBoxView), findsNothing);
      await _open(t, w, page);
      expect((_box(w).id, _box(w).data!.text), (id, text));
      for (var i = 0; i < 50 && _view(t).pictures.of(photo.id).image == null; i++) {
        await w.settle(t);
      }
      expect(_view(t).pictures.of(photo.id).image, isNotNull, reason: 'the picture is read from the folder');
      // From the file, by a notebook that never held it.
      late Notebook again;
      await t.runAsync(() async {
        again = Notebook(PageStore(Directory('${w.dir.path}/pages')), buildModules(), saveDelay: Duration.zero);
        await again.load();
        await again.open(page);
      });
      expect(again.current!.page.nodes.whereType<BoxRecord>().single.data!.text, text);
      again.dispose();
      expect(t.takeException(), isNull);
      await w.close(t);
    });
  }

  testWidgets('Delete and Backspace leave the box that is edited, and a field its text', (t) async {
    final w = await ShellWorld.open(t);
    w.nb.current!.insertBox(withCaption());
    await w.settle(t);
    final id = _box(w).id;
    expect(w.nb.current!.enterFocusView(id), isTrue);
    await w.settle(t);
    Future<void> both(String where) async {
      for (final key in [LogicalKeyboardKey.delete, LogicalKeyboardKey.backspace]) {
        await t.sendKeyEvent(key);
        await t.pump();
        await t.pump();
        expect((w.nb.current!.page.node(id) != null, w.nb.current!.focusViewId), (true, id), reason: where);
      }
    }

    expect(_view(t).surfaceFocus.hasPrimaryFocus, isTrue);
    await both('the photo');
    w.canvas(t).commands[PhotosCommandIds.tool(PhotosTool.pin)]!.run();
    await t.pump();
    await both('the toolbar');
    _view(t).active!.askText(const PhotoPoint(20, 15));
    await t.pump();
    await t.pump();
    expect(find.byKey(photosTextKey), findsOneWidget);
    await both('a field');
    expect(_saved(w).photos.single.caption, 'North wall');
    await w.close(t);
  });
}
