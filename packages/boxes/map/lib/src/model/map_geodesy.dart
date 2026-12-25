// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'map_limits.dart' show MapReadMeter;
import 'ring_groups.dart';

// Lengths and areas on the WGS84 ellipsoid, between vertices joined by the
// shortest line on it. The coordinates are laid out as in MapFeatures.
//
// Lengths: T. Vincenty, "Direct and inverse solutions of geodesics on the
// ellipsoid with application of nested equations", Survey Review 23 (1975).
// Areas: C. F. F. Karney, "Algorithms for geodesics", Journal of Geodesy 87
// (2013), equations 58 to 60 and 63, with the integral done by quadrature.

const double _a = 6378137, _f = 1 / 298.257223563;
const double _b = _a * (1 - _f);
const double _e2 = _f * (2 - _f), _ep2 = _e2 / (1 - _e2);
const double _radians = math.pi / 180;

/// A polygon with more rings than this has no area.
const int maxAreaRings = 2000;

/// The meters from one place to the other, or null for nearly opposite places.
double? geodesicDistance(double longitude1, double latitude1, double longitude2, double latitude2) =>
    _edge(longitude1, latitude1, longitude2, latitude2)?.length;

/// The length of the lines `firstPart` to `endPart`, in meters. Null when an
/// edge has none.
double? measureLine(Float64List coordinates, Int32List partStarts, int firstPart, int endPart) {
  var length = 0.0;
  for (var part = firstPart; part < endPart; part++) {
    for (var v = partStarts[part] + 1; v < partStarts[part + 1]; v++) {
      final edge = _edgeTo(coordinates, v - 1, v);
      if (edge == null) return null;
      length += edge.length;
    }
  }
  return length;
}

/// Why a shape that could be measured has no area: a ring of it crosses itself,
/// outlines of it overlap, or telling takes too long.
enum AreaGap { selfCrossing, overlapping, tooComplex }

/// The area in square meters and the length of all rings of the polygon with
/// the rings `firstPart` to `endPart`. Each is null when there is none, and
/// [AreaGap] says why where the reason is the rings' places.
///
/// Rings are combined by how they lie in one another, not by which way they
/// run: see [ringGroups]. A ring that doesn't end where it starts is closed. One
/// round the earth holds the pole it has a vertex at, else the nearer one; there
/// is no area when neither is.
({double? area, double? perimeter, AreaGap? gap}) measurePolygon(
  Float64List coordinates,
  Int32List partStarts,
  int firstPart,
  int endPart, {
  int most = ringSortSteps,
}) {
  final rings = <_Ring>[];
  var measurable = endPart - firstPart <= maxAreaRings;
  var perimeter = 0.0;
  for (var part = firstPart; part < endPart; part++) {
    final start = partStarts[part], end = partStarts[part + 1];
    if (end <= start) continue;
    var sum = 0.0, turned = 0.0;
    var atSouth = false, atNorth = false;
    for (var v = start; v < end; v++) {
      final edge = _edgeTo(coordinates, v, v + 1 < end ? v + 1 : start);
      if (edge == null) return (area: null, perimeter: null, gap: null);
      perimeter += edge.length;
      if (measurable) {
        sum += edge.areaToEquator();
        turned += edge.longitude;
        final latitude = coordinates[2 * v + 1];
        if (_isPole(latitude)) latitude < 0 ? atSouth = true : atNorth = true;
      }
    }
    if (turned.abs() > math.pi) {
      // Round the earth: what is counted is between the ring and the equator.
      final north = turned > 0 ? sum : -sum;
      if (atSouth == atNorth && (atSouth || north == 0)) {
        measurable = false;
        continue;
      }
      final pole = atNorth || (!atSouth && north > 0) ? _Pole.north : _Pole.south;
      rings.add((part: part, area: pole == _Pole.north ? _hemisphere - north : _hemisphere + north));
    } else if (sum != 0) {
      rings.add((part: part, area: sum.abs()));
    }
  }
  if (!measurable) return (area: null, perimeter: perimeter, gap: null);
  final (:area, :gap) = _combined(coordinates, partStarts, firstPart, endPart, rings, most);
  return (area: area, perimeter: perimeter, gap: gap);
}

/// The square of the radius of the sphere with the ellipsoid's area.
final double _authalic2 =
    _a * _a / 2 + _b * _b / 2 * (0.5 * math.log((1 + math.sqrt(_e2)) / (1 - math.sqrt(_e2))) / math.sqrt(_e2));
final double _hemisphere = 2 * math.pi * _authalic2;

