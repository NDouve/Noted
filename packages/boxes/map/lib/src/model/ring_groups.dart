// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Which rings of an area are holes: the one rule for drawing, clicks, labels,
/// areas and KML.
///
/// A ring is a hole when it lies wholly in an outline and overlaps no other hole
/// there. Every other ring is an outline of its own, so what is filled is all of
/// every outline but its own holes. Rings that only touch don't overlap. An
/// edge takes the shorter way round the earth, and is straight in longitude and
/// latitude.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'map_limits.dart' show MapReadMeter;

/// Degrees within which edges and places are the same, about 0.2 mm on the
/// ground: neighbors whose shared edge differs in the ninth decimal only touch.
const double ringTolerance = 2e-9;

/// Rings and edges looked at, after which no more areas of those that share a
/// meter are sorted.
const int ringSortSteps = 200000000;

/// The steps one area of so many vertices may take of them, so that one made to
/// be costly leaves the rest sorted.
int ringStepsFor(int vertices) => 2000000 + 200 * vertices;

/// What sorting an area's rings found: [isOverlapping] when outlines of it, or
/// rings that would have been holes, have ground in common; [isCrossing] when a
/// ring of it crosses itself.
typedef RingSorting = ({bool isOverlapping, bool isCrossing});

/// Sorts the rings `firstPart` to `endPart`: each one's entry in [groups] becomes
/// the part of the outline it is filled with, its own for an outline.
///
/// Null, with [groups] untouched, when the area takes more than [ringStepsFor]
/// its vertices, or [meter], which counts over as many calls as share it, passes
/// [most]. A ring with a vertex that is no number is its own outline.
RingSorting? ringGroups(
  Float64List coordinates,
  Int32List partStarts,
  int firstPart,
  int endPart,
  Int32List groups,
  MapReadMeter meter, {
  int most = ringSortSteps,
}) {
  final rings = <_Ring>[];
  // Fewer than two rings are in nothing, and needn't be looked at.
  if (endPart - firstPart > 1) {
    for (var part = firstPart; part < endPart; part++) {
      if (_Ring.of(coordinates, partStarts[part], partStarts[part + 1], part) case final ring?) rings.add(ring);
    }
  }
  final limit = _limit(partStarts, firstPart, endPart, meter, most);
  var isCrossing = false;
  for (final ring in rings) {
    final crosses = ring.crossesItself(meter, limit);
    if (crosses == null) return null;
    if (crosses) {
      isCrossing = true;
      // Its lobes take from one another, so what is in it may look larger.
      ring.area = (ring.east - ring.west) * (ring.north - ring.south);
    }
  }
  // Largest first: a ring is only in one before it.
  rings.sort((a, b) {
    final order = b.area.compareTo(a.area);
    return order != 0 ? order : a.part.compareTo(b.part);
  });

  final grid = _Grid(rings);
  var isOverlapping = false;
  // The rings before this one that it overlaps.
  final over = <_Ring>[];
  for (var i = 0; i < rings.length; i++) {
    final ring = rings[i];
    _Ring? round;
    var roundAt = -1;
    over.clear();
    grid.near(i, meter, (j, shift) {
      if (meter.steps > limit) return;
      final other = rings[j];
      final at = ring.against(other, shift, meter, limit);
      if (at.isInside && !at.isOutside) {
        // The smallest ring round it is the last of them.
        if (j > roundAt) {
          round = other;
          roundAt = j;
        }
      } else if (at.isInside || !at.isOutside) {
        // Partly in it, or all along its edge: the same ring again.
        isOverlapping = true;
        over.add(other);
      }
    });
    if (meter.steps > limit) return null;
    // In a hole it is an outline again.
    final outline = round;
    if (outline != null && outline.holeOf == null && !over.any((other) => other.holeOf == outline)) {
      ring.holeOf = outline;
    }
    grid.add(i, meter);
  }

  for (var part = firstPart; part < endPart; part++) {
    groups[part] = part;
  }
  for (final ring in rings) {
    if (ring.holeOf case final outline?) groups[ring.part] = outline.part;
  }
  return (isOverlapping: isOverlapping, isCrossing: isCrossing);
}

