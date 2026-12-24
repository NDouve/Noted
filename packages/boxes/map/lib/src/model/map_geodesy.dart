// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'map_limits.dart' show MapReadMeter;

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

/// Edges that cross another ring's test line, beyond which the nesting isn't
/// worked out: a real polygon has a few for each ring.
const int _maxCrossings = 20000000;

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

/// The area in square meters and the length of all rings of the polygon with
/// the rings `firstPart` to `endPart`. Each is null when there is none.
///
/// Rings are combined by how they lie in one another, not by which way they
/// run: one inside another is a hole, one inside that is land again. A ring that
/// doesn't end where it starts is closed. One round the earth holds the pole it
/// has a vertex at, else the nearer one; there is no area when neither is.
({double? area, double? perimeter}) measurePolygon(
  Float64List coordinates,
  Int32List partStarts,
  int firstPart,
  int endPart,
) {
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
      if (edge == null) return (area: null, perimeter: null);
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
      rings.add(_Ring(start, end, pole == _Pole.north ? _hemisphere - north : _hemisphere + north, pole));
    } else if (sum != 0) {
      rings.add(_Ring(start, end, sum.abs()));
    }
  }
  return (area: measurable ? _combined(coordinates, rings) : null, perimeter: perimeter);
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

final class _Ring {
  _Ring(this.start, this.end, this.area, [this.pole, this.part = 0]);

  final int start, end;
  final double area;

  /// Its number among the layer's parts, where [ringGroups] asks.
  final int part;

  /// The smallest larger ring round it.
  _Ring? parent;

  /// The pole inside a ring that goes round the earth.
  final _Pole? pole;

  /// A place inside this ring, its longitude from -180 to below 180.
  late double x, y;

  /// How many larger rings are round it.
  int depth = 0;
}

/// The area of [rings] together, or null when that takes too long.
double? _combined(Float64List coordinates, List<_Ring> rings) {
  if (rings.isEmpty) return 0;
  if (rings.length == 1) return rings.single.area;
  if (!_nest(coordinates, rings, MapReadMeter())) return null;

  var area = 0.0;
  for (final ring in rings) {
    area += ring.depth.isEven ? ring.area : -ring.area;
  }
  return area;
}

/// Says which of the rings `firstPart` to `endPart` are filled together: an
/// outline and the holes directly in it, a ring in a hole being an outline
/// again. Each ring's entry in [groups] becomes the part of its outline.
///
/// False, with [groups] untouched, when working it out takes too long: [meter]
/// counts the places looked at and the edges that cross a ring's test line, over
/// as many calls as share it. The area's rings then go in one path, and its
/// frame holds as many points as they have vertices in view, up to all the
/// layer's. A ring with a vertex that is no number is its own group.
bool ringGroups(
  Float64List coordinates,
  Int32List partStarts,
  int firstPart,
  int endPart,
  Int32List groups,
  MapReadMeter meter,
) {
  final rings = <_Ring>[];
  for (var part = firstPart; part < endPart; part++) {
    final start = partStarts[part], end = partStarts[part + 1];
    // In degrees on a flat map: it only has to say which ring is larger.
    var area = 0.0;
    for (var v = start; v < end; v++) {
      final next = v + 1 < end ? v + 1 : start;
      area +=
          _eastward(coordinates[2 * v], coordinates[2 * next]) * (coordinates[2 * v + 1] + coordinates[2 * next + 1]);
    }
    if (end > start && area.isFinite) rings.add(_Ring(start, end, area.abs() / 2, null, part));
  }
  // Fewer than two rings are in nothing.
  if (rings.length > 1 && !_nest(coordinates, rings, meter)) return false;
  for (var part = firstPart; part < endPart; part++) {
    groups[part] = part;
  }
  for (final ring in rings) {
    if (ring.depth.isOdd) groups[ring.part] = ring.parent!.part;
  }
  return true;
}

