// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The one rule for which ring is a hole, and what follows from it: the area, and
// that the drawing, clicks and KML fill the same ground. The places are
// invented, in open sea.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/src/ui/map_words.dart';
import 'package:noted_core/foreign_files.dart';

typedef _Ring = List<(double, double)>;
typedef _Box = (int, int, int, int);

const double _lon = -40, _lat = 40;

_Ring _corners(double west, double south, double east, double north) => [
  (west, south),
  (east, south),
  (east, north),
  (west, north),
  (west, south),
];

/// A rectangle, in hundredths of a degree from the corner of the chart.
_Ring _rect(num west, num south, num east, num north) =>
    _corners(_lon + west / 100, _lat + south / 100, _lon + east / 100, _lat + north / 100);

(Float64List, Int32List) _laid(List<_Ring> rings) {
  final partStarts = [0], coordinates = <double>[];
  for (final ring in rings) {
    for (final (x, y) in ring) {
      coordinates
        ..add(x)
        ..add(y);
    }
    partStarts.add(coordinates.length ~/ 2);
  }
  return (Float64List.fromList(coordinates), Int32List.fromList(partStarts));
}

final class _NoValues implements MapFieldValues {
  @override
  String valueOf(int feature, int field) => '';

  @override
  int get heldBytes => 0;
}

/// One area of [rings].
MapFeatures _area(List<_Ring> rings) {
  final (coordinates, partStarts) = _laid(rings);
  return MapFeatures(
    kinds: Uint8List.fromList([MapFeatureKind.polygon.index]),
    featureParts: Int32List.fromList([0, rings.length]),
    partStarts: partStarts,
    coordinates: coordinates,
    fields: const [],
    values: _NoValues(),
  );
}

/// Each outline's holes, and whether outlines overlap; null when not sorted.
({Map<int, List<int>> holes, bool isOverlapping})? _sorted(
  List<_Ring> rings, {
  int most = ringSortSteps,
  MapReadMeter? meter,
}) {
  final (coordinates, partStarts) = _laid(rings);
  final groups = Int32List(rings.length);
  final sorting = ringGroups(coordinates, partStarts, 0, rings.length, groups, meter ?? MapReadMeter(), most: most);
  if (sorting == null) return null;
  return (
    holes: {
      for (var p = 0; p < rings.length; p++)
        if (groups[p] == p) p: [
          for (var q = 0; q < rings.length; q++)
            if (q != p && groups[q] == p) q,
        ],
    },
    isOverlapping: sorting.isOverlapping,
  );
}

/// [_sorted] as a list, which compares by what it holds.
List<Object> _told(List<_Ring> rings) {
  final sorted = _sorted(rings)!;
  return [sorted.holes, sorted.isOverlapping];
}

({double? area, double? perimeter, AreaGap? gap}) _measure(List<_Ring> rings) {
  final (coordinates, partStarts) = _laid(rings);
  return measurePolygon(coordinates, partStarts, 0, rings.length);
}

double _one(_Ring ring) => _measure([ring]).area!;

KmlDone _write(MapFeatures features, {int ringSteps = ringSortSteps}) =>
    writeKml(
          title: '',
          layers: [
            (
              name: 'L',
              id: 'l',
              format: MapLayerFormat.shapefile,
              color: null,
              width: null,
              label: null,
              features: features,
            ),
          ],
          pins: const [],
          maxBytes: 1 << 26,
          ringSteps: ringSteps,
        )
        as KmlDone;

/// The polygons of a file, as whoever follows KML reads them: each an outline
/// and its holes.
final class _Polygons implements XmlHandler {
  final List<String> _open = [];
  final List<(List<_Ring>, List<_Ring>)> all = [];

  @override
  void start(String name, Map<String, String> attributes) {
    _open.add(name);
    if (name == 'Polygon') all.add(([], []));
  }

  @override
  void text(String text) {
    if (_open.lastOrNull != 'coordinates') return;
    final ring = [
      for (final pair in text.split(' ')) (double.parse(pair.split(',')[0]), double.parse(pair.split(',')[1])),
    ];
    final (outer, inner) = all.last;
    (_open.contains('innerBoundaryIs') ? inner : outer).add(ring);
  }

  @override
  void end(String name) => _open.removeLast();
}

List<(List<_Ring>, List<_Ring>)> _polygonsOf(Uint8List bytes) {
  final polygons = _Polygons();
  parseXml(utf8.decode(bytes), polygons);
  return polygons.all;
}

