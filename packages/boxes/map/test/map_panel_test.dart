// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The panel's layers: every change one undo step, and import.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/src/ui/map_words.dart';

import 'imagery_support.dart' show blockNetwork;
import 'map_ui_support.dart';

void main() {
  blockNetwork();

  Future<MapWorld> open(
    WidgetTester t, {
    Map<String, Object?> more = const {},
    Map<String, Object?> plots = const {},
    MapFolder? folder,
    Size window = const Size(1100, 800),
  }) async {
    final files = folder ?? MapFolder();
    final w = MapWorld(
      t,
      seaMap(files, more: more, plots: plots),
      folder: files,
      panel: true,
    );
    await w.pump(window: window);
    await w.enter();
    return w;
  }

  /// One step was taken, and taking it back gives [before].
  Future<void> undoes(MapWorld w, MapData before) async {
    expect(w.saved, isNot(before));
    w.c.undo();
    await w.settle();
    expect(w.saved, before);
    expect(w.c.canUndo, isFalse);
  }

  Finder tile(String id) => find.byKey(ValueKey('map-layer-$id'));
  Finder inTile(String id, Finder finder) => find.descendant(of: tile(id), matching: finder);

  testWidgets('the layer drawn on top is listed first, with its count', (t) async {
    final w = await open(t);
    expect(t.getTopLeft(tile('track')).dy, lessThan(t.getTopLeft(tile('plots')).dy));
    expect(inTile('plots', find.text('3 features')), findsOneWidget);
    expect(w.map.panel.isOpen, isTrue);
  });

  testWidgets('a layer\'s swatch has the legend\'s colors, the file\'s own', (t) async {
    final folder = MapFolder();
    final corners = [(0, 0), (0.004, 0), (0.004, 0.004), (0, 0)]
        .map((c) => '${seaLon + c.$1},${seaLat + c.$2}')
        .join(' ');
    final styled = utf8.encode(
      '<kml><Document><Placemark><Style><LineStyle><color>ff248846</color></LineStyle>'
      '<PolyStyle><color>66248846</color></PolyStyle></Style><Polygon><outerBoundaryIs><LinearRing>'
      '<coordinates>$corners</coordinates></LinearRing></outerBoundaryIs></Polygon></Placemark></Document></kml>',
    );
    final w = MapWorld(
      t,
      MapData.read({
        'layers': [kmlLayer(folder, 'survey', 'Survey', styled)],
      }),
      folder: folder,
      panel: true,
    );
    await w.pump(window: const Size(1100, 800));
    await w.enter();
    await w.settle();
    BoxDecoration swatch() =>
        t.widget<Container>(find.byKey(const ValueKey('map-swatch-survey'))).decoration! as BoxDecoration;
    expect(swatch().color, const Color(0x66468824));
    expect((swatch().border! as Border).top.color, const Color(0xFF468824));
    // A color the user chose goes over the file's.
    w.map.setColor('survey', 0x1A73E8);
    await w.settle();
    expect((swatch().border! as Border).top.color, const Color(0xFF1A73E8));
  });

  testWidgets('hide and show', (t) async {
    final w = await open(t);
    final before = w.saved;
    await w.tap(find.byTooltip('Hide Plots'));
    expect((w.saved['plots']! as MapLayer).isVisible, isFalse);
    expect(inTile('plots', find.text('Hidden')), findsOneWidget);
    expect(w.state.loader.scene.map((layer) => layer.id), ['track']);
    await undoes(w, before);
    expect(find.byTooltip('Hide Plots'), findsOneWidget);
  });

  testWidgets('reorder', (t) async {
    final w = await open(t);
    final before = w.saved;
    await w.tap(inTile('plots', find.text('Plots')));
    await w.tap(find.text('Move up'));
    expect([for (final layer in w.saved.layers) layer.id], ['track', 'plots']);
    expect([for (final layer in w.state.loader.scene) layer.id], ['track', 'plots']);
    await undoes(w, before);
  });

  testWidgets('rename: the field is written on Enter, as one step', (t) async {
    final w = await open(t);
    final before = w.saved;
    await w.tap(inTile('plots', find.text('Plots')));
    await t.enterText(inTile('plots', find.byType(TextField)), 'Skerries');
    expect(w.c.hasOpenEditorCommits, isTrue);
    expect(w.saved, before);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect(w.saved['plots']!.name, 'Skerries');
    expect(w.c.hasOpenEditorCommits, isFalse);
    await undoes(w, before);
    expect(t.widget<TextField>(inTile('plots', find.byType(TextField))).controller!.text, 'Plots');
  });

  testWidgets('rename: leaving the field writes it, an empty name is dropped, Escape drops', (t) async {
    final w = await open(t);
    await w.tap(inTile('plots', find.text('Plots')));
    final field = inTile('plots', find.byType(TextField));
    await t.enterText(field, 'Reef');
    // Open water: nothing is selected, so the panel stays.
    await t.tapAt(t.getTopLeft(w.surface) + const Offset(20, 200));
    await w.settle();
    expect(w.saved['plots']!.name, 'Reef');

    await t.enterText(field, '   ');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect(w.saved['plots']!.name, 'Reef');
    expect(t.widget<TextField>(field).controller!.text, 'Reef');

    await t.enterText(field, 'Nothing');
    await w.key(LogicalKeyboardKey.escape);
    expect(w.saved['plots']!.name, 'Reef');
    expect(t.widget<TextField>(field).controller!.text, 'Reef');
    expect(w.c.focusViewId, w.id);
  });

  testWidgets('rename: Tab out of the field writes it', (t) async {
    final w = await open(t);
    await w.tap(inTile('plots', find.text('Plots')));
    await t.enterText(inTile('plots', find.byType(TextField)), 'Shoal');
    await w.key(LogicalKeyboardKey.tab);
    expect(w.saved['plots']!.name, 'Shoal');
  });

  testWidgets('color, line width and label', (t) async {
    final w = await open(t);
    await w.tap(inTile('plots', find.text('Plots')));
    final before = w.saved;

    await w.tap(find.byTooltip('Green'));
    expect((w.saved['plots']! as MapLayer).color, mapPalette[2] & 0xFFFFFF);
    expect(w.state.loader.scene.first.color, mapPalette[2] & 0xFFFFFF);
    await undoes(w, before);

    await w.tap(inTile('plots', find.byType(DropdownButton<double>)));
    await w.tap(find.text('6').last);
    expect((w.saved['plots']! as MapLayer).width, 6);
    await undoes(w, before);

    await w.tap(inTile('plots', find.byType(DropdownButton<String>)));
    await w.tap(find.text('Owner').last);
    expect((w.saved['plots']! as MapLayer).label, 'Owner');
    expect(w.state.picture.labels.map((label) => label.text), contains('A. Keeper'));
    await undoes(w, before);
  });

  testWidgets('a shapefile has no style of its own: its choice is Default', (t) async {
    final w = await open(t);
    await w.tap(inTile('plots', find.text('Plots')));
    expect(inTile('plots', find.text('File\'s own')), findsNWidgets(2), reason: 'color and line width');
    expect(find.text('Default'), findsNothing);

    final folder = MapFolder();
    final shape = MapWorld(t, sparMap(folder), folder: folder, panel: true);
    await t.pumpWidget(const SizedBox());
    await shape.pump();
    await shape.enter();
    await shape.tap(inTile('s', find.text('Spar')));
    expect(inTile('s', find.text('Default')), findsNWidgets(2));
    expect(find.text('File\'s own'), findsNothing);
  });

  testWidgets('remove, and undo brings the layer back with its file', (t) async {
    final w = await open(t);
    final before = w.saved, files = w.folder.files.length;
    await w.tap(inTile('plots', find.text('Plots')));
    await w.tap(find.text('Remove layer'));
    expect(w.saved['plots'], isNull);
    expect(tile('plots'), findsNothing);
    expect(w.folder.files.length, files);
    await undoes(w, before);
    expect(tile('plots'), findsOneWidget);
  });

  testWidgets('zoom to a layer', (t) async {
    final w = await open(t);
    final zoom = w.view.camera.zoom;
    await w.tap(find.byTooltip('Zoom to Plots'));
    expect(w.view.camera.zoom, greaterThan(zoom));
    expect(w.view.camera.longitude, closeTo(seaLon + 0.004, 1e-6));
    expect(w.c.canUndo, isFalse);
  });

  test('a note is worded in the panel as in the import\'s report, without its count', () {
    for (final note in MapNote.values) {
      expect(mapNoteWords(note.name), MapImportText.noteWords(note), reason: note.name);
    }
    expect(MapImportText.noteWords(MapNote.binaryFields), 'Fields are left out, holding data that isn’t text.');
  });

  testWidgets('system, notes and file are said', (t) async {
    final w = await open(
      t,
      plots: {
        'summary': {
          'features': 3,
          'notes': ['zValues', 'something'],
        },
      },
    );
    await w.tap(inTile('plots', find.text('Plots')));
    expect(find.text('Coordinates: WGS84'), findsOneWidget);
    expect(find.text('From plots.kml'), findsOneWidget);
    expect(find.text('Heights (Z values) are left out.'), findsOneWidget);
    expect(find.text('Something a newer version of Noted names was left out.'), findsOneWidget);
    expect(find.text('Change coordinate system'), findsNothing);
  });

  /// Opens the question for another system and picks [code] in it.
  Future<void> pickSystem(WidgetTester t, MapWorld w, String code) async {
    await w.tap(inTile('s', find.text('Spar')));
    await w.tap(find.text('Change coordinate system'));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('map-import-search')), code);
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: find.byKey(const ValueKey('map-import-systems')), matching: find.text('EPSG:$code')));
    await t.pumpAndSettle();
  }

  testWidgets('the system the user chose can be changed, once where it puts it is shown', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, sparMap(folder), folder: folder, panel: true);
    await w.pump();
    await w.enter();
    final before = w.saved;
    final was = w.state.loader.scene.single.prepared.bounds!;
    await pickSystem(t, w, '32625');
    final there = MapBounds.tryOf(was.west + 6, was.south, was.east + 6, was.north)!;
    expect(find.text(MapImportText.bounds(there)), findsOneWidget);
    expect(w.saved, before, reason: 'a tap only shows it');
    await w.tap(find.text('Change'));
    await t.pumpAndSettle();
    await w.settle();
    final layer = w.saved['s']! as MapLayer;
    expect(layer.system.id, 'EPSG:32625');
    expect(layer.summary.bounds!.west, closeTo(was.west + 6, 1e-6));
    await undoes(w, before);
  });

  group('a system another device chose while one was picked here stays', () {
    const words = 'This layer\'s coordinate system was changed meanwhile. Choose again to replace it.';
    MapData taken(MapData data) =>
        (MapCommands(data).changeLayerSystem('s', 'EPSG:32626', name: 'Zone 26N', bounds: null) as MapChanged).data;

    Future<void> expectTheirs(MapWorld w, Map<String, Object?> theirs) async {
      await w.t.pumpAndSettle();
      await w.settle();
      expect(w.saved.json, theirs);
      expect(w.map.notice?.text, words);
    }

    testWidgets('with the question open', (t) async {
      final folder = MapFolder();
      final w = MapWorld(t, sparMap(folder), folder: folder, panel: true);
      await w.pump();
      await w.enter();
      await pickSystem(t, w, '32625');
      final theirs = taken(w.saved);
      await w.outside(theirs);
      await w.tap(find.text('Change'));
      await expectTheirs(w, theirs.json);
    });

    testWidgets('while the answer is checked', (t) async {
      final folder = MapFolder();
      Completer<void>? held;
      final w = MapWorld(
        t,
        sparMap(folder),
        folder: folder,
        panel: true,
        runner: (work) async {
          await held?.future;
          return work();
        },
      );
      await w.pump();
      await w.enter();
      await pickSystem(t, w, '32625');
      // What was seen was seen for other data, so it is read again.
      await w.outside((MapCommands(w.saved).renameLayer('s', 'Reef') as MapChanged).data);
      held = Completer<void>();
      await w.tap(find.text('Change'));
      await t.pump(const Duration(milliseconds: 400));
      final theirs = taken(w.saved);
      await w.outside(theirs);
      held.complete();
      held = null;
      await expectTheirs(w, theirs.json);
    });
  });

  testWidgets('a system the coordinates don\'t fit can\'t be taken', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, sparMap(folder), folder: folder, panel: true);
    await w.pump();
    await w.enter();
    final before = w.saved;
    await pickSystem(t, w, '4326');
    final change = t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Change'));
    expect(change.onPressed, isNull);
    await w.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(w.saved, before);
  });

  /// What the one point's layer takes while it is shown.
  Future<int> costOfSpar(WidgetTester t) async {
    final folder = MapFolder();
    final probe = MapWorld(t, sparMap(folder), folder: folder);
    await probe.pump();
    final cost = probe.module.budget.heldBytes;
    expect(cost, greaterThan(0));
    await t.pumpWidget(const SizedBox());
    return cost;
  }

  MapLimits totalOf(int bytes) {
    const desktop = MapLimits.desktop;
    return MapLimits(
      shpBytes: desktop.shpBytes,
      dbfBytes: desktop.dbfBytes,
      kmlBytes: desktop.kmlBytes,
      zipBytes: desktop.zipBytes,
      unzippedBytes: desktop.unzippedBytes,
      vertices: desktop.vertices,
      mapVertices: desktop.mapVertices,
      heldBytes: desktop.heldBytes,
      allHeldBytes: bytes,
    );
  }

  /// The spar, shown or hidden, and in front of it a second one that is shown.
  MapData twoSpars(MapFolder folder, {required bool isFirstShown}) {
    final spar = (sparMap(folder).json['layers']! as List).single as Map<String, Object?>;
    final data = MapData.read({
      'layers': [
        spar,
        {...spar, 'id': 'r', 'name': 'Reef'},
      ],
    });
    return isFirstShown ? data : (MapCommands(data).showLayer('s', visible: false) as MapChanged).data;
  }

  bool canChange(WidgetTester t) => t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Change')).onPressed != null;

  testWidgets('a layer over half of the memory can change its system', (t) async {
    final cost = await costOfSpar(t);
    final folder = MapFolder();
    final w = MapWorld(t, sparMap(folder), folder: folder, panel: true, limits: totalOf(cost));
    await w.pump();
    await w.enter();
    await pickSystem(t, w, '32625');
    expect(find.textContaining('Not enough memory'), findsNothing);
    expect(canChange(t), isTrue);
    expect(w.module.budget.heldBytes, cost);
  });

  testWidgets('what else is shown counts against the read for the question', (t) async {
    final cost = await costOfSpar(t);
    final folder = MapFolder();
    final data = twoSpars(folder, isFirstShown: false);
    final w = MapWorld(t, data, folder: folder, panel: true, limits: totalOf(cost));
    await w.pump();
    await w.enter();
    await pickSystem(t, w, '32625');
    expect(find.textContaining('Not enough memory'), findsOneWidget);
    expect(canChange(t), isFalse);
  });

  testWidgets('a hidden layer\'s system can be changed, with its bounds', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, twoSpars(folder, isFirstShown: false), folder: folder, panel: true);
    await w.pump();
    await w.enter();
    await pickSystem(t, w, '32625');
    expect(canChange(t), isTrue);
    await w.tap(find.text('Change'));
    await t.pumpAndSettle();
    await w.settle();
    final layer = w.saved['s']! as MapLayer;
    expect((layer.system.id, layer.isVisible), ('EPSG:32625', false));
    expect(layer.summary.bounds, isNotNull);
  });

  testWidgets('a read for the question ends with the map', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, sparMap(folder), folder: folder, panel: true);
    await w.pump();
    await w.enter();
    final release = Completer<void>();
    folder.held = release.future;
    await pickSystem(t, w, '32625');
    w.c.leaveFocusView();
    await t.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    final asked = folder.asked.length;
    release.complete();
    await t.pumpAndSettle();
    expect(folder.asked.skip(asked), isEmpty, reason: 'its file isn\'t read after the map is gone');
    expect(w.saved, sparMap(folder));
  });

  testWidgets('a file that changed while the question was open is read again', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, sparMap(folder), folder: folder, panel: true);
    await w.pump();
    await w.enter();
    await pickSystem(t, w, '32625');
    final moved = folder.add('spar.shp', onePointShapefile(600000, 4400000));
    final layers = sparMap(MapFolder()).json['layers']! as List;
    await w.outside(
      MapData.read({
        'layers': [
          {...layers.single as Map<String, Object?>, 'files': {'shp': moved}},
        ],
      }),
    );
    await w.tap(find.text('Change'));
    await t.pumpAndSettle();
    await w.settle();
    final layer = w.saved['s']! as MapLayer;
    expect(layer.system.id, 'EPSG:32625');
    expect(layer.summary.bounds!.west, closeTo(w.state.loader.scene.single.prepared.bounds!.west, 1e-9));
  });

  testWidgets('entries this version can\'t use are listed and can only be deleted', (t) async {
    final folder = MapFolder();
    final data = MapData.read({
      'layers': [
        kmlLayer(folder, 'plots', 'Plots', plotsKml()),
        {'id': 'x', 'name': 'Raster', 'format': 'raster'},
      ],
    });
    final w = MapWorld(t, data, folder: folder, panel: true);
    await w.pump();
    await w.enter();
    expect(find.text('Raster needs repair: this version of Noted can\'t use it.'), findsOneWidget);
    await w.tap(find.byTooltip('Delete the entry that needs repair'));
    expect(w.saved.problems, isEmpty);
    await undoes(w, data);
  });

  testWidgets('a layer without a color of its own shows the one it is drawn in', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, seaMap(folder), folder: folder, panel: true);
    await w.pump();
    await w.enter();
    for (final id in ['plots', 'track']) {
      final swatch = find.descendant(
        of: find.byKey(ValueKey('map-layer-$id')),
        matching: find.byWidgetPredicate(
          (widget) => widget is Container && widget.decoration is BoxDecoration && widget.constraints?.maxWidth == 12,
        ),
      );
      final border = (t.widget<Container>(swatch).decoration! as BoxDecoration).border! as Border;
      expect(border.top.color, Color(mapDefaultColor(id)), reason: id);
    }
  });

  testWidgets('a number that can\'t be saved is offered for removal', (t) async {
    final folder = MapFolder();
    final layer = jsonEncode(kmlLayer(folder, 'plots', 'Plots', plotsKml()));
    final w = MapWorld(
      t,
      MapData.empty(),
      folder: folder,
      raw: '{"units":"metric","layers":[$layer,{"id":"big","future":1e999}]}',
    );
    await w.pump();
    await w.enter();
    expect(
      find.text('1 entry can\'t be saved, so this map can\'t be changed. Removing it can\'t be undone.'),
      findsOneWidget,
    );
    await w.tap(find.text('Remove'));
    expect(w.saved.layers.single.id, 'plots');
    expect(w.saved.problems, isEmpty);
    expect(w.c.canUndo, isFalse);
  });

  testWidgets('units and title', (t) async {
    final w = await open(t);
    await w.tap(find.text('Map'));
    final before = w.saved;
    await w.tap(find.text('ft and mi'));
    expect(w.saved.units, MapUnits.imperial);
    await undoes(w, before);
    await t.enterText(find.widgetWithText(TextField, 'Title'), 'Reefs');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect(w.saved.title, 'Reefs');
    await undoes(w, before);
  });
}
