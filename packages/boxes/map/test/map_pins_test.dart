// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Pins: what the user drops, sees, moves, names, links and deletes. The places
// are invented, in open sea.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_box_map/src/ui/map_files_store.dart';
import 'package:noted_box_map/src/ui/map_loader.dart';
import 'package:noted_box_map/src/ui/map_painting.dart';
import 'package:noted_box_map/src/ui/map_panel.dart';
import 'package:noted_box_map/src/ui/map_panel_features.dart';
import 'package:noted_box_map/src/ui/map_panel_pins.dart';
import 'package:noted_box_map/src/ui/map_words.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'map_ui_support.dart';

const _page = '0123456789abcdef';

Map<String, Object?> _pin(String id, double lon, double lat, {String? name, String? href}) => {
  'id': id,
  'lon': lon,
  'lat': lat,
  'name': ?name,
  'href': ?href,
};

/// A buoy inside the north plot, and a mooring off the plots.
final _pins = [
  _pin('p', seaLon + 0.002, seaLat + 0.0005, name: 'Buoy'),
  _pin('q', seaLon + 0.0042, seaLat + 0.0035, name: 'Mooring'),
];

/// The host of the links, with what it was asked to open.
final class _Host implements NotedLinkHost {
  _Host(this.result);

  NotedLinkResult result;
  final List<String> opened = [];

  @override
  Future<NotedLinkResult> open(NotedLink link) async {
    opened.add(link.href);
    return result;
  }

  @override
  Future<List<LinkablePage>> pages() async => const [];

  @override
  Future<List<LinkableBox>> boxesOn(String pageId) async => const [];
}

_Host _host([NotedLinkResult result = NotedLinkResult.opened]) {
  final host = notedLinkHost = _Host(result);
  addTearDown(() => notedLinkHost = null);
  return host;
}

Future<MapWorld> _open(
  WidgetTester t, {
  List<Map<String, Object?>>? pins,
  bool panel = false,
  bool focus = true,
  PickMapPage? pickPage,
  MapData? data,
  MapLimits? limits,
}) async {
  final folder = MapFolder();
  final w = MapWorld(
    t,
    data ?? seaMap(folder, more: {'pins': pins ?? _pins}),
    folder: folder,
    panel: panel,
    pickPage: pickPage,
    limits: limits,
  );
  await w.pump();
  if (focus) await w.enter();
  return w;
}

/// The place in the window of the head of the pin [id].
Offset _head(MapWorld w, String id) {
  final pin = w.saved[id]! as MapPin;
  return w.place(pin.longitude, pin.latitude) - const Offset(0, mapPinHeadRise);
}

MapPin _saved(MapWorld w, String id) => w.saved[id]! as MapPin;

String? _text(WidgetTester t) => t
    .widgetList<SelectableText>(find.descendant(of: find.byKey(mapPanelKey), matching: find.byType(SelectableText)))
    .map((text) => text.data)
    .join('\n');

