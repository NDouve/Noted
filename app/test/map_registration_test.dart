// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Map box is registered in the app: its settings entry, its Insert
// command, its tools in both toolbars, its files picked and dropped through
// the real window into both kinds of page, and its imagery, which a device
// that hasn't allowed it never asks for. No test here reaches the network.

import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/imagery_permission.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/notebook_search.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_box_map/src/ui/map_box_view.dart';
import 'package:noted_box_map/src/ui/map_loader.dart';
import 'package:noted_box_map/src/ui/map_panel_pins.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/map_export_cases.dart';
import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';
import 'support/shell_world.dart';

/// Fails every client, and counts them: the imagery's client swallows what it
/// throws.
final class _NoNetwork extends HttpOverrides {
  int clients = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    clients++;
    throw StateError('A test used the network.');
  }
}

const _cantOpen = 'This page isn\'t available.';

/// The app's link host, for a user who may not open any page.
final class _Denies implements NotedLinkHost {
  _Denies(this.host);

  final NotedLinkHost host;

  @override
  Future<NotedLinkResult> open(NotedLink link) async => NotedLinkResult.pageUnavailable;

  @override
  Future<List<LinkablePage>> pages() => host.pages();

  @override
  Future<List<LinkableBox>> boxesOn(String pageId) => host.boxesOn(pageId);
}

const _kml = '''<?xml version="1.0" encoding="UTF-8"?>
<kml xmlns="http://www.opengis.net/kml/2.2"><Document><Placemark><name>Halyard buoy</name>
<ExtendedData><Data name="Caretaker"><value>Zyzzyva</value></Data></ExtendedData>
<Point><coordinates>-30,0</coordinates></Point></Placemark></Document></kml>''';

/// The fixtures of the map package: invented places in the ocean.
const _fixtures = '../packages/boxes/map/test/fixtures';

BoxRecord _box(ShellWorld w) => w.nb.current!.page.nodes.whereType<BoxRecord>().single;
MapData _saved(ShellWorld w) => const MapCodec().decode(_box(w).data!.decode(), 1);

Finder _tab(ToolbarStyle style) =>
    find.byKey(style == ToolbarStyle.tabs ? CommandToolbar.tabKey('map') : CommandToolbar.sectionKey('map'));

