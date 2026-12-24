// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'map_features.dart';
import 'map_projector.dart';
import 'map_wkt.dart';

/// The datums Noted reads. The last two are treated as WGS84, which is right to
/// about 2 m.
enum MapDatum {
  wgs84(298.257223563),
  nad83(298.257222101),
  etrs89(298.257222101);

  const MapDatum(this.inverseFlattening);

  final double semiMajor = 6378137;
  final double inverseFlattening;
}

/// A coordinate system Noted can convert to WGS84 longitude and latitude. Plain
/// values, so it can be sent to an isolate.
final class MapCrs {
  const MapCrs({required this.name, required this.datum, required this.unit, required this.projection});

  final String name;
  final MapDatum datum;

  /// The size of one unit of its coordinates: in meters, or in degrees for
  /// longitude and latitude.
  final double unit;
  final MapProjection projection;

  /// Whether it is another datum that is treated as WGS84.
  bool get treatedAsWgs84 => datum != MapDatum.wgs84;

  bool get isGeographic => projection.method == MapProjectionMethod.geographic;

  MapProjector projector() => createMapProjector(projection, unit);
}

/// What a `.prj` file's text gives.
sealed class MapCrsResult {
  const MapCrsResult();
}

final class MapCrsRead extends MapCrsResult {
  const MapCrsRead(this.crs);
  final MapCrs crs;
}

final class MapCrsRefused extends MapCrsResult {
  const MapCrsRefused(this.reason);

  /// For the user, to follow the file's name: `uses the datum NAD27, which …`.
  final String reason;
}

/// Reads a `.prj` file's text. Whatever Noted can't convert exactly is refused,
/// never guessed or left out.
MapCrsResult readMapCrs(String wkt) {
  try {
    return MapCrsRead(_system(_horizontal(parseWkt(wkt))));
  } on WktException catch (e) {
    return MapCrsRefused(e.reason);
  } on _Refusal catch (e) {
    return MapCrsRefused(e.reason);
  }
}

final class _Refusal implements Exception {
  const _Refusal(this.reason);
  final String reason;
}

/// A file's own word, made fit for a sentence.
String _shown(String text) {
  final plain = text.replaceAll(RegExp('[_\\s\\u0000-\\u001f\\u007f-\\u009f]+'), ' ');
  final clean = plain.replaceAll(RegExp('[\\u200b-\\u200f\\u2028-\\u202e\\u2060-\\u2069\\ufeff]'), '').trim();
  if (clean.isEmpty) return 'without a name';
  return clean.runes.length <= 60 ? clean : '${String.fromCharCodes(clean.runes.take(60))}…';
}

/// Names are compared without case, spaces and signs.
String _key(String name) => name.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');

/// The part that places things on the map, without a height system.
WktNode _horizontal(List<WktNode> nodes) {
  for (final other in nodes.skip(1)) {
    if (other.keyword != 'VERTCS' || nodes.length > 2) throw const _Refusal('has more than one coordinate system');
  }
  final first = nodes.first;
  if (first.keyword != 'COMPD_CS') return first;
  final parts = _Parts(first, one: const {'PROJCS', 'GEOGCS', 'VERT_CS', 'VERTCS', 'AUTHORITY'});
  final projected = parts.find('PROJCS'), geographic = parts.find('GEOGCS');
  if (projected != null && geographic != null) throw const _Refusal('has more than one coordinate system');
  return projected ?? geographic ?? (throw const _Refusal('has no coordinate system for a map'));
}

/// The name and parts of a node, each part known and there once.
final class _Parts {
  _Parts(this.node, {required Set<String> one, Set<String> many = const {}}) : name = _nameOf(node) {
    for (final value in node.values.skip(1)) {
      if (value is! WktNode) throw _Refusal('has something unexpected in its ${node.keyword}');
      if (many.contains(value.keyword)) {
        _many.add(value);
      } else if (!one.contains(value.keyword)) {
        throw _Refusal('uses ${_shown(value.keyword)} in its ${node.keyword}, which Noted doesn\'t support');
      } else if (_one.containsKey(value.keyword)) {
        throw _Refusal('gives ${value.keyword} more than once');
      } else {
        _one[value.keyword] = value;
      }
    }
  }

