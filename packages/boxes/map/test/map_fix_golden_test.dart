// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Imagery that isn't there, and labels on areas with a hole or two parts. The
// places are invented, in open sea.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_box_map/src/ui/imagery_client.dart';
import 'package:noted_box_map/src/ui/imagery_store.dart';

import 'imagery_support.dart' show FakeClient, FakePermission, blockNetwork, settle;
import 'map_ui_support.dart';

String _ring(double lon, double lat, double width, double height) => [
  for (final (x, y) in [(0.0, 0.0), (width, 0.0), (width, height), (0.0, height), (0.0, 0.0)]) '${lon + x},${lat + y}',
].join(' ');

String _polygon(String outer, [String? hole]) =>
    '<Polygon><outerBoundaryIs><LinearRing><coordinates>$outer</coordinates></LinearRing></outerBoundaryIs>'
    '${hole == null ? '' : '<innerBoundaryIs><LinearRing><coordinates>$hole</coordinates></LinearRing></innerBoundaryIs>'}'
    '</Polygon>';

String _placemark(String name, String geometry) =>
    '<Placemark><ExtendedData><Data name="Label"><value>$name</value></Data></ExtendedData>$geometry</Placemark>';

/// A reef with a lagoon in it, and a bank in two parts.
MapData _shapes(MapFolder folder) => MapData.read({
  'units': 'metric',
  'layers': [
    kmlLayer(
      folder,
      'shapes',
      'Shapes',
      utf8.encode(
        '<kml><Document>'
        '${_placemark('Ring reef', _polygon(_ring(seaLon, seaLat, 0.006, 0.005), _ring(seaLon + 0.001, seaLat + 0.001, 0.004, 0.003)))}'
        '${_placemark('Twin banks', '<MultiGeometry>${_polygon(_ring(seaLon + 0.008, seaLat, 0.002, 0.003))}'
            '${_polygon(_ring(seaLon + 0.013, seaLat, 0.003, 0.004))}</MultiGeometry>')}'
        '</Document></kml>',
      ),
      more: {'label': 'Label'},
    ),
  ],
});

void main() {
  blockNetwork();
  setUpAll(loadFonts);
  final skip = !Platform.isLinux;

  for (final brightness in Brightness.values) {
    Future<void> matches(WidgetTester t, String what) async {
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/map_${what}_${brightness.name}.png'));
    }

    testWidgets('labels on a holed and a two-part area, ${brightness.name}', (t) async {
      final folder = MapFolder();
      final w = MapWorld(t, _shapes(folder), folder: folder);
      await w.pump(brightness: brightness);
      await w.enter();
      expect(w.state.picture.labels, hasLength(2));
      await matches(t, 'labels');
    }, skip: skip);

    for (final (width, window, size) in [
      ('wide', const Size(1100, 800), newMapBoxSize),
      ('phone', const Size(390, 780), const Size(320, 240)),
    ]) {
      Future<FakeClient> open(WidgetTester t) async {
        final folder = MapFolder();
        final client = FakeClient();
        final permission = FakePermission(const []);
        final w = MapWorld(
          t,
          seaMap(folder, more: const {
            'imagery': {'on': true, 'source': 'usgs-imagery'},
          }),
          size: size,
          folder: folder,
          tiles: ImageryStore(open: () => client),
          permission: permission,
        );
        await w.pump(window: window, brightness: brightness, touch: width == 'phone');
        permission.allow(w.id);
        // On the page at phone width, in Focus view in the wide window.
        if (width == 'wide') await w.enter();
        await w.settle();
        return client;
      }

      testWidgets('imagery loading, ${brightness.name} $width', (t) async {
        await open(t);
        // A line of small words is within the pictures' tolerance.
        expect(find.text(imageryLoadingText), findsOneWidget);
        await matches(t, 'imagery_loading_$width');
      }, skip: skip);

      testWidgets('imagery failed, ${brightness.name} $width', (t) async {
        final client = await open(t);
        while (client.open.isNotEmpty) {
          for (final request in client.open) {
            request.answer(const TileMissing());
          }
          await settle(t);
        }
        // The narrow one is on the page, where the map can't be moved.
        expect(find.text(width == 'wide' ? imageryFailedText : imageryFailedOnPageText), findsOneWidget);
        await matches(t, 'imagery_failed_$width');
      }, skip: skip);
    }
  }
}
