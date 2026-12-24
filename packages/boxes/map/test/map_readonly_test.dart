// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Focus view of a map that is read-only (design section 11): what changes
// nothing stays, and nothing else.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'imagery_support.dart' show FakePermission, blockNetwork;
import 'map_ui_support.dart';

void main() {
  blockNetwork();

  Future<MapWorld> open(
    WidgetTester t, {
    bool isReadOnly = false,
    bool sealed = false,
    Map<String, Object?> more = const {},
  }) async {
    final folder = MapFolder();
    final w = MapWorld(
      t,
      seaMap(folder, more: more),
      folder: folder,
      panel: true,
      sealed: sealed,
      pickFiles: noPick,
      permission: FakePermission(const []),
    );
    if (isReadOnly) w.c.readOnly = true;
    await w.pump();
    await w.enter();
    return w;
  }

  Finder inTile(String id, Finder finder) => find.descendant(of: find.byKey(ValueKey('map-layer-$id')), matching: finder);

  Future<void> selectEast(MapWorld w) => w.click(w.place(seaLon + 0.0065, seaLat + 0.001));

  bool enabled(MapWorld w, String id) => w.canvas.currentState!.commands[id]!.enabled;

  /// No control that writes the map, in any part of the panel.
  Future<void> expectNoEditControls(MapWorld w) async {
    await w.tap(find.text('Layers'));
    expect(find.text('Add layer'), findsNothing);
    expect(find.byTooltip('Hide Plots'), findsNothing);
    if (w.map.openLayer != 'plots') await w.tap(inTile('plots', find.text('Plots')));
    expect(inTile('plots', find.byType(TextField)), findsNothing);
    expect(find.text('Color'), findsNothing);
    expect(find.text('Line width'), findsNothing);
    expect(find.text('Label by'), findsNothing);
    expect(find.text('Remove layer'), findsNothing);
    expect(find.text('Move down'), findsNothing);
    expect(find.text('From plots.kml'), findsOneWidget);
    await w.tap(find.text('Map'));
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Units'), findsNothing);
    expect(find.text('On the page'), findsNothing);
    expect(find.text('Imagery'), findsNothing);
    expect(find.text('Measure'), findsOneWidget);
  }

  for (final (name, isReadOnly, sealed) in [('a read-only page', true, false), ('a sealed box', false, true)]) {
    testWidgets('$name: features are selected, cycled, listed, zoomed to and measured', (t) async {
      final w = await open(t, isReadOnly: isReadOnly, sealed: sealed);
      final before = w.saved;
      await selectEast(w);
      expect(find.textContaining('Area: '), findsOneWidget);
      expect(find.text('C. Gull'), findsOneWidget);
      await w.click(w.place(seaLon + 0.002, seaLat + 0.002));
      final first = w.map.selectedFeature;
      await w.key(LogicalKeyboardKey.keyN);
      expect(w.map.selectedFeature, isNot(first));

      await w.tap(find.text('All features'));
      await t.enterText(find.byType(TextField), 'gull');
      await w.settle();
      expect(find.text('North plot'), findsNothing);
      final zoom = w.view.camera.zoom;
      await w.tap(find.text('East plot'));
      expect(w.view.camera.zoom, greaterThan(zoom));

      await w.tap(find.text('Layers'));
      final middle = w.view.camera.longitude;
      await w.tap(find.byTooltip('Zoom to Track'));
      expect(w.view.camera.longitude, isNot(middle));

      w.state.surfaceFocus.requestFocus();
      await w.settle();
      await w.key(LogicalKeyboardKey.keyM);
      await w.click(w.middle - const Offset(80, 0));
      await w.click(w.middle + const Offset(80, 0));
      expect(w.map.measure!.points, hasLength(2));
      expect(find.byKey(mapMeasureCardKey), findsOneWidget);
      await w.key(LogicalKeyboardKey.escape);
      await w.key(LogicalKeyboardKey.escape);
      await w.key(LogicalKeyboardKey.delete);
      expect(w.record, isNotNull);
      expect(w.saved, before);
    });

    testWidgets('$name: no control edits, no file is taken', (t) async {
      final w = await open(t, isReadOnly: isReadOnly, sealed: sealed);
      expect(w.c.fileTaker, isNull);
      expect(find.text('Sea plots'), findsOneWidget, reason: 'the title, which has no field');
      await expectNoEditControls(w);
    });
  }

  testWidgets('the commands that edit are off, the others work', (t) async {
    final w = await open(t, isReadOnly: true);
    for (final id in [
      MapCommandIds.addLayer,
      MapCommandIds.imagery,
      MapCommandIds.showOnPage,
      MapCommandIds.units,
      MapCommandIds.unitsOf(MapUnits.imperial),
    ]) {
      expect(enabled(w, id), isFalse, reason: id);
    }
    for (final id in [
      MapCommandIds.tool(MapTool.select),
      MapCommandIds.tool(MapTool.distance),
      MapCommandIds.tool(MapTool.area),
      MapCommandIds.panel,
      MapCommandIds.layers,
      MapCommandIds.features,
      MapCommandIds.zoomIn,
      MapCommandIds.zoomOut,
      MapCommandIds.fit,
    ]) {
      expect(enabled(w, id), isTrue, reason: id);
    }
    await selectEast(w);
    expect(enabled(w, MapCommandIds.zoomToSelection), isTrue);
  });

  testWidgets('fit everything on the page is off where the page shows its own area', (t) async {
    final w = await open(
      t,
      isReadOnly: true,
      more: {
        'view': {
          'bounds': [seaLon, seaLat, seaLon + 0.01, seaLat + 0.01],
        },
      },
    );
    expect(w.map.data.view, isNotNull);
    expect(enabled(w, MapCommandIds.fitOnPage), isFalse);
  });

  testWidgets('turning read-only writes the open name and keeps the selection and the measurement', (t) async {
    final w = await open(t);
    await selectEast(w);
    w.map.setTool(MapTool.distance);
    await w.settle();
    await w.click(w.middle - const Offset(80, 0));
    await w.click(w.middle + const Offset(80, 0));
    final map = w.map, feature = map.selectedFeature;
    await w.tap(find.text('Layers'));
    await w.tap(inTile('plots', find.text('Plots')));
    await t.enterText(inTile('plots', find.byType(TextField)), 'Skerries');
    await t.pump();

    w.c.readOnly = true;
    await w.settle();
    expect(w.saved['plots']!.name, 'Skerries');
    expect(w.map, same(map));
    expect(map.selectedLayer, 'plots');
    expect(map.selectedFeature, feature);
    expect(map.measure!.points, hasLength(2));
    expect(find.byKey(mapMeasureCardKey), findsOneWidget);
    expect(inTile('plots', find.byType(TextField)), findsNothing);
    expect(w.c.fileTaker, isNull);

    w.c.readOnly = false;
    await w.settle();
    expect(w.map, same(map));
    expect(inTile('plots', find.byType(TextField)), findsOneWidget);
    expect(find.text('Add layer'), findsOneWidget);
    expect(w.c.fileTaker, isNotNull);
    expect(enabled(w, MapCommandIds.addLayer), isTrue);
    expect(map.measure!.points, hasLength(2));
  });

  testWidgets('a page shown read-only without the controller writes the open name', (t) async {
    final w = await open(t);
    await w.tap(inTile('plots', find.text('Plots')));
    await t.enterText(inTile('plots', find.byType(TextField)), 'Skerries');
    await t.pump();
    w.frozen.value = true;
    await w.settle();
    expect(w.saved['plots']!.name, 'Skerries');
    expect(w.c.hasOpenEditorCommits, isFalse);
    expect(inTile('plots', find.byType(TextField)), findsNothing);
  });

  testWidgets('the question for another system closes with a page that turns read-only', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, sparMap(folder), folder: folder, panel: true);
    await w.pump();
    await w.enter();
    await w.tap(inTile('s', find.text('Spar')));
    await w.tap(find.text('Change coordinate system'));
    await t.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    w.c.readOnly = true;
    await t.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('an import under way ends with a page that turns read-only', (t) async {
    final w = await open(t);
    final before = w.saved;
    final bytes = trackKml();
    w.c.fileTaker!([OfferedFile('far.kml', length: bytes.length, read: () async => bytes)]);
    await t.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    w.c.readOnly = true;
    await t.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(w.saved, before);
  });

  testWidgets('a layer whose system the user chose has no button to change it', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, sparMap(folder), folder: folder, panel: true);
    w.c.readOnly = true;
    await w.pump();
    await w.enter();
    await w.tap(inTile('s', find.text('Spar')));
    expect(find.text('From spar.shp'), findsOneWidget);
    expect(find.text('Change coordinate system'), findsNothing);
  });

  testWidgets('entries that can\'t be saved are not offered for removal', (t) async {
    final w = MapWorld(t, MapData.read(const {}), panel: true, raw: '{"pins":[{"id":"u","lon":1,"lat":1,"x":1e999}]}');
    await w.pump();
    await w.enter();
    expect(find.text('Remove'), findsOneWidget);
    w.c.readOnly = true;
    await w.settle();
    expect(find.text('Remove'), findsNothing);
    expect(find.textContaining('can\'t be saved'), findsNothing);
  });

  testWidgets('an entry that needs repair is named and has no Delete', (t) async {
    final folder = MapFolder();
    final data = MapData.read({
      'layers': [
        {'id': 'x', 'name': 'Raster', 'format': 'raster'},
      ],
    });
    final w = MapWorld(t, data, folder: folder, panel: true, pickFiles: noPick);
    w.c.readOnly = true;
    await w.pump();
    await w.enter();
    expect(find.textContaining('Raster needs repair'), findsOneWidget);
    expect(find.byTooltip('Delete the entry that needs repair'), findsNothing);
  });

  testWidgets('an empty map that is read-only asks for nothing', (t) async {
    final w = MapWorld(t, MapData.read(const {}), panel: true, pickFiles: noPick);
    w.c.readOnly = true;
    await w.pump();
    await w.enter();
    expect(find.text('No layers.'), findsOneWidget);
    expect(find.textContaining('Add a'), findsNothing);
    expect(find.textContaining('Drop a'), findsNothing);
  });
}
