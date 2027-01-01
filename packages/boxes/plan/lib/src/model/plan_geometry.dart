// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

/// Coordinates, offsets and sizes are saved to this step, in meters. 1/64 in is
/// a whole number of them, so every length of a tape measure is exact.
const double planStep = 1 / _stepsPerMeter;
const double _stepsPerMeter = 1000000000;

/// What counts as touching, in meters. It is no step of what is saved: a plan
/// can hold points that are nearer to each other.
const double touchDistance = 0.000001;

/// Points this close are one: [touchDistance], and the noise of a double at the
/// edge of the plan.
const double joinDistance = touchDistance * 1.0001;

/// How far an opening's end may be past what it touches (its wall's end, a wall
/// joint, the next opening). A wall that is turned gets a hair longer or shorter,
/// and its openings keep their offsets.
const double openingSlack = touchDistance * 10;

/// A point of the plan in meters: x to the right, y up.
final class PlanPoint {
  const PlanPoint(this.x, this.y);

  final double x;
  final double y;

  PlanPoint operator +(PlanPoint other) => PlanPoint(x + other.x, y + other.y);
  PlanPoint operator -(PlanPoint other) => PlanPoint(x - other.x, y - other.y);
  PlanPoint operator *(double factor) => PlanPoint(x * factor, y * factor);

  /// Which side of this direction [other] turns to: above 0 is to the left.
  double cross(PlanPoint other) => x * other.y - y * other.x;
  double dot(PlanPoint other) => x * other.x + y * other.y;

  double get length => math.sqrt(x * x + y * y);
  double distanceTo(PlanPoint other) => (this - other).length;

  bool get isFinite => x.isFinite && y.isFinite;

  /// This point at the nearest step.
  PlanPoint get normalized => PlanPoint(normalize(x), normalize(y));

  @override
  bool operator ==(Object other) => other is PlanPoint && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);

  @override
  String toString() => '($x, $y)';
}

/// [value] in meters at the nearest [planStep], half away from zero, and never
/// -0.
double normalize(double value) => _rounded(value, _stepsPerMeter);

/// An angle in degrees, or a share such as an opacity, at the nearest 0.000001.
double normalizeNumber(double value) => _rounded(value, 1000000);

/// [value] at the nearest of [parts] steps in 1.
double _rounded(double value, double parts) {
  final steps = value * parts;
  // From about here on a double has no such step left to round to.
  if (!(steps.abs() < 1e15)) return value;
  final rounded = steps.roundToDouble() / parts;
  return rounded == 0 ? 0 : rounded;
}

/// [degrees] from 0 up to 360, at the nearest 0.000001.
double normalizeAngle(double degrees) {
  final turned = normalizeNumber(degrees % 360);
  return turned >= 360 ? 0 : turned;
}

/// The direction [degrees] counter-clockwise from +x; exact for right angles.
PlanPoint directionOf(double degrees) => switch (degrees % 360) {
  0 => const PlanPoint(1, 0),
  90 => const PlanPoint(0, 1),
  180 => const PlanPoint(-1, 0),
  270 => const PlanPoint(0, -1),
  final turned => PlanPoint(math.cos(turned * math.pi / 180), math.sin(turned * math.pi / 180)),
};

/// How far along the line from [a] to [b] the foot of [p] is: 0 at [a], 1 at
/// [b].
double footOf(PlanPoint p, PlanPoint a, PlanPoint b) {
  final along = b - a;
  final square = along.dot(along);
  return square == 0 ? 0 : (p - a).dot(along) / square;
}

/// The point of the segment from [a] to [b] nearest to [p].
PlanPoint nearestOn(PlanPoint p, PlanPoint a, PlanPoint b) => a + (b - a) * footOf(p, a, b).clamp(0, 1);

/// Whether [p] is on the segment from [a] to [b], its ends included.
bool isOnSegment(PlanPoint p, PlanPoint a, PlanPoint b) => p.distanceTo(nearestOn(p, a, b)) <= joinDistance;

