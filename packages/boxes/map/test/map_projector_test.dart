// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:proj4dart/proj4dart.dart' as proj4;

import 'map_reference.dart';

void main() {
  final refused = throwsA(isA<MapCoordinateException>());
  MapCrs system(String id) => findMapCrs(id)!.crs;

  group('PROJ\'s reference points', () {
    final systems = referenceSystems('projections.json');

    test('are all there', () => expect(systems, hasLength(246)));

    for (final system in systems) {
      test('${system.id} ${system.name}', () {
        final fromFile = readCrs(system.wkt), listed = findMapCrs(system.id)?.crs;
        for (final [longitude, latitude, x, y] in system.points) {
          for (final crs in [fromFile, ?listed]) {
            final (lon, lat) = convert(crs, x, y);
            // A point past the 180° meridian is the same place, written west.
            final wanted = longitude < -180
                ? longitude + 360
                : longitude > 180
                ? longitude - 360
                : longitude;
            expect(lon, closeTo(wanted, 1e-7), reason: crs.name);
            expect(lat, closeTo(latitude, 1e-7), reason: crs.name);
          }
        }
      });
    }

    test('are in the list, but for the systems only a file can give', () {
      final fileOnly = systems.where((s) => findMapCrs(s.id) == null).map((s) => s.id);
      expect(fileOnly, unorderedEquals(['EPSG:5070', 'EPSG:25832']));
    });
  });

  group('a coordinate outside its system is refused', () {
    for (final id in ['EPSG:2272', 'EPSG:26929', 'EPSG:26931', 'EPSG:32618', 'EPSG:32718', 'EPSG:3857', 'EPSG:5070']) {
      final crs = readCrsOrListed(id);
      for (final wild in [double.nan, double.infinity, double.negativeInfinity, 1e300, -1e18, 1e12, 4e8]) {
        test('$id: $wild', () {
          final p = crs.projection;
          final x = p.falseEasting / crs.unit, y = p.falseNorthing / crs.unit;
          expect(() => convert(crs, wild, y), refused);
          expect(() => convert(crs, x, wild), refused);
          expect(() => convert(crs, wild, wild), refused);
        });
      }

      // Every place this gives is one whose own coordinates are those asked for.
      test('$id: never another place', () {
        final random = math.Random(5);
        final p = crs.projection;
        var given = 0;
        for (var i = 0; i < 20000; i++) {
          final far = math.pow(10, 4 + 5 * random.nextDouble());
          final x = (p.falseEasting + far * (2 * random.nextDouble() - 1)) / crs.unit;
          final y = (p.falseNorthing + far * (2 * random.nextDouble() - 1)) / crs.unit;
          try {
            final (longitude, latitude) = convert(crs, x, y);
            expect(longitude.abs(), lessThanOrEqualTo(180));
            expect(latitude.abs(), lessThanOrEqualTo(90));
            given++;
            if (p.method == MapProjectionMethod.transverseMercator) {
              final from = (longitude - p.longitude + 540) % 360 - 180;
              expect(from.abs(), lessThanOrEqualTo(90 + 1e-9), reason: '$x, $y');
            }
          } on MapCoordinateException {
            // Refused.
          }
        }
        expect(given, inInclusiveRange(1000, 19000));
      });
    }

    test('over a pole', () {
      final utm = system('EPSG:32618');
      expect(convert(utm, 500000, 9990000).$2, closeTo(89.9, 0.1));
      expect(() => convert(utm, 500000, 10050000), refused);
    });

    test('in the gap of a cone', () {
      // Past the end of the cone, west of its meridian by more than 180°.
      final albers = readCrs(wktOf('EPSG:5070'));
      expect(() => convert(albers, 1000000, 9900000), refused);
      // proj4dart gives a place for this one, near the pole.
      final lambert = system('EPSG:32129');
      expect(() => convert(lambert, 601000, 8900000), refused);
    });

    test('one bad coordinate among many', () {
      final utm = system('EPSG:32618');
      for (final at in [0, 1, 999, 1998, 1999]) {
        final xy = Float64List(2000);
        for (var i = 0; i < 1000; i++) {
          xy[2 * i] = 400000.0 + i;
          xy[2 * i + 1] = 4400000.0 + i;
        }
        utm.projector().toWgs84(Float64List.fromList(xy));
        xy[at] = 5e7;
        expect(() => utm.projector().toWgs84(xy), refused, reason: '$at');
      }
    });
  });

  group('longitude and latitude', () {
    final wgs84 = system('EPSG:4326');

    test('stay as they are', () {
      final xy = Float64List.fromList([-77.123456789, 40.987654321, 180, 90, -180, -90, 0, 0]);
      final before = xy.toList();
      wgs84.projector().toWgs84(xy);
      expect(xy, before);
    });

    test('past their limits are refused, but for rounding', () {
      expect(convert(wgs84, 180 + 1e-10, -90 - 1e-10), (180, -90));
      for (final (x, y) in [(180.00001, 0.0), (-180.00001, 0.0), (0.0, 90.00001), (0.0, -90.00001), (277.0, 40.0)]) {
        expect(() => convert(wgs84, x, y), refused, reason: '$x, $y');
      }
      for (final bad in [double.nan, double.infinity, double.negativeInfinity]) {
        expect(() => convert(wgs84, bad, 0), refused);
        expect(() => convert(wgs84, 0, bad), refused);
      }
    });
  });

  test('the edge of Web Mercator may be rounded', () {
    final web = system('EPSG:3857');
    for (final x in [20037508.342789244, 20037508.3428, 20037508.35]) {
      expect(convert(web, x, 0).$1, closeTo(180, 1e-9), reason: '$x');
      expect(convert(web, -x, 0).$1, closeTo(-180, 1e-9), reason: '-$x');
    }
    expect(() => convert(web, 20037509, 0), refused);
  });

  test('a zone at the 180° meridian goes on past it', () {
    expectPlace(convert(system('EPSG:32601'), 250000, 5000000), 179.8, 45.1, within: 0.1);
  });

  test('works in an isolate', () async {
    final crs = system('EPSG:2272');
    final xy = await Isolate.run(() {
      final xy = Float64List.fromList([1968500, 0]);
      crs.projector().toWgs84(xy);
      return xy;
    });
    expectPlace((xy[0], xy[1]), -77.75, 39.3333333);
  });

  // Why proj4dart is used as it is, and what its next version may change.
  group('proj4dart', () {
    test('gives NaN or an infinity for a wild coordinate, and Noted doesn\'t', () {
      final utm = proj4.Projection.parse('+proj=utm +zone=18 +datum=WGS84');
      expect(utm.inverse(proj4.Point(x: 5e7, y: 0)).x.isFinite, isFalse);
      expect(proj4.Projection.GOOGLE.inverse(proj4.Point(x: double.nan, y: 0)).x.isNaN, isTrue);
      expect(() => convert(system('EPSG:32618'), 5e7, 0), refused);
      expect(() => convert(system('EPSG:3857'), double.nan, 0), refused);
    });

    test('can\'t make its exact transverse Mercator but as UTM', () {
      expect(
        () => proj4.Projection.parse('+proj=etmerc +lat_0=30 +lon_0=-85 +k_0=0.9999 +x_0=0 +y_0=0 +datum=WGS84'),
        throwsA(isA<Error>()),
      );
    });

    test('has nothing of Noted\'s in its store', () {
      for (final entry in mapCrsList) {
        entry.crs.projector();
      }
      for (final id in ['EPSG:2272', 'EPSG:32618', 'EPSG:32718', 'EPSG:26918']) {
        expect(proj4.Projection.get(id), isNull);
      }
      expect(proj4.Projection.get('EPSG:4326'), isNotNull);
    });

    test('is imported by the projector only', () {
      final files = Directory('lib').listSync(recursive: true).whereType<File>();
      final importers = files.where(
        (f) => f.path.endsWith('.dart') && f.readAsStringSync().contains('package:proj4dart/'),
      );
      expect(importers.map((f) => f.uri.pathSegments.last), ['map_projector.dart']);
    });
  });
}

MapCrs readCrsOrListed(String id) => findMapCrs(id)?.crs ?? readCrs(wktOf(id));
