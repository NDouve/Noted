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

/// How many sides of one corner are looked at, and of all of them. The nearest
/// corners come first, each with all of its own.
const int _sidesOfCorner = 256;
const int _mostSides = 4096;

/// How far from a corner its sides are looked at, in logical pixels.
const double _beside = 0.05;

typedef _Candidate = ({int index, double away});

/// A place on a side of the corner [corner] of a batch, close to it.
typedef _Side = ({int corner, double x, double y, double depth});

/// The nearest of [corners] within [radius] logical pixels of [x], [y] that is
/// seen, with its stored coordinates; null when there is none. A corner is seen
/// when one of its own sides is, right beside it. So one that is just behind the
/// outline of something else isn't taken or left by rounding.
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
    final away = view.out[0] * view.out[0] + view.out[1] * view.out[1];
    if (away > radius * radius) continue;
    if (near.length == _mostCorners) {
      if (away >= near.last.away) continue;
      near.removeLast();
    }
    var place = near.length;
    while (place > 0 && near[place - 1].away > away) {
      place--;
    }
    near.insert(place, (index: i, away: away));
  }
  if (near.isEmpty) return null;
  // More than the rounding between surfaces that touch.
  final behind = 1e-6 * boundsOf(mesh, shown: shown)!.diagonal * camera.scale;
  var sidesLeft = _mostSides;
  for (var from = 0; from < near.length && sidesLeft > 0; from += _together) {
    final batch = near.sublist(from, math.min(from + _together, near.length));
    final vertices = [for (final corner in batch) corners.vertices[corner.index]];
    final parts = [for (final corner in batch) corners.parts[corner.index]];
    final (sides, :all) = _sidesOf(mesh, view, vertices, parts, sidesLeft);
    sidesLeft = all ? sidesLeft - sides.length : 0;
    final first = _firstSeen(mesh, view, sides, behind, partIsShown);
    if (first == null) continue;
    return ModelHit(
      point: pointOfVertex(mesh, vertices[first]),
      part: corners.parts[batch[first].index],
      vertex: vertices[first],
    );
  }
  return null;
}

/// The sides at [vertices] that aren't looked at from their edge, each by a
/// place on it, from left to right: of each vertex those in its part of [parts].
/// When there are more than [most], those of the last corners are left out, and
/// `all` is false.
(List<_Side>, {bool all}) _sidesOf(ModelMesh mesh, _Projection view, List<int> vertices, List<int> parts, int most) {
  final cornersOf = <int, Map<int, int>>{};
  for (final (i, vertex) in vertices.indexed) {
    (cornersOf[parts[i]] ??= {})[vertex] = i;
  }
  final counts = List.filled(vertices.length, 0);
  final lowest = vertices.reduce(math.min), highest = vertices.reduce(math.max);
  final sides = <_Side>[], out = view.out;
  for (final MapEntry(key: index, value: cornerOf) in cornersOf.entries) {
    final part = mesh.parts[index];
    final end = 3 * (part.firstTriangle + part.triangles);
    for (var at = 3 * part.firstTriangle; at < end; at++) {
      final vertex = mesh.corners[at];
      if (vertex < lowest || vertex > highest) continue;
      final corner = cornerOf[vertex];
      if (corner == null || counts[corner] == _sidesOfCorner) continue;
      view.project(at ~/ 3);
      if (_isOnEdge(out)) continue;
      counts[corner]++;
      final own = 3 * (at % 3);
      final dx = (out[0] + out[3] + out[6]) / 3 - out[own];
      final dy = (out[1] + out[4] + out[7]) / 3 - out[own + 1];
      final dDepth = (out[2] + out[5] + out[8]) / 3 - out[own + 2];
      final by = math.min(1.0, _beside / math.sqrt(dx * dx + dy * dy));
      sides.add((corner: corner, x: out[own] + by * dx, y: out[own + 1] + by * dy, depth: out[own + 2] + by * dDepth));
    }
  }
  final all = sides.length <= most;
  if (!all) {
    var kept = 0, last = 0;
    while (kept + counts[last] <= most) {
      kept += counts[last++];
    }
    sides.removeWhere((side) => side.corner >= last);
  }
  return (sides..sort((a, b) => a.x.compareTo(b.x)), all: all);
}

/// Whether the triangle [t] is looked at from its edge, but for rounding.
bool _isOnEdge(Float64List t) {
  final ux = t[3] - t[0], uy = t[4] - t[1], uz = t[5] - t[2];
  final vx = t[6] - t[0], vy = t[7] - t[1], vz = t[8] - t[2];
  final x = uy * vz - uz * vy, y = uz * vx - ux * vz, z = ux * vy - uy * vx;
  return z.abs() <= 1e-9 * math.sqrt(x * x + y * y + z * z);
}

