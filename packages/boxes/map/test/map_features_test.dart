// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Selecting features, their fields and sizes, and the list with its filter.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/src/ui/map_panel_features.dart';
import 'package:noted_box_map/src/ui/map_search.dart';
import 'package:noted_box_map/src/ui/map_words.dart';

import 'imagery_support.dart' show blockNetwork;
import 'map_ui_support.dart';
import 'scene_support.dart';

void main() {
  blockNetwork();

  Future<MapWorld> open(WidgetTester t, {Map<String, Object?> more = const {}}) async {
    final folder = MapFolder();
    final w = MapWorld(t, seaMap(folder, more: more), folder: folder, panel: true);
    await w.pump();
    await w.enter();
    return w;
  }

  Finder details(String text) => find.descendant(of: find.byKey(mapFeatureDetailsKey), matching: find.text(text));

  group('a click', () {
    testWidgets('selects the nearest and shows its layer, fields and area', (t) async {
      final w = await open(t);
      final said = announced(t);
      await w.click(w.place(seaLon + 0.0065, seaLat + 0.001));
      expect(w.map.tab, MapPanelTab.features);
      expect(details('East plot'), findsNWidgets(2), reason: 'the heading and the field');
      expect(details('Area in Plots'), findsOneWidget);
      expect(details('Owner'), findsOneWidget);
      expect(details('C. Gull'), findsOneWidget);
      expect(find.textContaining('Area: '), findsOneWidget);
      expect(find.textContaining('Perimeter: '), findsOneWidget);
      // Plain text that can be selected and copied.
      expect(find.widgetWithText(SelectableText, 'C. Gull'), findsOneWidget);
      expect(said, contains('Selected East plot in Plots'));
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('a line has its length, a point neither', (t) async {
      final w = await open(t);
      await w.click(w.place(seaLon + 0.007, seaLat + 0.0052));
      expect(details('Line in Track'), findsOneWidget);
      expect(find.textContaining('Length: '), findsOneWidget);
      await w.click(w.place(seaLon + 0.002, seaLat + 0.0045));
      expect(details('Point in Track'), findsOneWidget);
      expect(find.textContaining('Length'), findsNothing);
      expect(find.textContaining('Area'), findsNothing);
    });

    testWidgets('a second click there takes the next, and so does N', (t) async {
      final w = await open(t);
      // Inside both the inner plot and the north one.
      final at = w.place(seaLon + 0.0015, seaLat + 0.0025);
      await w.click(at);
      final first = w.map.selectedFeature;
      expect(find.text('1 of 2 here'), findsOneWidget);
      await w.click(at);
      expect(w.map.selectedFeature, isNot(first));
      expect(find.text('2 of 2 here'), findsOneWidget);
      await w.click(at);
      expect(w.map.selectedFeature, first);
      await w.tap(find.byTooltip('Next feature here'));
      expect(w.map.selectedFeature, isNot(first));
      w.state.surfaceFocus.requestFocus();
      await w.settle();
      await w.key(LogicalKeyboardKey.keyN);
      expect(w.map.selectedFeature, first);
    });

    testWidgets('on nothing clears the selection; Escape does too', (t) async {
      final w = await open(t);
      await w.click(w.place(seaLon + 0.0065, seaLat + 0.001));
      await w.click(t.getTopLeft(w.surface) + const Offset(10, 300));
      expect(w.map.selectedLayer, isNull);
      expect(w.state.selection.drawn, 1);
      await w.click(w.place(seaLon + 0.0065, seaLat + 0.001));
      w.state.surfaceFocus.requestFocus();
      await w.settle();
      await w.key(LogicalKeyboardKey.escape);
      expect(w.map.selectedLayer, isNull);
      expect(w.c.focusViewId, w.id);
    });

    testWidgets('from the keyboard: Enter takes the middle, again the next', (t) async {
      final w = await open(t);
      w.view.show(MapBounds.tryOf(seaLon + 0.0012, seaLat + 0.0022, seaLon + 0.0018, seaLat + 0.0028)!);
      await w.settle();
      await w.key(LogicalKeyboardKey.enter);
      final first = w.map.selectedFeature;
      expect(w.map.selectedLayer, 'plots');
      expect(w.map.crosshair.value, isTrue);
      await w.key(LogicalKeyboardKey.enter);
      expect(w.map.selectedFeature, isNot(first));
    });

    testWidgets('a long value is cut where it is shown, and all fields are there', (t) async {
      final folder = MapFolder();
      final many = {for (var i = 0; i < 40; i++) 'field$i': 'value$i', 'long': 'x' * 20000};
      final kml =
          '<kml><Placemark><name>Spar</name><ExtendedData>'
          '${[for (final e in many.entries) '<Data name="${e.key}"><value>${e.value}</value></Data>'].join()}'
          '</ExtendedData><Point><coordinates>$seaLon,$seaLat</coordinates></Point></Placemark></kml>';
      final w = MapWorld(
        t,
        MapData.read({
          'layers': [kmlLayer(folder, 'p', 'Spars', Uint8List.fromList(kml.codeUnits))],
        }),
        folder: folder,
        panel: true,
      );
      await w.pump();
      await w.enter();
      await w.click(w.place(seaLon, seaLat));
      final list = find.descendant(of: find.byKey(mapFeatureDetailsKey), matching: find.byType(Scrollable)).first;
      await t.scrollUntilVisible(find.text('value39'), 300, scrollable: list);
      final long = find.byWidgetPredicate((widget) => widget is SelectableText && widget.data!.startsWith('xxx'));
      await t.scrollUntilVisible(long, 300, scrollable: list);
      expect(t.widget<SelectableText>(long).data!.length, mapValueLength);
    });

    // The readers cut at the same length; the panel does not count on it.
    testWidgets('a value of more than $mapValueLength characters is cut in the panel', (t) async {
      Future<MapLayerRead> longer(MapLayerRead Function() work) async => switch (work()) {
        MapLayerReadDone(:final layer) => MapLayerReadDone(MapPreparedLayer(_longValues(layer.features))),
        final other => other,
      };
      final folder = MapFolder();
      final w = MapWorld(t, seaMap(folder), folder: folder, panel: true, runner: longer);
      await w.pump();
      await w.enter();
      await w.click(w.place(seaLon + 0.0065, seaLat + 0.001));
      // The heading is a value too, and shorter.
      final lengths = [
        for (final words in t.widgetList<SelectableText>(find.byType(SelectableText)))
          if (words.data!.startsWith('yyy')) words.data!.length,
      ]..sort();
      expect(lengths.last, mapValueLength);
    });

    testWidgets('a size that isn\'t available is said in words', (t) async {
      final folder = MapFolder();
      // Nearly opposite places have no length.
      final kml =
          '<kml><Placemark><name>Far</name><LineString><coordinates>0,0 179.7,0</coordinates></LineString></Placemark></kml>';
      final w = MapWorld(
        t,
        MapData.read({
          'layers': [kmlLayer(folder, 'f', 'Far', Uint8List.fromList(kml.codeUnits))],
        }),
        folder: folder,
        panel: true,
      );
      await w.pump();
      await w.enter();
      w.map.selectFeature('f', 0);
      await w.settle();
      expect(find.text('Length isn\'t available for this line.'), findsOneWidget);
    });
  });

  group('the list', () {
    testWidgets('lists the features, the top layer first, and a tap zooms to one', (t) async {
      final w = await open(t);
      await w.tap(find.text('Features'));
      expect(find.text('6 features'), findsOneWidget);
      expect(t.getTopLeft(find.text('Boat track')).dy, lessThan(t.getTopLeft(find.text('North plot')).dy));
      final zoom = w.view.camera.zoom;
      await w.tap(find.text('Inner plot'));
      expect(w.map.selectedLayer, 'plots');
      expect(w.view.camera.zoom, greaterThan(zoom));
      expect(w.view.camera.longitude, closeTo(seaLon + 0.002, 1e-6));
      await w.tap(find.text('All features'));
      expect(find.byKey(mapFeatureListKey), findsOneWidget);
    });

    testWidgets('a filter by text finds by any field, without case', (t) async {
      final w = await open(t);
      await w.tap(find.text('Features'));
      await t.enterText(find.byKey(mapFilterKey), 'gull');
      await w.settle();
      expect(find.text('1 match'), findsOneWidget);
      expect(find.text('East plot'), findsOneWidget);
      expect(find.text('North plot'), findsNothing);
      // The filter stays when the panel goes to a feature and back.
      await w.tap(find.text('East plot'));
      await w.tap(find.text('All features'));
      expect(find.text('1 match'), findsOneWidget);
    });

    test('a feature is called by its label, else a text field, else its kind', () {
      final named = layerOf([point(0, 0)]);
      expect(mapFeatureName(named, 0), 'F0');
      final none = layerOf([point(0, 0)], values: Names((_) => ''));
      expect(mapFeatureName(none, 0), 'Point 1');
    });

    testWidgets('counting work: 200,000 features are filtered a slice a frame, only what shows is decoded', (t) async {
      final values = Names();
      final features = parcels(columns: 500, rows: 400, vertices: 5);
      final prepared = MapPreparedLayer(
        MapFeatures(
          kinds: features.kinds,
          featureParts: features.featureParts,
          partStarts: features.partStarts,
          coordinates: features.coordinates,
          fields: features.fields,
          values: values,
        ),
      );
      final search = MapFeatureSearch();
      addTearDown(search.dispose);
      search.show([MapSceneLayer('a', prepared)], '');
      expect(search.length, 200000);
      expect(search.at(199999).$2, 199999);
      expect(values.read, 0);

      search.show([MapSceneLayer('a', prepared)], 'f19999');
      expect(values.read, 0, reason: 'nothing while a widget builds');
      await t.pump();
      expect(values.read, lessThanOrEqualTo(mapSearchSlice));
      expect(search.isSearching, isTrue);
      while (search.isSearching) {
        await t.pump();
      }
      expect(search.mostInSlice, lessThanOrEqualTo(mapSearchSlice + 1));
      // F19999 and F199990 to F199999.
      expect(search.length, 11);
      expect(values.read, 200000);
    });
  });

  testWidgets('counting work: the list builds only the rows in view', (t) async {
    final folder = MapFolder();
    final kml = StringBuffer('<kml><Document>');
    for (var i = 0; i < 5000; i++) {
      kml.write('<Placemark><name>p$i</name><Point><coordinates>$seaLon,$seaLat</coordinates></Point></Placemark>');
    }
    kml.write('</Document></kml>');
    final w = MapWorld(
      t,
      MapData.read({
        'layers': [kmlLayer(folder, 'm', 'Many', Uint8List.fromList('$kml'.codeUnits))],
      }),
      folder: folder,
      panel: true,
    );
    await w.pump();
    await w.enter();
    await w.tap(find.text('Features'));
    expect(find.text('5,000 features'), findsOneWidget);
    // Those kept out of view count too.
    expect(find.textContaining(RegExp(r'^p\d+$'), skipOffstage: false).evaluate().length, lessThan(60));
  });
}

/// [features] with values no reader of today would give.
MapFeatures _longValues(MapFeatures features) => MapFeatures(
  kinds: features.kinds,
  featureParts: features.featureParts,
  partStarts: features.partStarts,
  coordinates: features.coordinates,
  fields: features.fields,
  values: _Long(),
);

final class _Long implements MapFieldValues {
  @override
  String valueOf(int feature, int field) => 'y' * (mapValueLength + 500);

  @override
  int get heldBytes => 0;
}
