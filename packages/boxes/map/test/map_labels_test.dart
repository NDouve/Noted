// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'scene_support.dart';

({double width, double height}) measure(String text) => (width: 8.0 * text.length, height: 16);

MapLabelJob placeAll(MapCamera camera, List<MapSceneLayer> layers) {
  final job = MapLabelJob(camera, layers, measure);
  while (!job.step(100)) {}
  return job;
}

bool overlap(MapLabel a, MapLabel b) =>
    (a.x - b.x).abs() * 2 < a.width + b.width && (a.y - b.y).abs() * 2 < a.height + b.height;

void main() {
  final camera = MapCamera(longitude: -77, latitude: 40, zoom: 15, width: 800, height: 600);
  final pixel = 360 / camera.scale;

  test('at most 300, none over another', () {
    final wide = MapCamera(longitude: -77, latitude: 40, zoom: 15, width: 3000, height: 3000);
    final layer = layerOf([
      for (var x = -30; x < 30; x++)
        for (var y = -30; y < 30; y++) point(-77 + x * 45 * pixel, 40 + y * 30 * pixel),
    ], labelField: 0);
    final job = placeAll(wide, [layer]);
    expect(job.placed, hasLength(mapMostLabels));
    expect(job.isLeftOut, isTrue);
    for (var i = 0; i < job.placed.length; i++) {
      for (var j = 0; j < i; j++) {
        expect(overlap(job.placed[i], job.placed[j]), isFalse);
      }
    }
  });

  test('the topmost layer\'s label wins, and the one below is left out', () {
    final job = placeAll(camera, [
      layerOf([point(-77, 40)], id: 'below', labelField: 0, values: Names((_) => 'below')),
      layerOf([point(-77, 40)], id: 'above', labelField: 0, values: Names((_) => 'above')),
    ]);
    expect(job.placed.map((label) => label.text), ['above']);
    expect(job.isLeftOut, isTrue);
  });

  test('a value is read only for a feature in view, of a layer with a label', () {
    final values = Names(), unlabeled = Names();
    final job = placeAll(camera, [
      layerOf([point(-77, 40), point(-70, 40), nothing], labelField: 0, values: values),
      layerOf([point(-77, 40)], values: unlabeled),
    ]);
    expect(values.read, 1);
    expect(unlabeled.read, 0);
    expect(job.placed.single.text, 'F0');
    expect(job.isLeftOut, isFalse);
  });

  test('features on one spot are not all read, and few of many are tried', () {
    final one = Names();
    placeAll(camera, [
      layerOf([for (var i = 0; i < 5000; i++) point(-77, 40)], labelField: 0, values: one),
    ]);
    expect(one.read, 1);
    final empty = Names((_) => '');
    final job = placeAll(camera, [
      layerOf([for (var i = 0; i < 5000; i++) point(-77, 40)], labelField: 0, values: empty),
    ]);
    expect(empty.read, 5000);
    expect(job.isLeftOut, isFalse);
    final wide = Names((_) => 'x' * 30);
    final crowded = placeAll(camera, [
      // Each is over the one before, but not under its middle: all are measured.
      layerOf(
        [for (var i = 0; i < 5000; i++) point(-77 + (i == 0 ? 0 : 200 * pixel), 40)],
        labelField: 0,
        values: wide,
      ),
    ]);
    expect(wide.read, mapLabelTries);
    expect(crowded.isLeftOut, isTrue);
  });

  test('empty values use none of the tries, and are bounded on their own', () {
    Names after(int empties) => Names((f) => f < empties ? '' : 'named');
    final layer = [for (var i = 0; i < 30000; i++) point(-77, 40)];
    expect(placeAll(camera, [layerOf(layer, labelField: 0, values: after(5000))]).placed.single.text, 'named');
    final endless = after(30000);
    final job = placeAll(camera, [layerOf(layer, labelField: 0, values: endless)]);
    expect(endless.read, mapLabelEmptyTries);
    expect(job.isLeftOut, isTrue);
  });

  test('a label is one line of at most 40 characters', () {
    final job = placeAll(camera, [
      layerOf([point(-77, 40)], labelField: 0, values: Names((_) => ' two\n\tlines\u202e ${'x' * 9000}')),
    ]);
    final text = job.placed.single.text;
    expect(text, startsWith('two lines x'));
    expect(text, endsWith('…'));
    expect(text.length, lessThanOrEqualTo(mapLabelLength + 1));
  });

  test('a point\'s label is under it, a line\'s on its middle vertex, an area\'s in its middle', () {
    final job = placeAll(camera, [
      layerOf([
        point(-77 - 200 * pixel, 40),
        line([(-77, 40 + 100 * pixel), (-77 + 100 * pixel, 40 + 100 * pixel), (-77 + 101 * pixel, 40 + 100 * pixel)]),
        polygon([square(-77 - 50 * pixel, 40 - 150 * pixel, 100 * pixel)]),
        // A speck gets none.
        polygon([square(-77, 40, pixel)]),
      ], labelField: 0),
    ]);
    expect(job.placed, hasLength(3));
    expect(job.placed[0].x, closeTo(200, 1e-6));
    expect(job.placed[0].y, closeTo(314, 1e-6));
    expect(job.placed[1].x, closeTo(500, 1e-6));
    expect(job.placed[2].x, closeTo(400, 1e-6));
  });
}
