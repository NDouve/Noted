// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The box on the page, and pan and zoom in Focus view.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart' show imageryConsentText;
import 'package:noted_box_map/src/ui/map_overlay.dart';
import 'package:noted_box_map/src/ui/map_panel.dart';

import 'imagery_support.dart' show FakePermission, blockNetwork;
import 'map_ui_support.dart';

void main() {
  blockNetwork();

  String scaleLabel(WidgetTester t) => t.widget<MapScaleBarView>(find.byType(MapScaleBarView)).bar.label;

  group('on the page', () {
    testWidgets('the map is drawn fitted, with its title and a scale bar', (t) async {
      final folder = MapFolder();
      final w = MapWorld(t, seaMap(folder), folder: folder);
      await w.pump();
      expect(find.text('Sea plots'), findsOneWidget);
      expect(w.state.picture.hasPicture, isTrue);
      expect(scaleLabel(t), endsWith(' m'));
      expect(w.status, '2 layers');
      final camera = w.view.camera;
      for (final (lon, lat) in [(seaLon - 0.002, seaLat - 0.002), (seaLon + 0.008, seaLat + 0.006)]) {
        final at = camera.toScreen(lon, lat);
        expect(at.x, inInclusiveRange(0, camera.width));
        expect(at.y, inInclusiveRange(0, camera.height));
      }
    });

    testWidgets('it shows the view the page keeps, in the map\'s units', (t) async {
      final folder = MapFolder();
      final w = MapWorld(
        t,
        seaMap(
          folder,
          more: {
            'units': 'imperial',
            'view': {
              'bounds': [seaLon, seaLat, seaLon + 0.001, seaLat + 0.001],
            },
          },
        ),
        folder: folder,
      );
      await w.pump();
      expect(w.view.camera.longitude, closeTo(seaLon + 0.0005, 1e-9));
      expect(scaleLabel(t), endsWith(' ft'));
    });

    testWidgets('an empty map says how to start', (t) async {
      final w = MapWorld(t, MapData.empty());
      await w.pump();
      expect(find.text('Nothing on this map yet. Select Edit map, then add a layer.'), findsOneWidget);
      expect(find.byType(MapScaleBarView), findsNothing);
      await w.tap(find.byKey(mapEditButtonKey));
      expect(w.c.focusViewId, w.id);
    });

    testWidgets('a missing file says so, and the map fills in when it comes', (t) async {
      final folder = MapFolder();
      final data = MapData.read({
        'layers': [kmlLayer(folder, 'plots', 'Plots', plotsKml(), isThere: false)],
      });
      final w = MapWorld(t, data, folder: folder);
      await w.pump();
      expect(w.status, 'Plots: Its file isn\'t here yet.');
      expect(w.state.picture.hasPicture, isFalse);
      folder.arrive(data.layers.single.files['kml']!['file']! as String, plotsKml());
      await w.settle();
      expect(w.status, '1 layer');
      expect(w.state.picture.hasPicture, isTrue);
    });

    testWidgets('too large, damaged, newer and unusable layers say so', (t) async {
      final folder = MapFolder();
      final large = kmlLayer(folder, 'a', 'Large', plotsKml());
      (large['files']! as Map)['kml'] = {
        ...(large['files']! as Map)['kml']! as Map<String, Object?>,
        'size': 200 * 1024 * 1024,
      };
      // What the folder says of its length, without the bytes.
      final huge = _HugeFolder(folder, (large['files']! as Map)['kml']['file'] as String);
      final damaged = kmlLayer(folder, 'b', 'Broken', trackKml());
      folder.files[(damaged['files']! as Map)['kml']['file'] as String] = Uint8List.fromList(
        List.filled((damaged['files']! as Map)['kml']['size'] as int, 65),
      );
      final w = MapWorld(
        t,
        MapData.read({
          'layers': [
            large,
            damaged,
            {
              ...kmlLayer(folder, 'c', 'Newer', plotsKml()),
              'format': 'shapefile',
              'files': {
                'zip': folder.add('z.zip', Uint8List.fromList([1])),
              },
              'member': 'm',
              'crs': {'from': 'user', 'id': 'EPSG:999999', 'name': 'x'},
            },
            {'id': 'd', 'name': 'Odd', 'format': 'geojson'},
          ],
        }),
        folder: huge,
        size: const Size(800, 400),
      );
      await w.pump();
      expect(w.status, contains('Large: Too large for this device.'));
      expect(w.status, contains('Broken: '));
      expect(w.status, contains('Newer: Needs a newer version of Noted.'));
      expect(w.status, contains('1 entry needs repair'));
      expect(find.byTooltip(w.status), findsOneWidget);
    });

    testWidgets('pan, wheel, pinch and drag over the map are the canvas\'s', (t) async {
      final folder = MapFolder();
      final w = MapWorld(t, seaMap(folder), folder: folder);
      await w.pump();
      final camera = w.view.camera;
      await w.wheel(w.middle, 200);
      await t.dragFrom(w.middle, const Offset(60, 40), kind: PointerDeviceKind.mouse);
      final a = await t.startGesture(w.middle - const Offset(20, 0));
      final b = await t.startGesture(w.middle + const Offset(20, 0));
      await a.moveBy(const Offset(-30, 0));
      await b.moveBy(const Offset(30, 0));
      await a.up();
      await b.up();
      await t.pumpAndSettle();
      expect(w.view.camera.zoom, camera.zoom);
      expect((w.view.camera.centerX, w.view.camera.centerY), (camera.centerX, camera.centerY));
      expect(w.map0, isNull);
    });

    testWidgets('on a small box nothing scrolls: the wheel over the imagery card is the canvas\'s', (t) async {
      final folder = MapFolder();
      final permission = FakePermission(const []);
      final w = MapWorld(
        t,
        seaMap(folder, more: {'imagery': {'on': true, 'source': 'usgs-imagery'}}),
        size: const Size(260, 180),
        folder: folder,
        permission: permission,
      );
      await w.pump();
      expect(find.descendant(of: find.byType(MapBoxView), matching: find.byType(Scrollable)), findsNothing);
      final card = t.getRect(find.byKey(mapAskKey)), before = t.getTopLeft(w.surface);
      await w.wheel(Offset(card.center.dx, card.bottom - 30), 120);
      expect(t.getTopLeft(w.surface), isNot(before));
      // The button is what stays in view.
      await w.tap(find.text('Show'));
      expect(find.text(imageryConsentText), findsOneWidget);
    });

    testWidgets('a double click opens Focus view', (t) async {
      final folder = MapFolder();
      final w = MapWorld(t, seaMap(folder), folder: folder);
      await w.pump();
      await t.tapAt(w.middle, kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 100));
      await t.tapAt(w.middle, kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      expect(w.c.focusViewId, w.id);
    });
  });

  group('in Focus view', () {
    Future<MapWorld> open(WidgetTester t, {bool touch = false, Map<String, Object?> more = const {}}) async {
      final folder = MapFolder();
      final w = MapWorld(t, seaMap(folder, more: more), folder: folder);
      await w.pump(touch: touch);
      await w.enter();
      return w;
    }

    testWidgets('a drag pans the map and nothing is saved', (t) async {
      final w = await open(t);
      final data = w.record!.data, before = w.view.camera;
      await t.dragFrom(w.middle, const Offset(100, 50), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect(w.view.camera.centerX, closeTo(before.centerX - 100 / before.scale, 1e-12));
      expect(w.view.camera.centerY, closeTo(before.centerY - 50 / before.scale, 1e-12));
      expect(identical(w.record!.data, data), isTrue);
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('a click doesn\'t move the map', (t) async {
      final w = await open(t);
      final before = w.view.camera;
      final gesture = await t.startGesture(w.middle, kind: PointerDeviceKind.mouse);
      await gesture.moveBy(const Offset(1, 0));
      await gesture.up();
      await w.settle();
      expect(w.view.camera, before);
    });

    testWidgets('the wheel zooms about the pointer', (t) async {
      final w = await open(t);
      final at = w.middle + const Offset(150, 90), local = at - t.getTopLeft(w.surface);
      final before = w.view.camera.toLonLat(local.dx, local.dy), zoom = w.view.camera.zoom;
      await w.wheel(at, -300);
      expect(w.view.camera.zoom, closeTo(zoom + 1.4427, 1e-3));
      final after = w.view.camera.toLonLat(local.dx, local.dy);
      expect(after.longitude, closeTo(before.longitude, 1e-9));
      expect(after.latitude, closeTo(before.latitude, 1e-9));
    });

    testWidgets('two fingers pan and zoom; a pen drags as a mouse does', (t) async {
      final w = await open(t, touch: true);
      final zoom = w.view.camera.zoom;
      final a = await t.startGesture(w.middle - const Offset(50, 0), pointer: 11);
      final b = await t.startGesture(w.middle + const Offset(50, 0), pointer: 12);
      await a.moveBy(const Offset(-50, 0));
      await b.moveBy(const Offset(50, 0));
      await a.up();
      await b.up();
      await w.settle();
      expect(w.view.camera.zoom, closeTo(zoom + 1, 1e-6));
      expect(w.map.selectedLayer, isNull);
      final x = w.view.camera.centerX;
      final pen = await t.startGesture(w.middle, kind: PointerDeviceKind.stylus);
      await pen.moveBy(const Offset(60, 0));
      await pen.up();
      await w.settle();
      expect(w.view.camera.centerX, lessThan(x));
    });

    testWidgets('a trackpad pans and pinches', (t) async {
      final w = await open(t);
      final before = w.view.camera;
      final pad = await t.createGesture(kind: PointerDeviceKind.trackpad);
      await pad.panZoomStart(w.middle);
      await pad.panZoomUpdate(w.middle, pan: const Offset(30, 0), scale: 2);
      await pad.panZoomEnd();
      await w.settle();
      expect(w.view.camera.zoom, closeTo(before.zoom + 1, 1e-6));
      expect(w.view.camera.centerX, lessThan(before.centerX));
    });

    testWidgets('keys pan, zoom and fit all', (t) async {
      final w = await open(t);
      final home = w.view.camera;
      await w.key(LogicalKeyboardKey.arrowRight);
      expect(w.view.camera.centerX, closeTo(home.centerX + 40 / home.scale, 1e-12));
      await w.key(LogicalKeyboardKey.equal, character: '+');
      expect(w.view.camera.zoom, home.zoom + 0.5);
      await w.key(LogicalKeyboardKey.minus, character: '-');
      await w.key(LogicalKeyboardKey.minus, character: '-');
      expect(w.view.camera.zoom, home.zoom - 0.5);
      await w.key(LogicalKeyboardKey.digit0, character: '0');
      expect(w.view.camera, home);
    });

    testWidgets('Fit all button, and Fit all goes past the page\'s view', (t) async {
      final w = await open(
        t,
        more: {
          'view': {
            'bounds': [seaLon, seaLat, seaLon + 0.0005, seaLat + 0.0005],
          },
        },
      );
      final kept = w.view.camera.zoom;
      await w.tap(find.byKey(mapFitButtonKey));
      expect(w.view.camera.zoom, lessThan(kept - 2));
      // Also after the view changes size.
      await w.tap(find.byKey(mapPanelButtonKey));
      final camera = w.view.camera, west = camera.toScreen(seaLon - 0.002, seaLat);
      expect(west.x, greaterThan(0));
    });

    testWidgets('where the user was is kept for the session', (t) async {
      final w = await open(t);
      await w.key(LogicalKeyboardKey.equal, character: '+');
      final at = w.view.camera;
      w.c.leaveFocusView();
      await w.settle();
      expect(w.view.camera.zoom, isNot(at.zoom));
      await w.enter();
      expect(w.view.camera.zoom, at.zoom);
    });

    testWidgets('the coordinates under the pointer are shown, latitude first', (t) async {
      final w = await open(t);
      final gesture = await t.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: w.middle);
      await gesture.moveTo(w.place(seaLon + 0.001, seaLat + 0.002));
      await w.settle();
      expect(w.status, startsWith('40.002000, -39.999000'));
      await gesture.removePointer();
    });

    testWidgets('Show this area on the page and Fit everything, one undo step each', (t) async {
      final w = await open(t);
      await w.key(LogicalKeyboardKey.equal, character: '+');
      final shown = w.view.shownBounds!;
      w.map.showOnPage();
      await w.settle();
      expect(w.saved.view!.west, closeTo(shown.west, 1e-8));
      expect(w.saved.view!.north, closeTo(shown.north, 1e-8));
      w.map.fitOnPage();
      await w.settle();
      expect(w.saved.view, isNull);
      w.c.undo();
      await w.settle();
      expect(w.saved.view, isNotNull);
      w.c.undo();
      await w.settle();
      expect(w.saved.view, isNull);
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('Escape leaves Focus view when nothing else is open', (t) async {
      final w = await open(t);
      await w.key(LogicalKeyboardKey.escape);
      expect(w.c.focusViewId, isNull);
    });
  });

  testWidgets('counting work: a pan or zoom rebuilds no panel and rereads no layer', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, seaMap(folder), folder: folder, panel: true);
    await w.pump();
    await w.enter();
    final builds = MapPanel.builds, reads = w.state.loader.reads, asked = folder.asked.length;
    await t.dragFrom(w.middle, const Offset(200, 100), kind: PointerDeviceKind.mouse);
    await w.wheel(w.middle, -200);
    await w.key(LogicalKeyboardKey.arrowLeft);
    expect(MapPanel.builds, builds);
    expect(w.state.loader.reads, reads);
    expect(folder.asked.length, asked);
  });

  testWidgets('counting work: selecting draws no layer again', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, seaMap(folder), folder: folder);
    await w.pump();
    await w.enter();
    final pictures = w.state.picture.started;
    await w.click(w.place(seaLon + 0.006, seaLat + 0.001));
    expect(w.map.selectedLayer, 'plots');
    expect(w.state.selection.drawn, 1);
    expect(w.state.picture.started, pictures);
  });
}

extension on MapWorld {
  ActiveMap? get map0 => state.map;
}

/// Says a file is huge without holding it.
class _HugeFolder extends MapFolder {
  _HugeFolder(this.of, this.huge) {
    files.addAll(of.files);
  }

  final MapFolder of;
  final String huge;

  @override
  Future<int?> length(String fileName) async => fileName == huge ? 200 * 1024 * 1024 : of.files[fileName]?.length;

  @override
  Future<Uint8List?> read(String fileName) async => of.files[fileName];
}
