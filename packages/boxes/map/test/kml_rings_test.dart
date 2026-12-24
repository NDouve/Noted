// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Which rings the KML writer makes holes of: the file fills all the drawing
// does, whatever way rings cross. The places are invented, in open sea.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/src/model/kml_rings.dart';
import 'package:noted_core/foreign_files.dart';

typedef _Ring = List<(double, double)>;

const double _lon = -40, _lat = 40;

/// A rectangle, in hundredths of a degree from the corner of the chart.
_Ring _rect(num west, num south, num east, num north) {
  double x(num v) => _lon + v / 100;
  double y(num v) => _lat + v / 100;
  return [(x(west), y(south)), (x(east), y(south)), (x(east), y(north)), (x(west), y(north)), (x(west), y(south))];
}

final class _NoValues implements MapFieldValues {
  @override
  String valueOf(int feature, int field) => '';

  @override
  int get heldBytes => 0;
}

/// One area of [rings].
MapFeatures _area(List<_Ring> rings) {
  final partStarts = [0], coordinates = <double>[];
  for (final ring in rings) {
    for (final (x, y) in ring) {
      coordinates
        ..add(x)
        ..add(y);
    }
    partStarts.add(coordinates.length ~/ 2);
  }
  return MapFeatures(
    kinds: Uint8List.fromList([MapFeatureKind.polygon.index]),
    featureParts: Int32List.fromList([0, rings.length]),
    partStarts: Int32List.fromList(partStarts),
    coordinates: Float64List.fromList(coordinates),
    fields: const [],
    values: _NoValues(),
  );
}

KmlDone _write(MapFeatures features, {int ringSteps = kmlRingSteps}) =>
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

/// The places where the map takes a click to be inside the area: what it draws.
bool Function(double, double) _drawn(MapFeatures features) {
  final layer = MapSceneLayer('l', MapPreparedLayer(features));
  final camera = MapCamera(longitude: _lon, latitude: _lat, zoom: 12, width: 800, height: 800);
  return (x, y) {
    final at = camera.screenOfWorld(mercatorX(x), mercatorY(y));
    return hitTestMap([layer], camera, at.x, at.y, radius: 0).isNotEmpty;
  };
}

/// Even and odd, for a ring that is a rectangle or any other.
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

/// Holds the file of [rings] against the drawing of them; with [isExact] the
/// two fill the same.
void _agrees(List<_Ring> rings, {bool isExact = false, String? reason}) {
  final features = _area(rings), bytes = _write(features).bytes;
  final polygons = _polygonsOf(bytes), drawn = _drawn(features);
  final back = _drawn(readKml('back.kml', bytes, MapLimits.desktop));
  expect(
    polygons.fold(0, (sum, polygon) => sum + polygon.$1.length + polygon.$2.length),
    rings.length,
    reason: 'every ring once: $reason',
  );
  for (final (x, y) in _places) {
    final isDrawn = drawn(x, y);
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
    if (isDrawn) expect(isInFile, isTrue, reason: 'drawn and not in the file at $x $y: $reason');
    if (isExact) expect(isInFile, isDrawn, reason: 'at $x $y: $reason');
    // Noted draws what it reads back as it drew the source.
    expect(back(x, y), isDrawn, reason: 'read back at $x $y: $reason');
  }
}

Map<int, List<int>>? _sorted(List<_Ring> rings, {int most = kmlRingSteps, MapReadMeter? meter}) {
  final features = _area(rings);
  return kmlPolygons(
    features.coordinates,
    features.partStarts,
    [for (var p = 0; p < rings.length; p++) p],
    meter ?? MapReadMeter(),
    most: most,
  );
}