  final WktNode node;
  final String name;
  final Map<String, WktNode> _one = {};
  final List<WktNode> _many = [];

  WktNode? find(String keyword) => _one[keyword];
  WktNode need(String keyword) => _one[keyword] ?? (throw _Refusal('has no $keyword in its ${node.keyword}'));
  Iterable<WktNode> all(String keyword) => _many.where((n) => n.keyword == keyword);

  static String _nameOf(WktNode node) => switch (node.values.first) {
    WktText(:final text) => text,
    _ => throw _Refusal('has a ${node.keyword} without a name'),
  };
}

/// `KEYWORD["name", number, …]` with [count] numbers, and an authority at most.
({String name, List<double> numbers}) _numbers(WktNode node, int count) {
  final name = _Parts._nameOf(node);
  final rest = node.values.skip(1).toList();
  if (rest.lastOrNull case WktNode(keyword: 'AUTHORITY')) rest.removeLast();
  final numbers = [
    for (final value in rest)
      if (value is WktNumber) value.value,
  ];
  if (numbers.length != count || rest.length != count) {
    throw _Refusal('has a damaged ${node.keyword} ${_shown(name)}');
  }
  return (name: name, numbers: numbers);
}

MapCrs _system(WktNode node) => switch (node.keyword) {
  'GEOGCS' => _geographic(node),
  'PROJCS' => _projected(node),
  final other => throw _Refusal('uses ${_shown(other)}, a kind of coordinate system Noted doesn\'t support'),
};

const double _degree = math.pi / 180;

/// The longitude and latitude system itself, or the one under a projection.
MapCrs _geographic(WktNode node) {
  final parts = _Parts(node, one: const {'DATUM', 'PRIMEM', 'UNIT', 'AUTHORITY', 'METADATA'}, many: const {'AXIS'});
  final datum = _datum(parts.need('DATUM'));

  final meridian = _numbers(parts.need('PRIMEM'), 1);
  if (meridian.numbers.single.abs() > 1e-9) {
    throw _Refusal('uses the prime meridian ${_shown(meridian.name)}, and Noted supports only Greenwich');
  }

  _checkAxes(parts);
  final size = _unit(parts.need('UNIT'));
  return MapCrs(
    name: _shown(parts.name),
    datum: datum,
    // Files write a degree with 6 to 16 digits.
    unit: _agree(size, _degree) ? 1 : size / _degree,
    projection: const MapProjection(MapProjectionMethod.geographic),
  );
}

const Map<String, MapDatum> _datums = {
  'wgs1984': MapDatum.wgs84,
  'wgs84': MapDatum.wgs84,
  'worldgeodeticsystem1984': MapDatum.wgs84,
  'northamerican1983': MapDatum.nad83,
  'northamericandatum1983': MapDatum.nad83,
  'nad83': MapDatum.nad83,
  'nad1983': MapDatum.nad83,
  'northamerican1983harn': MapDatum.nad83,
  'nad1983harn': MapDatum.nad83,
  'nad83highaccuracyreferencenetwork': MapDatum.nad83,
  // The same network, as older programs name it.
  'nad83highaccuracyregionalnetwork': MapDatum.nad83,
  'nad1983cors96': MapDatum.nad83,
  'nad83continuouslyoperatingreferencestation1996': MapDatum.nad83,
  'nad1983nsrs2007': MapDatum.nad83,
  'nad83nationalspatialreferencesystem2007': MapDatum.nad83,
  'nad19832011': MapDatum.nad83,
  'nad83nationalspatialreferencesystem2011': MapDatum.nad83,
  'etrs1989': MapDatum.etrs89,
  'etrs89': MapDatum.etrs89,
  'europeanterrestrialreferencesystem1989': MapDatum.etrs89,
};

const Set<String> _nad27 = {'northamerican1927', 'northamericandatum1927', 'nad1927', 'nad27'};

