// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'plan_data.dart';
import 'plan_geometry.dart';
import 'plan_items.dart';
import 'plan_limits.dart';
import 'plan_units.dart';

/// What a point was set by. The first six are in the order they win.
enum PlanSnapKind { endpoint, midpoint, perpendicular, wall, grid, angle, typed, none }

/// Everything a point snaps to.
const Set<PlanSnapKind> allSnaps = {
  PlanSnapKind.endpoint,
  PlanSnapKind.midpoint,
  PlanSnapKind.perpendicular,
  PlanSnapKind.wall,
  PlanSnapKind.grid,
  PlanSnapKind.angle,
};

/// The snap radius in logical pixels.
const double pointerSnapRadius = 8;
const double touchSnapRadius = 14;

/// A point and what set it.
final class PlanSnap {
  const PlanSnap(this.point, this.kind, {this.wall});

  final PlanPoint point;
  final PlanSnapKind kind;

  /// The id of the wall it snapped to.
  final String? wall;
}

/// The point [raw] snaps to, or [raw] itself. [radius] is in meters and
/// inclusive. The best kind wins, then the nearest, then the wall id, then x,
/// then y; two of them are never combined. A hidden structure layer has no
/// walls to snap to; a locked one does.
PlanSnap snapPoint(
  PlanData data,
  PlanPoint raw, {
  required double radius,
  PlanPoint? anchor,
  Set<PlanSnapKind> kinds = allSnaps,
  double? grid,
  Set<String> except = const {},
}) {
  _Candidate? best;
  void offer(PlanPoint point, PlanSnapKind kind, [String wall = '']) {
    if (!kinds.contains(kind)) return;
    final distance = point.distanceTo(raw);
    if (!(distance <= radius + _hair)) return;
    final candidate = _Candidate(point, kind, distance, wall);
    if (best == null || candidate.compareTo(best!) < 0) best = candidate;
  }

  if (data.layer(PlanLayer.structure).visible) {
    for (final wall in data.walls) {
      if (except.contains(wall.id) || wall.length == 0) continue;
      offer(wall.a, PlanSnapKind.endpoint, wall.id);
      offer(wall.b, PlanSnapKind.endpoint, wall.id);
      offer(wall.pointAt(wall.length / 2), PlanSnapKind.midpoint, wall.id);
      void foot(PlanPoint of, PlanSnapKind kind) {
        final along = footOf(of, wall.a, wall.b);
        if (along >= 0 && along <= 1) offer(wall.a + (wall.b - wall.a) * along, kind, wall.id);
      }

      foot(raw, PlanSnapKind.wall);
      if (anchor != null && !isOnSegment(anchor, wall.a, wall.b)) foot(anchor, PlanSnapKind.perpendicular);
    }
  }
  final cell = grid ?? data.units.grid;
  offer(PlanPoint(_nearestLine(raw.x, cell), _nearestLine(raw.y, cell)), PlanSnapKind.grid);
  if (anchor != null && raw != anchor) {
    final along = raw - anchor;
    final degrees = math.atan2(along.y, along.x) * 180 / math.pi;
    final nearest = (degrees / 15).roundToDouble() * 15;
    if ((degrees - nearest).abs() <= 5 + _hair) {
      offer(anchor + directionOf(nearest) * along.length, PlanSnapKind.angle);
    }
  }
  return switch (best) {
    null => PlanSnap(raw.normalized, PlanSnapKind.none),
    final best => PlanSnap(best.point.normalized, best.kind, wall: best.wall.isEmpty ? null : best.wall),
  };
}

/// More than the noise of a double, and no more than a step of what is saved.
const double _hair = 1e-9;

/// The grid line nearest to [value], the one away from 0 when two are.
double _nearestLine(double value, double cell) {
  final lines = (value.abs() / cell + 0.5 + _hair).floorToDouble();
  return (value < 0 ? -lines : lines) * cell;
}

final class _Candidate implements Comparable<_Candidate> {
  _Candidate(this.point, this.kind, double distance, this.wall)
    // In whole hairs, so noise doesn't decide between two equal distances.
    : distance = (distance / _hair).roundToDouble();

  final PlanPoint point;
  final PlanSnapKind kind;
  final double distance;
  final String wall;

  @override
  int compareTo(_Candidate other) {
    for (final order in [
      kind.index.compareTo(other.kind.index),
      distance.compareTo(other.distance),
      wall.compareTo(other.wall),
      point.x.compareTo(other.point.x),
      point.y.compareTo(other.point.y),
    ]) {
      if (order != 0) return order;
    }
    return 0;
  }
}

/// A point, or why the typed text gives none.
typedef PlanEntry = ({PlanSnap? snap, PlanRefusalReason? refused});

/// The far end of a line from [anchor] to [snapped], with a typed [length] or
/// [angle] in the place of its own. [raw] is where the pointer is.
///
/// A length alone goes the way of [snapped], or along +x when that is on the
/// anchor; an angle alone goes as far as [raw].
PlanEntry typedPoint(
  PlanSnap snapped, {
  required PlanPoint raw,
  required PlanPoint anchor,
  required PlanUnits units,
  String? length,
  String? angle,
}) {
  if (length == null && angle == null) return (snap: snapped, refused: null);
  final meters = length == null ? raw.distanceTo(anchor) : parseLength(length, units);
  if (meters == null) return (snap: null, refused: PlanRefusalReason.invalidLength);
  final PlanPoint direction;
  if (angle != null) {
    final degrees = parseAngle(angle);
    if (degrees == null) return (snap: null, refused: PlanRefusalReason.invalidAngle);
    direction = directionOf(degrees);
  } else {
    final along = snapped.point - anchor;
    direction = along.length == 0 ? const PlanPoint(1, 0) : along * (1 / along.length);
  }
  return (snap: PlanSnap((anchor + direction * meters).normalized, PlanSnapKind.typed), refused: null);
}

/// The scale two points of an image give. The first is the plan's origin, and
/// an image's y runs down.
final class ImageScale {
  const ImageScale._(this.origin, this.metersPerPixel);

  /// Null when the points are one or [meters] isn't a length above 0.
  static ImageScale? of(PlanPoint first, PlanPoint second, double meters) {
    final scale = meters / first.distanceTo(second);
    return scale.isFinite && scale > 0 ? ImageScale._(first, scale) : null;
  }

  final PlanPoint origin;
  final double metersPerPixel;

  /// Where a point of the image is in the plan.
  PlanPoint toPlan(PlanPoint pixel) => (PlanPoint(pixel.x - origin.x, origin.y - pixel.y) * metersPerPixel).normalized;
}
