// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The panel's layers: every change one undo step, and import.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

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

  testWidgets('the system the user chose can be changed, read again with it', (t) async {
    final folder = MapFolder();
    final shp = _onePointShapefile(500000, 4400000);
    final w = MapWorld(
      t,
      MapData.read({
        'layers': [
          {
            'id': 's',
            'name': 'Spar',
            'format': 'shapefile',
            'files': {'shp': folder.add('spar.shp', shp)},
            'crs': {'from': 'user', 'id': 'EPSG:32624', 'name': 'WGS 84 / UTM zone 24N'},
            'summary': {'features': 1},
          },
        ],
      }),
      folder: folder,
      panel: true,
    );
    await w.pump();
    await w.enter();
    final before = w.saved;
    final was = w.state.loader.scene.single.prepared.bounds!;
    await w.tap(inTile('s', find.text('Spar')));
    await w.tap(find.text('Change coordinate system'));
    await t.enterText(find.widgetWithText(TextField, 'Search by name or EPSG code'), '32625');
    await w.settle();
    await w.tap(find.text('EPSG:32625'));
    await w.settle();
    final layer = w.saved['s']! as MapLayer;
    expect(layer.system.id, 'EPSG:32625');
    expect(layer.summary.bounds!.west, closeTo(was.west + 6, 1e-6));
    await undoes(w, before);
  });

  testWidgets('a system the coordinates don\'t fit changes nothing', (t) async {
    final folder = MapFolder();
    final w = MapWorld(
      t,
      MapData.read({
        'layers': [
          {
            'id': 's',
            'name': 'Spar',
            'format': 'shapefile',
            'files': {'shp': folder.add('spar.shp', _onePointShapefile(500000, 4400000))},
            'crs': {'from': 'user', 'id': 'EPSG:32624', 'name': 'x'},
          },
        ],
      }),
      folder: folder,
      panel: true,
    );
    await w.pump();
    await w.enter();
    final before = w.saved;
    await w.tap(inTile('s', find.text('Spar')));
    await w.tap(find.text('Change coordinate system'));
    await t.enterText(find.widgetWithText(TextField, 'Search by name or EPSG code'), '4326');
    await w.settle();
    await w.tap(find.text('EPSG:4326'));
    await w.settle();
    expect(w.saved, before);
    expect(find.textContaining('The system wasn\'t changed.'), findsOneWidget);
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
      expect((t.widget<Container>(swatch).decoration! as BoxDecoration).color, Color(mapDefaultColor(id)), reason: id);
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

/// A shapefile of one point at [x], [y].
Uint8List _onePointShapefile(double x, double y) {
  final bytes = ByteData(100 + 8 + 20);
  bytes
    ..setInt32(0, 9994)
    ..setInt32(24, bytes.lengthInBytes ~/ 2)
    ..setInt32(28, 1000, Endian.little)
    ..setInt32(32, 1, Endian.little)
    ..setFloat64(36, x, Endian.little)
    ..setFloat64(44, y, Endian.little)
    ..setFloat64(52, x, Endian.little)
    ..setFloat64(60, y, Endian.little)
    ..setInt32(100, 1)
    ..setInt32(104, 10)
    ..setInt32(108, 1, Endian.little)
    ..setFloat64(112, x, Endian.little)
    ..setFloat64(120, y, Endian.little);
  return bytes.buffer.asUint8List();
}