/// The places where the map takes a click to be inside the area.
bool Function(double, double) _clicked(MapFeatures features) {
  final layer = MapSceneLayer('l', MapPreparedLayer(features));
  final camera = MapCamera(longitude: _lon, latitude: _lat, zoom: 12, width: 800, height: 800);
  return (x, y) {
    final at = camera.screenOfWorld(mercatorX(x), mercatorY(y));
    return hitTestMap([layer], camera, at.x, at.y, radius: 0).isNotEmpty;
  };
}

bool _isIn(_Ring ring, double x, double y) {
  var isIn = false;
  for (var i = 0; i + 1 < ring.length; i++) {
    final (ax, ay) = ring[i];
    final (bx, by) = ring[i + 1];
    if ((ay > y) != (by > y) && x < ax + (y - ay) * (bx - ax) / (by - ay)) isIn = !isIn;
  }
  return isIn;
}

/// The middle of every cell of the chart, which no edge runs through.
Iterable<(double, double)> get _places sync* {
  for (var i = -1; i < 14; i++) {
    for (var j = -1; j < 14; j++) {
      yield (_lon + (i + 0.5) / 100, _lat + (j + 0.5) / 100);
    }
  }
}

/// Holds the file of [rings] and the drawing of them against each other: both
/// fill every outline but its own holes.
void _agrees(List<_Ring> rings, {String? reason}) {
  final features = _area(rings), bytes = _write(features).bytes;
  final polygons = _polygonsOf(bytes), clicked = _clicked(features);
  final back = _clicked(readKml('back.kml', bytes, MapLimits.desktop));
  expect(
    polygons.fold(0, (sum, polygon) => sum + polygon.$1.length + polygon.$2.length),
    rings.length,
    reason: 'every ring once: $reason',
  );
  for (final (x, y) in _places) {
    var isInFile = false;
    for (final (outer, holes) in polygons) {
      final within = holes.where((hole) => _isIn(hole, x, y)).length;
      expect(within, lessThanOrEqualTo(1), reason: 'holes that overlap: $reason');
      if (within == 0) {
        isInFile = isInFile || _isIn(outer.single, x, y);
      } else {
        expect(_isIn(outer.single, x, y), isTrue, reason: 'a hole outside its outline: $reason');
      }
    }
    expect(clicked(x, y), isInFile, reason: 'at $x $y: $reason');
    expect(back(x, y), isInFile, reason: 'read back at $x $y: $reason');
  }
}

/// Rectangles none of which has ground in common with another, but for lying
/// wholly inside it: holes, islands in them, and parcels side by side.
List<_Box> _apartOrWithin(math.Random random) {
  final chosen = <_Box>[];
  bool isIn(_Box r, _Box s) => r.$1 > s.$1 && r.$2 > s.$2 && r.$3 < s.$3 && r.$4 < s.$4;
  for (var i = 0; i < 80; i++) {
    final west = random.nextInt(11), south = random.nextInt(11);
    final a = (west, south, west + 1 + random.nextInt(12 - west), south + 1 + random.nextInt(12 - south));
    if (chosen.every((b) => a.$3 <= b.$1 || b.$3 <= a.$1 || a.$4 <= b.$2 || b.$4 <= a.$2 || isIn(a, b) || isIn(b, a))) {
      chosen.add(a);
    }
  }
  return chosen;
}

