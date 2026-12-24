// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'map_reference.dart';

typedef _Place = (double, double);

(Float64List, Int32List) _parts(List<List<_Place>> parts) => (
  Float64List.fromList([
    for (final part in parts)
      for (final (x, y) in part) ...[x, y],
  ]),
  Int32List.fromList([
    0,
    for (var i = 1; i <= parts.length; i++) parts.take(i).fold(0, (sum, part) => sum + part.length),
  ]),
);

({double? area, double? perimeter}) _measure(List<List<_Place>> rings) {
  final (coordinates, starts) = _parts(rings);
  final (:area, :perimeter, gap: _) = measurePolygon(coordinates, starts, 0, rings.length);
  return (area: area, perimeter: perimeter);
}

/// A closed square with its middle at [x], [y].
List<_Place> _square(double x, double y, double half) => [
  (x - half, y - half), (x + half, y - half), (x + half, y + half), (x - half, y + half), (x - half, y - half), //
];

/// The groups of rings of corners, or null when they aren't worked out.
List<int>? groupsOf(List<List<(double, double)>> rings, [MapReadMeter? meter]) {
  final coordinates = Float64List.fromList([
    for (final ring in rings)
      for (final (x, y) in ring) ...[x, y],
  ]);
  final starts = Int32List(rings.length + 1);
  for (var i = 0; i < rings.length; i++) {
    starts[i + 1] = starts[i] + rings[i].length;
  }
  final groups = Int32List(rings.length);
  return ringGroups(coordinates, starts, 0, rings.length, groups, meter ?? MapReadMeter()) == null ? null : groups;
}

List<(double, double)> rectangle(double west, double south, double east, double north) => [
  (west, south),
  (east, south),
  (east, north),
  (west, north),
  (west, south),
];