/// Sets each ring's depth and parent, sorting [rings] by size. False when that
/// takes too long.
bool _nest(Float64List coordinates, List<_Ring> rings, MapReadMeter meter) {
  // Largest first: a ring is only inside one before it. That also settles rings
  // that are the same.
  rings.sort((r, s) => s.area.compareTo(r.area));
  for (final ring in rings) {
    _placeInside(coordinates, ring);
  }

  // A place is inside a ring when the way from it to the south pole, down its
  // meridian, crosses the ring an odd number of times; an even number for a ring
  // that holds that pole. Meridians, since they have two ends: a parallel comes
  // back round the earth to where it began.
  //
  // One pass over the edges, each with only the rings whose place is within the
  // ring's bounds and as far east, so many small holes in a long outline are
  // quick, and rings apart from each other cost next to nothing.
  final places = _Places(rings);
  final inside = Uint8List(rings.length);
  // The rings an edge has crossed, so that the others aren't gone through.
  final crossed = <int>[];
  final isCrossed = Uint8List(rings.length);
  for (var outer = 0; outer < rings.length; outer++) {
    if (meter.steps > _maxCrossings) return false;
    final ring = rings[outer];
    // The smaller rings it can hold, west to east.
    final found = places.within(coordinates, outer, meter);
    if (found.isEmpty) continue;
    final longitudes = Float64List.fromList([for (final i in found) rings[i].x]);
    for (var v = ring.start; v < ring.end; v++) {
      final span = _Span(coordinates, v, v + 1 < ring.end ? v + 1 : ring.start);
      for (final (from, to) in span.ranges) {
        for (var k = _firstFrom(longitudes, from); k < longitudes.length && longitudes[k] < to; k++) {
          if (++meter.steps > _maxCrossings) return false;
          final i = found[k];
          if (span.latitudeAt(longitudes[k]) < rings[i].y) {
            inside[i] ^= 1;
            if (isCrossed[i] == 0) {
              isCrossed[i] = 1;
              crossed.add(i);
            }
          }
        }
      }
    }
    // Later is smaller, so the last to hold a ring is its parent.
    void hold(int i) {
      rings[i].depth++;
      rings[i].parent = ring;
    }

    if (ring.pole == _Pole.south) {
      meter.steps += rings.length;
      for (var i = outer + 1; i < rings.length; i++) {
        if (inside[i] == 0) hold(i);
      }
    } else {
      for (final i in crossed) {
        if (i > outer && inside[i] == 1) hold(i);
      }
    }
    for (final i in crossed) {
      inside[i] = isCrossed[i] = 0;
    }
    crossed.clear();
  }
  return true;
}

/// The places of the rings, found by a box: in strips of as many each, west to
/// east, every strip south to north.
final class _Places {
  _Places(this.rings) : _side = math.sqrt(rings.length).ceil() {
    final byX = [for (var i = 0; i < rings.length; i++) i]..sort((i, j) => rings[i].x.compareTo(rings[j].x));
    for (var at = 0; at < byX.length; at += _side) {
      final strip = byX.sublist(at, math.min(at + _side, byX.length));
      _west.add(rings[strip.first].x);
      _east.add(rings[strip.last].x);
      _strips.add(strip..sort((i, j) => rings[i].y.compareTo(rings[j].y)));
    }
  }

  final List<_Ring> rings;
  final int _side;
  final List<List<int>> _strips = [];
  final List<double> _west = [], _east = [];

  /// The rings after [outer] whose place can be inside it, west to east. A place
  /// outside a ring's bounds has an even number of its crossings south of it,
  /// but for a ring round the earth, which can hold any.
  List<int> within(Float64List coordinates, int outer, MapReadMeter meter) {
    final ring = rings[outer];
    var turned = 0.0, west = 0.0, east = 0.0;
    var south = 90.0, north = -90.0;
    for (var v = ring.start; v < ring.end; v++) {
      final next = v + 1 < ring.end ? v + 1 : ring.start;
      turned += _eastward(coordinates[2 * v], coordinates[2 * next]);
      west = math.min(west, turned);
      east = math.max(east, turned);
      south = math.min(south, coordinates[2 * v + 1]);
      north = math.max(north, coordinates[2 * v + 1]);
    }
    final isRound = ring.pole != null || turned.abs() > 180 || east - west >= 360;
    final from = _normal((coordinates[2 * ring.start] + west + 540) % 360 - 180);
    final to = from + (east - west);
    final found = <int>[];
    if (isRound) {
      _add(found, outer, -180, 180, -90, 90, meter);
    } else {
      // The sum of an edge's degrees can miss a vertex's own by a little.
      const slack = 1e-9;
      _add(found, outer, from - slack, math.min(180, to + slack), south, north, meter);
      if (to + slack >= 180) _add(found, outer, -180, to - 360 + slack, south, north, meter);
    }
    return found..sort((i, j) => rings[i].x.compareTo(rings[j].x));
  }

  void _add(List<int> found, int outer, double west, double east, double south, double north, MapReadMeter meter) {
    var low = 0, high = _strips.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (_east[middle] < west) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    for (var s = low; s < _strips.length && _west[s] <= east; s++) {
      meter.steps++;
      final strip = _strips[s];
      var first = 0, last = strip.length;
      while (first < last) {
        final middle = (first + last) >> 1;
        if (rings[strip[middle]].y < south) {
          first = middle + 1;
        } else {
          last = middle;
        }
      }
      for (var k = first; k < strip.length && rings[strip[k]].y <= north; k++) {
        meter.steps++;
        final i = strip[k];
        if (i > outer && rings[i].x >= west && rings[i].x <= east) found.add(i);
      }
    }
  }
}