MapDatum _datum(WktNode node) {
  // By its name before anything else, so that the reason is the one that counts.
  final written = _Parts._nameOf(node).replaceFirst(RegExp('^D_', caseSensitive: false), '');
  final key = _key(written);
  if (_nad27.contains(key)) {
    throw const _Refusal('uses the datum NAD27, which needs a conversion grid Noted doesn\'t have');
  }
  final datum = _datums[key];
  if (datum == null) {
    throw _Refusal('uses the datum ${_shown(written)}, which Noted can\'t convert to WGS84');
  }

  final parts = _Parts(node, one: const {'SPHEROID', 'TOWGS84', 'AUTHORITY'});
  if (parts.find('TOWGS84') case final shift?) {
    // Older programs write a shift of nothing with NAD83.
    if (shift.values.any((value) => value is! WktNumber || value.value != 0)) {
      throw _Refusal('uses the datum ${_shown(written)} with its own shift to WGS84, which Noted doesn\'t support');
    }
  }
  final spheroid = _numbers(parts.need('SPHEROID'), 2);
  if (!_agree(spheroid.numbers[0], datum.semiMajor) || !_agree(spheroid.numbers[1], datum.inverseFlattening)) {
    throw _Refusal('gives the datum ${_shown(written)} the ellipsoid ${_shown(spheroid.name)}, which isn\'t its own');
  }
  return datum;
}

/// To one part in a million.
bool _agree(double value, double expected) => (value - expected).abs() <= expected * 1e-6;

double _unit(WktNode node) {
  final unit = _numbers(node, 1);
  final size = unit.numbers.single;
  if (!(size >= 1e-6 && size <= 1e7)) throw _Refusal('uses the unit ${_shown(unit.name)} with a size it can\'t have');
  return size;
}

/// A shapefile holds x, then y, whatever order is written; but both must point
/// the usual way.
void _checkAxes(_Parts parts) {
  final axes = parts.all('AXIS').toList();
  if (axes.isEmpty) return;
  final directions = <String>{};
  for (final axis in axes) {
    final direction = switch (axis.values) {
      [WktText(), WktWord(:final word)] => word,
      _ => throw const _Refusal('has a damaged AXIS'),
    };
    if (!const {'EAST', 'NORTH'}.contains(direction) || !directions.add(direction)) {
      throw _Refusal(
        'has the axis ${_shown(_Parts._nameOf(axis))} pointing ${_shown(direction)}, '
        'which Noted doesn\'t support',
      );
    }
  }
  if (axes.length != 2) throw const _Refusal('has one axis instead of two');
}

enum _Parameter {
  falseEasting('False_Easting'),
  falseNorthing('False_Northing'),
  latitude('Latitude_Of_Origin'),
  longitude('Central_Meridian'),
  parallel1('Standard_Parallel_1'),
  parallel2('Standard_Parallel_2'),
  scale('Scale_Factor'),
  azimuth('Azimuth'),
  gridAngle('Rectified_Grid_Angle'),
  sphereType('Auxiliary_Sphere_Type');

  const _Parameter(this.written);
  final String written;
}

/// How a projection is written: ESRI's and OGC's names differ.
typedef _Form = ({
  MapProjectionMethod method,
  Set<_Parameter> needed,
  Set<_Parameter> optional,

  /// Whether its origin is written as `Latitude_Of_Center` and
  /// `Longitude_Of_Center`.
  bool centered,
});

const Set<_Parameter> _offsets = {_Parameter.falseEasting, _Parameter.falseNorthing};
const Set<_Parameter> _origin = {..._offsets, _Parameter.latitude, _Parameter.longitude};
const Set<_Parameter> _parallels = {_Parameter.parallel1, _Parameter.parallel2};

const _Form _transverse = (
  method: MapProjectionMethod.transverseMercator,
  needed: {..._origin, _Parameter.scale},
  optional: {},
  centered: false,
);

