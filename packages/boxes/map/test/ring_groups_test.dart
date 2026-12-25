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

/// Corners in hundredths of a degree from the corner of the chart.
(double, double) _hundredth((num, num) corner) => (_lon + corner.$1 / 100, _lat + corner.$2 / 100);

/// Whether a closed ring of whole-numbered corners crosses itself, told by brute
/// force: every edge cut where any other meets it, and the turns of the ring
/// round a place just beside each piece counted. Crossed, when they are twice
/// round somewhere, or one way somewhere and the other elsewhere.
bool _isCrossedByTurns(List<(int, int)> ring) {
  int turns(double x, double y) {
    var turns = 0;
    for (var i = 0; i + 1 < ring.length; i++) {
      final (ax, ay) = ring[i];
      final (bx, by) = ring[i + 1];
      if ((ay > y) != (by > y) && x < ax + (y - ay) * (bx - ax) / (by - ay)) turns += by > ay ? 1 : -1;
    }
    return turns;
  }

  final found = <int>{};
  for (var i = 0; i + 1 < ring.length; i++) {
    final (ax, ay) = ring[i];
    final dx = ring[i + 1].$1 - ax, dy = ring[i + 1].$2 - ay;
    if (dx == 0 && dy == 0) continue;
    final cuts = <double>[0, 1];
    for (var j = 0; j + 1 < ring.length; j++) {
      final (cx, cy) = ring[j];
      final ex = ring[j + 1].$1 - cx, ey = ring[j + 1].$2 - cy;
      final turn = dx * ey - dy * ex;
      if (turn != 0) {
        final t = ((cx - ax) * ey - (cy - ay) * ex) / turn;
        final u = ((cx - ax) * dy - (cy - ay) * dx) / turn;
        if (u >= 0 && u <= 1) cuts.add(t);
      } else if ((cx - ax) * dy == (cy - ay) * dx) {
        cuts.add(((cx - ax) * dx + (cy - ay) * dy) / (dx * dx + dy * dy));
      }
    }
    final within = cuts.where((t) => t >= 0 && t <= 1).toList()..sort();
    for (var k = 0; k + 1 < within.length; k++) {
      if (within[k + 1] - within[k] < 1e-9) continue;
      final t = (within[k] + within[k + 1]) / 2;
      for (final side in const [-1e-6, 1e-6]) {
        found.add(turns(ax + t * dx - side * dy, ay + t * dy + side * dx));
      }
    }
  }
  return found.any((turns) => turns.abs() > 1) || (found.contains(1) && found.contains(-1));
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
      expect(done.areasUnlikeMap, 1);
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

  group('a ring that crosses itself', () {
    // Lobes to the left and the right of where it crosses.
    _Ring bowtie(num leftTop) => [(0, 0), (10, 10), (10, 0), (0, leftTop), (0, 0)].map(_hundredth).toList();
    // In one lobe.
    final square = _rect(1, 4, 2, 6);

    bool? crosses(_Ring ring) {
      final (coordinates, partStarts) = _laid([ring]);
      return ringCrossesItself(coordinates, partStarts, 0, MapReadMeter());
    }

    test('has no area, with or without rings in it', () {
      for (final rings in [
        [bowtie(10)],
        [bowtie(9)],
        [bowtie(10), square],
        [bowtie(9), square],
      ]) {
        final measured = _measure(rings);
        expect((measured.area, measured.gap), (null, AreaGap.selfCrossing), reason: '$rings');
        expect(measured.perimeter, isNotNull);
      }
      final words = mapMeasures(MapPreparedLayer(_area([bowtie(10)])), 0, MapUnits.metric);
      expect(words.first, 'Its outline crosses itself, so the area isn\'t given.');
    });

    test('is drawn and clicked alike, a ring in it being a hole', () {
      for (final top in [10, 9]) {
        final features = _area([bowtie(top), square]), clicked = _clicked(features);
        final (x, y) = _hundredth((1.5, 5));
        expect(clicked(x, y), isFalse, reason: '$top');
        final (lx, ly) = _hundredth((0.5, 3));
        expect(clicked(lx, ly), isTrue, reason: '$top');
        // By even and odd, together: as the drawing is.
        expect(MapPreparedLayer(features).ringGroup, [-1, -1]);
        // And the file has the hole too.
        expect(_polygonsOf(_write(features).bytes).map((polygon) => polygon.$2.length), [1]);
      }
    });

    test('has its feature counted by the KML file, which can\'t fill by even and odd', () {
      for (final (rings, count) in [
        // Beside an outline that overlaps another.
        ([bowtie(10), _rect(20, 0, 28, 8), _rect(24, 4, 32, 12)], 1),
        ([bowtie(9)], 1),
        ([bowtie(10), square], 1),
        ([_rect(0, 0, 8, 8), _rect(4, 4, 12, 12)], 0),
        ([square], 0),
      ]) {
        expect(_write(_area(rings)).areasUnlikeMap, count, reason: '$rings');
      }
    });

    test('keeps its area where it only touches itself or runs back along an edge', () {
      for (final corners in <List<(num, num)>>[
        // A hole cut into the outline by a slit.
        [(0, 0), (10, 0), (10, 10), (5, 10), (5, 7), (7, 3), (3, 3), (5, 7), (5, 10), (0, 10), (0, 0)],
        // Pinched to a point between two vertices of its own.
        [(0, 0), (10, 0), (10, 10), (5, 0), (0, 10), (0, 0)],
        // Two squares at a corner, the same way round.
        [(0, 0), (5, 0), (5, 5), (10, 5), (10, 10), (5, 10), (5, 5), (0, 5), (0, 0)],
        // Out along a line and back.
        [(0, 0), (10, 0), (10, 10), (0, 10), (0, 0), (-4, 0), (0, 0)],
      ]) {
        final ring = corners.map(_hundredth).toList();
        expect(crosses(ring), isFalse, reason: '$corners');
        expect(_measure([ring]).area, greaterThan(0), reason: '$corners');
      }
      // The same two squares, one the other way round: what they cover cancels.
      final eight = [(0, 0), (5, 0), (5, 5), (5, 10), (10, 10), (10, 5), (5, 5), (0, 5), (0, 0)];
      expect(crosses(eight.map(_hundredth).toList()), isTrue);
    });

    test('is told from one that doesn\'t as counting the turns round every part tells it', () {
      var crossing = 0, plain = 0, met = 0;
      for (var seed = 0; seed < 4000; seed++) {
        final random = math.Random(seed);
        var corners = [
          for (var i = 3 + random.nextInt(6); i > 0; i--) (random.nextInt(7), random.nextInt(7)),
        ];
        // Every other one around a middle, so that many cross nothing.
        if (seed.isEven) {
          corners.sort((a, b) => math.atan2(a.$2 - 3.1, a.$1 - 3.2).compareTo(math.atan2(b.$2 - 3.1, b.$1 - 3.2)));
        }
        corners = [...corners, corners.first];
        final expected = _isCrossedByTurns(corners);
        final ring = corners.map(_hundredth).toList();
        expect(crosses(ring), expected, reason: 'seed $seed $corners');
        // The same with each place a little off, within the tolerance.
        final off = [
          for (final (x, y) in ring.sublist(1)) (x + (random.nextDouble() - 0.5) * 6e-10, y + random.nextDouble() * 3e-10),
        ];
        expect(crosses([...off, off.first]), expected, reason: 'seed $seed, off');
        expected ? crossing++ : plain++;
        if (!expected && corners.toSet().length < corners.length - 1) met++;
      }
      expect(crossing, greaterThan(1000));
      expect(plain, greaterThan(1000));
      expect(met, greaterThan(50));
    });

    test('keeps its area with a long slit in it, out and back along a river', () {
      for (final vertices in [1000, 10000, 100000]) {
        for (final (name, at) in <(String, (double, double) Function(double))>[
          ('south', (t) => (_lon + 0.5, _lat + 1 - 0.5 * t)),
          ('winding', (t) => (_lon + 0.5 + 0.1 * math.sin(40 * t), _lat + 1 - 0.5 * t)),
          // Every edge of it level with every other.
          ('east', (t) => (_lon + 0.1 + 0.8 * t, _lat + 0.5)),
        ]) {
          final path = [for (var i = 0; i < vertices ~/ 2; i++) at(i / (vertices / 2))];
          // In from the outline where the path starts, and out the same way.
          final (x, y) = path.first;
          final mouth = name == 'east' ? (_lon, _lat + 0.5) : (x, _lat + 1);
          final corners = [(_lon + 1, _lat + 1), (_lon + 1, _lat), (_lon, _lat), (_lon, _lat + 1)];
          final ring = [
            mouth,
            ...path,
            ...path.reversed.skip(1),
            mouth,
            if (name == 'east') corners.last,
            ...name == 'east' ? corners.take(3) : corners,
            mouth,
          ];
          final (coordinates, partStarts) = _laid([ring]);
          final meter = MapReadMeter();
          expect(ringCrossesItself(coordinates, partStarts, 0, meter), isFalse, reason: '$name $vertices');
          expect(meter.steps, lessThan(200 * ring.length), reason: '$name $vertices');
          expect(_measure([ring]).area, isNotNull, reason: '$name $vertices');
        }
      }
    });

    test('is given up on in time where thousands of edges run along one line', () {
      final ring = [
        for (var i = 0; i <= 20000; i++) (_lon + (i.isEven ? 0.0 : 1.0) + i * 1e-12, _lat),
        (_lon, _lat),
      ];
      final (coordinates, partStarts) = _laid([ring]);
      final meter = MapReadMeter();
      expect(ringCrossesItself(coordinates, partStarts, 0, meter), isNull);
      expect(meter.steps, lessThan(ringStepsFor(ring.length) + 100000));
    });

    test('is given up on where it is cut in more places than a phone can hold', () {
      // On and back along a line, each time a little further, so that each edge
      // is cut by those beside it.
      final ring = [
        for (var i = 0; i < 300000; i++) (_lon + ((i ~/ 2) + (i.isEven ? 0 : 3.37)) * 1e-6, _lat),
        (_lon + 0.16, _lat + 1),
        (_lon, _lat + 1),
        (_lon, _lat),
      ];
      final (coordinates, partStarts) = _laid([ring]);
      final meter = MapReadMeter();
      expect(ringCrossesItself(coordinates, partStarts, 0, meter), isNull);
      // Before the steps ran out.
      expect(meter.steps, lessThan(ringStepsFor(ring.length) - 1000000));
    });

    test('of a million vertices is told in a few steps for each', () {
      _Ring circle(int vertices) => [
        for (var i = 0; i <= vertices; i++)
          (
            _lon + math.cos(2 * math.pi * (i % vertices) / vertices),
            _lat + math.sin(2 * math.pi * (i % vertices) / vertices),
          ),
      ];
      final (coordinates, partStarts) = _laid([circle(1000000)]);
      final meter = MapReadMeter();
      expect(ringCrossesItself(coordinates, partStarts, 0, meter), isFalse);
      expect(meter.steps, lessThan(5000000));
    });
  });

  group('the step limit', () {
    // A comb, and a hole that zigzags over its teeth: every edge of the hole
    // passes every edge of the comb.
    List<_Ring> combs(int n) => [
      [for (var i = 0; i <= n; i++) (i / n, i.isEven ? 0.0 : -1.0), (1.0, 0.01), (0.0, 0.01), (0.0, 0.0)],
      [
        for (var i = 1; i < n; i++) (i / n, i.isEven ? 0.002 : 0.003),
        (1 - 1 / n, 0.008),
        (1 / n, 0.008),
        (1 / n, 0.003),
      ],
    ];

    test('stops the work between two rings, however long they are', () {
      final meter = MapReadMeter();
      expect(_sorted(combs(16000), most: 1000000, meter: meter), isNull);
      expect(meter.steps, lessThan(1100000));
    });

    test('of one area leaves the rest of its layer sorted', () {
      final rings = [...combs(16000), _rect(0, 0, 12, 12), _rect(2, 2, 10, 10)];
      final (coordinates, partStarts) = _laid(rings);
      final layer = MapPreparedLayer(
        MapFeatures(
          kinds: Uint8List.fromList([MapFeatureKind.polygon.index, MapFeatureKind.polygon.index]),
          featureParts: Int32List.fromList([0, 2, 4]),
          partStarts: partStarts,
          coordinates: coordinates,
          fields: const [],
          values: _NoValues(),
        ),
      );
      expect(layer.ringGroup, [-1, -1, 2, 2]);
    });

    test('is said in the panel', () {
      final rings = [
        for (var ring = 1; ring <= maxAreaRings; ring++)
          [
            for (var i = 0; i <= 100; i++)
              (
                _lon + ring * 1e-4 * math.cos(2 * math.pi * (i % 100) / 100),
                _lat + ring * 1e-4 * math.sin(2 * math.pi * (i % 100) / 100),
              ),
          ],
      ];
      final words = mapMeasureJob(_area(rings), 0, MapUnits.metric)();
      expect(words.first, 'Its shape is too complex, so the area isn\'t given.');
      expect(words.last, startsWith('Perimeter: '));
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