/// Whether the ring `part` passes from one side of itself to the other, which
/// leaves it no area. Touching itself at a point, or running back along an edge,
/// isn't that. Null when it takes too long to tell.
bool? ringCrossesItself(
  Float64List coordinates,
  Int32List partStarts,
  int part,
  MapReadMeter meter, {
  int most = ringSortSteps,
}) {
  final ring = _Ring.of(coordinates, partStarts[part], partStarts[part + 1], part);
  return ring == null ? false : ring.crossesItself(meter, _limit(partStarts, part, part + 1, meter, most));
}

int _limit(Int32List partStarts, int firstPart, int endPart, MapReadMeter meter, int most) =>
    math.min(most, meter.steps + ringStepsFor(partStarts[endPart] - partStarts[firstPart]));

/// Where the edge of one ring runs, seen from another.
typedef _Against = ({bool isInside, bool isOutside});

enum _Place { inside, outside, edge }

/// A ring laid flat, its longitudes running on past 180 where an edge does.
final class _Ring {
  _Ring._(this.xy, this.part, {required this.isRound, required this.isClosedByPole}) : count = xy.length ~/ 2 {
    var sum = 0.0;
    for (var v = 0; v < count; v++) {
      final next = _after(v);
      west = math.min(west, xy[2 * v]);
      east = math.max(east, xy[2 * v]);
      south = math.min(south, xy[2 * v + 1]);
      north = math.max(north, xy[2 * v + 1]);
      sum += (xy[2 * next] - xy[2 * v]) * (xy[2 * next + 1] + xy[2 * v + 1]);
    }
    area = sum.abs() / 2;
  }

  /// Null for a part without a vertex or with one that is no number.
  static _Ring? of(Float64List coordinates, int start, int end, int part) {
    if (end <= start) return null;
    final count = end - start;
    double stepFrom(int v) {
      final next = v + 1 < end ? v + 1 : start;
      final step = coordinates[2 * next] - coordinates[2 * v];
      return step > 180 ? step - 360 : (step < -180 ? step + 360 : step);
    }

    var poles = 0;
    for (var v = start; v < end; v++) {
      if (!coordinates[2 * v].isFinite || !coordinates[2 * v + 1].isFinite) return null;
      if (_isPole(coordinates[2 * v + 1])) poles++;
    }
    if (poles == count) return null;
    final xy = Float64List(2 * (count + poles) + 6);
    var used = 0;
    var x = coordinates[2 * start], turned = 0.0;
    var west = x, pole = 0.0, latitudes = 0.0;
    void add(double x, double y) {
      xy[used++] = x;
      xy[used++] = y;
      west = math.min(west, x);
    }

    for (var v = start; v < end; v++) {
      final latitude = coordinates[2 * v + 1], step = stepFrom(v);
      latitudes += latitude;
      // A vertex at a pole is written with any longitude: the edges to and from
      // it run along the other end's meridian, and pass the rest at the pole.
      if (_isPole(latitude)) {
        pole = latitude.sign;
        final before = v > start ? v - 1 : end - 1, after = v + 1 < end ? v + 1 : start;
        if (!_isPole(coordinates[2 * before + 1])) add(x - stepFrom(before), latitude);
        if (!_isPole(coordinates[2 * after + 1])) add(x + step, latitude);
      } else {
        add(x, latitude);
      }
      x += step;
      turned += step;
    }
    // A ring round the earth holds the pole it has a vertex at, else the nearer
    // one: it is closed along that pole.
    final isClosedByPole = turned.abs() > 180;
    if (isClosedByPole) {
      final y = 90.0 * (pole != 0 ? pole : (latitudes < 0 ? -1 : 1));
      final first = xy[0], latitude = xy[1];
      add(first + turned, latitude);
      add(first + turned, y);
      add(first, y);
    }
    var east = west;
    for (var i = 0; i < used; i += 2) {
      east = math.max(east, xy[i]);
    }
    // As wide as the earth: also what runs along a pole and back.
    final isRound = east - west >= 360 - ringTolerance;
    // Its west end from -180 to 180, so that rings are found by place.
    final back = -360.0 * ((west + 180) / 360).floorToDouble();
    if (back != 0) {
      for (var i = 0; i < used; i += 2) {
        xy[i] += back;
      }
    }
    return _Ring._(Float64List.sublistView(xy, 0, used), part, isRound: isRound, isClosedByPole: isClosedByPole);
  }

