// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:proj4dart/proj4dart.dart';

import 'map_features.dart';

enum MapProjectionMethod { geographic, transverseMercator, lambertConic, albers, obliqueMercator, webMercator }

/// A projection in checked numbers: degrees, and meters for the ellipsoid and
/// the false origin.
final class MapProjection {
  const MapProjection(
    this.method, {
    this.semiMajor = 6378137,
    this.inverseFlattening = 298.257223563,
    this.latitude = 0,
    this.longitude = 0,
    this.parallel1 = 0,
    this.parallel2 = 0,
    this.azimuth = 0,
    this.scale = 1,
    this.falseEasting = 0,
    this.falseNorthing = 0,
  });

  final MapProjectionMethod method;
  final double semiMajor;
  final double inverseFlattening;

  /// Of the origin; an oblique Mercator's is its center.
  final double latitude;
  final double longitude;

  /// The parallels of a conic projection.
  final double parallel1;
  final double parallel2;

  /// Of an oblique Mercator's central line, above -90 and below 90.
  final double azimuth;
  final double scale;
  final double falseEasting;
  final double falseNorthing;
}

/// What converts coordinates of [projection], where one unit is [unit] meters,
/// or degrees for a geographic system.
MapProjector createMapProjector(MapProjection projection, double unit) =>
    projection.method == MapProjectionMethod.geographic
    ? _GeographicProjector(unit)
    : _PlaneProjector(projection, unit);

/// Longitude or latitude this far over its limit is rounding, and set to it.
const double _overDegrees = 1e-9;

/// How far a converted coordinate, projected again, may be from the file's: a
/// centimeter, as the reference points are checked to.
const double _roundTripMeters = 0.01;

double _within(double degrees, double limit) {
  if (degrees.abs() <= limit) return degrees;
  // Also when it isn't a number.
  if (!(degrees.abs() <= limit + _overDegrees)) throw const MapCoordinateException();
  return degrees < 0 ? -limit : limit;
}

final class _GeographicProjector implements MapProjector {
  const _GeographicProjector(this._unit);

  final double _unit;

  @override
  void toWgs84(Float64List xy) {
    for (var i = 0; i + 1 < xy.length; i += 2) {
      xy[i] = _within(xy[i] * _unit, 180);
      xy[i + 1] = _within(xy[i + 1] * _unit, 90);
    }
  }
}

/// Runs proj4dart. These of its ways are worked around here:
/// - The unit and the false origin are applied here, in meters, so it is given
///   neither.
/// - `Projection.transform` converts between datums and makes a few objects per
///   point. `inverse` and `forward` do the projection only and change the point
///   they are given, so one point serves for all.
/// - Its exact transverse Mercator (`etmerc`) can't be created, and `tmerc` is a
///   series that is meters off away from the central meridian. `utm` is the
///   exact one with a fixed meridian, scale and origin, so a transverse Mercator
///   is moved and scaled onto it.
/// - It gives NaN, an infinity or another place for a coordinate outside a
///   projection, and seldom throws. So every result is projected again and must
///   come back to where it was: that costs as much as converting it, and lets
///   nothing through that a sample would.
final class _PlaneProjector implements MapProjector {
  _PlaneProjector(this._p, this._unit) : _projection = Projection.parse(_definition(_p)) {
    if (_transverse) {
      _ratio = _utmScale / _p.scale;
      final origin = Point(x: _utmMeridian * _radians, y: _p.latitude * _radians);
      _originEasting = _utmFalseEasting;
      _originNorthing = _projection.forward(origin).y;
      _turn = _p.longitude - _utmMeridian;
    }
  }

  final MapProjection _p;
  final double _unit;
  final Projection _projection;

  double _ratio = 1, _originEasting = 0, _originNorthing = 0, _turn = 0;

  bool get _transverse => _p.method == MapProjectionMethod.transverseMercator;

  static const double _utmScale = 0.9996, _utmMeridian = 3, _utmFalseEasting = 500000;
  static const double _radians = math.pi / 180;

  /// Numbers only. proj4dart splits it at every `+`, so none may have an
  /// exponent above 0: all of these are small.
  static String _definition(MapProjection p) {
    final ellipsoid = '+a=${p.semiMajor} +rf=${p.inverseFlattening}';
    final origin = '+x_0=0 +y_0=0 +k_0=${p.scale}';
    return switch (p.method) {
      MapProjectionMethod.geographic => throw ArgumentError.value(p.method, 'method'),
      MapProjectionMethod.transverseMercator => '+proj=utm +zone=31 $ellipsoid',
      MapProjectionMethod.lambertConic || MapProjectionMethod.albers =>
        '+proj=${p.method == MapProjectionMethod.albers ? 'aea' : 'lcc'} $ellipsoid $origin '
            '+lat_0=${p.latitude} +lon_0=${p.longitude} +lat_1=${p.parallel1} +lat_2=${p.parallel2}',
      MapProjectionMethod.obliqueMercator =>
        '+proj=omerc $ellipsoid $origin '
            '+lat_0=${p.latitude} +lonc=${p.longitude} +alpha=${p.azimuth} +no_off',
      MapProjectionMethod.webMercator => '+proj=merc +a=${p.semiMajor} +b=${p.semiMajor} $origin +lon_0=0',
    };
  }

  /// How far from the false origin, in meters, a coordinate can be on each axis.
  /// A quarter of the way round the earth: further out these projections still
  /// give a place, on the other side of it. Web Mercator covers the world, and
  /// grows without end toward the poles.
  double get _reach => _p.method == MapProjectionMethod.webMercator ? 4.01e7 : 1.01e7;

  @override
  void toWgs84(Float64List xy) {
    final point = Point(x: 0, y: 0);
    final reach = _reach, tolerance = _roundTripMeters * _ratio;
    final edge = _p.method == MapProjectionMethod.webMercator ? math.pi * _p.semiMajor : double.infinity;
    try {
      for (var i = 0; i + 1 < xy.length; i += 2) {
        var east = xy[i] * _unit - _p.falseEasting;
        final north = xy[i + 1] * _unit - _p.falseNorthing;
        if (!(east.abs() <= reach && north.abs() <= reach)) throw const MapCoordinateException();
        // The 180° meridian, as a program that rounds writes it.
        if (east.abs() > edge && east.abs() <= edge + _roundTripMeters) east = east < 0 ? -edge : edge;

        final x = east * _ratio + _originEasting, y = north * _ratio + _originNorthing;
        point
          ..x = x
          ..y = y;
        _projection.inverse(point);
        final longitude = point.x / _radians, latitude = point.y / _radians;
        // Over a pole, on the other side of the earth.
        if (_transverse && !((longitude - _utmMeridian).abs() <= 90)) throw const MapCoordinateException();
        _projection.forward(point);
        if (!((point.x - x).abs() <= tolerance && (point.y - y).abs() <= tolerance)) {
          throw const MapCoordinateException();
        }
        var turned = longitude + _turn;
        if (turned > 180 + _overDegrees) turned -= 360;
        if (turned < -180 - _overDegrees) turned += 360;
        xy[i] = _within(turned, 180);
        xy[i + 1] = _within(latitude, 90);
      }
    } on MapCoordinateException {
      rethrow;
    } on Exception {
      // proj4dart's own refusals, such as an iteration that doesn't end.
      throw const MapCoordinateException();
    }
  }
}
