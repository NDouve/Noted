// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The box as it looks: light and dark, wide and at phone width. The places
// are invented, in open sea.

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart' show mapPinHeadRise;
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_box_map/src/ui/imagery_store.dart';

import 'imagery_support.dart' show FakeClient, FakePermission, blockNetwork;
import 'map_ui_support.dart';

/// A made-up sea floor, the same for every tile.
Future<Uint8List> _seaTile() {
  final recorder = ui.PictureRecorder(), canvas = Canvas(recorder);
  canvas.drawRect(const Rect.fromLTWH(0, 0, 256, 256), Paint()..color = const Color(0xFF1E4A66));
  canvas.drawOval(const Rect.fromLTWH(30, 60, 150, 90), Paint()..color = const Color(0xFF3F7D6A));
  canvas.drawOval(const Rect.fromLTWH(70, 80, 70, 40), Paint()..color = const Color(0xFFD9C89A));
  canvas.drawCircle(const Offset(200, 200), 26, Paint()..color = const Color(0xFF2C6480));
  return pngOf(recorder.endRecording().toImageSync(256, 256));
}

void main() {
  blockNetwork();
  setUpAll(loadFonts);
  final skip = !Platform.isLinux;

  const on = {
    'imagery': {'on': true, 'source': 'usgs-imagery'},
  };

  for (final brightness in Brightness.values) {
    for (final (width, window) in [('wide', const Size(1100, 800)), ('phone', const Size(390, 780))]) {
      final look = '${brightness.name}_$width';

      Future<MapWorld> open(
        WidgetTester t, {
        bool focus = true,
        bool panel = true,
        Map<String, Object?> more = const {},
        ImageryStore? tiles,
        FakePermission? permission,
        PickMapPage? pickPage,
      }) async {
        final folder = MapFolder();
        final w = MapWorld(
          t,
          seaMap(folder, more: more),
          folder: folder,
          panel: panel,
          tiles: tiles,
          permission: permission,
          size: width == 'phone' ? const Size(320, 240) : newMapBoxSize,
          pickFiles: noPick,
          pickPage: pickPage,
        );
        await w.pump(window: window, brightness: brightness, touch: width == 'phone');
        if (focus) await w.enter();
        return w;
      }

      Future<void> matches(WidgetTester t, String what) async {
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/map_${what}_$look.png'));
      }

      testWidgets('the box on the page, $look', (t) async {
        await open(t, focus: false);
        await matches(t, 'page');
      }, skip: skip);

      testWidgets('Focus view with layers and a selected feature, $look', (t) async {
        final w = await open(t);
        await w.click(w.place(seaLon + 0.0065, seaLat + 0.001));
        expect(w.map.selectedFeature, 2);
        w.map.openSettings('plots');
        w.map.showTab(MapPanelTab.layers);
        await w.settle();
        await matches(t, 'layers');
        w.map.showTab(MapPanelTab.features);
        await w.settle();
        await matches(t, 'feature');
      }, skip: skip);

      testWidgets('the features list, $look', (t) async {
        final w = await open(t);
        await w.tap(find.text('Features'));
        await matches(t, 'list');
      }, skip: skip);

      testWidgets('measuring, $look', (t) async {
        final w = await open(t, panel: false);
        w.map.setTool(MapTool.area);
        await w.settle();
        for (final (lon, lat) in [(0.001, 0.0015), (0.005, 0.0015), (0.005, 0.0045), (0.0015, 0.004)]) {
          await w.click(w.place(seaLon + lon, seaLat + lat));
        }
        await matches(t, 'measure');
      }, skip: skip);

      // A linked pin, one over an area, one without a name and one off the
      // plots.
      final pins = {
        'pins': [
          {'id': 'p', 'lon': seaLon + 0.002, 'lat': seaLat + 0.0005, 'name': 'Buoy'},
          {'id': 'q', 'lon': seaLon + 0.0042, 'lat': seaLat + 0.0035, 'name': 'Mooring', 'href': 'noted:page/${'0' * 16}'},
          {'id': 'u', 'lon': seaLon + 0.007, 'lat': seaLat + 0.0025},
          {'id': 'f', 'lon': seaLon - 0.0015, 'lat': seaLat + 0.0045, 'name': 'Fish trap'},
        ],
      };

      testWidgets('pins on the page, $look', (t) async {
        await open(t, focus: false, more: pins);
        await matches(t, 'pins_page');
      }, skip: skip);

      testWidgets('a selected pin, $look', (t) async {
        final w = await open(t, more: pins, pickPage: (context, host) async => null);
        w.map.selectPin('q');
        await w.settle();
        w.view.fitAll();
        await w.settle();
        await matches(t, 'pin');
        // The mark alone too: in the whole window it is within the tolerance.
        final head = w.place(seaLon + 0.0042, seaLat + 0.0035) - const Offset(0, mapPinHeadRise);
        final mark = (await t.runAsync(() async {
          final whole = await captureImage(t.element(find.byType(MaterialApp)));
          final recorder = ui.PictureRecorder(), canvas = Canvas(recorder);
          canvas.drawImageRect(
            whole,
            Rect.fromLTWH(head.dx.roundToDouble() - 20, head.dy.roundToDouble() - 20, 110, 48),
            const Rect.fromLTWH(0, 0, 110, 48),
            Paint(),
          );
          return recorder.endRecording().toImageSync(110, 48);
        }))!;
        await expectLater(mark, matchesGoldenFile('goldens/map_pin_mark_$look.png'));
      }, skip: skip);

      testWidgets('imagery on, $look', (t) async {
        final client = FakeClient();
        final bytes = (await t.runAsync(_seaTile))!;
        final permission = FakePermission(const []);
        final w = await open(
          t,
          panel: false,
          more: on,
          tiles: ImageryStore(open: () => client),
          permission: permission,
        );
        permission.allow(w.id);
        await w.settle();
        for (var i = 0; i < 20; i++) {
          client.answerAll(bytes: bytes);
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await w.settle();
        }
        expect(client.requests, isNotEmpty);
        await matches(t, 'imagery');
      }, skip: skip);

      testWidgets('the consent question, $look', (t) async {
        final w = await open(
          t,
          tiles: ImageryStore(open: FakeClient.new),
          permission: FakePermission(const []),
        );
        await w.tap(find.text('Map'));
        await w.tap(find.widgetWithText(SwitchListTile, 'Imagery'));
        await t.pumpAndSettle();
        await matches(t, 'consent');
      }, skip: skip);
    }
  }
}