/// The edge between two vertices. Null also when it runs from -180 to 180 along
/// a parallel: the file means the long way round, not the same place. At a pole
/// that is no way at all, and an outline may be drawn along it. A cap closed that
/// way can't be told from a band with one long edge, so no number would be right.
_Edge? _edgeTo(Float64List coordinates, int from, int to) {
  final x1 = coordinates[2 * from], y1 = coordinates[2 * from + 1];
  final x2 = coordinates[2 * to], y2 = coordinates[2 * to + 1];
  if ((x2 - x1).abs() >= 360 - 1e-9 && (y2 - y1).abs() <= 1e-9 && !_isPole(y1)) return null;
  return _edge(x1, y1, x2, y2);
}

/// How far east the second longitude is of the first, the shorter way round;
/// below 0 for west. In degrees, where the difference of near places is exact.
double _eastward(double longitude1, double longitude2) {
  final degrees = longitude2 - longitude1;
  if (degrees > 180) return degrees - 360;
  if (degrees < -180) return degrees + 360;
  return degrees;
}

/// Vincenty's inverse solution. Null where it doesn't converge.
_Edge? _edge(double longitude1, double latitude1, double longitude2, double latitude2) {
  final longitude = _eastward(longitude1, longitude2) * _radians;

  // The latitudes on the auxiliary sphere.
  final u1 = math.atan((1 - _f) * math.tan(latitude1 * _radians));
  final u2 = math.atan((1 - _f) * math.tan(latitude2 * _radians));
  final sinU1 = math.sin(u1), cosU1 = math.cos(u1);
  final sinU2 = math.sin(u2), cosU2 = math.cos(u2);

  var lambda = longitude;
  for (var i = 0; i < 100; i++) {
    final sinLambda = math.sin(lambda), cosLambda = math.cos(lambda);
    final east = cosU2 * sinLambda, north = cosU1 * sinU2 - sinU1 * cosU2 * cosLambda;
    final sinSigma = math.sqrt(east * east + north * north);
    if (sinSigma == 0) {
      // The same place, or its exact opposite.
      return sinU1 * sinU2 + cosU1 * cosU2 * cosLambda > 0 ? const _Edge.none() : null;
    }
    final cosSigma = sinU1 * sinU2 + cosU1 * cosU2 * cosLambda;
    final sigma = math.atan2(sinSigma, cosSigma);
    final sinAlpha = cosU1 * cosU2 * sinLambda / sinSigma;
    final cos2Alpha = math.max(0.0, 1 - sinAlpha * sinAlpha);
    // On the equator there is no middle.
    final cos2Middle = cos2Alpha < 1e-15 ? 0.0 : cosSigma - 2 * sinU1 * sinU2 / cos2Alpha;
    final middle2 = cos2Middle * cos2Middle;

    final c = _f / 16 * cos2Alpha * (4 + _f * (4 - 3 * cos2Alpha));
    final before = lambda;
    lambda =
        longitude + (1 - c) * _f * sinAlpha * (sigma + c * sinSigma * (cos2Middle + c * cosSigma * (2 * middle2 - 1)));
    // Past half way round: nearly opposite places. Also when not a number.
    if (!(lambda.abs() <= math.pi)) return null;
    // Finer for near places: an area is a small difference of what is left here.
    if ((lambda - before).abs() > 1e-13 * math.max(sigma, 1e-4) + 4e-16 * lambda.abs()) continue;

    final uu = cos2Alpha * _ep2;
    final bigA = 1 + uu / 16384 * (4096 + uu * (-768 + uu * (320 - 175 * uu)));
    final bigB = uu / 1024 * (256 + uu * (-128 + uu * (74 - 47 * uu)));
    final correction =
        bigB *
        sinSigma *
        (cos2Middle +
            bigB /
                4 *
                (cosSigma * (2 * middle2 - 1) -
                    bigB / 6 * cos2Middle * (4 * sinSigma * sinSigma - 3) * (4 * middle2 - 3)));
    return _Edge(
      length: _b * bigA * (sigma - correction),
      longitude: longitude,
      lambda: lambda,
      sigma: sigma,
      sinAzimuth: east / sinSigma,
      cosAzimuth: north / sinSigma,
      sin1: sinU1,
      cos1: cosU1,
      sin2: sinU2,
      cos2: cosU2,
    );
  }
  return null;
}

/// The shortest line between two places, and the great circle on the auxiliary
/// sphere that stands for it.
final class _Edge {
  const _Edge({
    required this.length,
    required this.longitude,
    required this.lambda,
    required this.sigma,
    required this.sinAzimuth,
    required this.cosAzimuth,
    required this.sin1,
    required this.cos1,
    required this.sin2,
    required this.cos2,
  });

