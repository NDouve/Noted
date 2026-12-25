// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'model_camera.dart';
import 'model_geometry.dart';
import 'model_mesh.dart';

/// What is under a place on the view.
final class ModelHit {
  const ModelHit({required this.point, required this.part, this.triangle, this.vertex});

  /// On the triangle [triangle], or the exact place of the vertex [vertex].
  final ModelPoint point;

  /// The index of the part.
  final int part;
  final int? triangle;
  final int? vertex;
}

/// The point of the model under [x], [y] on the view of [camera], in logical
/// pixels: of the nearest triangle there, seen from either side. Only the parts
/// whose keys are in [shown] count, or all without it. Null when there is
/// nothing.
ModelHit? pickPoint(ModelMesh mesh, ModelCamera camera, double x, double y, {Set<String>? shown}) {
  final view = _Projection(mesh, camera, x, y), out = view.out;
  var nearest = double.negativeInfinity;
  var found = -1, foundPart = 0;
  var weightB = 0.0, weightC = 0.0;
  for (final (i, part) in mesh.parts.indexed) {
    if (shown != null && !shown.contains(part.key)) continue;
    final end = part.firstTriangle + part.triangles;
    for (var triangle = part.firstTriangle; triangle < end; triangle++) {
      view.project(triangle);
      final ax = out[0], ay = out[1], bx = out[3], by = out[4], cx = out[6], cy = out[7];
      // The place is at 0, 0. Neighbors get the same number for the edge they
      // share, with the other sign, so nothing falls between them.
      final a = bx * cy - by * cx, b = cx * ay - cy * ax, c = ax * by - ay * bx;
      if (!((a >= 0 && b >= 0 && c >= 0) || (a <= 0 && b <= 0 && c <= 0))) continue;
      final sum = a + b + c;
      // Seen from its edge.
      if (sum == 0) continue;
      final depth = out[2] + (out[5] - out[2]) * (b / sum) + (out[8] - out[2]) * (c / sum);
      if (depth <= nearest) continue;
      nearest = depth;
      found = triangle;
      foundPart = i;
      weightB = b / sum;
      weightC = c / sum;
    }
  }
  if (found < 0) return null;
  final a = pointOfVertex(mesh, mesh.corners[3 * found]);
  final b = pointOfVertex(mesh, mesh.corners[3 * found + 1]);
  final c = pointOfVertex(mesh, mesh.corners[3 * found + 2]);
  return ModelHit(
    point: (
      x: a.x + (b.x - a.x) * weightB + (c.x - a.x) * weightC,
      y: a.y + (b.y - a.y) * weightB + (c.y - a.y) * weightC,
      z: a.z + (b.z - a.z) * weightB + (c.z - a.z) * weightC,
    ),
    part: foundPart,
    triangle: found,
  );
}

/// How many corners are looked at together, and at most in all: in a model with
/// more of them under the pointer the user has to come closer.
const int _together = 64;
const int _mostCorners = 512;

/// What is this close to a corner, in logical pixels, covers it: a corner just
/// behind an edge isn't seen beside it by rounding.
const double _beside = 0.01;

typedef _Candidate = ({int index, double away, double x, double y, double depth});

/// The nearest of [corners] within [radius] logical pixels of [x], [y] that no
/// visible triangle covers, with its stored coordinates; null when there is
/// none.
ModelHit? snapToCorner(
  ModelMesh mesh,
  SnapCorners corners,
  ModelCamera camera,
  double x,
  double y, {
  required double radius,
  Set<String>? shown,
}) {
  final partIsShown = [for (final part in mesh.parts) shown == null || shown.contains(part.key)];
  final view = _Projection(mesh, camera, x, y);
  // In order of their distance.
  final near = <_Candidate>[];
  for (var i = 0; i < corners.length; i++) {
    if (!partIsShown[corners.parts[i]]) continue;
    view.projectVertex(corners.vertices[i], 0);
    final cx = view.out[0], cy = view.out[1];
    final away = cx * cx + cy * cy;
    if (away > radius * radius) continue;
    if (near.length == _mostCorners) {
      if (away >= near.last.away) continue;
      near.removeLast();
    }
    var place = near.length;
    while (place > 0 && near[place - 1].away > away) {
      place--;
    }
    near.insert(place, (index: i, away: away, x: cx, y: cy, depth: view.out[2]));
  }
  if (near.isEmpty) return null;
  // More than the rounding of what touches a corner.
  final behind = 1e-6 * boundsOf(mesh, shown: shown)!.diagonal * camera.scale;
  for (var from = 0; from < near.length; from += _together) {
    final batch = near.sublist(from, math.min(from + _together, near.length));
    final covered = _covered(mesh, view, batch, behind, partIsShown);
    final free = covered.indexOf(false);
    if (free < 0) continue;
    final corner = batch[free].index, vertex = corners.vertices[corner];
    return ModelHit(point: pointOfVertex(mesh, vertex), part: corners.parts[corner], vertex: vertex);
  }
  return null;
}

