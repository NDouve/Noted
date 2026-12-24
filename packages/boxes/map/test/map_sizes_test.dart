// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The length and area of the selected feature: they follow the layer as it is
// read, and a large feature is measured off the UI thread.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_box_map/src/ui/map_panel_features.dart';
import 'package:noted_box_map/src/ui/map_words.dart';

import 'imagery_support.dart' show blockNetwork;
import 'map_ui_support.dart';

/// Holds each job until the test lets it run.
final class Gate {
  final List<void Function()> waiting = [];

  Future<R> run<R>(R Function() job) {
    final done = Completer<R>();
    waiting.add(() {
      try {
        done.complete(job());
      } on Object catch (e) {
        done.completeError(e);
      }
    });
    return done.future;
  }
}

/// A round plot of [vertices] corners, the closing one included, a short line
/// and then [more] plots like the first, each half a time larger.
Uint8List roundKml(int vertices, {double radius = 0.003, int more = 0}) {
  String plot(String name, double radius) {
    final ring = [
      for (var i = 0; i < vertices; i++)
        '${seaLon + radius * math.cos(2 * math.pi * (i % (vertices - 1)) / (vertices - 1))},'
            '${seaLat + radius * math.sin(2 * math.pi * (i % (vertices - 1)) / (vertices - 1))}',
    ].join(' ');
    return '<Placemark><name>$name</name><Polygon><outerBoundaryIs><LinearRing><coordinates>$ring'
        '</coordinates></LinearRing></outerBoundaryIs></Polygon></Placemark>';
  }

  return utf8.encode(
    '<kml><Document>${plot('Round', radius)}'
    '<Placemark><name>Spit</name><LineString><coordinates>${seaLon + 0.005},$seaLat ${seaLon + 0.007},$seaLat'
    '</coordinates></LineString></Placemark>'
    '${[for (var i = 1; i <= more; i++) plot('Round $i', radius * (1 + i / 2))].join()}</Document></kml>',
  );
}

