// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Measuring distance and area, never saved.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/src/ui/map_measure.dart';

import 'imagery_support.dart' show blockNetwork;
import 'map_ui_support.dart';

void main() {
  blockNetwork();

  const a = (longitude: seaLon, latitude: seaLat), b = (longitude: seaLon, latitude: seaLat + 0.001);
  const c = (longitude: seaLon + 0.001, latitude: seaLat + 0.001);

  test('the words give the total in the map\'s units', () {
    final line = MapMeasure(isArea: false).add(a).add(b);
    final meters = geodesicDistance(seaLon, seaLat, seaLon, seaLat + 0.001)!;
    expect(line.words(MapUnits.metric), 'Distance: ${MapUnits.metric.length(meters)}');
    expect(line.words(MapUnits.imperial), endsWith(' ft'));
    // With the pointer as the next point.
    expect(line.words(MapUnits.metric, c), isNot(line.words(MapUnits.metric)));
    expect(line.finish().words(MapUnits.metric, c), line.words(MapUnits.metric));
    final area = MapMeasure(isArea: true).add(a).add(b).add(c);
    expect(area.words(MapUnits.metric), startsWith('Area: '));
    expect(MapMeasure(isArea: true).add(a).add(b).words(MapUnits.metric), startsWith('Side: '));
    expect(MapMeasure(isArea: false).add(a).words(MapUnits.metric), 'Pick the points to measure between.');
    expect(
      MapMeasure(isArea: false)
          .add((longitude: 0, latitude: 0))
          .add((longitude: 179.7, latitude: 0))
          .words(MapUnits.metric),
      'Distance isn\'t available between these points.',
    );
  });

  Future<MapWorld> open(WidgetTester t) async {
    final folder = MapFolder();
    final w = MapWorld(t, seaMap(folder), folder: folder);
    await w.pump();
    await w.enter();
    return w;
  }

  testWidgets('on a phone the card\'s buttons stay on one line, the close one too', (t) async {
    final folder = MapFolder();
    final w = MapWorld(t, seaMap(folder), folder: folder);
    await w.pump(window: const Size(390, 780), touch: true);
    await w.enter();
    await w.key(LogicalKeyboardKey.keyM);
    await w.click(w.middle);
    double line(String tip) => t.getCenter(find.byTooltip(tip)).dy;
    for (final tip in ['Finish measuring', 'Clear the measurement', 'Stop measuring']) {
      expect(line(tip), line('Step back'), reason: tip);
    }
  });

  testWidgets('clicks measure, with step back, finish and clear; nothing is saved', (t) async {
    final w = await open(t);
    final data = w.record!.data;
    await w.key(LogicalKeyboardKey.keyM);
    expect(w.map.tool, MapTool.distance);
    expect(find.text('Pick the points to measure between.'), findsOneWidget);
    await w.click(w.place(seaLon, seaLat));
    await w.click(w.place(seaLon, seaLat + 0.003));
    expect(find.textContaining('Distance: 33'), findsOneWidget);
    expect(w.map.selectedLayer, isNull, reason: 'a click measures, it doesn\'t select');
    await w.click(w.place(seaLon + 0.003, seaLat + 0.003));
    expect(w.map.measure!.points.length, 3);
    await w.tap(find.byTooltip('Step back'));
    expect(w.map.measure!.points.length, 2);
    await w.tap(find.byTooltip('Finish measuring'));
    expect(w.map.measure!.isFinished, isTrue);
    await w.tap(find.byTooltip('Clear the measurement'));
    expect(w.map.measure!.points, isEmpty);
    await w.tap(find.byTooltip('Stop measuring'));
    expect(w.map.tool, MapTool.select);
    expect(find.byKey(mapMeasureCardKey), findsNothing);
    expect(identical(w.record!.data, data), isTrue);
    expect(w.c.canUndo, isFalse);
  });

  testWidgets('a click on the first corner closes an area; on the last point finishes', (t) async {
    final w = await open(t);
    await w.key(LogicalKeyboardKey.keyA);
    final first = w.place(seaLon, seaLat);
    await w.click(first);
    await w.click(w.place(seaLon + 0.003, seaLat));
    await w.click(w.place(seaLon + 0.003, seaLat + 0.003));
    await w.click(first);
    expect(w.map.measure!.isFinished, isTrue);
    expect(w.map.measure!.points.length, 3);
    expect(find.textContaining('Area: '), findsOneWidget);
    // The next click begins another.
    await w.click(w.place(seaLon, seaLat + 0.002));
    expect(w.map.measure!.points.length, 1);
  });

  testWidgets('from the keyboard: arrows move, Enter places, Shift+Enter finishes, Backspace steps back', (t) async {
    final w = await open(t);
    await w.key(LogicalKeyboardKey.keyM);
    await w.key(LogicalKeyboardKey.enter);
    await w.key(LogicalKeyboardKey.arrowRight);
    await w.key(LogicalKeyboardKey.enter);
    await w.key(LogicalKeyboardKey.arrowUp);
    await w.key(LogicalKeyboardKey.enter);
    expect(w.map.measure!.points.length, 3);
    await w.key(LogicalKeyboardKey.backspace);
    expect(w.map.measure!.points.length, 2);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await w.key(LogicalKeyboardKey.enter);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(w.map.measure!.isFinished, isTrue);
    expect(w.record, isNotNull);
    // Escape ends the tool, not Focus view.
    await w.key(LogicalKeyboardKey.escape);
    expect(w.map.tool, MapTool.select);
    expect(w.c.focusViewId, w.id);
  });

  testWidgets('leaving Focus view drops a measurement', (t) async {
    final w = await open(t);
    await w.key(LogicalKeyboardKey.keyM);
    await w.click(w.place(seaLon, seaLat));
    w.c.leaveFocusView();
    await w.settle();
    await w.enter();
    expect(w.map.tool, MapTool.select);
    expect(find.byKey(mapMeasureCardKey), findsNothing);
  });
}