const Map<String, _Form> _forms = {
  'transversemercator': _transverse,
  'gausskruger': _transverse,
  // ESRI's: with a second parallel, or a scale, or both.
  'lambertconformalconic': (
    method: MapProjectionMethod.lambertConic,
    needed: {..._origin, _Parameter.parallel1},
    optional: {_Parameter.parallel2, _Parameter.scale},
    centered: false,
  ),
  'lambertconformalconic1sp': (
    method: MapProjectionMethod.lambertConic,
    needed: {..._origin, _Parameter.scale},
    optional: {},
    centered: false,
  ),
  'lambertconformalconic2sp': (
    method: MapProjectionMethod.lambertConic,
    needed: {..._origin, ..._parallels},
    optional: {},
    centered: false,
  ),
  'albers': (method: MapProjectionMethod.albers, needed: {..._origin, ..._parallels}, optional: {}, centered: false),
  'albersconicequalarea': (
    method: MapProjectionMethod.albers,
    needed: {..._origin, ..._parallels},
    optional: {},
    centered: true,
  ),
  'hotineobliquemercatorazimuthnaturalorigin': (
    method: MapProjectionMethod.obliqueMercator,
    needed: {..._origin, _Parameter.scale, _Parameter.azimuth},
    optional: {},
    centered: true,
  ),
  'hotineobliquemercator': (
    method: MapProjectionMethod.obliqueMercator,
    needed: {..._origin, _Parameter.scale, _Parameter.azimuth, _Parameter.gridAngle},
    optional: {},
    centered: true,
  ),
  'mercatorauxiliarysphere': (
    method: MapProjectionMethod.webMercator,
    needed: {..._offsets, _Parameter.longitude, _Parameter.parallel1, _Parameter.sphereType},
    optional: {},
    centered: false,
  ),
  'popularvisualisationpseudomercator': _ogcWebMercator,
};

/// OGC has no name for Web Mercator: programs write `Mercator_1SP`, another
/// projection up to 40 km away, with the code 3857.
const _Form _ogcWebMercator = (
  method: MapProjectionMethod.webMercator,
  needed: {..._offsets, _Parameter.longitude},
  optional: {_Parameter.scale, _Parameter.latitude},
  centered: false,
);

MapCrs _projected(WktNode node) {
  final parts = _Parts(
    node,
    one: const {'GEOGCS', 'PROJECTION', 'UNIT', 'AUTHORITY', 'METADATA', 'EXTENSION'},
    many: const {'PARAMETER', 'AXIS'},
  );
  final base = _geographic(parts.need('GEOGCS'));
  if (base.unit != 1) throw const _Refusal('uses a projection with angles in another unit than degrees');

  final written = _Parts._nameOf(parts.need('PROJECTION'));
  final key = _key(written);
  final isWebMercator = _isCode3857(parts.find('AUTHORITY'));
  final form = key == 'mercator1sp' && isWebMercator ? _ogcWebMercator : _forms[key];
  if (form == null) throw _Refusal('uses the projection ${_shown(written)}, which Noted doesn\'t support');
  // It can replace everything else in the text. The one programs write with Web
  // Mercator says what the code does.
  if (parts.find('EXTENSION') != null && !(isWebMercator && form.method == MapProjectionMethod.webMercator)) {
    throw const _Refusal('uses an EXTENSION, which Noted doesn\'t support');
  }

  _checkAxes(parts);
  final unit = _unit(parts.need('UNIT'));
  final values = _parameters(parts, form, written);
  double value(_Parameter p, [double absent = 0]) => values[p] ?? absent;

  _checkRanges(form.method, values);
  final latitude = value(_Parameter.latitude);
  final parallel1 = value(_Parameter.parallel1, latitude);
  return MapCrs(
    name: _shown(parts.name),
    datum: base.datum,
    unit: unit,
    projection: MapProjection(
      form.method,
      semiMajor: base.datum.semiMajor,
      inverseFlattening: base.datum.inverseFlattening,
      latitude: latitude,
      longitude: value(_Parameter.longitude),
      parallel1: parallel1,
      parallel2: value(_Parameter.parallel2, parallel1),
      azimuth: _turned(value(_Parameter.azimuth)),
      scale: value(_Parameter.scale, 1),
      falseEasting: value(_Parameter.falseEasting) * unit,
      falseNorthing: value(_Parameter.falseNorthing) * unit,
    ),
  );
}