/// Pumps frames and real time until [done]. The test's clock goes no faster
/// than the real one: leaving a page gives its queued saves 5 seconds
/// (`leaveSaveLimit`) and then asks, and each round lets them go on by about
/// one file step. Windows takes more of those.
Future<void> _until(WidgetTester t, bool Function() done, String what) async {
  final clock = Stopwatch()..start();
  var rounds = 0;
  for (; clock.elapsed < const Duration(seconds: 45) && !done(); rounds++) {
    await t.pump(const Duration(milliseconds: 10));
    // no-fixed-wait: a bounded poll of the condition.
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  final took = '$rounds rounds, ${clock.elapsedMilliseconds} ms';
  if (rounds > 200) debugPrint('Slow: $what took $took');
  expect(done(), isTrue, reason: 'waited too long for $what: $took');
}

/// Inserts a map in the open page and opens it in Focus view.
Future<void> _insert(WidgetTester t, ShellWorld w) async {
  w.canvas(t).commands[MapCommandIds.insert]!.run();
  await w.settle(t);
  expect(w.nb.current!.enterFocusView(_box(w).id), isTrue);
  await w.settle(t);
}

/// Waits for the report of the import that runs, adds it and waits for the
/// layers to be there: [layers] in all.
Future<void> _add(WidgetTester t, ShellWorld w, int layers) async {
  final add = find.widgetWithText(FilledButton, MapImportText.add);
  await _until(t, () => add.evaluate().isNotEmpty, 'the report');
  await t.tap(add);
  await _until(t, () => _saved(w).layers.length == layers, 'the layers');
  await _until(t, () => find.text(MapImportText.reportTitle).evaluate().isEmpty, 'the dialog to close');
  await w.settle(t);
}

/// Waits until the map on the screen has read and drawn every layer of [data].
Future<void> _drawn(WidgetTester t, MapData data) async {
  await _until(t, () => find.byType(MapBoxView).evaluate().length == 1, 'the map');
  final state = t.state<MapBoxViewState>(find.byType(MapBoxView));
  await _until(
    t,
    () => data.layers.every((layer) => state.loader.stateOf(layer.id) is MapLayerReady),
    'the layers to be read: ${[for (final layer in data.layers) state.loader.stateOf(layer.id)]}',
  );
  expect(state.loader.scene, hasLength(data.layers.length));
}

void main() {
  late _NoNetwork network;
  HttpOverrides? before;

  setUp(() {
    before = HttpOverrides.current;
    HttpOverrides.global = network = _NoNetwork();
  });

  tearDown(() => HttpOverrides.global = before);

  group('export', mapExportTests);

  /// What the system's file dialog answers, with what it was asked in [asked].
  void answerPicker(List<String> paths, [List<Object?>? asked]) {
    const channel = MethodChannel('plugins.flutter.io/file_selector');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      asked?.add(call.arguments);
      return paths;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  test('it is on, can be switched off, and picks what a map reads', () {
    final modules = buildModules();
    final module = modules.moduleFor(MapCodec.id);
    expect(module, isA<MapModule>());
    expect((modules.codecs.isEnabled(MapCodec.id), modules.isSwitchable(MapCodec.id)), (true, true));
    expect((module! as MapModule).pickFiles, isNotNull);
    expect((module as MapModule).imagery, isNull, reason: 'no settings to keep the permission in');
    expect(mapFileExtensions, containsAll([for (final part in ShapefilePart.values) part.name, 'kml', 'kmz', 'zip']));
  });

  test('the app gives it the permission kept in its settings', () async {
    final root = await Directory.systemTemp.createTemp('noted_map_wiring');
    final settings = AppSettings(File('${root.path}/settings.json'));
    final nb = buildAppNotebook(
      settings: settings,
      pagesDirectory: Directory('${root.path}/pages'),
      bindersFile: File('${root.path}/binders.json'),
    );
    addTearDown(() async {
      nb.dispose();
      await deleteTestFolder(root);
    });
    final imagery = (nb.modules.moduleFor(MapCodec.id)! as MapModule).imagery;
    expect((imagery! as SettingsImageryPermission).settings, same(settings));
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

  testWidgets('the Insert command makes a box; a page that disallows the type has it off', (t) async {
    var commands = await pump(t);
    commands[MapCommandIds.insert]!.run();
    await t.pump();
    await t.pump();
    expect((c.page.nodes.single as BoxRecord).typeId, MapCodec.id);
    final page = c.page;
    await t.pumpWidget(const SizedBox());
    commands = await pump(t, off: {MapCodec.id}, page: page);
    final insert = commands[MapCommandIds.insert]!;
    expect(insert.enabled, isFalse);
    expect(insert.tooltip, contains('not allowed on this page'));
    expect(find.byType(MapBoxView), findsNothing, reason: 'the snapshot shows');
    expect(c.page.nodes.single, page.nodes.single);
  });

  testWidgets('a box shows its snapshot, with its data as it was, when the module is off', (t) async {
    const codec = MapCodec();
    final data = codec.decode({
      'v': 1,
      'title': 'Sea plots',
      'other': {'kept': true},
    }, 1);
    final box = commitBox(createBox(codec, const Bounds(40, 40, 480, 360)), codec, data);
    await pump(
      t,
      page: NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)).insertNode(box),
      off: {MapCodec.id},
    );
    await t.pump();
    expect(find.byType(MapBoxView), findsNothing);
    expect(find.textContaining('Map: Sea plots'), findsWidgets);
    expect((c.page.nodes.single as BoxRecord).data!.text, box.data!.text);
  });

  test('the toolbar has every command of a map that is edited, in its groups', () {
    expect(mapTools, MapCommandIds.toolbar);
    for (final insert in [
      tabbedToolbarLayout.tabs.firstWhere((tab) => tab.id == 'insert').groups,
      contextualToolbarLayout.sections.firstWhere((section) => section.id == 'insert').groups,
    ]) {
      expect(insert.expand((g) => g), contains(MapCommandIds.insert));
    }
  });

  group('settings', () {
    late Directory root;
    late Notebook nb;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('noted_map_reg');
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
      final row = find.byKey(const ValueKey('settings-type-noted.map'));
      expect(find.descendant(of: row, matching: find.text('Maps')), findsOneWidget);
      expect(find.text('Search doesn\'t find the feature names or field values of a map.'), findsOneWidget);
      expect((boxTypeName(MapCodec.id), boxTypeSingularName(MapCodec.id)), ('Maps', 'Map'));
    });
  });

  for (final style in ToolbarStyle.values) {
    testWidgets('the map tools are in the toolbar only while a map is edited, ${style.value}', (t) async {
      final w = await ShellWorld.open(t, toolbar: style);
      w.canvas(t).commands[MapCommandIds.insert]!.run();
      await w.settle(t);
      expect(_tab(style), findsNothing, reason: 'the box is only selected');
      expect(w.nb.current!.enterFocusView(_box(w).id), isTrue);
      await w.settle(t);
      expect(_tab(style), findsOneWidget);
      final distance = w.canvas(t).commands[MapCommandIds.tool(MapTool.distance)]!;
      expect(distance.enabled, isTrue);
      w.nb.current!.leaveFocusView();
      await w.settle(t);
      expect(_tab(style), findsNothing);
      expect(distance.enabled, isFalse);
      await w.close(t);
    });
  }

  for (final storage in [AttachmentStorage.folder, AttachmentStorage.embedded]) {
    testWidgets('files picked and dropped are kept, drawn again and undone by import, ${storage.name}', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1440, 900));
      final page = w.nb.currentId!;
      await w.run(t, () => w.nb.setAttachmentStorage(page, storage));
      await _insert(t, w);

      // Picked through the system's dialog.
      File('${w.dir.path}/harbor.kml').writeAsStringSync(_kml);
      final asked = <Object?>[];
      answerPicker(['${w.dir.path}/harbor.kml'], asked);
      w.canvas(t).commands[MapCommandIds.addLayer]!.run();
      await _add(t, w, 1);
      // The dialog's filter; the Linux one also needs the capitals.
      expect(
        '$asked',
        allOf(contains('kmz'), contains('cpg'), Platform.isLinux ? contains('SHP') : isNot(contains('SHP'))),
      );

      // Dropped on the map in Focus view: a shapefile's parts and a KML.
      final paths = [
        for (final part in const ['shp', 'shx', 'dbf', 'prj', 'cpg'])
          File('$_fixtures/points-wgs84.$part').copySync('${w.dir.path}/points-wgs84.$part').path,
        File('$_fixtures/survey.kml').copySync('${w.dir.path}/survey.kml').path,
      ];
      final at = t.getCenter(find.byKey(PageCanvas.overlayKey));
      t.widget<DropTarget>(find.byType(DropTarget)).onDragDone!(
        DropDoneDetails(files: [for (final p in paths) DropItemFile(p)], localPosition: at, globalPosition: at),
      );
      await _add(t, w, 3);

      expect(w.nb.current!.page.nodes, hasLength(1), reason: 'nothing became a box of its own');
      final data = _saved(w);
      final refs = [for (final layer in data.layers) ...layer.files.values];
      expect(refs, hasLength(7));
      final assets = Directory('${w.dir.path}/pages/$page.assets');
      if (storage == AttachmentStorage.folder) {
        for (final ref in refs) {
          expect(ref.containsKey('data'), isFalse);
          expect(File('${assets.path}/${ref['file']}').existsSync(), isTrue, reason: '${ref['name']}');
        }
      } else {
        expect(refs.every((ref) => ref['data'] is String), isTrue);
        expect(assets.existsSync() && assets.listSync().isNotEmpty, isFalse);
      }
      await _drawn(t, data);

      // One step takes back the whole drop.
      w.canvas(t).commands['canvas.undo']!.run();
      await w.settle(t);
      expect(_saved(w).layers, hasLength(1));
      w.canvas(t).commands['canvas.redo']!.run();
      await w.settle(t);
      expect(_saved(w).layers, hasLength(3));

      // Saved, closed and opened again.
      w.nb.current!.leaveFocusView();
      await w.settle(t);
      final text = _box(w).data!.text;
      await settleSaves(t, w.nb);
      await w.openPage(t, w.second);
      expect(find.byType(MapBoxView), findsNothing);
      await w.openPage(t, page);
      expect(_box(w).data!.text, text);
      await _drawn(t, _saved(w));
      await w.close(t);
    });
  }

  testWidgets('each import is one undo step', (t) async {
    final w = await ShellWorld.open(t, size: const Size(1440, 900));
    await _insert(t, w);
    File('${w.dir.path}/harbor.kml').writeAsStringSync(_kml);
    File('${w.dir.path}/cove.kml').writeAsStringSync(_kml.replaceAll('-30,0', '-31,1'));
    answerPicker(['${w.dir.path}/harbor.kml', '${w.dir.path}/cove.kml']);
    w.canvas(t).commands[MapCommandIds.addLayer]!.run();
    await _add(t, w, 2);
    answerPicker(['${w.dir.path}/harbor.kml']);
    w.canvas(t).commands[MapCommandIds.addLayer]!.run();
    await _add(t, w, 3);
    for (final layers in [2, 0]) {
      w.canvas(t).commands['canvas.undo']!.run();
      await w.settle(t);
      expect(_saved(w).layers, hasLength(layers));
    }
    w.canvas(t).commands['canvas.redo']!.run();
    await w.settle(t);
    expect(_saved(w).layers, hasLength(2));
    await w.close(t);
  });

  testWidgets('search finds what the snapshot has, and no feature name or field value', (t) async {
    final w = await ShellWorld.open(t, size: const Size(1440, 900));
    await _insert(t, w);
    File('${w.dir.path}/harbor.kml').writeAsStringSync(_kml);
    answerPicker(['${w.dir.path}/harbor.kml']);
    w.canvas(t).commands[MapCommandIds.addLayer]!.run();
    await _add(t, w, 1);
    await settleSaves(t, w.nb);
    await t.runAsync(() async {
      final again = Notebook(PageStore(Directory('${w.dir.path}/pages')), buildModules(), saveDelay: Duration.zero);
      await again.load();
      final search = NotebookSearch(again);
      Future<int> found(String text) async {
        await search.setText(text);
        return search.results.fold<int>(0, (n, page) => n + page.boxes.length);
      }

      expect(await found('harbor'), 1, reason: 'the layer');
      expect(await found('Caretaker'), 1, reason: 'the field');
      expect(await found('Zyzzyva'), 0, reason: 'a value');
      expect(await found('Halyard'), 0, reason: 'a feature');
      search.dispose();
      again.dispose();
    });
    await w.close(t);
  });

  testWidgets('a pin links through the app\'s page picker, opens its page, and says little of one it can\'t', (t) async {
    final w = await ShellWorld.open(t, size: const Size(1440, 900));
    await _insert(t, w);
    w.canvas(t).commands[MapCommandIds.tool(MapTool.pin)]!.run();
    await w.settle(t);
    await t.tapAt(t.getCenter(find.byKey(mapSurfaceKey)));
    await w.settle(t);
    expect(_saved(w).pins, hasLength(1));
    Future<void> press(Finder button) async {
      await t.tap(button);
      await w.settle(t);
      await w.settle(t);
    }

    await press(find.byKey(mapLinkPinKey));
    await press(find.byKey(ValueKey('link-picker-item-${w.second}')));
    expect(_saved(w).pins.single.href, notedPageLink(w.second));
    Finder inMap(String text) => find.descendant(of: find.byType(MapBoxView), matching: find.textContaining(text));
    for (final secret in [w.second, 'noted:', 'Beta']) {
      expect(inMap(secret), findsNothing, reason: secret);
    }

    await press(find.byKey(mapOpenPinKey));
    await _until(t, () => w.nb.currentId == w.second, 'the page to open');
    expect(find.text(_cantOpen), findsNothing);
    await w.openPage(t, w.first);

    // A page this user may not open, as a binder that is away gives it, and then
    // one that is deleted.
    Future<void> saysOnlyThat(String why) async {
      expect(w.nb.current!.enterFocusView(_box(w).id), isTrue);
      await w.settle(t);
      // The place the pin was left at is kept for the session.
      await t.tapAt(t.getCenter(find.byKey(mapSurfaceKey)) - const Offset(0, mapPinHeadRise));
      await w.settle(t);
      await press(find.byKey(mapOpenPinKey));
      expect(find.text(_cantOpen), findsOneWidget, reason: why);
      expect(find.text(pageGoneNotice), findsNothing, reason: why);
      expect(find.text(pageUnavailableNotice), findsNothing, reason: why);
      expect(inMap(w.second), findsNothing, reason: why);
      expect(inMap('Beta'), findsNothing, reason: why);
      expect(w.nb.currentId, w.first, reason: why);
      w.nb.current!.leaveFocusView();
      await w.settle(t);
    }

    final host = notedLinkHost!;
    notedLinkHost = _Denies(host);
    await saysOnlyThat('denied');
    notedLinkHost = host;
    await w.run(t, () => w.nb.delete(w.second));
    await w.settle(t);
    await saysOnlyThat('gone');
    await w.close(t);
  });

  testWidgets('a page that came with imagery on sends nothing until this device allows it', (t) async {
    final w = await ShellWorld.open(
      t,
      size: const Size(1440, 900),
      modulesFor: (settings) => buildModules(imagery: SettingsImageryPermission(settings)),
    );
    // As a sync brings it: imagery on, over an area of the United States.
    const codec = MapCodec();
    final data = codec.decode({
      'v': 1,
      'imagery': {'on': true, 'source': usgsImagery},
      'view': {
        'bounds': [-100.1, 40.0, -100.0, 40.1],
      },
    }, 1);
    expect((data.isImageryOn, data.isImageryKnown), (true, true));
    final box = commitBox(createBox(codec, const Bounds(40, 40, 480, 360)), codec, data);
    w.nb.current!.insertBox(box);
    await w.settle(t);
    await w.settle(t);
    final settingsFile = File('${w.dir.path}/settings.json');
    expect(network.clients, 0, reason: 'on the page');
    expect(w.nb.current!.enterFocusView(box.id), isTrue);
    await w.settle(t);
    await w.settle(t);
    expect(network.clients, 0, reason: 'in Focus view');
    expect(find.byKey(mapAskKey), findsOneWidget);
    expect(settingsFile.readAsStringSync(), isNot(contains(box.id)));

    // The card's button only opens the full question.
    Finder inQuestion(String text) =>
        find.descendant(of: find.byType(AlertDialog), matching: find.textContaining(text));
    Future<void> press(Finder button) async {
      await t.tap(button);
      await w.settle(t);
      await w.settle(t);
    }

    final show = find.descendant(of: find.byKey(mapAskKey), matching: find.text('Show'));
    for (final answer in ['Cancel', 'Show']) {
      await press(show);
      expect(inQuestion('basemap.nationalmap.gov'), findsOneWidget);
      expect(settingsFile.readAsStringSync(), isNot(contains(box.id)));
      expect(network.clients, 0, reason: 'asked, not answered');
      await press(find.descendant(of: find.byType(AlertDialog), matching: find.text(answer)));
      expect(find.byType(AlertDialog), findsNothing);
      if (answer == 'Cancel') {
        expect(settingsFile.readAsStringSync(), isNot(contains(box.id)));
        expect(network.clients, 0, reason: 'canceled');
      }
    }
    expect(settingsFile.readAsStringSync(), contains(box.id));
    expect(AppSettings(settingsFile).isImageryAllowed(box.id), isTrue);
    expect(network.clients, greaterThan(0), reason: 'now it asks: the override sees the imagery\'s client');
    await settleSaves(t, w.nb);
    expect(File('${w.dir.path}/pages/${w.first}.canvas').readAsStringSync(), isNot(contains('imageryAllowed')));

    // A copy of the box, with its imagery on, is another map and asks again.
    w.nb.current!.leaveFocusView();
    await w.settle(t);
    final copy = BoxRecord.unsealedCopy(w.nb.current!.page.node(box.id)! as BoxRecord, newId: 'copy');
    w.nb.current!.insertBox(copy);
    await w.settle(t);
    expect(w.nb.current!.enterFocusView(copy.id), isTrue);
    await w.settle(t);
    final asked = network.clients;
    await w.settle(t);
    expect(find.byKey(mapAskKey), findsOneWidget);
    expect(AppSettings(settingsFile).isImageryAllowed(copy.id), isFalse);
    expect(network.clients, asked);
    await w.close(t);
  });
}
