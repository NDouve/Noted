// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:proj4dart/proj4dart.dart' as proj4;

import 'map_reference.dart';

const _wgs84 =
    'GEOGCS["WGS 84",DATUM["WGS_1984",SPHEROID["WGS 84",6378137,298.257223563]],'
    'PRIMEM["Greenwich",0],UNIT["degree",0.0174532925199433]]';

/// A projected system on WGS84, in OGC's form.
String _projected(String projection, Map<String, num> parameters, {String base = _wgs84, String rest = ''}) =>
    'PROJCS["Test",$base,PROJECTION["$projection"],'
    '${[for (final e in parameters.entries) 'PARAMETER["${e.key}",${e.value}],'].join()}UNIT["metre",1]$rest]';

const _transverse = {
  'latitude_of_origin': 0,
  'central_meridian': 9,
  'scale_factor': 0.9996,
  'false_easting': 500000,
  'false_northing': 0, //
};
const _lambert = {
  'latitude_of_origin': 40, 'central_meridian': 9, 'false_easting': 0, 'false_northing': 0, //
};

void main() {
  final other = {for (final system in referenceSystems('other_systems.json')) system.id: system.wkt};
  final pennsylvania = wktOf('EPSG:2272');

  group('a text of PROJ', () {
    for (final (id, reason) in [
      ('EPSG:4267', 'uses the datum NAD27, which needs a conversion grid Noted doesn\'t have'),
      ('EPSG:26729', 'uses the datum NAD27, which needs a conversion grid Noted doesn\'t have'),
      ('EPSG:27700', 'uses the datum OSGB 1936, which Noted can\'t convert to WGS84'),
      ('EPSG:31467', 'uses the datum Deutsches Hauptdreiecksnetz, which Noted can\'t convert to WGS84'),
      ('EPSG:2154', 'uses the datum RGF 1993, which Noted can\'t convert to WGS84'),
      ('EPSG:28992', 'uses the datum Amersfoort, which Noted can\'t convert to WGS84'),
      ('EPSG:2193', 'uses the datum NZGD 2000, which Noted can\'t convert to WGS84'),
      ('EPSG:3035', 'uses the projection Lambert Azimuthal Equal Area, which Noted doesn\'t support'),
      ('EPSG:3031', 'uses the projection Stereographic South Pole, which Noted doesn\'t support'),
    ]) {
      test('$id is refused by name', () => expect(refusal(other[id]!), reason));
    }

    test('the others are read', () {
      expect(other, hasLength(12));
      final wgs84 = readCrs(other['EPSG:4326']!), nad83 = readCrs(other['EPSG:4269']!);
      expect((wgs84.name, wgs84.isGeographic, wgs84.treatedAsWgs84, wgs84.unit), ('GCS WGS 1984', true, false, 1));
      expect((nad83.datum, nad83.isGeographic, nad83.treatedAsWgs84), (MapDatum.nad83, true, true));
      final adjusted = readCrs(other['EPSG:6565']!);
      expect(adjusted.name, 'NAD 1983 2011 StatePlane Pennsylvania South FIPS 3702 Ft US');
      expect((adjusted.datum, adjusted.isGeographic, adjusted.treatedAsWgs84), (MapDatum.nad83, false, true));
      expect(adjusted.unit, closeTo(1200 / 3937, 1e-15));
    });

    test('proj4dart alone takes NAD27 for WGS84 and says nothing', () {
      final nad27 = proj4.Projection.parse(other['EPSG:4267']!);
      final moved = nad27.transform(proj4.Projection.WGS84, proj4.Point(x: -86, y: 32));
      // Only the ellipsoid is changed, about the earth's center: 200 m south.
      expect(moved.x, closeTo(-86, 1e-9));
      expect(moved.y, closeTo(31.99807, 1e-5));
      final alabama = proj4.Projection.parse(other['EPSG:26729']!);
      expect(alabama.transform(proj4.Projection.WGS84, proj4.Point(x: 500000, y: 0)).x, closeTo(-85.8333333, 1e-6));
    });
  });

  group('the fixtures\' files', () {
    final bounds =
        (jsonDecode(File('test/fixtures/expected-bounds.json').readAsStringSync()) as Map<String, dynamic>)['fixtures']
            as Map<String, dynamic>;

    MapCrs crsOf(String name) => readCrs(File('test/fixtures/$name.prj').readAsStringSync());

    /// The bounds in a `.shp` file's header, converted by its `.prj`.
    void check(String name) {
      final header = File('test/fixtures/$name.shp').readAsBytesSync().buffer.asByteData();
      double at(int offset) => header.getFloat64(offset, Endian.little);
      final expected = doubles((bounds[name] as Map<String, dynamic>)['boundsWGS84']);
      final (west, south) = convert(crsOf(name), at(36), at(44));
      final (east, north) = convert(crsOf(name), at(52), at(60));
      // The header's corners aren't vertices, so in a projection they are near
      // the expected bounds, not on them.
      final near = crsOf(name).isGeographic ? 1e-7 : 2e-3;
      for (final (value, wanted) in [
        (west, expected[0]),
        (south, expected[1]),
        (east, expected[2]),
        (north, expected[3]),
      ]) {
        expect(value, closeTo(wanted, near));
      }
    }

    test('points-wgs84', () {
      expect(crsOf('points-wgs84').isGeographic, isTrue);
      check('points-wgs84');
    });

    test('lines-utm', () {
      expect(crsOf('lines-utm').name, 'WGS 1984 UTM Zone 31N');
      check('lines-utm');
    });

    test('polygons-state-plane', () {
      expect(crsOf('polygons-state-plane').name, 'NAD 1983 StatePlane Pennsylvania South FIPS 3702 Feet');
      expect(crsOf('polygons-state-plane').treatedAsWgs84, isTrue);
      check('polygons-state-plane');
    });
  });

  group('a datum', () {
    String on(String datum, {String ellipsoid = '6378137,298.257222101', String more = ''}) =>
        'GEOGCS["x",DATUM["$datum",SPHEROID["GRS 1980",$ellipsoid]$more],PRIMEM["Greenwich",0],UNIT["Degree",0.0174532925199433]]';

    for (final (datum, expected) in [
      ('D_WGS_1984', MapDatum.wgs84), ('WGS_1984', MapDatum.wgs84), //
      ('D_North_American_1983', MapDatum.nad83), ('North_American_Datum_1983', MapDatum.nad83),
      ('D_North_American_1983_HARN', MapDatum.nad83), ('NAD83_High_Accuracy_Reference_Network', MapDatum.nad83),
      ('NAD83_High_Accuracy_Regional_Network', MapDatum.nad83),
      ('D_NAD_1983_CORS96', MapDatum.nad83), ('NAD83_Continuously_Operating_Reference_Station_1996', MapDatum.nad83),
      ('D_NAD_1983_NSRS2007', MapDatum.nad83), ('NAD83_National_Spatial_Reference_System_2007', MapDatum.nad83),
      ('D_NAD_1983_2011', MapDatum.nad83), ('NAD83_National_Spatial_Reference_System_2011', MapDatum.nad83),
      ('D_ETRS_1989', MapDatum.etrs89), ('European_Terrestrial_Reference_System_1989', MapDatum.etrs89),
    ]) {
      test('$datum is read', () => expect(readCrs(on(datum)).datum, expected));
    }

    for (final datum in [
      'North_American_Datum_1927', 'D_North_American_1927_CGQ77', 'D_North_American_1983_CSRS', 'D_NAD_1983_PA11', //
      'D_WGS_1972', 'NAD83 (old)', 'WGS_1984_x', '', 'D_',
    ]) {
      test('"$datum" is refused', () => expect(refusal(on(datum)), contains('datum')));
    }

    test('must have its own ellipsoid', () {
      const reason = 'gives the datum WGS 1984 the ellipsoid GRS 1980, which isn\'t its own';
      expect(refusal(on('D_WGS_1984', ellipsoid: '6378206.4,294.978698213898')), reason);
      expect(refusal(on('D_WGS_1984', ellipsoid: '6378137,298.2569')), reason);
      expect(refusal(on('D_WGS_1984', ellipsoid: '6378144,298.257223563')), reason);
      expect(refusal(on('D_WGS_1984', ellipsoid: '6378137,0')), reason);
      expect(readCrs(on('D_WGS_1984', ellipsoid: '6378137.0,298.2572')).datum, MapDatum.wgs84);
    });

    test('with its own shift is refused, unless that is nothing', () {
      expect(refusal(on('North_American_Datum_1983', more: ',TOWGS84[1,0,0,0,0,0,0]')), contains('its own shift'));
      expect(
        refusal(on('Potsdam', more: ',TOWGS84[598.1,73.7,418.2,0.202,0.045,-2.455,6.7]')),
        contains('datum Potsdam'),
      );
      expect(readCrs(on('North_American_Datum_1983', more: ',TOWGS84[0,0,0,0,0,0,0]')).datum, MapDatum.nad83);
    });
  });

  test('a prime meridian other than Greenwich is refused', () {
    final paris = _wgs84.replaceFirst('PRIMEM["Greenwich",0]', 'PRIMEM["Paris",2.33722917]');
    const reason = 'uses the prime meridian Paris, and Noted supports only Greenwich';
    expect(refusal(paris), reason);
    expect(refusal(_projected('Transverse_Mercator', _transverse, base: paris)), reason);
  });

  group('a unit', () {
    test('counts by its number, not its name', () {
      final named = pennsylvania.replaceFirst('"US survey foot",0.304800609601219', '"Meter",0.3048');
      expect(readCrs(named).unit, 0.3048);
      final grads = _wgs84.replaceFirst('"degree",0.0174532925199433', '"Degree",0.0157079632679489');
      expectPlace(convert(readCrs(grads), 100, -50), 90, -45);
    });

    test('of no size is refused', () {
      for (final size in ['0', '-1', '1e9']) {
        expect(
          refusal(pennsylvania.replaceFirst('0.304800609601219', size)),
          'uses the unit US survey foot with a size it can\'t have',
        );
      }
    });

    test('of angle under a projection is degrees', () {
      final grads = _wgs84.replaceFirst('0.0174532925199433', '0.0157079632679489');
      expect(refusal(_projected('Transverse_Mercator', _transverse, base: grads)), contains('angles in another unit'));
    });

    test('read as the international foot puts State Plane several feet off', () {
      final feet = readCrs(File('test/fixtures/polygons-state-plane.prj').readAsStringSync());
      final wrong = MapCrs(
        name: 'wrong',
        datum: feet.datum,
        unit: 0.3048,
        projection: MapProjection(
          feet.projection.method,
          inverseFlattening: feet.projection.inverseFlattening,
          latitude: feet.projection.latitude,
          longitude: feet.projection.longitude,
          parallel1: feet.projection.parallel1,
          parallel2: feet.projection.parallel2,
          falseEasting: 600000,
        ),
      );
      final [_, _, x, y] = referenceSystems('projections.json').firstWhere((s) => s.id == 'EPSG:2272').points.last;
      final (longitude, latitude) = convert(feet, x, y);
      final (longitude2, latitude2) = convert(wrong, x, y);
      final off = geodesicDistance(longitude, latitude, longitude2, latitude2)! / metersPerFoot;
      expect(off, inInclusiveRange(3, 10));
    });
  });

  group('a projection', () {
    for (final (name, parameters) in [
      ('Transverse_Mercator', _transverse),
      ('Gauss_Kruger', _transverse),
      ('Lambert_Conformal_Conic_1SP', {..._lambert, 'scale_factor': 0.9999}),
      ('Lambert_Conformal_Conic_2SP', {..._lambert, 'standard_parallel_1': 42, 'standard_parallel_2': 38}),
      ('Lambert_Conformal_Conic', {..._lambert, 'standard_parallel_1': 40, 'scale_factor': 0.9999}),
      ('Albers', {..._lambert, 'standard_parallel_1': 42, 'standard_parallel_2': 38}),
    ]) {
      test('$name puts its origin where it says', () {
        final crs = readCrs(_projected(name, parameters));
        final place = convert(crs, parameters['false_easting']!.toDouble(), 0);
        expectPlace(place, 9, parameters['latitude_of_origin']!.toDouble());
      });
    }

    test('one parallel with a scale is the two parallels that touch as much', () {
      // The scale is what the ellipsoid has halfway between them.
      final one = readCrs(_projected('Lambert_Conformal_Conic_1SP', {..._lambert, 'scale_factor': 0.99939}));
      final two = readCrs(
        _projected('Lambert_Conformal_Conic_2SP', {..._lambert, 'standard_parallel_1': 42, 'standard_parallel_2': 38}),
      );
      final (x1, _) = convert(one, 100000, 0);
      final (x2, _) = convert(two, 100000, 0);
      expect(x1, closeTo(x2, 1e-5));
      expect(
        x1,
        isNot(
          closeTo(
            convert(readCrs(_projected('Lambert_Conformal_Conic_1SP', {..._lambert, 'scale_factor': 1})), 100000, 0).$1,
            1e-4,
          ),
        ),
      );
    });

    test('of another name is refused', () {
      for (final name in [
        'Mercator',
        'Polyconic',
        'Hotine_Oblique_Mercator_Azimuth_Center',
        'Transverse Mercator +proj=x',
      ]) {
        expect(
          refusal(_projected(name, _transverse)),
          contains('uses the projection ${name.replaceAll('_', ' ')}, which'),
        );
      }
    });

    test('lacking any of its parameters is refused', () {
      final parameters = RegExp('PARAMETER\\["([^"]+)",[^\\]]+\\],');
      for (final id in ['EPSG:2272', 'EPSG:26918', 'EPSG:26931', 'EPSG:3857', 'EPSG:5070']) {
        final wkt = wktOf(id);
        for (final match in parameters.allMatches(wkt)) {
          final name = match[1]!.replaceAll('_', ' ');
          expect(refusal(wkt.replaceFirst(match[0]!, '')), 'has no parameter $name', reason: id);
          expect(
            refusal(wkt.replaceFirst(match[0]!, match[0]! * 2)),
            'gives the parameter $name more than once',
            reason: id,
          );
        }
      }
    });

    test('with a parameter it doesn\'t have is refused', () {
      expect(
        refusal(_projected('Transverse_Mercator', {..._transverse, 'azimuth': 0})),
        'gives Transverse Mercator the parameter azimuth, which Noted doesn\'t know',
      );
      expect(
        refusal(_projected('Transverse_Mercator', {..._transverse, 'latitude_of_center': 0})),
        contains('latitude of center'),
      );
    });

    test('with a value it can\'t have is refused', () {
      String tm(String name, num value) => refusal(_projected('Transverse_Mercator', {..._transverse, name: value}));
      expect(tm('scale_factor', 0), 'gives the parameter Scale Factor the value 0.0, which Noted doesn\'t support');
      expect(tm('scale_factor', -1), contains('Scale Factor'));
      expect(tm('latitude_of_origin', 91), contains('Latitude Of Origin'));
      expect(tm('central_meridian', 181), contains('Central Meridian'));

      String conic(String name, num one, num two, [num origin = 40]) => refusal(
        _projected(name, {
          ..._lambert,
          'latitude_of_origin': origin,
          'standard_parallel_1': one,
          'standard_parallel_2': two,
        }),
      );
      for (final name in ['Lambert_Conformal_Conic_2SP', 'Albers']) {
        expect(conic(name, 30, -30), contains('Standard Parallel 1'));
        expect(conic(name, 90, 30), contains('Standard Parallel 1'));
        expect(conic(name, 30, 90), contains('Standard Parallel 2'));
        expect(conic(name, 30, 40, -90), contains('Latitude Of Origin'));
      }
      expect(
        refusal(_projected('Lambert_Conformal_Conic_1SP', {..._lambert, 'latitude_of_origin': 0, 'scale_factor': 1})),
        contains('Latitude Of Origin'),
      );

      final alaska = wktOf('EPSG:26931');
      for (final azimuth in ['0', '90', '-90', '180', '143.13']) {
        expect(refusal(alaska.replaceFirst('-36.8698976388889', azimuth)), contains('Azimuth'), reason: azimuth);
      }
    });

    test('turned by another angle than its azimuth is refused', () {
      String alaska(num angle) => _projected('Hotine_Oblique_Mercator', {
        'latitude_of_center': 57, 'longitude_of_center': -133.666666666667, 'azimuth': 323.130102361111, //
        'rectified_grid_angle': angle, 'scale_factor': 0.9999, 'false_easting': 5000000, 'false_northing': -5000000,
      });
      final [longitude, latitude, x, y] = referenceSystems('projections.json')
          .firstWhere((s) => s.id == 'EPSG:26931')
          .points
          .first;
      expectPlace(convert(readCrs(alaska(323.130102361111)), x, y), longitude, latitude);
      expect(refusal(alaska(0)), contains('Rectified Grid Angle'));
    });

    test('Web Mercator is read as programs write it, and no other Mercator', () {
      const parameters = {'central_meridian': 0, 'scale_factor': 1, 'false_easting': 0, 'false_northing': 0};
      const extension = ',EXTENSION["PROJ4","+proj=merc +a=6378137 +b=6378137 +nadgrids=@null"]';
      const code = ',AUTHORITY["EPSG","3857"]';
      final ogc = readCrs(_projected('Mercator_1SP', parameters, rest: '$extension$code'));
      expect(ogc.projection.method, MapProjectionMethod.webMercator);
      expectPlace(convert(ogc, -8571600.791082066, 4865942.279503175), -77, 40);

      expect(refusal(_projected('Mercator_1SP', parameters)), contains('projection Mercator 1SP'));
      expect(refusal(_projected('Mercator_1SP', parameters, rest: extension)), contains('projection Mercator 1SP'));
      expect(
        refusal(_projected('Mercator_1SP', parameters, rest: ',AUTHORITY["EPSG","3395"]')),
        contains('projection Mercator 1SP'),
      );
      expect(
        refusal(wktOf('EPSG:3857').replaceFirst('"Auxiliary_Sphere_Type",0.0', '"Auxiliary_Sphere_Type",1')),
        contains('Auxiliary Sphere Type'),
      );
      expect(
        refusal(wktOf('EPSG:3857').replaceFirst('"Central_Meridian",0.0', '"Central_Meridian",150')),
        contains('Central Meridian'),
      );
    });

    test('an extension that could replace the rest is refused', () {
      expect(
        refusal(
          _projected('Transverse_Mercator', _transverse, rest: ',EXTENSION["PROJ4","+proj=tmerc +nadgrids=x.gsb"]'),
        ),
        'uses an EXTENSION, which Noted doesn\'t support',
      );
    });
  });

  test('axes point east and north, in either order', () {
    String axes(String text) => _projected('Transverse_Mercator', _transverse, rest: text);
    expect(readCrs(axes(',AXIS["Easting",EAST],AXIS["Northing",NORTH]')).name, 'Test');
    expect(readCrs(axes(',AXIS["N",NORTH],AXIS["E",EAST],AUTHORITY["EPSG","1"]')).name, 'Test');
    expect(
      refusal(axes(',AXIS["Westing",WEST],AXIS["Southing",SOUTH]')),
      'has the axis Westing pointing WEST, which Noted doesn\'t support',
    );
    expect(refusal(axes(',AXIS["E",EAST],AXIS["F",EAST]')), contains('axis F'));
    expect(refusal(axes(',AXIS["E",EAST]')), contains('one axis'));
  });

  group('with a height system', () {
    const heights =
        '["NAVD88",VERT_DATUM["North American Vertical Datum 1988",2005],UNIT["Foot_US",0.3048006096012192]]';

    test('only the horizontal part is read', () {
      final plain = readCrs(pennsylvania);
      for (final wkt in [
        '$pennsylvania,VERTCS["NAVD_1988",VDATUM["x"],PARAMETER["Direction",1.0],UNIT["Meter",1.0]]',
        'COMPD_CS["both",$pennsylvania,VERT_CS$heights,AUTHORITY["EPSG","8801"]]',
      ]) {
        final crs = readCrs(wkt);
        expect((crs.name, crs.unit), (plain.name, plain.unit));
      }
      expect(readCrs('COMPD_CS["both",$_wgs84,VERT_CS$heights]').isGeographic, isTrue);
    });

    test('alone, or with a second map system, it is refused', () {
      expect(refusal('VERT_CS$heights'), contains('VERT CS'));
      expect(refusal('COMPD_CS["x",VERT_CS$heights]'), contains('no coordinate system for a map'));
      expect(refusal('COMPD_CS["x",$pennsylvania,$_wgs84]'), contains('more than one'));
      expect(refusal('$pennsylvania,$_wgs84'), contains('more than one'));
      expect(refusal('$_wgs84,VERTCS$heights,VERTCS$heights'), contains('more than one'));
    });
  });

  test('a missing, repeated or unknown part is refused', () {
    for (final (part, name) in [
      ('DATUM["WGS_1984",SPHEROID["WGS 84",6378137,298.257223563]],', 'DATUM'),
      ('SPHEROID["WGS 84",6378137,298.257223563]', 'SPHEROID'),
      ('PRIMEM["Greenwich",0],', 'PRIMEM'),
      (',UNIT["degree",0.0174532925199433]', 'UNIT'),
    ]) {
      expect(
        refusal(_wgs84.replaceFirst(part, part == _wgs84 ? '' : (name == 'SPHEROID' ? 'AUTHORITY["x","1"]' : ''))),
        contains('has no $name'),
      );
    }
    expect(
      refusal(pennsylvania.replaceFirst('UNIT["US survey foot",0.304800609601219]', 'UNIT["a",1],UNIT["b",2]')),
      'gives UNIT more than once',
    );
    expect(
      refusal(_wgs84.replaceFirst('PRIMEM', 'GRIDS["x"],PRIMEM')),
      'uses GRIDS in its GEOGCS, which Noted doesn\'t support',
    );
    expect(refusal(_wgs84.replaceFirst('PRIMEM', '5,PRIMEM')), contains('unexpected'));
    expect(refusal('GEOGCS[1]'), contains('without a name'));
    expect(refusal(_wgs84.replaceFirst('"Greenwich",0', '"Greenwich"')), contains('damaged PRIMEM'));
    expect(refusal(_wgs84.replaceFirst('"Greenwich",0', '"Greenwich",NaN')), contains('damaged PRIMEM'));
  });

  test('newer and other kinds of text are refused by name', () {
    expect(refusal('PROJCRS["x"]'), 'uses PROJCRS, a kind of coordinate system Noted doesn\'t support');
    expect(refusal('GEOCCS["x"]'), contains('GEOCCS'));
    expect(refusal('+proj=longlat +datum=WGS84'), contains('damaged'));
  });

  test('a name of the file\'s own is short and plain in the reason', () {
    final reason = refusal(_wgs84.replaceFirst('WGS_1984', 'a\u202e\n${'😀' * 200}'));
    expect(reason, 'uses the datum a ${'😀' * 58}…, which Noted can\'t convert to WGS84');
  });
}
