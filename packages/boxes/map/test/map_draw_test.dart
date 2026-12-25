// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'scene_support.dart';

void main() {
  final camera = MapCamera(longitude: -77, latitude: 40, zoom: 12, width: 800, height: 600);

  test('a polygon with a hole is one shape of two closed rings, for even-odd filling', () {
    final drawn = drawAll(camera, [
      layerOf([
        polygon([square(-77.02, 39.98, 0.04), square(-77.01, 39.99, 0.02)]),
      ]),
    ]);
    final shape = drawn.shapes.single;
    expect(shape.kind, MapFeatureKind.polygon);
    expect(shape.paths, hasLength(2));
    expect(shape.closed, 2);
    expect(shape.paths[0], hasLength(5));
  });

  test('vertices 1 cm apart keep their places at the deepest zoom', () {
    // A centimeter of longitude at latitude 40.
    const centimeter = 0.01 / 85394;
    final deep = MapCamera(longitude: -77, latitude: 40, zoom: mapMaxZoom, width: 800, height: 600);
    final drawn = drawAll(deep, [
      layerOf([
        line([for (var i = 0; i < 20; i++) (-77 + i * centimeter, 40)]),
      ]),
    ]);
    final xs = [for (final (x, _) in drawn.shapes.single.paths.single) x];
    expect(xs, hasLength(20));
    final step = centimeter / 360 * deep.scale;
    expect(step, greaterThan(0.4));
    for (var i = 0; i < 20; i++) {
      // As 32 bits, which the canvas takes.
      expect((xs[i] + 0.0).toFloat32(), closeTo(400 + i * step, 0.01));
    }
  });

  test('a shape far larger than the view is cut to it, a ring round it to its corners', () {
    final deep = MapCamera(longitude: -77, latitude: 40, zoom: 22, width: 800, height: 600);
    final drawn = drawAll(deep, [
      layerOf([
        polygon([square(-87, 30, 20)]),
        line([(-87, 40), (-67, 40)]),
      ]),
    ], margin: 100);
    expect(drawn.numbers.map((value) => value.abs()), everyElement(lessThan(1000)));
    expect(drawn.shapes.first.paths.single.toSet(), {
      (-116.0, -116.0),
      (916.0, -116.0),
      (916.0, 716.0),
      (-116.0, 716.0),
    });
    final across = drawn.shapes.last.paths.single;
    expect(across.first.$1, closeTo(-116, 1e-6));
    expect(across.last.$1, closeTo(916, 1e-6));
  });

  test('a line that leaves the view and comes back is two runs', () {
    final drawn = drawAll(camera, [
      layerOf([
        line([(-77, 40), (-60, 40), (-60, 39.99), (-77, 39.99)]),
      ]),
    ]);
    expect(drawn.shapes.single.paths, hasLength(2));
  });

  test('what is out of view is not visited', () {
    final layer = layerOf([
      polygon([square(-77, 40, 0.001)]),
      polygon([square(10, 10, 0.001)]),
      point(10, 10),
    ]);
    final job = MapDrawJob(camera, [layer]);
    final sink = Recording();
    while (!job.step(100, sink)) {}
    expect(job.features, 1);
    expect(sink.shapes, hasLength(1));
    expect(sink.dots, isEmpty);
  });

  test('points are dots, and layers are drawn first to last', () {
    final drawn = drawAll(camera, [
      layerOf([point(-77, 40)], id: 'a'),
      layerOf([point(-77.01, 40)], id: 'b'),
    ]);
    expect(drawn.dots.first.$1, closeTo(400, 1e-6));
    expect(drawn.dots.last.$1, lessThan(400));
  });

  test('a step does at most its budget, whatever the size of one shape', () {
    final layer = layerOf([
      polygon([
        [for (var i = 0; i < 100000; i++) (-77 + (i % 2) * 0.01, 40 + i * 1e-8)],
      ]),
    ]);
    final job = MapDrawJob(MapCamera(longitude: -77, latitude: 40, zoom: 18, width: 800, height: 600), [layer]);
    final sink = Recording();
    var steps = 0, before = 0;
    var done = false;
    while (!done) {
      done = job.step(5000, sink);
      expect(job.vertices - before, lessThanOrEqualTo(5000));
      before = job.vertices;
      steps++;
    }
    // A large area is gone through three times: counted, filled and outlined.
    expect(job.vertices, 300000);
    expect(steps, greaterThanOrEqualTo(60));
  });

  test('the whole of a layer at the caps is drawn from a simpler copy', () {
    final features = parcels();
    expect(features.length, 200000);
    expect(features.vertexCount, 3000000);
    final layer = MapSceneLayer('a', MapPreparedLayer(features));
    final whole = overParcels(layer.prepared);
    final job = MapDrawJob(whole, [layer]);
    final sink = Recording();
    var steps = 0;
    while (!job.step(20000, sink)) {
      steps++;
    }
    expect(job.features, 200000);
    // Each parcel is under a pixel here: one dot, one vertex.
    expect(job.vertices, lessThanOrEqualTo(200000));
    expect(steps, lessThan(60));
    // Close up, only what is there.
    final near = MapDrawJob(whole.zoomedTo(19, 400, 300), [layer]);
    while (!near.step(20000, Recording())) {}
    expect(near.features, lessThan(200));
    expect(near.vertices, lessThan(3000));
  });

  test('coordinates that are no numbers never reach the sink', () {
    final drawn = drawAll(camera, [
      layerOf([
        line([(-77, 40), (double.nan, double.nan), (-77.01, 40), (double.infinity, 40)]),
        polygon([
          [(double.nan, 40), (-77, 40), (-76.99, 40), (-76.99, double.nan), (-76.99, 40.01), (-77, 40)],
        ]),
        point(double.nan, 40),
      ]),
    ]);
    expect(drawn.numbers, isNotEmpty);
    expect(drawn.numbers.where((value) => !value.isFinite), isEmpty);
  });

  test('a view of no size draws nothing', () {
    final drawn = drawAll(MapCamera(longitude: -77, latitude: 40, zoom: 12), [
      layerOf([point(-77, 40)]),
    ]);
    expect(drawn.numbers, isEmpty);
  });

  test('only one feature can be drawn, and none for a number there is none of', () {
    final layer = layerOf([point(-77, 40), point(-77.001, 40), nothing]);
    for (final (only, dots) in [(1, 1), (2, 0), (-1, 0), (3, 0)]) {
      final job = MapDrawJob(camera, [layer], only: only);
      final sink = Recording();
      while (!job.step(100, sink)) {}
      expect(sink.dots, hasLength(dots), reason: '$only');
    }
  });

  /// A jagged ring round the middle of the view with [count] vertices, every
  /// other one a tenth nearer the middle.
  List<(double, double)> ring(double radius, int count) => [
    for (var i = 0; i <= count; i++)
      (
        -77 + radius * (i.isOdd ? 0.9 : 1) * math.cos(2 * math.pi * (i % count) / count),
        40 + radius * (i.isOdd ? 0.9 : 1) * math.sin(2 * math.pi * (i % count) / count),
      ),
  ];

  test('a large area is filled from a thinned ring and outlined whole, as a line', () {
    // Past the last simpler copy, about 150 px of radius: all 60,000 are in view.
    final near = MapCamera(longitude: -77, latitude: 40, zoom: 17, width: 800, height: 600);
    final drawn = drawAll(near, [
      layerOf([
        polygon([ring(0.0015, 60000)]),
      ]),
    ]);
    final [fill, outline] = drawn.shapes;
    expect((fill.kind, fill.fillOnly, fill.closed), (MapFeatureKind.polygon, true, 1));
    expect(fill.paths.single.length, inInclusiveRange(2000, mapPathMost + 2));
    expect((outline.kind, outline.fillOnly, outline.closed), (MapFeatureKind.line, false, 0));
    expect(outline.paths.single.length, greaterThan(mapPathMost));
  });

  test('a large area with few vertices in view is filled from all of those', () {
    final deep = MapCamera(longitude: -76.9, latitude: 40, zoom: 20, width: 800, height: 600);
    final drawn = drawAll(deep, [
      layerOf([
        polygon([ring(0.1, 60000)]),
      ]),
    ]);
    final [fill, outline] = drawn.shapes;
    final inView = [
      for (final (x, y) in outline.paths.expand((path) => path))
        if (x > 0 && x < 800 && y > 0 && y < 600) (x, y),
    ];
    expect(inView.length, inInclusiveRange(10, mapPathMost));
    expect(fill.paths.single.toSet().containsAll(inView), isTrue);
  });

  group('style', () {
    const red = 0xFFFF0000;
    MapSceneLayer styled(MapFeatureStyle? own, {int? color, double? width, int place = 0}) => MapSceneLayer(
      'a',
      MapPreparedLayer(
        featuresOf([point(0, 0)], styles: own == null ? const [] : [own], styleOf: own == null ? null : [0]),
      ),
      color: color,
      width: width,
      place: place,
    );

    test('without one, the color of the layer\'s id wherever it stands, 2 wide', () {
      for (final place in [0, 1, 9]) {
        expect(styled(null, place: place).styleOf(0), (line: 0xFFE03131, width: 2, fill: 0x40E03131));
      }
      // FNV-1a, which no version of Dart or platform changes.
      expect(mapDefaultColor('a'), mapPalette[0xe40c292c % 8]);
      expect(mapDefaultColor('b'), mapPalette[0xe70c2de5 % 8]);
      expect(mapDefaultColor('foobar'), mapPalette[0xbf9cf968 % 8]);
    });

    test('the file\'s own where the layer has none', () {
      expect(styled((line: red, width: 5, fill: 0x80112233)).styleOf(0), (line: red, width: 5, fill: 0x80112233));
      expect(styled((line: red, width: null, fill: null)).styleOf(0), (line: red, width: 2, fill: 0x40FF0000));
    });

    test('the layer\'s color and width over the file\'s', () {
      final style = styled((line: red, width: 5, fill: 0x80112233), color: 0x00FF00, width: 1).styleOf(0);
      expect(style, (line: 0xFF00FF00, width: 1, fill: 0x4000FF00));
    });

    test('what the file turns off stays off, unless that is all of it', () {
      expect(styled((line: 0, width: null, fill: null), color: 0x00FF00).styleOf(0).line, 0);
      expect(styled((line: null, width: null, fill: 0), color: 0x00FF00).styleOf(0).fill, 0);
      expect(styled((line: 0, width: null, fill: 0), color: 0x00FF00).styleOf(0).line, 0xFF00FF00);
      expect(styled((line: 0, width: null, fill: null)).styleOf(0).fill, 0x40E03131);
    });

    test('a width is within 0.5 and 12 and a number', () {
      expect(styled((line: null, width: 900, fill: null)).styleOf(0).width, 12);
      expect(styled((line: null, width: 0, fill: null)).styleOf(0).width, 0.5);
      expect(styled((line: null, width: double.nan, fill: null)).styleOf(0).width, 2);
    });
  });
}

extension on double {
  double toFloat32() => (Float32List(1)..[0] = this)[0];
}
