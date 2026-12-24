// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The fill of areas with more vertices than one path holds, by their pixels.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/src/ui/map_painting.dart';

import 'scene_support.dart';

typedef Ring = List<(double, double)>;

const look = MapLook.imagery;
const fill = 0x80FF0000;

/// Zoom 17 draws the file's own vertices.
final camera = MapCamera(longitude: -77, latitude: 40, zoom: 17, width: 800, height: 600);

(double, double) at(double x, double y) =>
    (longitudeOfMercator(camera.worldX(x)), latitudeOfMercator(camera.worldY(y)));

/// A closed ring of [count] vertices around a place of the screen, [radius]
/// pixels from it.
Ring circle(double x, double y, double radius, int count) => [
  for (var i = 0; i <= count; i++)
    at(
      x + radius * math.cos(2 * math.pi * (i % count) / count),
      y + radius * math.sin(2 * math.pi * (i % count) / count),
    ),
];

/// An area without an outline, so that only its fill shows.
MapSceneLayer area(List<Ring> rings) => MapSceneLayer(
  'a',
  MapPreparedLayer(
    featuresOf([polygon(rings)], styles: const [(line: 0, width: null, fill: fill)], styleOf: const [0]),
  ),
);

Future<ByteData> pixels(WidgetTester tester, void Function(Canvas canvas) paint) async {
  final recorder = ui.PictureRecorder();
  paint(Canvas(recorder));
  final picture = recorder.endRecording();
  final data = await tester.runAsync(() async {
    final image = await picture.toImage(800, 600);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    image.dispose();
    return bytes;
  });
  picture.dispose();
  return data!;
}

int alphaAt(ByteData data, int x, int y) => data.getUint8((y * 800 + x) * 4 + 3);

/// The pixels the export paints otherwise than one path of all the rings does,
/// and those that one paints.
Future<(int, int)> compared(WidgetTester tester, List<Ring> rings) async {
  final layer = area(rings);
  expect(layer.prepared.features.vertexCount, greaterThan(mapPathMost));
  final drawn = await pixels(tester, (canvas) => paintMapNow(canvas, camera, [layer], look));
  final whole = await pixels(tester, (canvas) {
    final path = Path()..fillType = PathFillType.evenOdd;
    for (final ring in rings) {
      path.addPolygon([
        for (final (longitude, latitude) in ring)
          () {
            final at = camera.screenOfWorld(mercatorX(longitude), mercatorY(latitude));
            return Offset(at.x, at.y);
          }(),
      ], true);
    }
    canvas.drawPath(path, Paint()..color = const Color(fill));
  });
  var other = 0, painted = 0;
  for (var y = 0; y < 600; y++) {
    for (var x = 0; x < 800; x++) {
      final expected = alphaAt(whole, x, y);
      if (expected > 0) painted++;
      // A vertex under a quarter pixel from the last is left out, so an edge
      // pixel may differ a little.
      if ((alphaAt(drawn, x, y) - expected).abs() > 40) other++;
    }
  }
  return (other, painted);
}

void main() {
  testWidgets('every one of 2,000 small islands is filled as itself', (tester) async {
    final (other, painted) = await compared(tester, [
      for (var row = 0; row < 40; row++)
        for (var column = 0; column < 50; column++) circle(25 + column * 15, 10 + row * 14.6, 6, 16),
    ]);
    expect(painted, greaterThan(200000));
    expect(other, lessThan(painted ~/ 200));
  });

  testWidgets('a large outline keeps all its small holes open', (tester) async {
    final (other, painted) = await compared(tester, [
      circle(400, 300, 280, 100000),
      for (var row = 0; row < 15; row++)
        for (var column = 0; column < 20; column++) circle(245 + column * 16, 180 + row * 17, 5, 12),
    ]);
    expect(painted, greaterThan(200000));
    expect(other, lessThan(painted ~/ 200));
  });

  testWidgets('an island in a lake in an island, each in its place', (tester) async {
    final rings = [circle(400, 300, 100, 3000), circle(400, 300, 250, 20000), circle(400, 300, 180, 3000)];
    final layer = area(rings);
    final groups = layer.prepared.ringGroup!;
    // The smallest is its own outline; the lake goes with the largest.
    expect(groups, [0, 1, 1]);
    final data = await pixels(tester, (canvas) => paintMapNow(canvas, camera, [layer], look));
    expect(
      [
        for (final x in [400, 540, 620, 670]) alphaAt(data, x, 300),
      ],
      [128, 0, 128, 0],
    );
    final (other, painted) = await compared(tester, rings);
    expect(other, lessThan(painted ~/ 200));
  });

  testWidgets('outlines that touch, in different paths, are not filled twice where they meet', (tester) async {
    Ring square(double west) => [
      for (var i = 0; i < 4000; i++) at(west + i / 4000 * 200, 200),
      for (var i = 0; i < 4000; i++) at(west + 200, 200 + i / 4000 * 200),
      for (var i = 0; i < 4000; i++) at(west + 200 - i / 4000 * 200, 400),
      for (var i = 0; i <= 4000; i++) at(west, 400 - i / 4000 * 200),
    ];
    final layer = area([square(200.5), square(400.5)]);
    var paths = 0;
    final data = await pixels(tester, (canvas) {
      final sink = MapCanvasSink()..canvas = canvas;
      final job = MapDrawJob(camera, [layer]);
      while (!job.step(1 << 30, sink)) {}
      paths = sink.calls;
    });
    expect(paths, 2);
    for (var x = 398; x <= 402; x++) {
      expect(alphaAt(data, x, 300), inInclusiveRange(90, 128), reason: '$x');
    }
  });

  test('where the groups aren\'t worked out, the rings of an area are filled together', () {
    final coordinates = Float64List.fromList([
      for (final (x, y) in [...circle(400, 300, 100, 8), ...circle(400, 300, 50, 8)]) ...[x, y],
    ]);
    final parts = Int32List.fromList([0, 9, 18]);
    final groups = Int32List.fromList([7, 7]);
    // All the work for the layer is spent already.
    expect(ringGroups(coordinates, parts, 0, 2, groups, MapReadMeter()..steps = 1 << 40), isFalse);
    expect(groups, [7, 7]);
    expect(ringGroups(coordinates, parts, 0, 2, groups, MapReadMeter()), isTrue);
    expect(groups, [0, 0]);
  });
}