void main() {
  test('a ring over an outline\'s edge is no hole of it, and what it holds is that ring\'s', () {
    final rings = [_rect(0, 0, 10, 10), _rect(5, 2, 13, 8), _rect(11, 4, 12, 5)];
    expect(_sorted(rings), {0: <int>[], 1: [2]});
    _agrees(rings);
  });

  test('a ring within an outline\'s bounds and partly out of the outline is no hole of it', () {
    final bend = [
      for (final (x, y) in [(0, 0), (12, 0), (12, 4), (4, 4), (4, 12), (0, 12), (0, 0)])
        (_lon + x / 100, _lat + y / 100),
    ];
    final rings = [bend, _rect(2, 2, 10, 10)];
    expect(_sorted(rings), {0: <int>[], 1: <int>[]});
    _agrees(rings);
  });

  test('two polygons that overlap are two outlines', () {
    final rings = [_rect(0, 0, 8, 8), _rect(4, 4, 12, 12)];
    expect(_sorted(rings), {0: <int>[], 1: <int>[]});
    _agrees(rings);
    // Also where no corner of one is in the other, and where edges run along.
    for (final crossed in [
      [_rect(0, 4, 12, 6), _rect(5, 0, 7, 12)],
      [_rect(0, 0, 8, 4), _rect(4, 0, 12, 4)],
    ]) {
      expect(_sorted(crossed), {0: <int>[], 1: <int>[]});
      _agrees(crossed);
    }
  });

  test('a polygon in the hole of another is an outline', () {
    final rings = [_rect(0, 0, 12, 12), _rect(2, 2, 10, 10), _rect(4, 4, 8, 8)];
    expect(_sorted(rings), {0: [1], 2: <int>[]});
    _agrees(rings, isExact: true);
  });

  test('identical polygons are both outlines, so that neither takes the other away', () {
    final rings = [_rect(0, 0, 8, 8), _rect(0, 0, 8, 8)];
    expect(_sorted(rings), {0: <int>[], 1: <int>[]});
    _agrees(rings);
    expect(_polygonsOf(_write(_area(rings)).bytes), hasLength(2));
  });

  test('of two holes that overlap, one is written as an outline', () {
    final rings = [_rect(0, 0, 12, 12), _rect(1, 1, 7, 7), _rect(4, 4, 10, 10)];
    expect(_sorted(rings), {0: [1], 2: <int>[]});
    _agrees(rings);
  });

  test('holes that touch their outline or each other stay holes', () {
    final rings = [_rect(0, 0, 12, 12), _rect(0, 0, 4, 4), _rect(4, 0, 8, 4), _rect(8, 4, 12, 8)];
    expect(_sorted(rings), {0: [1, 2, 3]});
    _agrees(rings, isExact: true);
  });

  test('many overlapping rectangles: the file fills all the drawing does', () {
    for (var seed = 0; seed < 150; seed++) {
      final random = math.Random(seed);
      final rings = [
        for (var i = 2 + random.nextInt(6); i > 0; i--)
          () {
            final west = random.nextInt(10), south = random.nextInt(10);
            return _rect(west, south, west + 1 + random.nextInt(8), south + 1 + random.nextInt(8));
          }(),
      ];
      _agrees(rings, reason: 'seed $seed');
    }
  });

  test('rectangles apart or one in another: the file fills just what the drawing does', () {
    var holes = 0;
    for (var seed = 0; seed < 150; seed++) {
      final random = math.Random(seed);
      final chosen = <(int, int, int, int)>[];
      for (var i = 0; i < 60; i++) {
        final west = random.nextInt(11), south = random.nextInt(11);
        final a = (west, south, west + 1 + random.nextInt(12 - west), south + 1 + random.nextInt(12 - south));
        bool isIn((int, int, int, int) r, (int, int, int, int) s) =>
            r.$1 > s.$1 && r.$2 > s.$2 && r.$3 < s.$3 && r.$4 < s.$4;
        if (chosen.every((b) => a.$3 < b.$1 || b.$3 < a.$1 || a.$4 < b.$2 || b.$4 < a.$2 || isIn(a, b) || isIn(b, a))) {
          chosen.add(a);
        }
      }
      final rings = [for (final (w, s, e, n) in chosen) _rect(w, s, e, n)];
      holes += _sorted(rings)!.values.fold(0, (sum, inner) => sum + inner.length);
      _agrees(rings, isExact: true, reason: 'seed $seed');
    }
    expect(holes, greaterThan(50));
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
    expect(_sorted([circle(20000, 0.1), circle(5000, 0.05)], meter: meter), {0: [1]});
    expect(meter.steps, lessThan(5000 * 20000 ~/ 10));
  });

  test('holes of an area across the date line are in it, on both sides', () {
    _Ring across(double west, double east, double south, double north) => [
      (west, south),
      (east, south),
      (east, north),
      (west, north),
      (west, south),
    ];
    final rings = [across(170, -170, -10, 10), across(175, 179, -5, 5), across(-179, -175, -5, 5)];
    expect(_sorted(rings), {0: [1, 2]});
  });

  test('rings that take too long are each an outline, and the file counts the areas', () {
    final rings = [_rect(0, 0, 12, 12), _rect(2, 2, 10, 10)];
    expect(_sorted(rings, most: 0), isNull);
    final done = _write(_area(rings), ringSteps: 0);
    expect(done.areasWithoutHoles, 1);
    expect(_polygonsOf(done.bytes).map((polygon) => polygon.$2.length), [0, 0]);
  });
}
