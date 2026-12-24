// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Which rings of an area are written as holes. A KML hole lies in its outline,
/// and a file from a stranger can have rings that cross, so what `ringGroups`
/// says, that a ring is in an odd number of others, isn't enough.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'map_limits.dart' show MapReadMeter;

/// Edges compared, over all the areas of a file, after which the rings of the
/// rest aren't sorted.
const int kmlRingSteps = 100000000;

/// Degrees a point may be off an edge and still be on it.
const double _near = 1e-10;

/// Each outline among [parts] with the holes written in it, both in the order of
/// [parts]; null when working it out takes more than [most] steps.
///
/// A ring is a hole only when it lies wholly in an outline and overlaps none of
/// that outline's other holes; every other ring is an outline. So whatever an
/// even and odd count over all the rings fills, some outline covers outside its
/// holes: nothing drawn is missing from the file.
Map<int, List<int>>? kmlPolygons(
  Float64List coordinates,
  Int32List partStarts,
  List<int> parts,
  MapReadMeter meter, {
  int most = kmlRingSteps,
}) {
  final isOverDateLine = _isOverDateLine(coordinates, partStarts, parts);
  final rings = [
    for (final p in parts) _Ring(coordinates, partStarts[p], partStarts[p + 1], p, isOverDateLine: isOverDateLine),
  ];
  // Largest first: a ring is only in one before it.
  final bySize = [...rings]
    ..sort((a, b) {
      final order = b.area.compareTo(a.area);
      return order != 0 ? order : a.part.compareTo(b.part);
    });
  for (var i = 0; i < bySize.length; i++) {
    final ring = bySize[i];
    // The smallest ring round it.
    for (var j = i - 1; j >= 0; j--) {
      final other = bySize[j];
      meter.steps++;
      if (!other.holdsBoxOf(ring)) continue;
      final at = ring.against(other, meter);
      if (!at.isInside || at.isOutside) continue;
      // In a hole it is an outline again.
      if (other.holeOf == null && !other.holes.any((hole) => ring.overlaps(hole, meter))) {
        ring.holeOf = other;
        other.holes.add(ring);
      }
      break;
    }
    if (meter.steps > most) return null;
  }
  return {
    for (final ring in rings)
      if (ring.holeOf == null) ring.part: [for (final hole in ring.holes) hole.part]..sort(),
  };
}

/// Whether an area lies across the date line: all of it is on the far side of
/// the earth from Greenwich, and an edge goes over half way round. KML takes such
/// an edge the short way.
bool _isOverDateLine(Float64List xy, Int32List partStarts, List<int> parts) {
  var isLong = false;
  for (final p in parts) {
    for (var v = partStarts[p]; v < partStarts[p + 1]; v++) {
      if (xy[2 * v].abs() <= 90) return false;
      if (v > partStarts[p] && (xy[2 * v] - xy[2 * v - 2]).abs() > 180) isLong = true;
    }
  }
  return isLong;
}

/// Where the edge of one ring runs, seen from another.
typedef _Against = ({bool isInside, bool isOutside});

enum _Place { inside, outside, edge }

final class _Ring {
  _Ring(this.xy, this.start, this.end, this.part, {required this.isOverDateLine}) {
    var sum = 0.0;
    for (var v = start; v < end; v++) {
      final next = _after(v);
      west = math.min(west, _x(v));
      east = math.max(east, _x(v));
      south = math.min(south, _y(v));
      north = math.max(north, _y(v));
      sum += (_x(next) - _x(v)) * (_y(next) + _y(v));
    }
    area = sum.abs() / 2;
  }

  final Float64List xy;
  final int start, end, part;
  final bool isOverDateLine;
  double west = double.infinity, south = double.infinity, east = -double.infinity, north = -double.infinity;
  late final double area;

  /// The outline this is a hole of, or null.
  _Ring? holeOf;
  final List<_Ring> holes = [];

  int _after(int v) => v + 1 < end ? v + 1 : start;

  double _x(int v) => isOverDateLine && xy[2 * v] < 0 ? xy[2 * v] + 360 : xy[2 * v];
  double _y(int v) => xy[2 * v + 1];

  bool holdsBoxOf(_Ring other) =>
      other.west >= west - _near &&
      other.east <= east + _near &&
      other.south >= south - _near &&
      other.north <= north + _near;

