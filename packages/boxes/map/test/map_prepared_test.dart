// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'scene_support.dart';

/// The vertex numbers of each part of feature [f].
List<List<int>> partsAt(MapLevel level, int f) => [
  for (var p = level.featureParts[f]; p < level.featureParts[f + 1]; p++)
    [for (var i = level.partStarts[p]; i < level.partStarts[p + 1]; i++) level.vertexAt(i)],
];

/// A circle with many vertices.
List<(double, double)> circle(double lon, double lat, double radius, int count) => [
  for (var i = 0; i <= count; i++)
    (
      lon + radius * math.cos(2 * math.pi * (i % count) / count),
      lat + radius * math.sin(2 * math.pi * (i % count) / count),
    ),
];

void main() {
  test('a coarse level has fewer vertices and keeps each box', () {
    final layer = MapPreparedLayer(
      featuresOf([
        polygon([circle(-77, 40, 0.2, 20000)]),
      ]),
    );
    final counts = [for (final level in layer.levels) level.vertexCount];
    expect(counts.take(3), [lessThan(100), lessThan(400), lessThan(1500)]);
    expect(counts.last, 20001);
    for (var i = 1; i < counts.length; i++) {
      expect(counts[i], greaterThanOrEqualTo(counts[i - 1]));
    }
    expect(layer.levelFor(20), same(layer.full));
    expect(layer.levelFor(4), same(layer.levels.first));
    expect(layer.levelFor(7), same(layer.levels[2]));
    for (final level in layer.levels) {
      final ring = partsAt(level, 0).single;
      final xs = [for (final v in ring) layer.world[2 * v]], ys = [for (final v in ring) layer.world[2 * v + 1]];
      expect(xs.reduce(math.min), layer.boxes[0]);
      expect(ys.reduce(math.min), layer.boxes[1]);
      expect(xs.reduce(math.max), layer.boxes[2]);
      expect(ys.reduce(math.max), layer.boxes[3]);
      expect(ring.first, 0);
      expect(ring.last, 20000);
    }
  });

  test('what is too small for a shape stays as one dot at its place', () {
    final layer = MapPreparedLayer(
      featuresOf([
        polygon([square(-77, 40, 0.0001), square(-76.99998, 40.00002, 0.00005)]),
        line([(-77, 40), (-76.9999, 40.0001)]),
        point(-77, 40),
        nothing,
      ]),
    );
    final coarse = layer.levelFor(4);
    expect(partsAt(coarse, 0), [
      [0],
    ]);
    expect(partsAt(coarse, 1), [
      [10],
    ]);
    expect(partsAt(coarse, 2), [
      [12],
    ]);
    expect(partsAt(coarse, 3), isEmpty);
  });

  test('a hole too small for a level goes, and its outline stays', () {
    final layer = MapPreparedLayer(
      featuresOf([
        polygon([square(-77, 40, 1), square(-76.5, 40.5, 0.0001)]),
      ]),
    );
    expect(partsAt(layer.levelFor(4), 0), [
      [0, 1, 2, 3, 4],
    ]);
  });

  test('a multipart feature of tiny parts stays as dots spread over it', () {
    final layer = MapPreparedLayer(
      featuresOf([
        (
          kind: MapFeatureKind.line,
          parts: [
            for (var i = 0; i < 2000; i++) [(-80 + i * 0.01, 40.0), (-80 + i * 0.01 + 0.001, 40.0)],
          ],
        ),
      ]),
    );
    final dots = partsAt(layer.levelFor(4), 0);
    expect(dots, everyElement(hasLength(1)));
    // One for each pixel of 20 degrees at zoom 4 (about 0.09°), not one for all.
    expect(dots.length, inInclusiveRange(150, 260));
  });

  test('a line\'s small parts stay as dots beside a large one', () {
    final layer = MapPreparedLayer(
      featuresOf([
        (
          kind: MapFeatureKind.line,
          parts: [
            [(-80.0, 40.0), (-75.0, 41.0)],
            for (var i = 0; i < 2000; i++) [(-80 + i * 0.01, 42.0), (-80 + i * 0.01 + 0.001, 42.0)],
          ],
        ),
      ]),
    );
    final parts = partsAt(layer.levelFor(4), 0);
    expect(parts.first.length, greaterThan(1));
    expect(parts.skip(1), everyElement(hasLength(1)));
    expect(parts.length, inInclusiveRange(150, 260));
  });

  test('a hole never reaches past its outline at any level', () {
    final random = math.Random(3);
    for (var round = 0; round < 40; round++) {
      final radius = math.pow(10, -4 + 3 * random.nextDouble()).toDouble();
      final outline = circle(-77, 40, radius, 3 + random.nextInt(200));
      // Nearly on the outline.
      final hole = circle(-77, 40, radius * 0.95, 3 + random.nextInt(200));
      final layer = MapPreparedLayer(
        featuresOf([
          polygon([outline, hole]),
        ]),
      );
      for (final level in layer.levels) {
        final rings = partsAt(level, 0);
        if (rings.length < 2) continue;
        double width(List<int> ring) {
          final xs = [for (final v in ring) layer.world[2 * v]];
          return xs.reduce(math.max) - xs.reduce(math.min);
        }

        expect(width(rings[1]), lessThanOrEqualTo(width(rings[0])), reason: 'round $round');
      }
    }
  });

  test('a vertex that is no number is in no level and no box', () {
    final layer = MapPreparedLayer(
      featuresOf([
        line([(-77, 40), (double.nan, 40), (-76, double.infinity), (-76, 41)]),
        point(double.nan, double.nan),
      ]),
    );
    for (final level in [layer.full, ...layer.levels]) {
      expect(partsAt(level, 0), [
        [0, 3],
      ]);
      expect(partsAt(level, 1), isEmpty);
    }
    expect(layer.bounds, MapBounds.tryOf(-77, 40, -76, 41));
    expect(layer.boundsOf(1), isNull);
    expect(layer.boundsOf(0)!.east, closeTo(-76, 1e-9));
    expect(layer.boundsOf(-1), isNull);
    expect(layer.boundsOf(2), isNull);
  });

  test('a part without a vertex is in no level', () {
    final layer = MapPreparedLayer(
      featuresOf([
        (kind: MapFeatureKind.polygon, parts: [[], square(-77, 40, 0.00001), []]),
        (kind: MapFeatureKind.line, parts: [[]]),
      ]),
    );
    for (final level in [layer.full, ...layer.levels]) {
      expect(partsAt(level, 0), hasLength(1));
      expect(partsAt(level, 1), isEmpty);
    }
  });

  test('nothing with a place has no bounds', () {
    final layer = MapPreparedLayer(featuresOf([nothing]));
    expect(layer.bounds, isNull);
    expect(layer.index.query(0, 0, 1, 1), isEmpty);
  });

  test('the index finds what a test of every box finds, in the order of the file', () {
    final random = math.Random(7);
    final layer = MapPreparedLayer(
      featuresOf([
        for (var i = 0; i < 3000; i++)
          if (i % 500 == 0)
            polygon([square(-77, 40, 2)])
          else if (i % 77 == 0)
            nothing
          else
            polygon([square(-77 + 2 * random.nextDouble(), 40 + 2 * random.nextDouble(), 0.01 * random.nextDouble())]),
      ]),
    );
    for (var round = 0; round < 200; round++) {
      final x = mercatorX(-77.5 + 3 * random.nextDouble()), y = mercatorY(39.5 + 3 * random.nextDouble());
      final w = 0.004 * random.nextDouble(), h = 0.004 * random.nextDouble();
      final expected = [
        for (var f = 0; f < 3000; f++)
          if (layer.boxes[4 * f] <= x + w &&
              layer.boxes[4 * f + 2] >= x &&
              layer.boxes[4 * f + 1] <= y + h &&
              layer.boxes[4 * f + 3] >= y)
            f,
      ];
      expect(layer.index.query(x, y, x + w, y + h), expected, reason: 'round $round');
    }
  });

  test('a small area of a layer at the cap tests few boxes', () {
    final layer = MapPreparedLayer(parcels());
    MapFeatureIndex.looks = 0;
    final x = mercatorX(-76.93), y = mercatorY(40.05);
    final found = layer.index.query(x, y, x + 1e-6, y + 1e-6);
    expect(found.length, lessThan(10));
    expect(MapFeatureIndex.looks, lessThan(200));
  });

  test('a layer of equal large shapes is listed four times each at most', () {
    final layer = MapPreparedLayer(
      featuresOf([
        for (var i = 0; i < 5000; i++) polygon([square(-77, 40, 1)]),
      ]),
    );
    expect(layer.index.heldBytes, lessThan(5000 * 4 * 4 + 400000));
  });

  test('what is held counts the features, the copies and the index', () {
    final features = parcels(columns: 100, rows: 100);
    final layer = MapPreparedLayer(features);
    var copies = 0;
    final seen = <Int32List>{features.featureParts, features.partStarts};
    for (final level in layer.levels) {
      for (final list in [level.featureParts, level.partStarts, level.vertices]) {
        if (list != null && seen.add(list)) copies += list.lengthInBytes;
      }
    }
    expect(copies, greaterThan(100000));
    expect(
      layer.heldBytes,
      greaterThanOrEqualTo(
        features.heldBytes + layer.world.lengthInBytes + layer.boxes.lengthInBytes + layer.index.heldBytes + copies,
      ),
    );
  });

  test('a layer can be sent back from the isolate that made it', () async {
    final layer = await Isolate.run(() => MapPreparedLayer(parcels(columns: 10, rows: 10)));
    expect(layer.features.length, 100);
    expect(layer.index.query(0, 0, 1, 1), hasLength(100));
    expect(layer.heldBytes, greaterThan(0));
  });
}