  const _Edge.none()
    : length = 0,
      longitude = 0,
      lambda = 0,
      sigma = 0,
      sinAzimuth = 0,
      cosAzimuth = 1,
      sin1 = 0,
      cos1 = 1,
      sin2 = 0,
      cos2 = 1;

  final double length;

  /// The difference in longitude, on the ellipsoid and on the sphere.
  final double longitude, lambda;

  /// The angle between the places, seen from the sphere's center.
  final double sigma;

  /// The direction at the first place.
  final double sinAzimuth, cosAzimuth;

  /// Of the latitudes on the sphere.
  final double sin1, cos1, sin2, cos2;

  /// The area between this edge, the equator and the meridians of its ends;
  /// below 0 for an edge that runs west, or south of the equator.
  double areaToEquator() {
    if (lambda == 0) return 0;
    // The sphere's part: its spherical excess.
    final half1 = sin1 / (1 + cos1), half2 = sin2 / (1 + cos2);
    final excess = 2 * math.atan2(math.sin(lambda / 2) * (half1 + half2), math.cos(lambda / 2) * (1 + half1 * half2));

    // The ellipsoid's part. Azimuth and distance are counted from where the
    // great circle crosses the equator.
    final sin0 = sinAzimuth * cos1;
    final cos0 = math.sqrt(cosAzimuth * cosAzimuth + sinAzimuth * sinAzimuth * sin1 * sin1);
    final start = math.atan2(sin1, cosAzimuth * cos1);
    final k2 = _ep2 * cos0 * cos0;
    final middle = start + sigma / 2;
    var integral = 0.0;
    for (final (at, weight) in _nodes) {
      for (final angle in [middle + at * sigma / 2, middle - at * sigma / 2]) {
        final sine = math.sin(angle);
        integral += weight * _slope(_ep2, k2 * sine * sine) * sine;
      }
    }
    return _authalic2 * excess - _e2 * _a * _a * cos0 * sin0 * integral * sigma / 4;
  }
}

/// `(t(x) - t(y)) / (x - y)` for Karney's `t(x) = x + sqrt(1 / x + 1) asinh(sqrt x)`,
/// from the series of `t`, so that nothing is lost where [x] and [y] are near.
/// Both are below 0.007, where the terms left out are under 1e-13.
double _slope(double x, double y) {
  var sum = 1.0, factor = 1 / 3, powers = 1.0, power = 1.0;
  for (var n = 1; n <= 6; n++) {
    sum += factor * powers;
    factor *= -2 * n / (2 * n + 3);
    power *= y;
    powers = powers * x + power;
  }
  return sum;
}

/// Gauss-Legendre points and weights, eight of them.
const List<(double, double)> _nodes = [
  (0.1834346424956498, 0.3626837833783620),
  (0.5255324099163290, 0.3137066458778873),
  (0.7966664774136267, 0.2223810344533745),
  (0.9602898564975363, 0.1012285362903763),
];

enum _Pole { south, north }

bool _isPole(double latitude) => latitude.abs() >= 90 - 1e-9;

/// A ring measured: its part and, in square meters, its area.
typedef _Ring = ({int part, double area});

/// The area of [rings] together: the outlines' less their holes', as
/// [ringGroups] sorts them. None where outlines overlap, whose common ground
/// would count twice.
({double? area, AreaGap? gap}) _combined(
  Float64List coordinates,
  Int32List partStarts,
  int firstPart,
  int endPart,
  List<_Ring> rings,
  int most,
) {
  // Even one that adds up to nothing: the lobes of a bowtie take each other away.
  final groups = Int32List(partStarts.length - 1);
  if (endPart - firstPart == 1) {
    final crosses = ringCrossesItself(coordinates, partStarts, firstPart, MapReadMeter(), most: most);
    if (crosses == null) return (area: null, gap: AreaGap.tooComplex);
    if (crosses) return (area: null, gap: AreaGap.selfCrossing);
  } else {
    final sorting = ringGroups(coordinates, partStarts, firstPart, endPart, groups, MapReadMeter(), most: most);
    if (sorting == null) return (area: null, gap: AreaGap.tooComplex);
    if (sorting.isCrossing) return (area: null, gap: AreaGap.selfCrossing);
    if (sorting.isOverlapping) return (area: null, gap: AreaGap.overlapping);
  }
  if (rings.isEmpty) return (area: 0, gap: null);
  if (rings.length == 1) return (area: rings.single.area, gap: null);

  var area = 0.0;
  for (final ring in rings..sort((r, s) => s.area.compareTo(r.area))) {
    area += groups[ring.part] == ring.part ? ring.area : -ring.area;
  }
  return (area: area, gap: null);
}