  // The edges by strips from south to north, so that a long outline isn't gone
  // through for every point.
  late final int _count = ((end - start) ~/ 16).clamp(1, 128);
  late final double _height = (north - south) / _count;
  late final List<List<int>> _strips = () {
    final strips = [for (var i = 0; i < _count; i++) <int>[]];
    for (var v = start; v < end; v++) {
      final a = _y(v), b = _y(_after(v));
      for (var i = _stripOf(math.min(a, b) - _near); i <= _stripOf(math.max(a, b) + _near); i++) {
        strips[i].add(v);
      }
    }
    return strips;
  }();

  int _stripOf(double y) => _height > 0 ? ((y - south) / _height).floor().clamp(0, _count - 1) : 0;

  _Place _placeOf(double x, double y, MapReadMeter meter) {
    if (x < west - _near || x > east + _near || y < south - _near || y > north + _near) return _Place.outside;
    var isIn = false;
    for (final v in _strips[_stripOf(y)]) {
      meter.steps++;
      final next = _after(v);
      final ax = _x(v), ay = _y(v), bx = _x(next), by = _y(next);
      if (_isOn(x, y, ax, ay, bx, by)) return _Place.edge;
      if ((ay > y) != (by > y) && x < ax + (y - ay) * (bx - ax) / (by - ay)) isIn = !isIn;
    }
    return isIn ? _Place.inside : _Place.outside;
  }

  /// Whether this ring's edge has parts in [other], and parts outside it. Each
  /// edge is cut where it meets [other], and the middle of each piece placed.
  _Against against(_Ring other, MapReadMeter meter) {
    var isInside = false, isOutside = false;
    final cuts = <double>[];
    for (var v = start; v < end && !(isInside && isOutside); v++) {
      final next = _after(v);
      final ax = _x(v), ay = _y(v), bx = _x(next), by = _y(next);
      final dx = bx - ax, dy = by - ay, length = dx * dx + dy * dy;
      if (length == 0) continue;
      cuts
        ..clear()
        ..add(0)
        ..add(1);
      final low = math.min(ay, by), high = math.max(ay, by);
      if (high >= other.south - _near && low <= other.north + _near) {
        for (var i = other._stripOf(low); i <= other._stripOf(high); i++) {
          for (final w in other._strips[i]) {
            meter.steps++;
            final after = other._after(w);
            final cx = other._x(w), cy = other._y(w);
            if (_isOn(cx, cy, ax, ay, bx, by)) cuts.add(((cx - ax) * dx + (cy - ay) * dy) / length);
            final ex = other._x(after) - cx, ey = other._y(after) - cy;
            final turn = dx * ey - dy * ex;
            if (turn == 0) continue;
            final t = ((cx - ax) * ey - (cy - ay) * ex) / turn;
            final u = ((cx - ax) * dy - (cy - ay) * dx) / turn;
            if (t > 0 && t < 1 && u >= 0 && u <= 1) cuts.add(t);
          }
        }
      }
      cuts.sort();
      for (var i = 0; i + 1 < cuts.length; i++) {
        final t = (cuts[i] + cuts[i + 1]) / 2;
        if ((cuts[i + 1] - cuts[i]) * (cuts[i + 1] - cuts[i]) * length <= 4 * _near * _near) continue;
        switch (other._placeOf(ax + t * dx, ay + t * dy, meter)) {
          case _Place.inside:
            isInside = true;
          case _Place.outside:
            isOutside = true;
          case _Place.edge:
            break;
        }
      }
    }
    return (isInside: isInside, isOutside: isOutside);
  }

  /// Whether the two have ground in common; rings that only touch don't.
  bool overlaps(_Ring other, MapReadMeter meter) {
    meter.steps++;
    if (other.west >= east || other.east <= west || other.south >= north || other.north <= south) return false;
    final mine = against(other, meter);
    if (mine.isInside) return true;
    final theirs = other.against(this, meter);
    // With neither in nor out, both run along the same edge.
    return theirs.isInside || (!mine.isOutside && !theirs.isOutside);
  }
}

/// Whether the point is on the edge from a to b.
bool _isOn(double x, double y, double ax, double ay, double bx, double by) {
  if (x < math.min(ax, bx) - _near || x > math.max(ax, bx) + _near) return false;
  if (y < math.min(ay, by) - _near || y > math.max(ay, by) + _near) return false;
  final dx = bx - ax, dy = by - ay, turn = dx * (y - ay) - dy * (x - ax);
  return turn * turn <= _near * _near * (dx * dx + dy * dy);
}