void main() {
  group('which ring is a hole', () {
    test('a ring over an outline\'s edge is no hole of it, and what it holds is that ring\'s', () {
      final rings = [_rect(0, 0, 10, 10), _rect(5, 2, 13, 8), _rect(11, 4, 12, 5)];
      expect(_told(rings), [{0: <int>[], 1: [2]}, true]);
      _agrees(rings);
    });

    test('a ring within an outline\'s bounds and partly out of it is no hole of it', () {
      final bend = [
        for (final (x, y) in [(0, 0), (12, 0), (12, 4), (4, 4), (4, 12), (0, 12), (0, 0)])
          (_lon + x / 100, _lat + y / 100),
      ];
      final rings = [bend, _rect(2, 2, 10, 10)];
      expect(_sorted(rings)!.holes, {0: <int>[], 1: <int>[]});
      _agrees(rings);
    });

    test('two polygons that overlap are two outlines', () {
      for (final rings in [
        [_rect(0, 0, 8, 8), _rect(4, 4, 12, 12)],
        // No corner of one in the other, and edges running along.
        [_rect(0, 4, 12, 6), _rect(5, 0, 7, 12)],
        [_rect(0, 0, 8, 4), _rect(4, 0, 12, 4)],
        // Identical.
        [_rect(0, 0, 8, 8), _rect(0, 0, 8, 8)],
      ]) {
        final sorted = _sorted(rings)!;
        expect(sorted.holes.keys, [0, 1]);
        expect(sorted.isOverlapping, isTrue);
        _agrees(rings);
      }
    });

    test('a polygon in the hole of another is an outline', () {
      final rings = [_rect(0, 0, 12, 12), _rect(2, 2, 10, 10), _rect(4, 4, 8, 8)];
      expect(_told(rings), [{0: [1], 2: <int>[]}, false]);
      _agrees(rings);
    });

    test('of two holes that overlap, one is an outline', () {
      final rings = [_rect(0, 0, 12, 12), _rect(1, 1, 7, 7), _rect(4, 4, 10, 10)];
      expect(_told(rings), [{0: [1], 2: <int>[]}, true]);
      _agrees(rings);
    });

    test('holes that touch their outline or each other stay holes', () {
      final rings = [_rect(0, 0, 12, 12), _rect(0, 0, 4, 4), _rect(4, 0, 8, 4), _rect(8, 4, 12, 8)];
      expect(_told(rings), [{0: [1, 2, 3]}, false]);
      _agrees(rings);
    });

    test('holes of an area across the date line are in it, on both sides', () {
      final rings = [_corners(170, -10, -170, 10), _corners(175, -5, 179, 5), _corners(-179, -5, -175, 5)];
      expect(_told(rings), [{0: [1, 2]}, false]);
    });

    test('a long outline and its lake are sorted without going through all of one for each of the other', () {
      _Ring circle(int vertices, double radius) => [
        for (var i = 0; i <= vertices; i++)
          (
            _lon + radius * math.cos(2 * math.pi * (i % vertices) / vertices),
            _lat + radius * math.sin(2 * math.pi * (i % vertices) / vertices),
          ),
      ];
      final meter = MapReadMeter();
      expect(_sorted([circle(20000, 0.1), circle(5000, 0.05)], meter: meter)!.holes, {0: [1]});
      expect(meter.steps, lessThan(5000 * 20000 ~/ 10));
    });

    test('rings that take too long aren\'t sorted', () {
      final rings = [_rect(0, 0, 12, 12), _rect(2, 2, 10, 10)];
      expect(_sorted(rings, most: 0), isNull);
      final done = _write(_area(rings), ringSteps: 0);
      expect(done.areasWithoutHoles, 1);
      expect(_polygonsOf(done.bytes).map((polygon) => polygon.$2.length), [0, 0]);
      final (coordinates, partStarts) = _laid(rings);
      final measured = measurePolygon(coordinates, partStarts, 0, 2, most: 0);
      expect((measured.area, measured.gap), (null, AreaGap.tooComplex));
    });
  });

  group('parcels that only touch', () {
    // Corners in degrees: two parcels of about 100 m, side by side.
    const west = -40.0, edge = -39.999, east = -39.998, south = 40.0, north = 40.001;

    void expectBoth(_Ring a, _Ring b, {String? reason}) {
      final measured = _measure([a, b]);
      expect(measured.gap, isNull, reason: reason);
      expect(measured.area, _one(a) + _one(b), reason: reason);
      expect(_told([a, b]), [{0: <int>[], 1: <int>[]}, false], reason: reason);
    }

    final left = _corners(west, south, edge, north);

    test('along a shared edge keep their area', () {
      expectBoth(left, _corners(edge, south, east, north));
      expectBoth(left, _corners(edge, south, east, north).reversed.toList());
      // At a point.
      expectBoth(left, _corners(edge, north, east, north + 0.001));
      // Part of each other's edge.
      expectBoth(left, _corners(edge, south + 0.0004, east, north + 0.0004));
    });

    test('with more vertices on one side of the edge keep it', () {
      final right = [
        (edge, south),
        (east, south),
        (east, north),
        (edge, north),
        (edge, 40.00071),
        (edge, 40.00043),
        (edge, 40.0001),
        (edge, south),
      ];
      expectBoth(left, right);
      expectBoth(right, left);
    });

    test('with an edge that differs in the ninth decimal keep it', () {
      for (final off in [-1e-9, -3e-10, 3e-10, 1e-9]) {
        expectBoth(left, _corners(edge + off, south, east, north), reason: '$off');
        // Askew, so that the edges cross.
        expectBoth(
          left,
          [(edge + off, south), (east, south), (east, north), (edge - off, north), (edge + off, south)],
          reason: 'askew $off',
        );
        expectBoth(left, _corners(edge, south + off, east, north - off), reason: 'ends $off');
      }
    });

    test('along a slanted edge, so that their bounds overlap, keep their area', () {
      // The shared edge leans 30 m east on its way north.
      const lean = 0.0003;
      (double, double) on(double part, [double off = 0]) =>
          (edge + lean * part + off, south + (north - south) * part);
      final a = [(west, south), on(0), on(1), (west, north), (west, south)];
      final b = [on(0), (east, south), (east, north), on(1), on(0)];
      expectBoth(a, b);
      expectBoth(a, b.reversed.toList());
      // More vertices on one side of it.
      expectBoth(a, [on(0), (east, south), (east, north), on(1), on(0.7), on(0.41), on(0.13), on(0)]);
      for (final off in [-1e-9, 1e-9]) {
        expectBoth(a, [on(0, off), (east, south), (east, north), on(1, off), on(0, off)], reason: '$off');
        expectBoth(a, [on(0, off), (east, south), (east, north), on(1, -off), on(0.5, off), on(0, off)], reason: '$off');
      }
    });

    test('but one that reaches a millimeter into the other overlaps it', () {
      final into = _measure([left, _corners(edge - 1e-8, south, east, north)]);
      expect((into.area, into.gap), (null, AreaGap.overlapping));
      expect(into.perimeter, isNotNull);
    });
  });

  group('the area', () {
    test('isn\'t given where outlines overlap', () {
      for (final rings in [
        [_rect(0, 0, 8, 8), _rect(4, 4, 12, 12)],
        [_rect(0, 0, 8, 8), _rect(0, 0, 8, 8)],
        [_rect(0, 0, 10, 10), _rect(5, 2, 13, 8), _rect(11, 4, 12, 5)],
      ]) {
        final measured = _measure(rings);
        expect((measured.area, measured.gap), (null, AreaGap.overlapping));
        expect(measured.perimeter, closeTo(rings.fold(0.0, (sum, ring) => sum + _measure([ring]).perimeter!), 1e-6));
      }
    });

    test('is said to be missing for the overlap, under the outlines\' length', () {
      final features = _area([_rect(0, 0, 8, 8), _rect(4, 4, 12, 12)]);
      final words = mapMeasures(MapPreparedLayer(features), 0, MapUnits.metric);
      expect(words.first, 'Its areas overlap, so the area isn\'t given.');
      expect(words.last, startsWith('Perimeter: '));
    });

    test('of rings apart or one in another is what it was: each ring\'s, the holes taken away', () {
      var holes = 0, islands = 0;
      for (var seed = 0; seed < 150; seed++) {
        final boxes = _apartOrWithin(math.Random(seed));
        final rings = [for (final (w, s, e, n) in boxes) _rect(w, s, e, n)];
        // How many of the others a box is in says which it is, as before.
        final depths = [
          for (final a in boxes)
            boxes.where((b) => a.$1 > b.$1 && a.$2 > b.$2 && a.$3 < b.$3 && a.$4 < b.$4).length,
        ];
        holes += depths.where((depth) => depth.isOdd).length;
        islands += depths.where((depth) => depth == 2).length;
        final signed = [for (var i = 0; i < rings.length; i++) depths[i].isEven ? _one(rings[i]) : -_one(rings[i])]
          ..sort((a, b) => b.abs().compareTo(a.abs()));
        final measured = _measure(rings);
        expect(measured.gap, isNull, reason: 'seed $seed');
        expect(measured.area, closeTo(signed.fold(0.0, (sum, area) => sum + area), 1e-3), reason: 'seed $seed');
        _agrees(rings, reason: 'seed $seed');
      }
      expect(holes, greaterThan(100));
      expect(islands, greaterThan(0));
    });
  });

  test('many overlapping rectangles: the drawing and the file fill the same', () {
    for (var seed = 0; seed < 200; seed++) {
      final random = math.Random(seed);
      final rings = [
        for (var i = 2 + random.nextInt(6); i > 0; i--)
          () {
            final west = random.nextInt(10), south = random.nextInt(10);
            final ring = _rect(west, south, west + 1 + random.nextInt(8), south + 1 + random.nextInt(8));
            return random.nextBool() ? ring : ring.reversed.toList();
          }(),
      ];
      _agrees(rings, reason: 'seed $seed');
    }
  });
}