void main() {
  blockNetwork();

  MapData roundMap(MapFolder folder, int vertices, {double radius = 0.003, int more = 0}) => MapData.read({
    'layers': [kmlLayer(folder, 'r', 'Rounds', roundKml(vertices, radius: radius, more: more))],
  });

  Future<MapWorld> open(WidgetTester t, int vertices, {Gate? gate, int more = 0}) async {
    final folder = MapFolder();
    final data = roundMap(folder, vertices, more: more);
    final w = MapWorld(t, data, folder: folder, panel: true, importRunner: gate?.run);
    await w.pump();
    await w.enter();
    return w;
  }

  Future<void> select(MapWorld w, [int feature = 0]) async {
    w.map.selectFeature('r', feature);
    await w.settle();
  }

  final area = find.textContaining('Area: '), working = find.text('Working out…');

  String shownArea(WidgetTester t) => t
      .widgetList<SelectableText>(find.byType(SelectableText))
      .map((words) => words.data!)
      .firstWhere((words) => words.startsWith('Area: '));

  testWidgets('a file another device replaced is measured again', (t) async {
    final w = await open(t, 9);
    await select(w);
    final before = shownArea(t);
    await w.outside(roundMap(w.folder, 9, radius: 0.006));
    expect(w.map.selectedLayer, 'r');
    expect(shownArea(t), isNot(before));
  });

  testWidgets('a feature of $mapMeasuredHere vertices is measured at once', (t) async {
    final gate = Gate();
    final w = await open(t, mapMeasuredHere, gate: gate);
    await select(w);
    expect(area, findsOneWidget);
    expect(working, findsNothing);
    expect(gate.waiting, isEmpty);
  });

  testWidgets('a larger one is worked out apart, once', (t) async {
    final gate = Gate();
    final w = await open(t, mapMeasuredHere + 1, gate: gate);
    await select(w);
    expect(working, findsOneWidget);
    expect(area, findsNothing);
    w.map.showTab(MapPanelTab.features);
    await w.settle();
    expect(gate.waiting, hasLength(1));
    gate.waiting.single();
    await w.settle();
    expect(working, findsNothing);
    expect(area, findsOneWidget);
  });

  testWidgets('an answer for what was selected before is dropped', (t) async {
    final gate = Gate();
    final w = await open(t, mapMeasuredHere + 1, gate: gate);
    await select(w);
    await select(w, 1);
    expect(find.textContaining('Length: '), findsOneWidget);
    gate.waiting.single();
    await w.settle();
    expect(area, findsNothing);
    expect(find.textContaining('Length: '), findsOneWidget);
  });

  testWidgets('an answer for the layer as it was is dropped', (t) async {
    final gate = Gate();
    final w = await open(t, mapMeasuredHere + 1, gate: gate);
    await select(w);
    await w.outside(roundMap(w.folder, mapMeasuredHere + 1, radius: 0.006));
    expect(gate.waiting, hasLength(1), reason: 'one at a time');
    gate.waiting.first();
    await w.settle();
    expect(working, findsOneWidget);
    expect(gate.waiting, hasLength(2));
    gate.waiting.last();
    await w.settle();
    expect(area, findsOneWidget);
  });

  testWidgets('one is measured at a time, and next the one asked for last', (t) async {
    final gate = Gate();
    final w = await open(t, mapMeasuredHere + 1, gate: gate, more: 3);
    // Round, then the plots after the line, as a key held down goes over them.
    for (final feature in [0, 2, 3, 4]) {
      await select(w, feature);
    }
    expect(gate.waiting, hasLength(1));
    gate.waiting.single();
    await w.settle();
    expect(gate.waiting, hasLength(2));
    expect(working, findsOneWidget);
    gate.waiting.last();
    await w.settle();
    final last = w.map.selected!.prepared;
    expect(shownArea(t), mapMeasures(last, 4, w.map.data.units).first);
    expect(gate.waiting, hasLength(2));
  });

  testWidgets('a job that waits is dropped by a feature that is measured here', (t) async {
    final gate = Gate();
    final w = await open(t, mapMeasuredHere + 1, gate: gate, more: 1);
    for (final feature in [0, 2, 1]) {
      await select(w, feature);
    }
    gate.waiting.single();
    await w.settle();
    expect(gate.waiting, hasLength(1));
  });

  testWidgets('after the map is left its answer is dropped and nothing more starts', (t) async {
    final gate = Gate();
    final w = await open(t, mapMeasuredHere + 1, gate: gate, more: 1);
    await select(w);
    await select(w, 2);
    w.c.leaveFocusView();
    await w.settle();
    gate.waiting.single();
    await w.settle();
    expect(gate.waiting, hasLength(1));
    expect(t.takeException(), isNull);
    expect(find.byKey(mapFeatureDetailsKey), findsNothing);
  });

  testWidgets('a job that fails says so', (t) async {
    Future<R> broken<R>(R Function() job) async => throw StateError('no');
    final folder = MapFolder();
    final w = MapWorld(t, roundMap(folder, mapMeasuredHere + 1), folder: folder, panel: true, importRunner: broken);
    await w.pump();
    await w.enter();
    await select(w);
    expect(find.text('The size isn\'t available.'), findsOneWidget);
    expect(working, findsNothing);
  });

  test('the job says what measuring here says, off the thread', () async {
    final layer = MapPreparedLayer(readKml('sea.kml', trackKml(), MapLimits.desktop));
    final round = MapPreparedLayer(readKml('round.kml', roundKml(9), MapLimits.desktop));
    // The first line, and features after it, whose vertices don't start at 0.
    for (final (prepared, feature) in [(layer, 0), (round, 0), (round, 1)]) {
      final here = mapMeasures(prepared, feature, MapUnits.imperial);
      expect(here, isNotEmpty);
      expect(await runOffUi(mapMeasureJob(prepared.features, feature, MapUnits.imperial)), here);
    }
  });
}