  /// Whether it was closed with three places of its own, along a pole.
  final bool isClosedByPole;

  final Float64List xy;
  final int count, part;

  /// Round the earth: the same place 360 degrees on is in it too.
  final bool isRound;
  double west = double.infinity, south = double.infinity, east = -double.infinity, north = -double.infinity;
  /// What rings are ordered by.
  late double area;

  /// The outline this is a hole of, or null.
  _Ring? holeOf;

  int _after(int v) => v + 1 < count ? v + 1 : 0;

  // The edges by strips from south to north, so that a long outline isn't gone
  // through for every place.
  late final List<List<int>> _strips = () {
    var strips = (count ~/ 4).clamp(1, 4096);
    // Edges that run far would be in most of them.
    while (strips > 1) {
      var entries = 0;
      _height = (north - south) / strips;
      _count = strips;
      for (var v = 0; v < count; v++) {
        entries += (_stripOf(xy[2 * v + 1]) - _stripOf(xy[2 * _after(v) + 1])).abs() + 1;
      }
      if (entries <= 8 * count) break;
      strips ~/= 4;
    }
    _count = math.max(1, strips);
    _height = (north - south) / _count;
    final lists = [for (var i = 0; i < _count; i++) <int>[]];
    for (var v = 0; v < count; v++) {
      final a = xy[2 * v + 1], b = xy[2 * _after(v) + 1];
      final last = _stripOf(math.max(a, b) + ringTolerance);
      for (var i = _stripOf(math.min(a, b) - ringTolerance); i <= last; i++) {
        lists[i].add(v);
      }
    }
    return lists;
  }();

  int _count = 1;
  double _height = 0;

  int _stripOf(double y) => _height > 0 ? ((y - south) / _height).floor().clamp(0, _count - 1) : 0;

  _Place _placeOf(double x, double y, MapReadMeter meter) {
    if (isRound) x = west + (x - west) % 360;
    if (x < west - ringTolerance || x > east + ringTolerance) return _Place.outside;
    if (y < south - ringTolerance || y > north + ringTolerance) return _Place.outside;
    final strips = _strips;
    var isIn = false;
    for (final v in strips[_stripOf(y)]) {
      meter.steps++;
      final next = _after(v);
      final ax = xy[2 * v], ay = xy[2 * v + 1], bx = xy[2 * next], by = xy[2 * next + 1];
      if (_isOn(x, y, ax, ay, bx, by)) return _Place.edge;
      if ((ay > y) != (by > y) && x < ax + (y - ay) * (bx - ax) / (by - ay)) isIn = !isIn;
    }
    return isIn ? _Place.inside : _Place.outside;
  }