bool _isCode3857(WktNode? authority) => switch (authority?.values) {
  [WktText(text: final by), WktText(text: '3857') || WktNumber(value: 3857)] => by.toUpperCase() == 'EPSG',
  _ => false,
};

Map<_Parameter, double> _parameters(_Parts parts, _Form form, String projection) {
  final known = {
    for (final p in {...form.needed, ...form.optional}) _key(_written(p, form)): p,
  };
  final values = <_Parameter, double>{};
  for (final node in parts.all('PARAMETER')) {
    final (:name, :numbers) = _numbers(node, 1);
    final parameter = known[_key(name)];
    if (parameter == null) {
      throw _Refusal('gives ${_shown(projection)} the parameter ${_shown(name)}, which Noted doesn\'t know');
    }
    if (values.containsKey(parameter)) throw _Refusal('gives the parameter ${_shown(name)} more than once');
    values[parameter] = numbers.single;
  }
  // One parallel without a scale is more likely a file that lost the other.
  final oneOf = {_Parameter.parallel2, _Parameter.scale};
  final missing =
      form.needed.where((p) => !values.containsKey(p)).firstOrNull ??
      (form.optional.containsAll(oneOf) && !oneOf.any(values.containsKey) ? _Parameter.parallel2 : null);
  if (missing != null) throw _Refusal('has no parameter ${_shown(_written(missing, form))}');
  return values;
}

String _written(_Parameter p, _Form form) => switch (p) {
  _Parameter.latitude when form.centered => 'Latitude_Of_Center',
  _Parameter.longitude when form.centered => 'Longitude_Of_Center',
  _ => p.written,
};

/// An angle from -180 to 180.
double _turned(double degrees) => (degrees + 180) % 360 - 180;

/// Values the projections have no answer for, or another one than the file's
/// program would give.
void _checkRanges(MapProjectionMethod method, Map<_Parameter, double> values) {
  Never refuse(_Parameter p) =>
      throw _Refusal('gives the parameter ${_shown(p.written)} the value ${values[p]}, which Noted doesn\'t support');
  void check(_Parameter p, bool Function(double value) valid) {
    if (values[p] case final value? when !valid(value)) refuse(p);
  }

  final conic = method == MapProjectionMethod.lambertConic || method == MapProjectionMethod.albers;
  check(_Parameter.longitude, (v) => v.abs() <= 180);
  check(_Parameter.latitude, (v) => v.abs() <= (method == MapProjectionMethod.obliqueMercator ? 89 : 90));
  check(_Parameter.scale, (v) => v >= 0.5 && v <= 2);
  switch (method) {
    case MapProjectionMethod.webMercator:
      for (final p in const [
        _Parameter.longitude,
        _Parameter.latitude,
        _Parameter.parallel1,
        _Parameter.sphereType,
        _Parameter.falseEasting,
        _Parameter.falseNorthing,
      ]) {
        check(p, (v) => v == 0);
      }
      check(_Parameter.scale, (v) => v == 1);
    case MapProjectionMethod.obliqueMercator:
      check(_Parameter.azimuth, (v) {
        final angle = _turned(v).abs();
        return v.abs() <= 360 && angle >= 0.01 && angle <= 89.99;
      });
      // The grid turned by another angle than the line's.
      final azimuth = values[_Parameter.azimuth]!;
      check(_Parameter.gridAngle, (v) => (v - azimuth).abs() <= 1e-9);
    case _ when conic:
      final latitude = values[_Parameter.latitude]!;
      final first = values.containsKey(_Parameter.parallel1) ? _Parameter.parallel1 : _Parameter.latitude;
      final one = values[first]!, two = values[_Parameter.parallel2] ?? one;
      check(first, (v) => v.abs() <= 89.99);
      check(_Parameter.parallel2, (v) => v.abs() <= 89.99);
      // Parallels as far north as south make a cylinder, not a cone, and a cone
      // has no place for the other pole.
      if ((one + two).abs() < 0.01) refuse(first);
      if (latitude.abs() > 89.99 && latitude * (one + two) < 0) refuse(_Parameter.latitude);
    case _:
      break;
  }
}