/// Where the line through [a] and [b] meets the line through [c] and [d], or
/// null when they are parallel.
PlanPoint? lineCrossing(PlanPoint a, PlanPoint b, PlanPoint c, PlanPoint d) {
  final along = b - a, other = d - c;
  final turn = along.cross(other);
  if (turn == 0) return null;
  return a + along * ((c - a).cross(other) / turn);
}

/// The area inside [ring], above 0 when it runs counter-clockwise.
double signedArea(List<PlanPoint> ring) {
  // From its first point, so a plan far from the origin loses nothing.
  final origin = ring.first;
  var twice = 0.0;
  for (var i = 1; i + 1 < ring.length; i++) {
    twice += (ring[i] - origin).cross(ring[i + 1] - origin);
  }
  return twice / 2;
}

double ringLength(List<PlanPoint> ring) {
  var length = 0.0;
  for (var i = 0; i < ring.length; i++) {
    length += ring[i].distanceTo(ring[(i + 1) % ring.length]);
  }
  return length;
}

bool ringContains(List<PlanPoint> ring, PlanPoint p) {
  var inside = false;
  for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    final a = ring[i], b = ring[j];
    if ((a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x) inside = !inside;
  }
  return inside;
}

/// A point well inside [ring]: its centroid when that is inside, else the
/// middle of the widest stretch on a few level lines.
PlanPoint pointInside(List<PlanPoint> ring) {
  final origin = ring.first;
  var twice = 0.0, x = 0.0, y = 0.0;
  for (var i = 1; i + 1 < ring.length; i++) {
    final a = ring[i] - origin, b = ring[i + 1] - origin;
    final part = a.cross(b);
    twice += part;
    x += (a.x + b.x) * part;
    y += (a.y + b.y) * part;
  }
  final centroid = twice == 0 ? origin : origin + PlanPoint(x / (3 * twice), y / (3 * twice));
  if (ringContains(ring, centroid)) return centroid;

  final levels = [for (final point in ring) point.y]..sort();
  final gaps = [for (var i = 1; i < levels.length; i++) (levels[i - 1], levels[i])]
    ..sort((a, b) {
      final wider = (b.$2 - b.$1).compareTo(a.$2 - a.$1);
      return wider != 0 ? wider : a.$1.compareTo(b.$1);
    });
  var best = centroid, widest = 0.0;
  for (final (low, high) in gaps.take(8)) {
    final level = (low + high) / 2;
    final meets = <double>[];
    for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
      final a = ring[i], b = ring[j];
      if ((a.y > level) != (b.y > level)) meets.add((b.x - a.x) * (level - a.y) / (b.y - a.y) + a.x);
    }
    meets.sort();
    for (var i = 0; i + 1 < meets.length; i += 2) {
      if (meets[i + 1] - meets[i] <= widest) continue;
      widest = meets[i + 1] - meets[i];
      best = PlanPoint((meets[i] + meets[i + 1]) / 2, level);
    }
  }
  return best;
}

/// How many ids were compared, for the tests that count work.
int debugIdComparisons = 0;

/// Where in the cyclic list [ids] the rotation that comes first starts. A file
/// can hold any list, so this is linear for one that repeats itself too.
int leastRotationStart(List<String> ids) {
  final count = ids.length;
  var one = 0, two = 1, same = 0;
  while (one < count && two < count && same < count) {
    debugIdComparisons++;
    final order = ids[(one + same) % count].compareTo(ids[(two + same) % count]);
    if (order == 0) {
      same++;
      continue;
    }
    // No start in the part that was the same can come first either.
    if (order > 0) {
      one += same + 1;
    } else {
      two += same + 1;
    }
    if (one == two) two++;
    same = 0;
  }
  return math.min(one, two);
}

/// The rotation of the cyclic list [ids] that comes first.
List<String> leastRotation(List<String> ids) {
  final start = leastRotationStart(ids);
  return List.unmodifiable([...ids.skip(start), ...ids.take(start)]);
}