  /// Whether this ring's edge has parts in [other], and parts outside it. Each
  /// edge is cut where it meets [other], and the middle of each piece placed.
  /// [shift] degrees east brings this ring to where [other] is.
  _Against against(_Ring other, double shift, MapReadMeter meter, int limit) {
    var isInside = false, isOutside = false;
    final strips = other._strips;
    final cuts = <double>[];
    for (var v = 0; v < count && !(isInside && isOutside) && meter.steps <= limit; v++) {
      meter.steps++;
      final next = _after(v);
      final ax = xy[2 * v] + shift, ay = xy[2 * v + 1], bx = xy[2 * next] + shift, by = xy[2 * next + 1];
      final dx = bx - ax, dy = by - ay, length = dx * dx + dy * dy;
      if (length == 0) continue;
      cuts
        ..clear()
        ..add(0)
        ..add(1);
      final low = math.min(ay, by), high = math.max(ay, by);
      if (high >= other.south - ringTolerance && low <= other.north + ringTolerance) {
        final first = other._stripOf(low - ringTolerance), last = other._stripOf(high + ringTolerance);
        // A ring round the earth is met 360 degrees on too.
        for (var on = other.isRound ? -360.0 : 0.0; on <= (other.isRound ? 360 : 0); on += 360) {
          final fromX = ax + on, toX = bx + on;
          final left = math.min(fromX, toX) - ringTolerance, right = math.max(fromX, toX) + ringTolerance;
          for (var i = first; i <= last; i++) {
            for (final w in strips[i]) {
              meter.steps++;
              final after = other._after(w);
              final cx = other.xy[2 * w], cy = other.xy[2 * w + 1];
              final ex = other.xy[2 * after] - cx, ey = other.xy[2 * after + 1] - cy;
              if (math.max(cx, cx + ex) < left || math.min(cx, cx + ex) > right) continue;
              if (_isOn(cx, cy, fromX, ay, toX, by)) cuts.add(((cx - fromX) * dx + (cy - ay) * dy) / length);
              final turn = dx * ey - dy * ex;
              if (turn == 0) continue;
              final t = ((cx - fromX) * ey - (cy - ay) * ex) / turn;
              final u = ((cx - fromX) * dy - (cy - ay) * dx) / turn;
              if (t > 0 && t < 1 && u >= 0 && u <= 1) cuts.add(t);
            }
          }
        }
      }
      cuts.sort();
      // An edge can be cut thousands of times, and each piece is placed.
      for (var i = 0; i + 1 < cuts.length && meter.steps <= limit; i++) {
        final piece = cuts[i + 1] - cuts[i];
        // Too short to be anywhere but where its ends are.
        if (piece * piece * length <= 4 * ringTolerance * ringTolerance) continue;
        final t = (cuts[i] + cuts[i + 1]) / 2;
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

  /// See [ringCrossesItself]. Where edges meet, it is crossed when the ring goes
  /// round some ground twice, or round some one way and other ground the other:
  /// an edge over one run twice changes nothing. Null past [limit] steps.
  bool? crossesItself(MapReadMeter meter, int limit) {
    // A ring closed along a pole is the path between its two ends.
    final places = isClosedByPole ? count - 2 : count;
    final from = <int>[];
    // The number of the edge that starts at each place, or -1.
    final edgeAt = Int32List(count)..fillRange(0, count, -1);
    for (var v = 0; v < (isClosedByPole ? places - 1 : places); v++) {
      final next = _after(v);
      if ((xy[2 * next] - xy[2 * v]).abs() <= ringTolerance &&
          (xy[2 * next + 1] - xy[2 * v + 1]).abs() <= ringTolerance) {
        continue;
      }
      edgeAt[v] = from.length;
      from.add(v);
    }
    if (from.length < 3) return false;

    double west(int v) => math.min(xy[2 * v], xy[2 * _after(v)]);
    double east(int v) => math.max(xy[2 * v], xy[2 * _after(v)]);
    double south(int v) => math.min(xy[2 * v + 1], xy[2 * _after(v) + 1]);

    final met = _Meetings(from.length);
    // Each strip swept from west to east, so only edges near one another meet.
    for (final (at, strip) in _strips.indexed) {
      final here = [
        for (final v in strip)
          if (edgeAt[v] >= 0) v,
      ]..sort((a, b) => west(a).compareTo(west(b)));
      meter.steps += here.length;
      for (var i = 0; i < here.length; i++) {
        final v = here[i], end = east(v) + ringTolerance;
        for (var j = i + 1; j < here.length && west(here[j]) <= end; j++) {
          if (++meter.steps > limit) return null;
          final w = here[j];
          // Once: in the first strip that holds both.
          if (_stripOf(math.max(south(v), south(w)) - ringTolerance) != at) continue;
          if (_meet(from, edgeAt[v], edgeAt[w], met, meter)) return true;
          if (met.isFull) return null;
        }
        if (meter.steps > limit) return null;
      }
    }
    if (!met.isAny || isClosedByPole) return false;

    var isLeft = false, isRight = false;
    var order = Int32List(16);
    for (var e = 0; e < from.length; e++) {
      if (met.last[e] == _Meetings.apart) continue;
      var n = 0;
      for (var i = met.last[e]; i >= 0; i = met.before[i]) {
        if (n == order.length) order = Int32List(2 * n)..setAll(0, order);
        order[n++] = i;
      }
      Int32List.sublistView(order, 0, n).sort((a, b) => met.at[a].compareTo(met.at[b]));
      meter.steps += n + 2;
      final v = from[e], next = _after(v);
      final ax = xy[2 * v], ay = xy[2 * v + 1], dx = xy[2 * next] - ax, dy = xy[2 * next + 1] - ay;
      final length = math.sqrt(dx * dx + dy * dy);
      var times = met.times[e], passed = 0;
      var stop = 0.0;
      // The pieces between one cut and the next.
      for (var i = 0; i <= n; i++) {
        final start = stop;
        stop = i < n ? met.at[order[i]] : 1;
        if ((stop - start) * length <= 2 * ringTolerance) continue;
        final t = (start + stop) / 2;
        while (passed < n && met.at[order[passed]] < t) {
          times += met.way[order[passed++]];
        }
        // Run as often back as out: the same ground on both sides of it, which
        // the edges round that ground tell.
        if (times == 0) continue;
        // Just beside the middle of the piece, on each side.
        for (final side in const [-4.0, 4.0]) {
          final turns = _turnsAround(
            ax + t * dx - side * ringTolerance * dy / length,
            ay + t * dy + side * ringTolerance * dx / length,
            meter,
          );
          if (meter.steps > limit) return null;
          if (turns == null) continue;
          if (turns > 1 || turns < -1) return true;
          isLeft = isLeft || turns == 1;
          isRight = isRight || turns == -1;
        }
        if (isLeft && isRight) return true;
      }
    }
    return false;
  }

  /// What two edges that meet count as.
  static const int _meetingSteps = 100;

  /// Notes in [met] where edges [e] and [f] of [from] meet, and where one runs
  /// along the other. Whether that settles it: two that cross, in a ring whose
  /// turns can't be counted.
  bool _meet(List<int> from, int e, int f, _Meetings met, MapReadMeter meter) {
    final a = from[e], b = _after(a), c = from[f], d = _after(c);
    final ax = xy[2 * a], ay = xy[2 * a + 1], bx = xy[2 * b], by = xy[2 * b + 1];
    final cx = xy[2 * c], cy = xy[2 * c + 1], dx = xy[2 * d], dy = xy[2 * d + 1];
    if (math.max(ax, bx) < math.min(cx, dx) - ringTolerance ||
        math.min(ax, bx) > math.max(cx, dx) + ringTolerance ||
        math.max(ay, by) < math.min(cy, dy) - ringTolerance ||
        math.min(ay, by) > math.max(cy, dy) + ringTolerance) {
      return false;
    }
    // Neighbors share a place, which is no meeting.
    final isNext = f == (e + 1) % from.length, isLast = e == (f + 1) % from.length;
    if (!isNext && !isLast) {
      final first = _sideOf(cx, cy, ax, ay, bx, by), second = _sideOf(dx, dy, ax, ay, bx, by);
      final third = _sideOf(ax, ay, cx, cy, dx, dy), fourth = _sideOf(bx, by, cx, cy, dx, dy);
      if (first * second < 0 && third * fourth < 0) {
        if (isClosedByPole) return true;
        final rx = bx - ax, ry = by - ay, sx = dx - cx, sy = dy - cy, turn = rx * sy - ry * sx;
        met
          ..meet(e)
          ..meet(f)
          ..cut(e, ((cx - ax) * sy - (cy - ay) * sx) / turn)
          ..cut(f, ((cx - ax) * ry - (cy - ay) * rx) / turn);
        meter.steps += _meetingSteps;
        return false;
      }
    }
    var isMet = false;
    void note(double x, double y, int on, int of, double px, double py, double qx, double qy) {
      if (!_isOn(x, y, px, py, qx, qy)) return;
      final rx = qx - px, ry = qy - py, length = rx * rx + ry * ry;
      final t = ((x - px) * rx + (y - py) * ry) / length;
      met
        ..meet(on)
        ..meet(of);
      // At an end of the edge it cuts nothing off.
      if (math.min(t, 1 - t) * math.sqrt(length) > 2 * ringTolerance) met.cut(on, t);
      isMet = true;
    }

    if (!isLast) note(dx, dy, e, f, ax, ay, bx, by);
    if (!isNext) note(cx, cy, e, f, ax, ay, bx, by);
    if (!isLast) note(ax, ay, f, e, cx, cy, dx, dy);
    if (!isNext) note(bx, by, f, e, cx, cy, dx, dy);

    // The part of the edge from p to q that the one from r to s runs along.
    void along(int on, double px, double py, double qx, double qy, double rx, double ry, double sx, double sy) {
      if (_sideOf(rx, ry, px, py, qx, qy) != 0 || _sideOf(sx, sy, px, py, qx, qy) != 0) return;
      final ux = qx - px, uy = qy - py, length = ux * ux + uy * uy;
      final r = ((rx - px) * ux + (ry - py) * uy) / length, s = ((sx - px) * ux + (sy - py) * uy) / length;
      final start = math.max(0.0, math.min(r, s)), stop = math.min(1.0, math.max(r, s));
      if ((stop - start) * math.sqrt(length) <= 2 * ringTolerance) return;
      final way = s > r ? 1 : -1;
      met.meet(on);
      // A run from end to end, which each half of a retraced path is, takes no
      // room.
      if (start * math.sqrt(length) <= 2 * ringTolerance) {
        met.times[on] += way;
      } else {
        met.cut(on, start, way);
      }
      if ((1 - stop) * math.sqrt(length) > 2 * ringTolerance) met.cut(on, stop, -way);
      isMet = true;
    }

    along(e, ax, ay, bx, by, cx, cy, dx, dy);
    along(f, cx, cy, dx, dy, ax, ay, bx, by);
    if (isMet) meter.steps += _meetingSteps;
    return false;
  }

  /// How often the ring goes round the place, one way less the other; null on
  /// its edge.
  int? _turnsAround(double x, double y, MapReadMeter meter) {
    if (x < west - ringTolerance || x > east + ringTolerance) return 0;
    if (y < south - ringTolerance || y > north + ringTolerance) return 0;
    final strips = _strips;
    var turns = 0;
    for (final v in strips[_stripOf(y)]) {
      meter.steps++;
      final next = _after(v);
      final ax = xy[2 * v], ay = xy[2 * v + 1], bx = xy[2 * next], by = xy[2 * next + 1];
      if (_isOn(x, y, ax, ay, bx, by)) return null;
      if ((ay > y) != (by > y) && x < ax + (y - ay) * (bx - ax) / (by - ay)) turns += by > y ? 1 : -1;
    }
    return turns;
  }
}

/// Where the edges of a ring meet others, in typed lists that a phone can hold:
/// for each edge, the places between its ends where it is cut.
final class _Meetings {
  _Meetings(int edges)
    : last = Int32List(edges)..fillRange(0, edges, apart),
      times = Int32List(edges)..fillRange(0, edges, 1);

  /// In [last]: the edge meets no other; or meets one, and nothing cuts it.
  static const int apart = -2, _whole = -1;

  /// The most cuts held, about 15 MB; past it the ring is too complex.
  static const int most = 1 << 20;

  /// The cut last noted of each edge, else [apart] or [_whole].
  final Int32List last;

  /// How often the ring runs each edge at its start, one way less the other.
  final Int32List times;

  /// Of each cut: where on its edge, how much [times] changes there, and the
  /// cut of the same edge noted before it, or negative.
  Float64List at = Float64List(16);
  Int8List way = Int8List(16);
  Int32List before = Int32List(16);

  int _cuts = 0;
  bool isAny = false;
  bool isFull = false;

  void meet(int e) {
    if (last[e] == apart) last[e] = _whole;
    isAny = true;
  }

  /// Cuts edge [e], which [meet] has had, at [t].
  void cut(int e, double t, [int by = 0]) {
    if (_cuts == most) {
      isFull = true;
      return;
    }
    if (_cuts == at.length) {
      at = Float64List(2 * _cuts)..setAll(0, at);
      way = Int8List(2 * _cuts)..setAll(0, way);
      before = Int32List(2 * _cuts)..setAll(0, before);
    }
    at[_cuts] = t;
    way[_cuts] = by;
    before[_cuts] = last[e];
    last[e] = _cuts++;
  }
}

/// 1 or -1 by the side of the line from a to b the place is on, 0 within the
/// tolerance of it.
int _sideOf(double x, double y, double ax, double ay, double bx, double by) {
  final dx = bx - ax, dy = by - ay, turn = dx * (y - ay) - dy * (x - ax);
  if (turn * turn <= ringTolerance * ringTolerance * (dx * dx + dy * dy)) return 0;
  return turn > 0 ? 1 : -1;
}

bool _isPole(double latitude) => latitude.abs() >= 90 - 1e-9;

/// Whether the place is on the edge from a to b.
bool _isOn(double x, double y, double ax, double ay, double bx, double by) {
  if (x < math.min(ax, bx) - ringTolerance || x > math.max(ax, bx) + ringTolerance) return false;
  if (y < math.min(ay, by) - ringTolerance || y > math.max(ay, by) + ringTolerance) return false;
  final dx = bx - ax, dy = by - ay, turn = dx * (y - ay) - dy * (x - ax);
  return turn * turn <= ringTolerance * ringTolerance * (dx * dx + dy * dy);
}

/// The rings already looked at, by place: grids of ever larger cells, each ring
/// in the one whose cells are at least as large as it, so in four cells at most.
final class _Grid {
  _Grid(this.rings) : _seen = Int32List(rings.length);

  final List<_Ring> rings;
  final Int32List _seen;

  /// By the cells' size, as a power of two of degrees.
  final Map<int, Map<int, List<int>>> _levels = {};
  final Map<int, List<int>> _all = {};

  /// Cells of about 2 m, under which all rings are alike; and of 1,024 degrees.
  static const int _finest = -16, _coarsest = 10;

  static double _size(int level) => level < 0 ? 1 / (1 << -level) : (1 << level).toDouble();

  static int _key(int column, int row) => (column + 0x4000000) * 0x2000000 + row + 0x1000000;

  void add(int i, MapReadMeter meter) {
    final ring = rings[i];
    final extent = math.max(ring.east - ring.west, ring.north - ring.south);
    var level = _finest;
    while (level < _coarsest && _size(level) < extent) {
      level++;
    }
    final size = _size(level), cells = _levels.putIfAbsent(level, () => {});
    for (var column = (ring.west / size).floor(); column <= (ring.east / size).floor(); column++) {
      for (var row = (ring.south / size).floor(); row <= (ring.north / size).floor(); row++) {
        cells.putIfAbsent(_key(column, row), () => []).add(i);
      }
    }
    _all.putIfAbsent(level, () => []).add(i);
  }

  /// Visits each ring added whose box has ground in common with ring [i]'s, once,
  /// with the degrees east that bring ring [i] to it.
  void near(int i, MapReadMeter meter, void Function(int j, double shift) visit) {
    final ring = rings[i];
    void look(int j) {
      meter.steps++;
      if (_seen[j] == i + 1) return;
      final other = rings[j];
      final height = math.min(ring.north, other.north) - math.max(ring.south, other.south);
      if (height <= ringTolerance) return;
      // Round the earth, two can meet more than one way: the widest counts.
      var widest = ringTolerance, shift = 0.0;
      for (var turn = -360.0; turn <= 360; turn += 360) {
        final width = math.min(ring.east + turn, other.east) - math.max(ring.west + turn, other.west);
        if (width > widest) {
          widest = width;
          shift = turn;
        }
      }
      if (widest <= ringTolerance) return;
      _seen[j] = i + 1;
      visit(j, shift);
    }

    for (final MapEntry(key: level, value: cells) in _levels.entries) {
      final size = _size(level), all = _all[level]!;
      final rows = (ring.north / size).floor() - (ring.south / size).floor() + 1;
      final columns = (ring.east / size).floor() - (ring.west / size).floor() + 1;
      // A large ring over small cells: going through the rings is less.
      if (3 * rows * columns > all.length) {
        all.forEach(look);
        continue;
      }
      for (var turn = -360.0; turn <= 360; turn += 360) {
        final first = ((ring.west + turn) / size).floor(), last = ((ring.east + turn) / size).floor();
        // Nothing lies wholly there.
        if ((last + 1) * size <= -180 || first * size >= 540) continue;
        for (var column = first; column <= last; column++) {
          for (var row = (ring.south / size).floor(); row <= (ring.north / size).floor(); row++) {
            meter.steps++;
            cells[_key(column, row)]?.forEach(look);
          }
        }
      }
    }
  }
}