void main() {
  group('which rings are filled together', () {
    test('200,000 rings apart from each other cost next to nothing', () {
      final meter = MapReadMeter();
      final groups = groupsOf([
        for (var row = 0; row < 400; row++)
          for (var column = 0; column < 500; column++)
            rectangle(column * 0.001, row * 0.001, (column + 1) * 0.001, (row + 1) * 0.001),
      ], meter);
      expect(groups, List.generate(200000, (i) => i));
      // Each looks at itself and its neighbors, and no further.
      expect(meter.steps, lessThan(200000 * 25));
    });

    test('holes on both sides of the 180 degree meridian are their outline\'s', () {
      expect(
        groupsOf([rectangle(170, -10, -170, 10), rectangle(175, -5, 179, 5), rectangle(-179, -5, -175, 5)]),
        [0, 0, 0],
      );
    });

    test('a ring round the earth holds what is past its latitudes', () {
      final round = [(0.0, 80.0), (90.0, 80.0), (180.0, 80.0), (-90.0, 80.0), (0.0, 80.0)];
      expect(groupsOf([round, rectangle(10, 84, 20, 86)]), [0, 0]);
    });

    test('a single ring is in nothing and costs nothing', () {
      expect(groupsOf([rectangle(0, 0, 1, 1)], MapReadMeter()..steps = 1 << 40), [0]);
    });
  });

  final reference = readReference('geodesic.json');

  test('lengths agree with GeographicLib', () {
    var compared = 0;
    final without = <double>[];
    for (final [lon1, lat1, lon2, lat2, meters] in (reference['lengths'] as List<dynamic>).map(doubles)) {
      final length = geodesicDistance(lon1, lat1, lon2, lat2);
      if (length == null) {
        without.add(meters);
      } else {
        expect(length, closeTo(meters, 0.001), reason: '$lon1, $lat1 to $lon2, $lat2');
      }
      compared++;
    }
    expect(compared, 48);
    // 0, 0 to 179.7, 0.5: nearly opposite.
    expect(without, [19944127.420750458]);
  });

  test('areas and perimeters agree with GeographicLib', () {
    final areas = (reference['areas'] as List<dynamic>).cast<Map<String, dynamic>>();
    expect(areas, hasLength(35));
    for (final polygon in areas) {
      final ring = [for (final place in polygon['ring'] as List<dynamic>) (doubles(place)[0], doubles(place)[1])];
      final area = polygon['area'] as double;
      for (final way in [
        ring,
        ring.reversed.toList(),
        [...ring, ring.first],
      ]) {
        final measured = _measure([way]);
        expect(measured.area, closeTo(area, area * 1e-6));
        expect(measured.perimeter, closeTo(polygon['perimeter'] as double, 0.001));
      }
    }
  });

  test('nearly opposite places have no length, and nothing with them has', () {
    expect(geodesicDistance(0, 0, 179.9, 0.1), isNull);
    expect(geodesicDistance(0, 0, 180, 0), isNull);
    expect(geodesicDistance(20, 30, -160, -30), isNull);
    final (coordinates, starts) = _parts([
      [(1, 1), (0, 0), (179.9, 0.1)],
    ]);
    expect(measureLine(coordinates, starts, 0, 1), isNull);
    expect(
      _measure([
        [(0, 0), (179.9, 0.1), (1, 1)],
      ]),
      (area: null, perimeter: null),
    );
    expect(geodesicDistance(double.nan, 0, 1, 1), isNull);
  });

  test('the same place is no distance', () {
    for (final (x, y) in [(0.0, 0.0), (-77.0, 40.0), (180.0, 90.0)]) {
      expect(geodesicDistance(x, y, x, y), 0);
    }
    expect(geodesicDistance(180, 12, -180, 12), 0);
  });

  test('a line in parts is the sum of them, without the gaps', () {
    final (coordinates, starts) = _parts([
      [(9, 9), (8, 8)],
      [(0, 0), (0, 1), (0, 2)],
      [(5, 0), (5, 1)],
      [(7, 7)],
    ]);
    final degree = geodesicDistance(0, 0, 0, 1)!;
    expect(measureLine(coordinates, starts, 1, 4), closeTo(3 * degree, 50));
    expect(measureLine(coordinates, starts, 3, 4), 0);
  });

  group('rings', () {
    final outer = _square(-77, 40, 0.5), hole = _square(-77, 40, 0.2), island = _square(-77, 40, 0.1);
    double area(List<List<_Place>> rings) => _measure(rings).area!;
    final whole = area([outer]), cut = area([hole]), land = area([island]);

    test('count by nesting, whichever way they run and in any order', () {
      for (final a in [outer, outer.reversed.toList()]) {
        for (final b in [hole, hole.reversed.toList()]) {
          expect(area([a, b]), closeTo(whole - cut, 1));
          expect(area([b, a]), closeTo(whole - cut, 1));
          expect(area([b, island, a]), closeTo(whole - cut + land, 1));
        }
      }
    });

    test('beside each other add up, also with an edge in common', () {
      expect(area([outer, _square(-70, 40, 0.5)]), closeTo(2 * whole, 1));
      expect(area([outer, _square(-76, 40, 0.5)]), closeTo(2 * whole, 1));
    });

    test('a hole that touches the outline is a hole', () {
      final touching = <_Place>[(-77.5, 39.5), (-77.2, 39.7), (-77.3, 39.8), (-77.5, 39.5)];
      expect(area([outer, touching]), closeTo(whole - area([touching]), 1));
    });

    test('drawn twice overlap, and have no area', () {
      final measured = _measure([outer, outer]);
      expect((measured.area, measured.perimeter! > 0), (null, true));
    });

    test('of no area count for nothing', () {
      expect(
        area([
          outer,
          [(-77, 40), (-76.9, 40), (-77, 40)],
          [(-77, 40)],
          [],
        ]),
        closeTo(whole, 1),
      );
      expect(area([]), 0);
    });

    test('the perimeter has the holes in it', () {
      expect(
        _measure([outer, hole]).perimeter,
        closeTo(_measure([outer]).perimeter! + _measure([hole]).perimeter!, 1e-6),
      );
    });

    test('over 2,000 have no area but a perimeter', () {
      List<List<_Place>> many(int count) => [for (var i = 0; i < count; i++) _square(i / 100, i / 100, 0.001)];
      expect(_measure(many(maxAreaRings)).area, isNotNull);
      final over = _measure(many(maxAreaRings + 1));
      expect(over.area, isNull);
      expect(over.perimeter, isNotNull);
    });

    test('many holes in a long outline are quick', () {
      const corners = 200000;
      final circle = [
        for (var i = 0; i <= corners; i++)
          (10 * math.cos(2 * math.pi * i / corners), 10 * math.sin(2 * math.pi * i / corners)),
      ];
      final holes = [for (var i = 0; i < 1999; i++) _square(i % 50 / 10 - 2.5, i ~/ 50 / 10 - 2, 0.01)];
      final watch = Stopwatch()..start();
      expect(area([circle, ...holes]), lessThan(area([circle])));
      expect(watch.elapsed, lessThan(const Duration(seconds: 20)));
    });

    test('made to take for ever have no area', () {
      // Every edge passes every ring's middle.
      List<_Place> comb(int i) => [for (var k = 0; k < 400; k++) (k.isEven ? -1 - i * 1e-6 : 1 + i * 1e-6, k * 1e-5)];
      expect(_measure([for (var i = 0; i < 1000; i++) comb(i)]).area, isNull);
    });
  });

  // The areas of the single rings are GeographicLib 2.1's.
  group('rings across the 180° meridian', () {
    /// A closed box from [west] to [east], which may be on the other side.
    List<_Place> box(double west, double south, double east, double north) => [
      (west, south), (east, south), (east, north), (west, north), (west, south), //
    ];

    /// The ring from each of its vertices, both ways.
    Iterable<List<_Place>> ways(List<_Place> ring) sync* {
      final open = ring.sublist(1);
      for (var i = 0; i < open.length; i++) {
        final turned = [...open.skip(i), ...open.take(i)];
        yield [...turned, turned.first];
        yield [turned.first, ...turned.reversed];
      }
    }

    void expectArea(List<_Place> outer, List<_Place> other, double area) {
      for (final a in ways(outer)) {
        for (final b in ways(other)) {
          expect(_measure([a, b]).area, closeTo(area, area * 1e-9), reason: '$a $b');
          expect(_measure([b, a]).area, closeTo(area, area * 1e-9), reason: '$b $a');
        }
      }
    }

    test('an island beside is not a hole', () {
      expectArea(box(179, -1, -179, 1), box(170, -0.5, 171, 0.5), 49238887518.55441 + 12309234582.502958);
    });

    test('a hole on either side of it is one', () {
      final outer = box(178, -2, -178, 2);
      expectArea(outer, box(178.5, -1, 179.5, 1), 196986686059.25967 - 24617556722.938904);
      expectArea(outer, box(-179.5, -1, -178.5, 1), 196986686059.25967 - 24617556722.938904);
      expectArea(outer, box(179, -1, -179, 1), 196986686059.25967 - 49238887518.55441);
    });

    test('longitudes of 180 and -180 are the same there', () {
      final east = box(-180, -2, -178, 2), small = box(-180, -1, -179, 1);
      final whole = _measure([east]).area!, part = _measure([small]).area!;
      expectArea(east, small, whole - part);
      expectArea(box(180, -2, -178, 2), small, whole - part);
      expectArea(box(178, -2, 180, 2), small, whole + part);
    });
  });

  group('an edge from -180 to 180', () {
    test('in a ring has no area and no length', () {
      final world = <_Place>[(-180, -60), (180, -60), (180, 60), (-180, 60), (-180, -60)];
      for (final ring in [world, world.reversed.toList(), world.sublist(1)]) {
        expect(_measure([ring]), (area: null, perimeter: null));
        expect(_measure([_square(0, 0, 1), ring]), (area: null, perimeter: null));
      }
    });

    test('in a line has no length', () {
      for (final line in <List<_Place>>[
        [(-180, 0), (180, 0)],
        [(180, 0), (-180, 0)],
        [(170, 5), (180, 5), (-180 + 1e-10, 5)],
      ]) {
        final (coordinates, starts) = _parts([line]);
        expect(measureLine(coordinates, starts, 0, 1), isNull);
      }
    });

    test('at a pole is none, and the outline keeps its area', () {
      for (final pole in [-90.0, 90.0]) {
        final outline = <_Place>[
          for (var x = -180.0; x <= 180; x += 10) (x, pole * 7 / 9),
          (180, pole),
          (-180, pole),
          (-180, pole * 7 / 9),
        ];
        // From GeographicLib 2.1.
        expect(_measure([outline]).area, closeTo(15434664387546.562, 15434));
        expect(_measure([outline]).perimeter, isNotNull);
      }
    });
  });

  group('a ring round a pole', () {
    const cap = 15434664387546.562, lake = 159551410744.9746;
    final coast = <_Place>[for (var x = -180.0; x < 180; x += 10) (x, -70)];
    final outlines = {
      'closed at its first vertex': [...coast, coast.first],
      'along 180° and the pole': <_Place>[...coast, (180, -70), (180, -90), (-180, -90), coast.first],
      'along the pole in steps': <_Place>[
        ...coast,
        (180, -70),
        for (var x = 180.0; x >= -180; x -= 45) (x, -90),
        coast.first,
      ],
      'reversed': [...coast.reversed, coast.last],
    };
    List<_Place> water(double west, double east) => [(west, -85), (east, -85), (east, -80), (west, -80), (west, -85)];
    List<_Place> mirrored(List<_Place> ring) => [for (final (x, y) in ring) (x, -y)];

    for (final MapEntry(key: how, value: outline) in outlines.entries) {
      test('$how has its holes taken out, and islands added', () {
        for (final turn in [(List<_Place> ring) => ring, mirrored]) {
          final land = turn(outline);
          expect(_measure([land]).area, closeTo(cap, cap * 1e-9));
          for (final hole in [water(20, 40), water(170, -170), water(-10, 10)]) {
            expect(_measure([land, turn(hole)]).area, closeTo(cap - lake, cap * 1e-9));
            expect(_measure([turn(hole), land]).area, closeTo(cap - lake, cap * 1e-9));
          }
          final island = [for (final (x, y) in water(20, 40)) (x, y + 30)];
          expect(_measure([land, turn(island)]).area, closeTo(cap + _measure([island]).area!, cap * 1e-9));
        }
      });
    }

    test('has a hole round the pole too', () {
      final inner = <_Place>[for (var x = -180.0; x < 180; x += 10) (x, -80)];
      final outer = _measure([coast]).area!, cut = _measure([inner]).area!;
      expect(_measure([coast, inner]).area, closeTo(outer - cut, 1000));
      expect(_measure([coast, mirrored(inner)]).area, closeTo(outer + cut, 1000));
    });

    test('is the one it has a vertex at, however large', () {
      final large = <_Place>[
        for (var x = -180.0; x <= 180; x += 10) (x, 30),
        (180, -90),
        (-180, -90),
      ];
      final rest = _measure([
        [for (var x = -180.0; x < 180; x += 10) (x, 30)],
      ]).area!;
      const earth = 510065621724088.44;
      expect(_measure([large]).area, closeTo(earth - rest, 1e6));
      expect(_measure([large, _square(0, 0, 5)]).area, closeTo(earth - rest - _measure([_square(0, 0, 5)]).area!, 1e6));
    });

    test('that is the equator, or has both, has no area', () {
      final equator = <_Place>[for (var x = -180.0; x < 180; x += 10) (x, 0)];
      expect(_measure([equator]).area, isNull);
      expect(_measure([equator]).perimeter, closeTo(2 * math.pi * 6378137, 1));
      expect(_measure([equator, _square(0, 40, 1)]).area, isNull);
      expect(
        _measure([
          [(0, -90), (120, 0), (-120, 90)],
        ]).area,
        isNull,
      );
    });

    test('has a hole that touches the pole, written at any longitude', () {
      List<_Place> slice(double pole, List<_Place> coast) => [(pole, 90), ...coast, (pole, 90)];
      const land = <_Place>[(0, 70), (45, 70), (90, 70)], water = <_Place>[(20, 80), (40, 80), (60, 80)];
      final cut = _measure([slice(0, land)]).area! - _measure([slice(30, water)]).area!;
      expect(cut, closeTo(3.09e12, 0.01e12));
      // The hole again from another vertex, with the pole in the middle.
      List<_Place> turned(double pole) => [(40, 80), (60, 80), (pole, 90), (20, 80), (40, 80)];
      for (final pole in [30.0, 180.0, -180.0, -100.0, 0.0]) {
        for (final hole in [slice(pole, water), turned(pole), slice(pole, water).reversed.toList()]) {
          expect(_measure([slice(0, land), hole]).area, closeTo(cut, 1000), reason: '$hole');
          expect(_measure([slice(pole, land), hole]).area, closeTo(cut, 1000), reason: '$hole');
          final south = [
            for (final ring in [slice(pole, land), hole]) [for (final (x, y) in ring) (x, -y)],
          ];
          expect(_measure(south).area, closeTo(cut, 1000), reason: '$hole');
        }
      }
    });

    test('is not one that only touches it', () {
      // A slice 60° wide, with the pole written at any longitude.
      final slice = <double, double>{
        for (final x in [0.0, 150.0, 180.0, -150.0])
          x: _measure([
            [(x, -90), (150, -70), (180, -70), (-150, -70), (x, -90)],
            _square(170, -80, 1),
          ]).area!,
      };
      final whole = _measure([
        [(180, -90), (150, -70), (180, -70), (-150, -70)],
      ]).area!;
      for (final area in slice.values) {
        expect(area, closeTo(whole - _measure([_square(170, -80, 1)]).area!, 1000));
      }
      expect(whole, closeTo(cap / 6, cap / 100));
    });
  });

  test('a ring round a pole has the area on the pole\'s side', () {
    final north = _measure([
      [(-90, 80), (0, 80), (90, 80), (180, 80)],
    ]).area!;
    // From GeographicLib 2.1.
    expect(north, closeTo(2507270031169.875, 1000));
    final south = _measure([
      [(-90, -80), (180, -80), (90, -80), (0, -80)],
    ]).area!;
    expect(south, closeTo(north, 1));
  });

  test('a ring across the 180° meridian is the small one', () {
    final across = <_Place>[(179.5, 10), (-179.5, 10), (-179.5, 11), (179.5, 11)];
    final same = <_Place>[(9.5, 10), (10.5, 10), (10.5, 11), (9.5, 11)];
    expect(_measure([across]).area, closeTo(_measure([same]).area!, 100));
  });
}