Future<void> _drag(MapWorld w, Offset from, Offset by, {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
  final gesture = await w.t.startGesture(from, kind: kind, buttons: kPrimaryButton);
  await w.t.pump();
  for (var i = 1; i <= 4; i++) {
    await gesture.moveTo(from + by * (i / 4));
    await w.t.pump();
  }
  await gesture.up();
  await w.settle();
}

Future<void> _altKey(MapWorld w, LogicalKeyboardKey key) async {
  await w.t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await w.t.sendKeyEvent(key);
  await w.t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  await w.settle();
}

Finder get _nameField => find.descendant(of: find.byKey(mapPinNameKey), matching: find.byType(TextField));

void main() {
  testWidgets('a click with the pin tool drops one pin, selects it and takes its name', (t) async {
    final w = await _open(t, pins: []);
    final command = w.canvas.currentState!.commands[MapCommandIds.tool(MapTool.pin)]!;
    expect((command.enabled, command.tooltip), (true, 'Drop a pin (P)'));
    await w.key(LogicalKeyboardKey.keyP);
    expect(w.map.tool, MapTool.pin);
    // Far outside what the map holds, where a view that fits would move.
    final at = t.getTopLeft(w.surface) + const Offset(20, 60);
    final camera = w.view.camera;
    final expected = camera.toLonLat((at - t.getTopLeft(w.surface)).dx, (at - t.getTopLeft(w.surface)).dy);
    await w.click(at);
    final pin = w.saved.pins.single;
    expect(pin.longitude, closeTo(expected.longitude, 1e-8));
    expect(pin.latitude, closeTo(expected.latitude, 1e-8));
    expect(
      (w.map.tool, w.map.selectedPin?.id, w.map.tab, w.map.panel.isOpen),
      (MapTool.select, pin.id, MapPanelTab.features, true),
    );
    // The view doesn't fit itself to the new pin. The panel took the side it
    // was on, so it is panned just back into view.
    expect((w.view.camera.latitude, w.view.camera.zoom), (camera.latitude, camera.zoom));
    expect(w.view.camera.toScreen(pin.longitude, pin.latitude).x, closeTo(mapPinRingRadius + 8, 0.01));
    final field = t.widget<TextField>(_nameField);
    expect(field.focusNode!.hasPrimaryFocus, isTrue, reason: 'the name is ready to type');
    await t.enterText(_nameField, 'Slip');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect(w.saved.pins.single.name, 'Slip');
    w.c.undo();
    await w.settle();
    expect(w.saved.pins.single.name, '');
    w.c.undo();
    await w.settle();
    expect(w.saved.pins, isEmpty);
    expect(w.map.selectedPin, isNull);
    expect(find.byKey(mapPinDetailsKey), findsNothing);
    // A pin that comes back is not selected again.
    w.c.redo();
    await w.settle();
    expect((w.saved.pins.length, w.map.selectedPin), (1, null));
  });

  testWidgets('at 500 pins the refusal shows and nothing is added', (t) async {
    final pins = [for (var i = 0; i < 500; i++) _pin('p$i', seaLon + i * 1e-5, seaLat)];
    final w = await _open(t, pins: pins);
    w.map.setTool(MapTool.pin);
    final before = w.record!.data!.text;
    await w.click(w.middle);
    expect(find.text('A map holds 500 pins.'), findsOneWidget);
    expect(w.record!.data!.text, before);
  });

  testWidgets('pins are on the page and in Focus view, over the layers, the same size at every zoom', (t) async {
    final w = await _open(t, focus: false);
    expect(find.byKey(mapPinsKey), findsOneWidget, reason: 'on the page');
    expect(w.status, contains('2 pins'));
    await w.enter();
    // Over the layers' drawing, which is painted by the surface.
    final stack = t.widget<Stack>(find.ancestor(of: find.byKey(mapPinsKey), matching: find.byType(Stack)).first);
    int indexOf(Key key) => stack.children.indexWhere(
      (child) => find.descendant(of: find.byWidget(child), matching: find.byKey(key)).evaluate().isNotEmpty,
    );
    expect(indexOf(mapPinsKey), greaterThan(indexOf(mapSurfaceKey)));
    expect(w.state.pinWords.laidOut, 2);
    await w.wheel(w.middle, -200);
    await w.wheel(w.middle, 100);
    w.view.panBy(const Offset(10, 0));
    await w.settle();
    expect(w.state.pinWords.laidOut, 2, reason: 'a pan and a zoom lay out no name again');
  });

  testWidgets('a pin is painted over an area, at one size, with its name beside it', (t) async {
    const look = MapLook(text: Color(0xFF000000), halo: Color(0xFFFFFFFF), selection: Color(0xFF0000FF));
    final data = MapData.read({
      'pins': [_pin('p', seaLon, seaLat, name: 'Buoy'), _pin('u', seaLon + 0.001, seaLat)],
    });
    for (final zoom in [12.0, 17.0]) {
      final camera = MapCamera(longitude: seaLon, latitude: seaLat, zoom: zoom, width: 400, height: 300);
      final image = await t.runAsync(() async {
        final recorder = ui.PictureRecorder(), canvas = Canvas(recorder);
        paintMapNow(canvas, camera, const [], look, pins: data.pins);
        final picture = recorder.endRecording().toImageSync(400, 300);
        return (await picture.toByteData())!;
      });
      int at(int x, int y) => image!.getUint32((y * 400 + x) * 4);
      final tip = camera.toScreen(seaLon, seaLat);
      final x = tip.x.round(), y = tip.y.round();
      expect(at(x - 5, y - 18), 0x000000FF, reason: 'the head, $zoom');
      expect(at(x - 12, y - 18), 0, reason: 'nothing left of the head, $zoom');
      var isNamed = false;
      for (var dx = 11; dx < 40; dx++) {
        for (var dy = 12; dy < 24; dy++) {
          isNamed |= at(x + dx, y - dy) == 0x000000FF;
        }
      }
      expect(isNamed, isTrue, reason: 'the name, $zoom');
    }
  });

  testWidgets('pins count in what fits all, on the page and in a template', (t) async {
    final w = await _open(t, pins: [_pin('far', seaLon + 0.3, seaLat)]);
    final far = w.view.camera.toScreen(seaLon + 0.3, seaLat);
    expect(far.x, inInclusiveRange(0, w.view.camera.width));
    final data = MapData.read({
      'pins': [_pin('a', seaLon, seaLat), _pin('b', seaLon + 0.02, seaLat + 0.005)],
    });
    final size = w.module.templateSize(data, const Size(400, 400))!;
    expect(size.width, greaterThan(size.height));
    expect(mapContentBounds(const [], (_) => throw StateError(''), pins: data.pins)!.east, seaLon + 0.02);
  });

  testWidgets('a pin wins over the feature under it, and the next click takes the feature', (t) async {
    final w = await _open(t, panel: true);
    final said = announced(t);
    final handle = t.ensureSemantics();
    await w.click(_head(w, 'p'));
    expect((w.map.selectedPin?.id, w.map.selected), ('p', null));
    expect(w.map.tab, MapPanelTab.features);
    expect(said.last, 'Selected pin Buoy, 1 of 2 here');
    expect(_text(t), contains(mapDegrees(seaLon + 0.002, seaLat + 0.0005)));
    expect(find.bySemanticsLabel(RegExp('2 pins. Selected pin: Buoy')), findsOneWidget);
    await w.click(_head(w, 'p'));
    expect((w.map.selectedPin, w.map.selectedFeature), (null, 0));
    handle.dispose();
  });

  testWidgets('a map with nothing but pins doesn\'t say it has nothing', (t) async {
    final w = await _open(t, data: MapData.read({'pins': _pins}));
    expect(find.textContaining('to start'), findsNothing);
    expect(w.status, 'No layers · 2 pins');
  });

  testWidgets('a pin that is gone is under no place any more', (t) async {
    final w = await _open(t, panel: true);
    // The second click takes the area under the pin, which stays selected.
    await w.click(_head(w, 'p'));
    await w.click(_head(w, 'p'));
    expect((w.map.selectedFeature, w.map.atPlace), (0, (2, 2)));
    await w.outside((MapCommands(w.saved).deletePin('p') as MapChanged).data);
    w.map.cycle();
    await w.settle();
    expect((w.map.selectedFeature, w.map.atPlace.$2), (0, 0));
  });

  /// A map with the pin over the north plot selected, so two are at the place.
  Future<MapWorld> overPlot(WidgetTester t, {MapLimits? limits}) async {
    final w = await _open(t, panel: true, limits: limits);
    await w.click(_head(w, 'p'));
    expect((w.map.selectedPin?.id, w.map.atPlace), ('p', (1, 2)));
    return w;
  }

  /// Nothing is offered beside the pin, and a step stays on it.
  Future<void> expectPinAlone(MapWorld w) async {
    expect(w.map.atPlace.$2, lessThan(2));
    expect(find.byTooltip('Next feature here'), findsNothing);
    w.map.cycle();
    await w.settle();
    expect((w.map.selectedPin?.id, w.map.selected), ('p', null));
  }

  testWidgets('a layer hidden here is under no place any more', (t) async {
    final w = await overPlot(t);
    w.map.edit((c) => c.showLayer('plots', visible: false));
    await w.settle();
    await expectPinAlone(w);
  });

  testWidgets('a layer another device hid or removed is under no place any more', (t) async {
    for (final change in [
      (MapCommands c) => c.showLayer('plots', visible: false),
      (MapCommands c) => c.removeLayer('plots'),
    ]) {
      final w = await overPlot(t);
      await w.outside((change(MapCommands(w.saved)) as MapChanged).data);
      await expectPinAlone(w);
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a layer that got other files is under no place any more', (t) async {
    final w = await overPlot(t);
    final track = (w.saved['track']! as MapLayer).json['files'];
    await w.outside(
      MapData.read({
        ...w.saved.json,
        'layers': [
          for (final layer in w.saved.layers) layer.id == 'plots' ? {...layer.json, 'files': track} : layer.json,
        ],
      }),
    );
    expect(w.state.loader.stateOf('plots'), isA<MapLayerReady>());
    await expectPinAlone(w);
  });

  testWidgets('a layer that only looks different stays under the place', (t) async {
    final w = await overPlot(t);
    w.map.edit((c) => c.renameLayer('plots', 'Fields'));
    await w.settle();
    expect(w.map.atPlace, (1, 2));
    w.map.cycle();
    await w.settle();
    expect((w.map.selected?.id, w.map.atPlace), ('plots', (2, 2)));
  });

  Future<MapWorld> overPlotInLittleRoom(WidgetTester t) {
    const desktop = MapLimits.desktop;
    return overPlot(
      t,
      limits: MapLimits(
        shpBytes: desktop.shpBytes,
        dbfBytes: desktop.dbfBytes,
        kmlBytes: desktop.kmlBytes,
        zipBytes: desktop.zipBytes,
        unzippedBytes: desktop.unzippedBytes,
        vertices: desktop.vertices,
        mapVertices: desktop.mapVertices,
        heldBytes: desktop.heldBytes,
        allHeldBytes: desktop.heldBytes,
      ),
    );
  }

  // This map was off the screen while another one took all the room.
  Future<MapShare> takeRoom(MapWorld w) async {
    final files = PageMapFiles(w.folder), bytes = MapLimits.desktop.heldBytes;
    final other = w.module.budget.share(onEvicted: (_) {})..show(onScreen: true, focused: true);
    w.state.loader.show(w.map.data.shownLayers, files, onScreen: false);
    expect(other.take('x', (bytes: bytes, features: 1, vertices: 1)), isTrue);
    w.state.loader.show(w.map.data.shownLayers, files, onScreen: true, focused: true);
    await w.settle();
    expect(w.state.loader.scene, isEmpty);
    return other;
  }

  testWidgets('a step passes over a layer that isn\'t held now, which is back with its data', (t) async {
    final w = await overPlotInLittleRoom(t);
    final other = await takeRoom(w);
    await expectPinAlone(w);

    other.dispose();
    await w.settle();
    expect(w.map.atPlace, (1, 2));
    w.map.cycle();
    await w.settle();
    expect((w.map.selected?.id, w.map.atPlace), ('plots', (2, 2)));
  });

  testWidgets('a selected feature counts at its place while its layer isn\'t held', (t) async {
    final w = await overPlotInLittleRoom(t);
    w.map.cycle();
    await w.settle();
    expect((w.map.selected?.id, w.map.atPlace), ('plots', (2, 2)));
    final other = await takeRoom(w);
    expect(w.map.atPlace, (2, 2));
    other.dispose();
    await w.settle();
    expect(w.map.atPlace, (2, 2));
  });

  testWidgets('a touch finds a pin from farther than a mouse', (t) async {
    final w = await _open(t);
    final beside = _head(w, 'q') + const Offset(-18, 0);
    await w.click(beside);
    expect(w.map.selectedPin, isNull);
    await w.click(beside, kind: PointerDeviceKind.touch);
    expect(w.map.selectedPin?.id, 'q');
  });

  testWidgets('pins are found by name in the list and by the keyboard at the middle', (t) async {
    final w = await _open(t, panel: true);
    await w.tap(find.text('Features'));
    expect(find.text('Filter pins and features'), findsOneWidget);
    expect(find.textContaining('2 pins, '), findsOneWidget);
    await t.enterText(find.byKey(mapFilterKey), 'moor');
    await w.settle();
    expect(find.text('1 pin'), findsOneWidget);
    expect(find.text('Buoy'), findsNothing);
    await w.tap(find.descendant(of: find.byKey(mapFeatureListKey), matching: find.text('Mooring')));
    expect(w.map.selectedPin?.id, 'q');
    final at = w.view.camera.toScreen(seaLon + 0.0042, seaLat + 0.0035);
    expect((at.x - w.view.camera.width / 2).abs(), lessThan(1), reason: 'the list shows it');

    // The pin's head at the middle, for Enter.
    w.map.clearSelection();
    w.view.panBy(const Offset(0, mapPinHeadRise));
    w.state.surfaceFocus.requestFocus();
    await w.settle();
    await w.key(LogicalKeyboardKey.enter);
    expect(w.map.selectedPin?.id, 'q');
  });

  testWidgets('dragging a selected pin moves it as one undo step', (t) async {
    final w = await _open(t);
    final before = w.record!.data!.text, camera = w.view.camera;
    await w.click(_head(w, 'q'));
    final from = _head(w, 'q');
    // Past everything else, where a view that fits would move.
    await _drag(w, from, const Offset(380, -30));
    final moved = _head(w, 'q') - from;
    expect(moved.dx, closeTo(380, 0.1));
    expect(moved.dy, closeTo(-30, 0.1));
    expect((w.view.camera.longitude, w.view.camera.latitude), (camera.longitude, camera.latitude));
    expect(w.map.selectedPin?.id, 'q');
    w.c.undo();
    await w.settle();
    expect(w.record!.data!.text, before);
  });

  for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.stylus]) {
    testWidgets('a drag with a ${kind.name} that starts on a pin selects and moves it, as one step', (t) async {
      final w = await _open(t);
      final before = w.record!.data!.text, camera = w.view.camera;
      // Another one is selected.
      await w.click(_head(w, 'p'));
      final from = _head(w, 'q');
      await _drag(w, from, const Offset(60, -30), kind: kind);
      final moved = _head(w, 'q') - from;
      expect(moved.dx, closeTo(60, 0.1));
      expect(moved.dy, closeTo(-30, 0.1));
      expect((w.view.camera.longitude, w.view.camera.latitude), (camera.longitude, camera.latitude));
      expect(w.map.selectedPin?.id, 'q');
      w.c.undo();
      await w.settle();
      expect(w.record!.data!.text, before);
    });
  }

  for (final (selected, shake) in [(false, 1.5), (true, 1.5), (false, 5.5), (true, 5.5)]) {
    testWidgets('a click that shakes $shake px on a ${selected ? '' : 'not '}selected pin moves and pans nothing', (
      t,
    ) async {
      final w = await _open(t);
      if (selected) await w.click(_head(w, 'q'));
      final before = w.record!.data!.text, camera = w.view.camera;
      // From the edge of the pin, so that the release is beside it.
      bool isHit(Offset at) {
        final here = at - t.getTopLeft(w.surface);
        return hitsMapPin(w.view.camera, w.saved['q']! as MapPin, here.dx, here.dy, radius: mapHitRadius);
      }

      var from = _head(w, 'q');
      while (isHit(from - const Offset(1, 0))) {
        from -= const Offset(1, 0);
      }
      final to = from - Offset(shake, 0);
      expect(isHit(to), isFalse);
      final gesture = await t.startGesture(from, kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
      await gesture.moveTo(to);
      await w.settle();
      expect(w.map.dragged.value, isNull);
      await gesture.up();
      await w.settle();
      expect(w.record!.data!.text, before);
      expect((w.view.camera.longitude, w.view.camera.latitude), (camera.longitude, camera.latitude));
      expect(w.map.selectedPin?.id, 'q');
    });
  }

  testWidgets('past 6 px the pin follows the pointer from where it was taken', (t) async {
    final w = await _open(t);
    final from = _head(w, 'q');
    final gesture = await t.startGesture(from, kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
    await gesture.moveTo(from + const Offset(7, 0));
    await w.settle();
    final pin = _saved(w, 'q');
    Offset dragged() => w.place(w.map.dragged.value!.longitude, w.map.dragged.value!.latitude);
    expect(dragged().dx - w.place(pin.longitude, pin.latitude).dx, closeTo(7, 0.1));
    await gesture.up();
    await w.settle();
    expect(_head(w, 'q').dx - from.dx, closeTo(7, 0.1));
  });

  testWidgets('Escape ends a drag of a pin that was not selected, without a write', (t) async {
    final w = await _open(t);
    final before = w.record!.data!.text, camera = w.view.camera;
    final from = _head(w, 'q');
    final gesture = await t.startGesture(from, kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
    await gesture.moveTo(from + const Offset(50, 0));
    await w.settle();
    expect((w.map.selectedPin?.id, w.map.dragged.value?.pin), ('q', 'q'));
    await w.key(LogicalKeyboardKey.escape);
    await gesture.moveTo(from + const Offset(80, 0));
    await gesture.up();
    await w.settle();
    expect(w.map.dragged.value, isNull);
    expect(w.record!.data!.text, before);
    expect((w.view.camera.longitude, w.view.camera.latitude), (camera.longitude, camera.latitude));
  });

  testWidgets('a finger drags only the selected pin: on another the map pans', (t) async {
    final w = await _open(t);
    final before = w.record!.data!.text, longitude = w.view.camera.longitude;
    await _drag(w, _head(w, 'q'), const Offset(60, 0), kind: PointerDeviceKind.touch);
    expect(w.record!.data!.text, before);
    expect(w.map.selectedPin, isNull);
    expect(w.view.camera.longitude, lessThan(longitude));
  });

  testWidgets('a press beside a selected pin pans', (t) async {
    final w = await _open(t);
    final before = w.record!.data!.text;
    await w.click(_head(w, 'q'));
    await _drag(w, _head(w, 'q') + const Offset(0, 120), const Offset(60, 0));
    expect(w.record!.data!.text, before);
  });

  testWidgets('Escape, a second finger and a change from outside end a drag without a write', (t) async {
    final w = await _open(t);
    await w.click(_head(w, 'q'));
    final before = w.record!.data!.text;

    Future<TestGesture> start(PointerDeviceKind kind) async {
      final from = _head(w, 'q');
      final gesture = await t.startGesture(from, kind: kind, buttons: kPrimaryButton);
      await gesture.moveTo(from + const Offset(50, 0));
      await w.settle();
      expect(w.map.dragged.value?.pin, 'q');
      return gesture;
    }

    var gesture = await start(PointerDeviceKind.mouse);
    await w.key(LogicalKeyboardKey.escape);
    expect(w.map.dragged.value, isNull);
    await gesture.up();
    await w.settle();
    expect((w.record!.data!.text, w.map.selectedPin?.id), (before, 'q'));

    gesture = await start(PointerDeviceKind.touch);
    final second = await t.startGesture(w.middle, kind: PointerDeviceKind.touch);
    expect(w.map.dragged.value, isNull);
    await gesture.up();
    await second.up();
    await w.settle();
    expect(w.record!.data!.text, before);
    w.view.fitAll();
    await w.settle();

    gesture = await start(PointerDeviceKind.mouse);
    final outside = MapCommands(w.saved).renamePin('p', 'Other') as MapChanged;
    await w.outside(outside.data);
    expect(w.map.dragged.value, isNull);
    final after = w.record!.data!.text;
    await gesture.moveTo(w.middle);
    await gesture.up();
    await w.settle();
    expect(w.record!.data!.text, after);
  });

  testWidgets('a pin deleted by sync loses its selection, its open name and its drag', (t) async {
    final w = await _open(t);
    await w.click(_head(w, 'q'));
    w.map.togglePanel();
    await w.settle();
    final from = _head(w, 'q');
    final gesture = await t.startGesture(from, kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
    await gesture.moveTo(from + const Offset(50, 0));
    await w.settle();
    // A press on the drawing writes a name, so it is typed after.
    await t.enterText(_nameField, 'Half typed');
    await w.settle();
    expect((w.map.text?.item, w.map.dragged.value?.pin), ('q', 'q'));
    await w.outside((MapCommands(w.saved).deletePin('q') as MapChanged).data);
    expect((w.map.selectedPin, w.map.text, w.map.dragged.value), (null, null, null));
    expect(find.text('The map changed, so what you were typing was dropped.'), findsOneWidget);
    final after = w.record!.data!.text;
    await gesture.up();
    await w.settle();
    expect(w.record!.data!.text, after);
    expect(t.takeException(), isNull);
  });

  testWidgets('a name typed is written when Focus view is left', (t) async {
    final w = await _open(t, panel: true);
    await w.click(_head(w, 'q'));
    await t.enterText(_nameField, 'Anchorage');
    w.c.leaveFocusView(w.id);
    await w.settle();
    expect(_saved(w, 'q').name, 'Anchorage');
  });

  testWidgets('Alt and an arrow nudge the selected pin, an arrow alone still pans', (t) async {
    final w = await _open(t);
    await w.click(_head(w, 'q'));
    final from = _head(w, 'q');
    await _altKey(w, LogicalKeyboardKey.arrowRight);
    expect((_head(w, 'q') - from).dx, closeTo(1, 0.01));
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await _altKey(w, LogicalKeyboardKey.arrowUp);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect((_head(w, 'q') - from).dy, closeTo(-10, 0.01));
    final data = w.record!.data!.text, latitude = w.view.camera.latitude;
    await w.key(LogicalKeyboardKey.arrowUp);
    expect(w.record!.data!.text, data);
    expect(w.view.camera.latitude, greaterThan(latitude));
  });

  testWidgets('Delete takes the selected pin, from the drawing and from the panel', (t) async {
    final w = await _open(t, panel: true);
    await w.click(_head(w, 'q'));
    // Not while its name is typed.
    await t.enterText(_nameField, 'Moorin');
    await w.key(LogicalKeyboardKey.delete);
    await w.key(LogicalKeyboardKey.backspace);
    expect(w.saved.pins, hasLength(2));
    w.state.surfaceFocus.requestFocus();
    await w.settle();
    await w.key(LogicalKeyboardKey.delete);
    expect([for (final pin in w.saved.pins) pin.id], ['p']);
    w.c.undo();
    await w.settle();
    expect(w.saved.pins, hasLength(2));

    w.map.selectPin('p');
    await w.settle();
    await w.tap(find.byKey(mapDeletePinKey));
    expect([for (final pin in w.saved.pins) pin.id], ['q']);

    // With a button of the panel focused, and after the pin is gone.
    w.map.selectPin('q');
    await w.settle();
    Focus.of(t.element(find.text('Zoom to it'))).requestFocus();
    await w.settle();
    await w.key(LogicalKeyboardKey.delete);
    expect(w.saved.pins, isEmpty);
    Focus.of(t.element(find.text('Layers').last)).requestFocus();
    await w.settle();
    await w.key(LogicalKeyboardKey.delete);
    expect(w.record, isNotNull, reason: 'the box stays');
  });

  testWidgets('a pin links to a picked page, opens it and unlinks, showing no id or title', (t) async {
    final host = _host();
    final asked = <NotedLinkHost>[];
    final w = await _open(
      t,
      panel: true,
      pickPage: (context, of) async {
        asked.add(of);
        return const LinkablePage(_page, ['Secret title']);
      },
    );
    await w.click(_head(w, 'q'));
    expect(find.byKey(mapOpenPinKey), findsNothing);
    expect(find.byKey(mapUnlinkPinKey), findsNothing);
    await w.tap(find.byKey(mapLinkPinKey));
    expect(asked, [host]);
    expect(_saved(w, 'q').href, notedPageLink(_page));
    for (final secret in [_page, 'noted:', 'Secret title']) {
      expect(find.textContaining(secret), findsNothing, reason: secret);
      expect(w.record!.snapshotText, isNot(contains(secret)));
    }
    await w.tap(find.byKey(mapOpenPinKey));
    expect(host.opened, [notedPageLink(_page)]);
    await w.tap(find.byKey(mapUnlinkPinKey));
    expect(_saved(w, 'q').href, isNull);
    expect(find.byKey(mapOpenPinKey), findsNothing);
  });

  group('a pin whose link changed while a page was picked', () {
    const other = 'fedcba9876543210', meanwhile = 'This pin was linked to another page meanwhile.';

    /// The mooring, linked to [href], with the picker open. What comes back
    /// picks the page.
    Future<(MapWorld, Future<void> Function())> picking(WidgetTester t, {String? href}) async {
      _host();
      final picked = Completer<LinkablePage?>();
      final w = await _open(
        t,
        panel: true,
        pins: [_pin('q', seaLon + 0.0042, seaLat + 0.0035, name: 'Mooring', href: href)],
        pickPage: (context, of) => picked.future,
      );
      await w.click(_head(w, 'q'));
      await w.tap(find.byKey(mapLinkPinKey));
      return (
        w,
        () async {
          picked.complete(const LinkablePage(_page, ['Page']));
          await w.settle();
        },
      );
    }

    Future<void> outside(MapWorld w, MapOutcome Function(MapCommands c) change) =>
        w.outside((change(MapCommands(w.saved)) as MapChanged).data);

    testWidgets('keeps the other page', (t) async {
      for (final href in [null, notedPageLink('00000000000000ff')]) {
        final (w, pick) = await picking(t, href: href);
        await outside(w, (c) => c.linkPin('q', notedPageLink(other)));
        final before = w.record!.data!.text;
        await pick();
        expect(w.record!.data!.text, before);
        expect(w.map.notice?.text, '$meanwhile Choose again to replace it.');
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('stays without one that was removed', (t) async {
      final (w, pick) = await picking(t, href: notedPageLink(other));
      await outside(w, (c) => c.linkPin('q', null));
      await pick();
      expect(_saved(w, 'q').href, isNull);
      expect(w.map.notice?.text, 'This pin\'s link was removed meanwhile. Choose again to link it.');
    });

    testWidgets('keeps what an undo here brought back', (t) async {
      _host();
      final picked = Completer<LinkablePage?>();
      final w = await _open(
        t,
        panel: true,
        pins: [_pin('q', seaLon + 0.0042, seaLat + 0.0035, href: notedPageLink(other))],
        pickPage: (context, of) => picked.future,
      );
      await w.click(_head(w, 'q'));
      await w.tap(find.byKey(mapUnlinkPinKey));
      expect(_saved(w, 'q').href, isNull);
      await w.tap(find.byKey(mapLinkPinKey));
      w.c.undo();
      await w.settle();
      picked.complete(const LinkablePage(_page, ['Page']));
      await w.settle();
      expect(_saved(w, 'q').href, notedPageLink(other));
      expect(w.map.notice?.text, startsWith(meanwhile));
    });

    testWidgets('is linked when only something else changed', (t) async {
      final (w, pick) = await picking(t, href: notedPageLink(other));
      await outside(w, (c) => c.renamePin('q', 'Anchorage'));
      await pick();
      expect((_saved(w, 'q').name, _saved(w, 'q').href), ('Anchorage', notedPageLink(_page)));
      expect(w.map.notice, isNull);
    });
  });

  testWidgets('a canceled picker, or one that fails, links nothing', (t) async {
    _host();
    var fails = false;
    final w = await _open(t, panel: true, pickPage: (context, of) async => fails ? throw StateError('x') : null);
    await w.click(_head(w, 'q'));
    final before = w.record!.data!.text;
    await w.tap(find.byKey(mapLinkPinKey));
    fails = true;
    await w.tap(find.byKey(mapLinkPinKey));
    expect(w.record!.data!.text, before);
  });

  testWidgets('a pin whose page does not open says the same, whatever the reason', (t) async {
    final host = _host();
    final w = await _open(
      t,
      panel: true,
      pins: [
        _pin('q', seaLon + 0.0042, seaLat + 0.0035, href: notedPageLink(_page)),
        _pin('w', seaLon, seaLat + 0.0035, href: 'https://example.org/secret'),
        _pin('b', seaLon + 0.001, seaLat + 0.0035, href: notedBoxLink(_page)),
      ],
    );
    for (final (id, result) in [
      ('q', NotedLinkResult.pageGone),
      ('q', NotedLinkResult.pageUnavailable),
      ('w', NotedLinkResult.opened),
      ('b', NotedLinkResult.opened),
    ]) {
      host.result = result;
      w.map.selectPin(id);
      await w.settle();
      await w.tap(find.byKey(mapOpenPinKey));
      expect(find.text('This page isn\'t available.'), findsOneWidget, reason: '$id $result');
      expect(find.textContaining('example.org'), findsNothing);
      expect(find.textContaining(_page), findsNothing);
      w.map.closeNotice();
      await w.settle();
    }
    expect(host.opened, hasLength(2), reason: 'what is no page link is not opened');
  });

  testWidgets('a pin says nothing when the user stays on the page', (t) async {
    final host = _host(NotedLinkResult.cancelled);
    final w = await _open(
      t,
      panel: true,
      pins: [_pin('q', seaLon + 0.0042, seaLat + 0.0035, href: notedPageLink(_page))],
    );
    w.map.selectPin('q');
    await w.settle();
    await w.tap(find.byKey(mapOpenPinKey));
    expect(host.opened, [notedPageLink(_page)]);
    expect(find.text('This page isn\'t available.'), findsNothing);
    expect((w.map.notice, w.c.focusViewId), (null, w.id));
  });

  testWidgets('a read-only page lists, selects and opens pins and changes none', (t) async {
    final host = _host(NotedLinkResult.pageGone);
    final w = await _open(
      t,
      panel: true,
      pickPage: (context, of) async => null,
      pins: [_pin('q', seaLon + 0.0042, seaLat + 0.0035, name: 'Mooring', href: notedPageLink(_page))],
    );
    w.map.setTool(MapTool.pin);
    w.frozen.value = true;
    await w.settle();
    final before = w.record!.data!.text;
    expect(w.map.tool, MapTool.select, reason: 'the pin tool goes');
    expect(w.canvas.currentState!.commands[MapCommandIds.tool(MapTool.pin)]!.enabled, isFalse);
    await w.key(LogicalKeyboardKey.keyP);
    expect(w.map.tool, MapTool.select);
    // A drag on a pin selects nothing either.
    await _drag(w, _head(w, 'q'), const Offset(30, 0));
    expect(w.map.selectedPin, isNull);
    await w.click(_head(w, 'q'));
    expect(w.map.selectedPin?.id, 'q');
    expect(_text(t), contains('Mooring'));
    expect(_nameField, findsNothing);
    for (final key in [mapLinkPinKey, mapUnlinkPinKey, mapDeletePinKey]) {
      expect(find.byKey(key), findsNothing, reason: '$key');
    }
    final longitude = w.view.camera.longitude;
    await _drag(w, _head(w, 'q'), const Offset(40, 0));
    expect(w.view.camera.longitude, lessThan(longitude), reason: 'a drag pans');
    await w.key(LogicalKeyboardKey.delete);
    await _altKey(w, LogicalKeyboardKey.arrowRight);
    w.map.deleteSelectedPin();
    w.map.nudgePin(const Offset(5, 5));
    w.map.unlinkPin();
    await w.map.linkPin();
    expect(w.map.grabPin(_head(w, 'q') - t.getTopLeft(w.surface)), isFalse);
    await w.settle();
    expect(w.record!.data!.text, before);
    await w.tap(find.byKey(mapOpenPinKey));
    expect(host.opened, [notedPageLink(_page)]);
    expect(find.text('This page isn\'t available.'), findsOneWidget);
  });

  testWidgets('a sealed box takes no pin', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, seaMap(folder), folder: folder, sealed: true);
    await w.pump();
    await w.enter();
    final before = w.record!.data!.text;
    // Not by the command, the key or the tool set from code.
    expect(w.canvas.currentState!.commands[MapCommandIds.tool(MapTool.pin)]!.enabled, isFalse);
    await w.key(LogicalKeyboardKey.keyP);
    w.map.setTool(MapTool.pin);
    await w.settle();
    expect(w.map.tool, MapTool.select);
    await w.click(w.middle);
    expect(w.map.edit((c) => c.addPin(seaLon, seaLat)), isNull);
    expect(w.record!.data!.text, before);
  });

  for (final share in [0.1, 0.85]) {
    testWidgets('a pin dropped at $share of a phone\'s height stays in view when the panel opens', (t) async {
      final folder = MapFolder();
      final w = MapWorld(t, seaMap(folder), folder: folder);
      await w.pump(window: const Size(390, 700), touch: true);
      await w.enter();
      w.map.setTool(MapTool.pin);
      await w.settle();
      final before = t.getRect(w.surface);
      await w.click(Offset(before.center.dx, before.top + before.height * share));
      final after = t.getRect(w.surface);
      expect(after.height, lessThan(before.height / 2), reason: 'the panel took the room');
      final pin = w.saved.pins.single;
      final tip = w.view.camera.toScreen(pin.longitude, pin.latitude);
      expect(tip.x, inInclusiveRange(mapPinRingRadius, after.width - mapPinRingRadius));
      expect(tip.y, inInclusiveRange(mapPinHeadRise + mapPinRingRadius, after.height));
    });
  }

  testWidgets('a pin dropped where it stays in view doesn\'t pan the map', (t) async {
    final w = await _open(t, pins: []);
    w.map.setTool(MapTool.pin);
    await w.settle();
    final camera = w.view.camera;
    await w.click(w.middle);
    expect(w.map.panel.isOpen, isTrue);
    expect((w.view.camera.longitude, w.view.camera.latitude), (camera.longitude, camera.latitude));

    // Nor for a mark that is whole, however near the edge.
    w.map.setTool(MapTool.pin);
    await w.settle();
    final held = w.view.camera;
    await w.click(t.getTopLeft(w.surface) + const Offset(mapPinRingRadius + 2, mapPinHeadRise + mapPinRingRadius + 2));
    expect(w.saved.pins, hasLength(2));
    expect((w.view.camera.longitude, w.view.camera.latitude), (held.longitude, held.latitude));
  });

  /// Drops a pin near the left edge, where the panel that opens would hide it.
  Future<MapWorld> dropAtEdge(WidgetTester t) async {
    final w = await _open(t);
    w.map.setTool(MapTool.pin);
    await w.settle();
    await w.click(t.getTopLeft(w.surface) + const Offset(20, 60));
    expect(w.saved.pins, hasLength(3));
    return w;
  }

  // Narrower, so that the left of the view as it was is outside it.
  Future<void> narrow(MapWorld w) async {
    w.t.view.physicalSize = const Size(900, 800);
    await w.settle();
  }

  ({double longitude, double latitude}) middleOf(MapWorld w) =>
      (longitude: w.view.camera.longitude, latitude: w.view.camera.latitude);

  testWidgets('a dropped pin is let go when the user moves the view', (t) async {
    final w = await dropAtEdge(t);
    final camera = w.view.camera;
    w.view.panBy(const Offset(-300, 0));
    final panned = w.view.camera;
    expect(panned.longitude, greaterThan(camera.longitude));
    await w.settle();
    expect(w.view.camera, panned, reason: 'not brought back');
    await narrow(w);
    expect(middleOf(w), (longitude: panned.longitude, latitude: panned.latitude));
  });

  for (final (what, then) in <(String, Future<void> Function(MapWorld))>[
    ('the drop is undone', (w) async => w.c.undo()),
    ('it is deselected', (w) async => w.map.clearSelection()),
    ('another pin is selected', (w) async => w.map.click(_head(w, 'q') - w.t.getTopLeft(w.surface))),
  ]) {
    testWidgets('a dropped pin is let go when $what', (t) async {
      final w = await dropAtEdge(t);
      await then(w);
      await w.settle();
      final middle = middleOf(w);
      await narrow(w);
      expect(middleOf(w), middle);
    });
  }

  testWidgets('a pin chosen in the list from outside the view is shown', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, seaMap(folder, more: {'pins': _pins}), folder: folder, panel: true);
    await w.pump(window: const Size(390, 700), touch: true);
    await w.enter();
    await w.tap(find.text('Features'));
    w.view.panBy(const Offset(2000, 2000));
    await w.settle();
    await w.tap(find.descendant(of: find.byKey(mapFeatureListKey), matching: find.text('Mooring')));
    final tip = w.view.camera.toScreen(seaLon + 0.0042, seaLat + 0.0035);
    expect(tip.x, inInclusiveRange(mapPinRingRadius, w.view.camera.width - mapPinRingRadius));
    expect(tip.y, inInclusiveRange(mapPinHeadRise + mapPinRingRadius, w.view.camera.height));
  });

  testWidgets('a move with no part up or across keeps what is stored there', (t) async {
    // Past the latitude the drawing ends at.
    final w = await _open(t, pins: [_pin('p', seaLon, 89)]);
    w.map.selectPin('p');
    await w.settle();
    await _altKey(w, LogicalKeyboardKey.arrowRight);
    expect((_saved(w, 'p').longitude > seaLon, _saved(w, 'p').latitude), (true, 89));
    final longitude = _saved(w, 'p').longitude;
    await _drag(w, _head(w, 'p'), const Offset(40, 0));
    expect((_saved(w, 'p').longitude > longitude, _saved(w, 'p').latitude), (true, 89));
    final across = _saved(w, 'p').longitude;
    // While it is dragged too, to the last digit.
    for (final dy in [40.0, 41.0, 43.0, 47.0, 53.0]) {
      final gesture = await t.startGesture(_head(w, 'p'), kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
      await gesture.moveBy(Offset(0, dy));
      await w.settle();
      expect(w.map.dragged.value!.longitude, across);
      await gesture.cancel();
      await w.settle();
    }
    await _drag(w, _head(w, 'p'), const Offset(0, 40));
    expect((_saved(w, 'p').longitude, _saved(w, 'p').latitude < 89), (across, true));
    w.c.undo();
    await w.settle();
    await _altKey(w, LogicalKeyboardKey.arrowDown);
    expect((_saved(w, 'p').longitude, _saved(w, 'p').latitude < 89), (across, true));
  });

  testWidgets('a pin that cannot be used is listed, kept and only deletable', (t) async {
    final bad = {'id': 'z', 'name': 'Wreck', 'lon': 500, 'lat': 0, 'extra': 1};
    final w = await _open(t, panel: true, pins: [..._pins, bad]);
    expect(find.text('Wreck needs repair: this version of Noted can\'t use it.'), findsOneWidget);
    w.map.setTool(MapTool.pin);
    await w.click(w.middle);
    expect(w.record!.data!.text, contains('"name":"Wreck","lon":500,"lat":0,"extra":1'));
    await w.tap(find.text('All features'));
    expect(find.descendant(of: find.byKey(mapFeatureListKey), matching: find.text('Wreck')), findsNothing);
    await w.tap(find.text('Layers'));
    await w.tap(find.byTooltip('Delete the entry that needs repair'));
    expect(w.record!.data!.text, isNot(contains('Wreck')));
  });
}