/// The first index in [sorted] whose value is [value] or more.
int _firstFrom(Float64List sorted, double value) {
  var low = 0, high = sorted.length;
  while (low < high) {
    final middle = (low + high) >> 1;
    if (sorted[middle] < value) {
      low = middle + 1;
    } else {
      high = middle;
    }
  }
  return low;
}

/// A longitude from -180 to below 180.
double _normal(double longitude) =>
    longitude >= 180 ? longitude - 360 : (longitude < -180 ? longitude + 360 : longitude);

/// The meridians an edge crosses, the shorter way round. The one at its west end
/// counts and the one at its east end doesn't, so that a meridian through a
/// vertex crosses the ring there once, or not at all.
final class _Span {
  factory _Span(Float64List coordinates, int from, int to) {
    final x1 = coordinates[2 * from], y1 = coordinates[2 * from + 1];
    final x2 = coordinates[2 * to], y2 = coordinates[2 * to + 1];
    final width = _eastward(x1, x2);
    return width >= 0
        ? _Span._(_normal(x1), y1, _normal(x2), y2, width)
        : _Span._(_normal(x2), y2, _normal(x1), y1, -width);
  }

  const _Span._(this._west, this._westLatitude, this._east, this._eastLatitude, this._width);

  final double _west, _westLatitude, _east, _eastLatitude, _width;

  /// As longitudes from -180 to 180: two ranges across the 180° meridian.
  List<(double, double)> get ranges {
    if (_width == 0) return const [];
    return _west < _east ? [(_west, _east)] : [(_west, 180), (-180, _east)];
  }

  bool crosses(double longitude) => ranges.any((range) => longitude >= range.$1 && longitude < range.$2);

  double latitudeAt(double longitude) {
    // To or from a pole an edge runs along the other end's meridian, and passes
    // the rest of them at the pole.
    if (_isPole(_westLatitude)) return _westLatitude;
    if (_isPole(_eastLatitude)) return _eastLatitude;
    final along = longitude < _west ? longitude + 360 - _west : longitude - _west;
    return _westLatitude + along / _width * (_eastLatitude - _westLatitude);
  }
}

/// The meridian halfway along [ring]. A vertex at a pole is written with any
/// longitude, so this is halfway along the widest run of vertices between two of
/// them; without one the ring is a single run.
double _middle(Float64List coordinates, _Ring ring) {
  final count = ring.end - ring.start;
  var first = 0;
  while (first < count && !_isPole(coordinates[2 * (ring.start + first) + 1])) {
    first++;
  }
  if (first == count) first = 0;

  var middle = coordinates[2 * ring.start], widest = -1.0;
  // Of the run so far: its first and last longitude, and how far it goes.
  double? begin;
  var last = 0.0, at = 0.0, west = 0.0, east = 0.0;
  for (var i = 0; i < count; i++) {
    final v = ring.start + (first + i) % count;
    if (_isPole(coordinates[2 * v + 1])) {
      begin = null;
      continue;
    }
    final longitude = coordinates[2 * v];
    if (begin == null) {
      begin = longitude;
      at = west = east = 0;
    } else {
      at += _eastward(last, longitude);
      west = math.min(west, at);
      east = math.max(east, at);
    }
    last = longitude;
    if (east - west > widest) {
      widest = east - west;
      middle = begin + (west + east) / 2;
    }
  }
  return _normal((middle + 540) % 360 - 180);
}

/// Finds a place inside [ring]: the middle of the longest stretch of it on the
/// meridian halfway along it. A vertex wouldn't do, since a hole may touch the
/// outline there.
void _placeInside(Float64List coordinates, _Ring ring) {
  final x = _middle(coordinates, ring);

  final crossings = [
    // The part that holds a pole ends there.
    if (ring.pole == _Pole.south) -90.0,
    if (ring.pole == _Pole.north) 90.0,
  ];
  for (var v = ring.start; v < ring.end; v++) {
    final span = _Span(coordinates, v, v + 1 < ring.end ? v + 1 : ring.start);
    if (span.crosses(x)) crossings.add(span.latitudeAt(x));
  }
  crossings.sort();
  ring
    ..x = x
    ..y = coordinates[2 * ring.start + 1];
  var longest = -1.0;
  for (var i = 0; i + 1 < crossings.length; i += 2) {
    final length = crossings[i + 1] - crossings[i];
    if (length > longest) {
      longest = length;
      ring.y = (crossings[i] + crossings[i + 1]) / 2;
    }
  }
}
