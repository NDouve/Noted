// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'scene_support.dart';

void main() {
  final camera = MapCamera(longitude: -77, latitude: 40, zoom: 15, width: 800, height: 600);
  // Degrees of longitude to a pixel.
  final pixel = 360 / camera.scale;

  List<(String, int)> hit(List<MapSceneLayer> layers, {double x = 400, double y = 300, double radius = 8}) => [
    for (final hit in hitTestMap(layers, camera, x, y, radius: radius)) (hit.layer, hit.feature),
  ];

  test('points before lines before areas, whatever the layer and the distance', () {
    final layers = [
      layerOf([point(-77 + 6 * pixel, 40)], id: 'points'),
      layerOf([
        line([(-77 + 3 * pixel, 39.99), (-77 + 3 * pixel, 40.01)]),
      ], id: 'lines'),
      layerOf([
        polygon([square(-77.01, 39.99, 0.02)]),
      ], id: 'areas'),
    ];
    expect(hit(layers), [('points', 0), ('lines', 0), ('areas', 0)]);
    expect(hitTestMap(layers, camera, 400, 300).map((h) => h.distance), [closeTo(6, 1e-6), closeTo(3, 1e-6), 0]);
  });

  test('within a kind the topmost layer first, then the nearest, then the last drawn', () {
    final layers = [
      layerOf([point(-77, 40)], id: 'below'),
      layerOf([point(-77 + 5 * pixel, 40), point(-77 + 2 * pixel, 40), point(-77 + 5 * pixel, 40)], id: 'above'),
    ];
    expect(hit(layers), [('above', 1), ('above', 2), ('above', 0), ('below', 0)]);
  });

  test('only what is within the radius', () {
    final layers = [
      layerOf([point(-77 + 12 * pixel, 40)]),
    ];
    expect(hit(layers), isEmpty);
    expect(hit(layers, radius: mapTouchHitRadius), [('a', 0)]);
    // At the corner of the square around the point, but past the circle.
    expect(hit(layers, x: 406, y: 306), isEmpty);
  });

  test('a point in a hole is not in the area, one near the hole\'s edge is near it', () {
    final layers = [
      layerOf([
        polygon([square(-77.01, 39.99, 0.02), square(-77 - 40 * pixel, 40 - 40 * pixel, 80 * pixel)]),
      ]),
    ];
    expect(hit(layers), isEmpty);
    expect(hit(layers, x: 400 + 35), [('a', 0)]);
    expect(hit(layers, x: 400 + 60), [('a', 0)]);
  });

  test('a line is measured between its vertices, not at them only', () {
    final layers = [
      layerOf([
        line([(-77.02, 40), (-76.98, 40)]),
      ]),
    ];
    expect(hit(layers, y: 305), [('a', 0)]);
    expect(hit(layers, y: 320), isEmpty);
  });

  test('a feature without a shape is never hit, and bad numbers hit nothing', () {
    final layers = [
      layerOf([nothing, point(-77, 40)]),
    ];
    expect(hit(layers), [('a', 1)]);
    expect(hit(layers, x: double.nan), isEmpty);
    expect(hit(layers, radius: double.infinity), isEmpty);
    expect(hitTestMap(layers, MapCamera(longitude: -77, latitude: 40, zoom: 15), 0, 0), isEmpty);
  });

  test('many features at one place give the first ones, without sorting or measuring them all', () {
    final areas = layerOf([
      for (var i = 0; i < 200000; i++) polygon([square(-77.001, 39.999, 0.002)]),
    ], id: 'areas');
    final meter = MapReadMeter();
    final found = hitTestMap([areas], camera, 400, 300, meter: meter);
    expect(found.map((h) => h.feature), [for (var i = 0; i < mapMostHits; i++) 199999 - i]);
    // Fifty measured and placed; the rest can't get in.
    expect(meter.steps, lessThan(mapMostHits * 8));

    final points = layerOf([for (var i = 0; i < 200000; i++) point(-77, 40)], id: 'points');
    meter.steps = 0;
    final both = hitTestMap([points, areas], camera, 400, 300, meter: meter);
    expect(both.map((h) => h.layer).toSet(), {'points'});
    expect(both.first.feature, 199999);
    // Each point is measured once and compared once with the last kept.
    expect(meter.steps, lessThan(200000 * 2 + mapMostHits * 8));
    // With the points on top, no area under them is even measured.
    meter.steps = 0;
    hitTestMap([areas, points], camera, 400, 300, meter: meter);
    expect(meter.steps, lessThan(200000 * 2 + mapMostHits * 8));
  });

  test('a nearer feature met last still comes first, and pushes the farthest out', () {
    final layer = layerOf([point(-77, 40), for (var i = 0; i < 5; i++) point(-77 + (i + 1) * pixel, 40)]);
    expect(hitTestMap([layer], camera, 400, 300, most: 3).map((h) => h.feature), [0, 1, 2]);
    expect(hitTestMap([layer], camera, 400, 300, most: 0), isEmpty);
  });

  test('a click in a layer at the cap tests few boxes', () {
    final layer = MapSceneLayer('a', MapPreparedLayer(parcels()));
    final near = MapCamera(longitude: -76.93, latitude: 40.05, zoom: 18, width: 800, height: 600);
    MapFeatureIndex.looks = 0;
    hitTestMap([layer], near, 400, 300);
    expect(MapFeatureIndex.looks, lessThan(300));
  });
}
