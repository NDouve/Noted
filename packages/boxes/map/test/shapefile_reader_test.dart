// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'reader_support.dart';

MapFeatures read(ShapefileParts parts, {MapProjector? projector, MapLimits limits = MapLimits.desktop}) {
  final features = readShapefile(parts, limits, projector: projector);
  expectWhole(features);
  return features;
}

int noteOf(MapFeatures features, MapNote note) =>
    features.notes.where((given) => given.note == note).firstOrNull?.count ?? 0;

void main() {
  group('kinds', () {
    test('a set of points is one point feature with a part for each', () {
      final features = read(
        partsOf(
          buildShp(8, [
            pointsShape([1, 2, 3, 4]),
            nullShape,
            pointsShape([]),
          ]),
        ),
      );
      expect(features.kinds, [MapFeatureKind.point.index, 0, 0]);
      expect(features.featureParts, [0, 2, 2, 2]);
      expect(features.coordinates, [1, 2, 3, 4]);
    });

    test('a line and a polygon without parts are empty features', () {
      for (final type in [3, 5]) {
        expect(read(partsOf(buildShp(type, [partsShape(type, [])]))).kindOf(0), MapFeatureKind.empty);
      }
    });

    test('a ring that is left open is closed', () {
      final open = square(0, 0).sublist(0, 8);
      final features = read(
        partsOf(
          buildShp(5, [
            partsShape(5, [open, square(5, 5)]),
          ]),
        ),
      );
      expect(features.partStarts, [0, 5, 10]);
      expect(features.coordinates.sublist(0, 10), square(0, 0));
    });

    test('Z and M are dropped and counted, in each kind and with M left out', () {
      const m = [0.0, 9.0, 7.0, 8.0], none = [-2e38, -2e38, -2e38, -2e38];
      final line = [0.0, 0.0, 1.0, 1.0];
      final cases = <(int, Uint8List, int, int)>[
        (11, pointShape(1, 1, type: 11, extra: [5]), 1, 0),
        (11, pointShape(1, 1, type: 11, extra: [5, 6]), 1, 1),
        (11, pointShape(1, 1, type: 11, extra: [5, -2e38]), 1, 0),
        (21, pointShape(1, 1, type: 21, extra: [6]), 0, 1),
        (13, partsShape(13, [line], extra: m), 1, 0),
        (13, partsShape(13, [line], extra: [...m, ...m]), 1, 1),
        (15, partsShape(15, [square(0, 0)], extra: List.filled(14, 1)), 1, 1),
        (23, partsShape(23, [line], extra: m), 0, 1),
        (23, partsShape(23, [line], extra: none), 0, 0),
        (23, partsShape(23, [line]), 0, 0),
        (25, partsShape(25, [square(0, 0)], extra: List.filled(7, 1)), 0, 1),
        (18, pointsShape(line, type: 18, extra: [...m, ...none]), 1, 0),
        (28, pointsShape(line, type: 28, extra: m), 0, 1),
      ];
      for (final (type, shape, z, measures) in cases) {
        final features = read(partsOf(buildShp(type, [shape])));
        expect((noteOf(features, MapNote.zValues), noteOf(features, MapNote.mValues)), (z, measures), reason: '$type');
        expect(features.coordinates.take(2), type == 11 || type == 21 ? [1, 1] : [0, 0]);
      }
    });

    test('3D surfaces are refused by their name', () {
      expect(() => read(partsOf(buildShp(31, []))), refuses(MapFileProblem.unsupported, 'MultiPatch'));
    });
  });

  test('without an index or a table the shapes are read and that is noted', () {
    final features = read(partsOf(buildShp(1, [pointShape(1, 2)])));
    expect([for (final note in features.notes) note.note], [MapNote.noIndex, MapNote.noFields]);
    expect(features.fields, isEmpty);
  });

  test('a deleted row keeps its place and takes its shape and values with it', () {
    final shapes = [pointShape(1, 1), pointShape(2, 2), pointShape(3, 3)];
    final table = buildDbf(
      [(name: 'A', type: 'C', length: 3)],
      [
        ['one'],
        [null, 'two'],
        ['six'],
      ],
    );
    final features = read(partsOf(buildShp(1, shapes), shx: buildShx(1, shapes), dbf: table));
    expect(features.kinds, [MapFeatureKind.point.index, 0, MapFeatureKind.point.index]);
    expect(features.coordinates, [1, 1, 3, 3]);
    expect([for (var f = 0; f < 3; f++) features.values.valueOf(f, 0)], ['one', '', 'six']);
    expect(noteOf(features, MapNote.deletedRows), 1);
  });

  group('coordinates', () {
    final shp = buildShp(1, [pointShape(2000000, 300000)]);

    test('go through the projector', () {
      final projector = FakeProjector();
      expect(read(partsOf(shp), projector: projector).coordinates, [20, 3]);
      expect(projector.raw, [2000000, 300000]);
    });

    test('are checked without a projector', () {
      expect(() => read(partsOf(shp)), refuses(MapFileProblem.damaged, 'isn’t a longitude and latitude'));
      read(partsOf(buildShp(1, [pointShape(-180, 90)])));
      expect(
        () => read(partsOf(buildShp(1, [pointShape(180.001, 0)]))),
        refuses(MapFileProblem.damaged, 'Parcels.shp'),
      );
      expect(
        () => read(partsOf(buildShp(1, [pointShape(0, -90.001)]))),
        refuses(MapFileProblem.damaged, 'Parcels.shp'),
      );
    });

    test('are checked after a projector', () {
      expect(
        () => read(partsOf(shp), projector: FakeProjector(1000)),
        refuses(MapFileProblem.damaged, 'isn’t on the earth'),
      );
      // 0 / 0: a projection that gives NaN.
      final origin = partsOf(buildShp(1, [pointShape(0, 0)]));
      expect(() => read(origin, projector: FakeProjector(0)), refuses(MapFileProblem.damaged, 'isn’t on the earth'));
      expect(() => read(origin, projector: const RefusingProjector()), refuses(MapFileProblem.damaged, 'can’t have'));
    });
  });

  group('caps', () {
    final shapes = [for (var i = 0; i < 5; i++) pointShape(0, 0)];

    test('an index gives the number of features, before it is read', () {
      expect(
        () => checkShapefileLengths('Parcels', (shp: 1 << 40, shx: 100 + 8 * 412000, dbf: null), MapLimits.desktop),
        refuses(MapFileProblem.tooLarge, 'Parcels.shp has 412,000 features. A layer holds 200,000.'),
      );
    });

    test('the headers alone answer, with a table and without', () {
      // Only the beginnings are there: a reader that touched more would fail.
      final whole = partsOf(buildShp(1, shapes), shx: buildShx(1, shapes), dbf: textTable(['a', 'b', 'c', 'd', 'e']));
      final heads = partsOf(
        Uint8List.sublistView(whole.shp, 0, 100),
        shx: Uint8List.sublistView(whole.shx!, 0, 100),
        dbf: Uint8List.sublistView(whole.dbf!, 0, 65),
      );
      final ShapefileLengths lengths = (shp: whole.shp.length, shx: whole.shx!.length, dbf: whole.dbf!.length);
      final head = readShapefileHead(heads, MapLimits.desktop, lengths: lengths);
      expect((head.kind, head.features), (MapFeatureKind.point, 5));
      expect(head.fields, [(name: 'LABEL', type: MapFieldType.text)]);

      for (final shx in [heads.shx, null]) {
        expect(
          () => readShapefileHead(
            partsOf(heads.shp, shx: shx, dbf: heads.dbf),
            smallLimits(features: 4),
            lengths: (shp: lengths.shp, shx: shx == null ? null : lengths.shx, dbf: lengths.dbf),
          ),
          refuses(MapFileProblem.tooLarge, 'has 5 features. A layer holds 4.'),
        );
      }
    });

    test('without a count, reading stops at the cap', () {
      expect(read(partsOf(buildShp(1, shapes)), limits: smallLimits(features: 5)), hasLength5);
      expect(
        () => read(partsOf(buildShp(1, shapes)), limits: smallLimits(features: 4)),
        refuses(MapFileProblem.tooLarge, 'has more than 4 features'),
      );
    });

    test('vertices, those that close a ring included', () {
      final shp = partsOf(
        buildShp(5, [
          partsShape(5, [square(0, 0).sublist(0, 8)]),
        ]),
      );
      expect(read(shp, limits: smallLimits(vertices: 5)).vertexCount, 5);
      expect(() => read(shp, limits: smallLimits(vertices: 4)), refuses(MapFileProblem.tooLarge, 'more than 4 points'));
    });

    test('each part has its own length', () {
      const limits = MapLimits.phone;
      for (final (part, lengths) in <(String, ShapefileLengths)>[
        ('Parcels.shp', (shp: limits.shpBytes + 1, shx: null, dbf: null)),
        ('Parcels.dbf', (shp: 100, shx: null, dbf: limits.dbfBytes + 1)),
      ]) {
        expect(() => checkShapefileLengths('Parcels', lengths, limits), refuses(MapFileProblem.tooLarge, part));
        checkShapefileLengths('Parcels', lengths, MapLimits.desktop);
      }
    });

    test('a layer of 200,000 features is read, and one more is refused', () {
      final many = List.filled(MapLimits.desktop.features, pointShape(1, 2));
      expect(read(partsOf(buildShp(1, many), shx: buildShx(1, many))).length, many.length);
      final more = [...many, many.first];
      expect(
        () => read(partsOf(buildShp(1, more), shx: buildShx(1, more))),
        refuses(MapFileProblem.tooLarge, 'has 200,001 features'),
      );
    });
  });

  test('the work grows with the file, not faster', () {
    int steps(int count) {
      final meter = MapReadMeter();
      final rings = [for (var i = 0; i < count; i++) square(0, 0)];
      final shapes = [
        partsShape(5, rings),
        for (final ring in rings) partsShape(5, [ring]),
      ];
      readShapefile(partsOf(buildShp(5, shapes)), MapLimits.desktop, projector: null, meter: meter);
      return meter.steps;
    }

    expect(steps(2000), lessThan(2.1 * steps(1000)));
  });

  test('the result crosses from an isolate', () async {
    final parts = fixtureParts('points-wgs84');
    final here = readShapefile(parts, MapLimits.desktop, projector: null);
    final there = await Isolate.run(() => readShapefile(parts, MapLimits.desktop, projector: null));
    expect(describe(there), describe(here));
  });
}

final Matcher hasLength5 = isA<MapFeatures>().having((features) => features.length, 'length', 5);
