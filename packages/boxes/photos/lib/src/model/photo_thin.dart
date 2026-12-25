// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'json_value.dart';
import 'photo_point.dart';
import 'photos_limits.dart';

/// How far a thinned line may be from the drawn one, in screen pixels.
const double thinScreenPixels = 0.75;

/// A freehand line with fewer points, for an outline: its ends stay, and every
/// point of [points] is within [tolerance] photo pixels of the result
/// ([thinScreenPixels] over the zoom). A line that needs over [most] points
/// for that gets a larger tolerance. The points are rounded as they are stored.
List<PhotoPoint> thinLine(List<PhotoPoint> points, {required double tolerance, int most = PhotosLimits.outlinePoints}) {
  assert(most >= 2);
  final drawn = [
    for (final point in points)
      if (point.isFinite) point.rounded,
  ];
  if (drawn.length < 2) return drawn;
  // Each point moved up to half of 0.01 either way before this.
  var within = math.max(tolerance.isFinite ? tolerance - 0.0071 : 0.0, 0.005);
  while (true) {
    final thin = _thin(drawn, within);
    if (thin.length <= most) return thin;
    // Of points too far apart for a double to measure.
    if (!within.isFinite) return [drawn.first, drawn.last];
    within *= 2;
  }
}

/// One pass. From each kept point the line goes on as long as one straight
/// piece passes near every point since: what is left of the directions that do
/// is all it needs to know of them, so a point is looked at twice at most.
List<PhotoPoint> _thin(List<PhotoPoint> points, double within) {
  // Beside the piece and past its end; together within.
  final beside = within * 0.8, past = within * 0.6;
  final kept = [points.first];
  var from = 0, i = 1;
  // The directions left, around [middle]; every one while it is null.
  double? middle;
  var least = 0.0, most = 0.0, farthest = 0.0;
  while (i < points.length) {
    debugWork++;
    final anchor = points[from], point = points[i];
    final distance = anchor.distanceTo(point);
    final direction = math.atan2(point.y - anchor.y, point.x - anchor.x);
    final off = middle == null ? 0.0 : _turn(direction - middle);
    final fits = distance >= farthest - past && (middle == null || off >= least && off <= most);
    if (!fits && i - 1 > from) {
      from = i - 1;
      kept.add(points[from]);
      middle = null;
      farthest = 0;
      continue;
    }
    farthest = math.max(farthest, distance);
    if (distance > beside) {
      final spread = math.asin(beside / distance);
      if (middle == null) {
        middle = direction;
        least = -spread;
        most = spread;
      } else {
        least = math.max(least, off - spread);
        most = math.min(most, off + spread);
      }
    }
    i++;
  }
  if (points.last != kept.last || kept.length == 1) kept.add(points.last);
  return kept;
}

/// [angle] from -pi to pi.
double _turn(double angle) => angle > math.pi
    ? angle - 2 * math.pi
    : angle < -math.pi
    ? angle + 2 * math.pi
    : angle;