/// The first corner with one of its [sides] seen: no triangle is more than
/// [behind] in front of it. Null when all are covered.
int? _firstSeen(ModelMesh mesh, _Projection view, List<_Side> sides, double behind, List<bool> partIsShown) {
  if (sides.isEmpty) return null;
  final covered = List.filled(sides.length, false), out = view.out;
  final low = sides.map((side) => side.y).reduce(math.min), high = sides.map((side) => side.y).reduce(math.max);
  final farthest = sides.map((side) => side.depth).reduce(math.min) + behind;
  for (final (i, part) in mesh.parts.indexed) {
    if (!partIsShown[i]) continue;
    final end = part.firstTriangle + part.triangles;
    for (var triangle = part.firstTriangle; triangle < end; triangle++) {
      // Most triangles are above or below, which is found first.
      if (!view.projectBetween(triangle, low, high)) continue;
      if (out[2] <= farthest && out[5] <= farthest && out[8] <= farthest) continue;
      final left = math.min(out[0], math.min(out[3], out[6])), right = math.max(out[0], math.max(out[3], out[6]));
      if (right < sides.first.x || left > sides.last.x) continue;
      for (var j = _firstFrom(sides, left); j < sides.length && sides[j].x <= right; j++) {
        if (covered[j]) continue;
        final side = sides[j];
        covered[j] = _depthAt(out, side.x, side.y) > side.depth + behind;
      }
    }
  }
  int? first;
  for (var j = 0; j < sides.length; j++) {
    if (!covered[j] && (first == null || sides[j].corner < first)) first = sides[j].corner;
  }
  return first;
}

/// The index of the first of [sides] that isn't left of [x].
int _firstFrom(List<_Side> sides, double x) {
  var from = 0, to = sides.length;
  while (from < to) {
    final middle = (from + to) >> 1;
    if (sides[middle].x < x) {
      from = middle + 1;
    } else {
      to = middle;
    }
  }
  return from;
}

/// The depth of the triangle [t] at [x], [y]; minus infinity beside it.
double _depthAt(Float64List t, double x, double y) {
  final ax = t[0] - x, ay = t[1] - y, bx = t[3] - x, by = t[4] - y, cx = t[6] - x, cy = t[7] - y;
  final a = bx * cy - by * cx, b = cx * ay - cy * ax, c = ax * by - ay * bx;
  final sum = a + b + c;
  if (sum == 0 || !((a >= 0 && b >= 0 && c >= 0) || (a <= 0 && b <= 0 && c <= 0))) return double.negativeInfinity;
  return t[2] + (t[5] - t[2]) * (b / sum) + (t[8] - t[2]) * (c / sum);
}

/// Puts vertices on the view of a camera: right and up from one place on it,
/// and toward the viewer, in logical pixels.
final class _Projection {
  _Projection(ModelMesh mesh, ModelCamera camera, double x, double y)
    : this._(
        mesh.positions,
        mesh.corners,
        camera.center,
        _times(camera.turn.toRight, camera.scale),
        _times(camera.turn.toTop, camera.scale),
        _times(camera.turn.toViewer, camera.scale),
        x - camera.width / 2,
        camera.height / 2 - y,
      );

  _Projection._(
    this._positions,
    this._corners,
    ModelPoint center,
    ModelPoint right,
    ModelPoint up,
    ModelPoint viewer,
    this._x,
    this._y,
  ) : _cx = center.x,
      _cy = center.y,
      _cz = center.z,
      _rx = right.x,
      _ry = right.y,
      _rz = right.z,
      _ux = up.x,
      _uy = up.y,
      _uz = up.z,
      _vx = viewer.x,
      _vy = viewer.y,
      _vz = viewer.z;

  final Float64List _positions;
  final Uint32List _corners;
  final double _cx, _cy, _cz;
  final double _rx, _ry, _rz;
  final double _ux, _uy, _uz;
  final double _vx, _vy, _vz;
  final double _x;
  final double _y;

  /// Right, up and depth of up to three vertices.
  final Float64List out = Float64List(9);

  static ModelPoint _times(ModelPoint axis, double by) => (x: axis.x * by, y: axis.y * by, z: axis.z * by);

  void project(int triangle) {
    projectVertex(_corners[3 * triangle], 0);
    projectVertex(_corners[3 * triangle + 1], 3);
    projectVertex(_corners[3 * triangle + 2], 6);
  }

  void projectVertex(int vertex, int at) {
    final p = _positions;
    final x = p[3 * vertex] - _cx, y = p[3 * vertex + 1] - _cy, z = p[3 * vertex + 2] - _cz;
    out[at] = x * _rx + y * _ry + z * _rz - _x;
    out[at + 1] = x * _ux + y * _uy + z * _uz - _y;
    out[at + 2] = x * _vx + y * _vy + z * _vz;
  }

  /// Whether some of the triangle can be between [low] and [high]. Only then it
  /// is projected.
  bool projectBetween(int triangle, double low, double high) {
    final a = _upOf(_corners[3 * triangle]), b = _upOf(_corners[3 * triangle + 1]);
    final c = _upOf(_corners[3 * triangle + 2]);
    if ((a < low && b < low && c < low) || (a > high && b > high && c > high)) return false;
    project(triangle);
    return true;
  }

  double _upOf(int vertex) {
    final p = _positions;
    return (p[3 * vertex] - _cx) * _ux + (p[3 * vertex + 1] - _cy) * _uy + (p[3 * vertex + 2] - _cz) * _uz - _y;
  }
}