/// Which corners have a triangle more than [behind] in front of them.
List<bool> _covered(ModelMesh mesh, _Projection view, List<_Candidate> corners, double behind, List<bool> partIsShown) {
  final covered = List.filled(corners.length, false), out = view.out;
  final xs = corners.map((corner) => corner.x), ys = corners.map((corner) => corner.y);
  final left = xs.reduce(math.min) - _beside, right = xs.reduce(math.max) + _beside;
  final low = ys.reduce(math.min) - _beside, high = ys.reduce(math.max) + _beside;
  final farthest = corners.map((corner) => corner.depth).reduce(math.min) + behind;
  for (final (i, part) in mesh.parts.indexed) {
    if (!partIsShown[i]) continue;
    final end = part.firstTriangle + part.triangles;
    for (var triangle = part.firstTriangle; triangle < end; triangle++) {
      view.project(triangle);
      if (out[2] <= farthest && out[5] <= farthest && out[8] <= farthest) continue;
      if (out[0] < left && out[3] < left && out[6] < left) continue;
      if (out[0] > right && out[3] > right && out[6] > right) continue;
      if (out[1] < low && out[4] < low && out[7] < low) continue;
      if (out[1] > high && out[4] > high && out[7] > high) continue;
      for (var j = 0; j < corners.length; j++) {
        if (covered[j]) continue;
        final corner = corners[j];
        covered[j] = _depthAt(out, corner.x, corner.y) > corner.depth + behind;
      }
    }
  }
  return covered;
}

/// The depth of the triangle [t] at [x], [y], or of its nearest place when that
/// is at most [_beside] away; minus infinity when it isn't there.
double _depthAt(Float64List t, double x, double y) {
  final ax = t[0] - x, ay = t[1] - y, bx = t[3] - x, by = t[4] - y, cx = t[6] - x, cy = t[7] - y;
  final a = bx * cy - by * cx, b = cx * ay - cy * ax, c = ax * by - ay * bx;
  final sum = a + b + c;
  if (sum != 0 && ((a >= 0 && b >= 0 && c >= 0) || (a <= 0 && b <= 0 && c <= 0))) {
    return t[2] + (t[5] - t[2]) * (b / sum) + (t[8] - t[2]) * (c / sum);
  }
  return math.max(
    _depthOnSide(ax, ay, t[2], bx, by, t[5]),
    math.max(_depthOnSide(bx, by, t[5], cx, cy, t[8]), _depthOnSide(cx, cy, t[8], ax, ay, t[2])),
  );
}

/// The depth of the line from a to b where it is nearest to 0, 0, when that is
/// at most [_beside] away.
double _depthOnSide(double ax, double ay, double aDepth, double bx, double by, double bDepth) {
  final dx = bx - ax, dy = by - ay;
  final length = dx * dx + dy * dy;
  // Looked at along the line: its nearer end is what is seen.
  if (length == 0) return ax * ax + ay * ay <= _beside * _beside ? math.max(aDepth, bDepth) : double.negativeInfinity;
  final along = (-(ax * dx + ay * dy) / length).clamp(0.0, 1.0);
  final x = ax + along * dx, y = ay + along * dy;
  return x * x + y * y <= _beside * _beside ? aDepth + along * (bDepth - aDepth) : double.negativeInfinity;
}

/// Puts vertices on the view of a camera: right and up from one place on it,
/// and toward the viewer, in logical pixels.
final class _Projection {
  _Projection(this._mesh, ModelCamera camera, double x, double y)
    : _center = camera.center,
      _right = _times(camera.turn.toRight, camera.scale),
      _up = _times(camera.turn.toTop, camera.scale),
      _viewer = _times(camera.turn.toViewer, camera.scale),
      _x = x - camera.width / 2,
      _y = camera.height / 2 - y;

  final ModelMesh _mesh;
  final ModelPoint _center;
  final ModelPoint _right;
  final ModelPoint _up;
  final ModelPoint _viewer;
  final double _x;
  final double _y;

  /// Right, up and depth of up to three vertices.
  final Float64List out = Float64List(9);

  static ModelPoint _times(ModelPoint axis, double by) => (x: axis.x * by, y: axis.y * by, z: axis.z * by);

  void project(int triangle) {
    projectVertex(_mesh.corners[3 * triangle], 0);
    projectVertex(_mesh.corners[3 * triangle + 1], 3);
    projectVertex(_mesh.corners[3 * triangle + 2], 6);
  }

  void projectVertex(int vertex, int at) {
    final p = _mesh.positions;
    final x = p[3 * vertex] - _center.x, y = p[3 * vertex + 1] - _center.y, z = p[3 * vertex + 2] - _center.z;
    out[at] = x * _right.x + y * _right.y + z * _right.z - _x;
    out[at + 1] = x * _up.x + y * _up.y + z * _up.z - _y;
    out[at + 2] = x * _viewer.x + y * _viewer.y + z * _viewer.z;
  }
}
