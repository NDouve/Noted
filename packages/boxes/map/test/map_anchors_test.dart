// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A label goes on its feature.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'scene_support.dart';

/// Whether [lon], [lat] is within [ring].
bool within(List<(double, double)> ring, double lon, double lat) {
  var inside = false;
  var (ax, ay) = ring.last;
  for (final (bx, by) in ring) {
    if ((ay > lat) != (by > lat) && lon < ax + (lat - ay) / (by - ay) * (bx - ax)) inside = !inside;
    (ax, ay) = (bx, by);
  }
  return inside;
}

(double, double) anchorOf(Shape shape) {
  final anchors = MapPreparedLayer(featuresOf([shape])).anchors;
  return (longitudeOfMercator(anchors[0]), latitudeOfMercator(anchors[1]));
}

void main() {
  test('not in the hole', () {
    final outer = square(-40, 40, 0.004), hole = square(-39.999, 40.001, 0.002);
    // Whichever ring the file gives first.
    for (final rings in [
      [outer, hole],
      [hole, outer],
    ]) {
      final (lon, lat) = anchorOf(polygon(rings));
      expect(within(outer, lon, lat), isTrue);
      expect(within(hole, lon, lat), isFalse);
      expect(lon, closeTo(-39.998, 1e-9), reason: 'across the middle of the outline');
    }
  });

  test('not in a hole that is wider than the ring around it at every height', () {
    final outer = square(-40, 40, 0.004);
    final hole = [(-39.9995, 40.0002), (-39.9965, 40.0002), (-39.9965, 40.0038), (-39.9995, 40.0038), (-39.9995, 40.0002)];
    final (lon, lat) = anchorOf(polygon([outer, hole]));
    expect(within(outer, lon, lat), isTrue);
    expect(within(hole, lon, lat), isFalse);
  });

  test('in the largest of two parts, not between them', () {
    final small = square(-40, 40, 0.001), large = square(-39.99, 40, 0.003);
    final (lon, lat) = anchorOf(polygon([small, large]));
    expect(within(large, lon, lat), isTrue);
    expect(lon, closeTo(-39.9885, 1e-9));
  });

  test('a part within the box of the largest one doesn\'t take the label', () {
    // A wide gap between the arms of an L, with a smaller island in it.
    final ell = [(-40.0, 40.0), (-39.99, 40.0), (-39.99, 40.001), (-39.999, 40.001), (-39.999, 40.01), (-40.0, 40.01), (-40.0, 40.0)];
    final (lon, lat) = anchorOf(polygon([ell, square(-39.998, 40.0042, 0.0015)]));
    expect(within(ell, lon, lat), isTrue);
  });

  test('a ring with its middle outside it', () {
    // A C, open to the east.
    final c = [
      (-40.0, 40.0),
      (-39.99, 40.0),
      (-39.99, 40.002),
      (-39.998, 40.002),
      (-39.998, 40.008),
      (-39.99, 40.008),
      (-39.99, 40.01),
      (-40.0, 40.01),
      (-40.0, 40.0),
    ];
    final (lon, lat) = anchorOf(polygon([c]));
    expect(within(c, lon, lat), isTrue);
  });

  test('on the middle vertex of the longest part of a line', () {
    final (lon, lat) = anchorOf((
      kind: MapFeatureKind.line,
      parts: [
        [(-40.0, 40.0), (-39.999, 40.0), (-39.998, 40.0)],
        [(-39.9, 40.0), (-39.89, 40.0), (-39.88, 40.0)],
      ],
    ));
    expect(lon, closeTo(-39.89, 1e-9));
    expect(lat, closeTo(40, 1e-9));
  });

  test('a ring of no size, and no feature at all', () {
    final flat = [(-40.0, 40.0), (-39.0, 40.0), (-40.0, 40.0)];
    final (lon, lat) = anchorOf(polygon([flat]));
    expect(lon, closeTo(-39.5, 1e-9));
    expect(lat, closeTo(40, 1e-9));
    expect(MapPreparedLayer(featuresOf([nothing])).anchors[0].isNaN, isTrue);
  });

  test('uneven rings with holes: always inside', () {
    final random = math.Random(7);
    List<(double, double)> star(double x, double y, double radius, int points) {
      final ring = [
        for (var i = 0; i < points; i++)
          () {
            final angle = 2 * math.pi * i / points, r = radius * (0.5 + random.nextDouble() / 2);
            return (x + r * math.cos(angle), y + r * math.sin(angle));
          }(),
      ];
      return [...ring, ring.first];
    }

    for (var i = 0; i < 300; i++) {
      final outer = star(-40, 40, 0.01, 3 + random.nextInt(20));
      // Small enough to lie within any outline of this kind.
      final hole = star(-40, 40, 0.0012, 8);
      final rings = [outer, if (i.isEven) hole];
      final (lon, lat) = anchorOf(polygon(rings));
      expect(rings.where((ring) => within(ring, lon, lat)), hasLength(1), reason: '$i');
      expect(within(outer, lon, lat), isTrue, reason: '$i');
    }
  });
}
