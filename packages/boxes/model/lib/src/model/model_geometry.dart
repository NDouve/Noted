// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'model_mesh.dart';

/// A place in the model, in the file's own unit and axes.
typedef ModelPoint = ({double x, double y, double z});

/// The box around a model or some of its parts.
final class ModelBounds {
  const ModelBounds(this.min, this.max);

  final ModelPoint min;
  final ModelPoint max;

  /// Along X, Y and Z.
  double get width => max.x - min.x;
  double get depth => max.y - min.y;
  double get height => max.z - min.z;

  ModelPoint get center => (x: min.x + width / 2, y: min.y + depth / 2, z: min.z + height / 2);
  double get diagonal => math.sqrt(width * width + depth * depth + height * height);

  @override
  bool operator ==(Object other) => other is ModelBounds && other.min == min && other.max == max;

  @override
  int get hashCode => Object.hash(min, max);

  @override
  String toString() => 'ModelBounds($min, $max)';
}

/// The bounds of each part of a mesh, found once: a mesh never changes, and a
/// snap needs them at every move of the pointer.
final Expando<List<ModelBounds>> _partBounds = Expando();

/// The bounds of the triangles of the parts whose keys are in [shown], or of
/// all without it. Null when there are none.
ModelBounds? boundsOf(ModelMesh mesh, {Set<String>? shown}) {
  final each = _partBounds[mesh] ??= [for (final part in mesh.parts) _boundsOfPart(mesh, part)];
  ModelBounds? all;
  for (final (i, part) in mesh.parts.indexed) {
    if (shown != null && !shown.contains(part.key)) continue;
    all = all == null ? each[i] : _around(all, each[i]);
  }
  return all;
}

ModelBounds _around(ModelBounds a, ModelBounds b) => ModelBounds(
  (x: math.min(a.min.x, b.min.x), y: math.min(a.min.y, b.min.y), z: math.min(a.min.z, b.min.z)),
  (x: math.max(a.max.x, b.max.x), y: math.max(a.max.y, b.max.y), z: math.max(a.max.z, b.max.z)),
);

ModelBounds _boundsOfPart(ModelMesh mesh, ModelPart part) {
  final positions = mesh.positions, corners = mesh.corners;
  var minX = double.infinity, minY = double.infinity, minZ = double.infinity;
  var maxX = double.negativeInfinity, maxY = double.negativeInfinity, maxZ = double.negativeInfinity;
  final end = 3 * (part.firstTriangle + part.triangles);
  for (var i = 3 * part.firstTriangle; i < end; i++) {
    final at = 3 * corners[i];
    final x = positions[at], y = positions[at + 1], z = positions[at + 2];
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
    if (z < minZ) minZ = z;
    if (z > maxZ) maxZ = z;
  }
  return ModelBounds((x: minX, y: minY, z: minZ), (x: maxX, y: maxY, z: maxZ));
}

/// The parts of [mesh] whose keys are in [shown], or all without it.
Iterable<ModelPart> shownParts(ModelMesh mesh, Set<String>? shown) =>
    shown == null ? mesh.parts : mesh.parts.where((part) => shown.contains(part.key));

ModelPoint pointOfVertex(ModelMesh mesh, int vertex) =>
    (x: mesh.positions[3 * vertex], y: mesh.positions[3 * vertex + 1], z: mesh.positions[3 * vertex + 2]);

/// The edges of a mesh that are drawn as lines: those with one triangle, with
/// more than two, or with two whose planes meet at 30 degrees or more. Only the
/// triangles of one part count together.
final class SharpEdges {
  const SharpEdges({required this.ends, required this.parts});

  /// Two vertices for each edge. The edges of a part follow each other.
  final Uint32List ends;

  /// The index of each edge's part.
  final Uint32List parts;

  int get length => parts.length;
}

/// The cosine of 30 degrees, and more than the rounding of the numbers in a
/// binary STL makes of it, so that an edge of just 30 degrees is sharp. It is
/// that of 29.99 degrees.
const double _sharp = 0.8660254037844387 + 1e-4;

/// Finds the sharp edges of [mesh]. The work and memory grow only with the
/// number of triangles, whatever the shape: edges are sorted by counting.
SharpEdges sharpEdgesOf(ModelMesh mesh) {
  final corners = mesh.corners;
  // The edge of a corner goes to the next corner of its triangle.
  int next(int corner) => corner % 3 == 2 ? corner - 2 : corner + 1;
  int low(int corner) => math.min(corners[corner], corners[next(corner)]);
  int high(int corner) => math.max(corners[corner], corners[next(corner)]);

  // Sorted by one end, then by the other in the same order.
  final byHigh = _sorted(corners.length, mesh.vertexCount, high, (i) => i);
  final sorted = _sorted(corners.length, mesh.vertexCount, low, (i) => byHigh[i]);

  final partOf = _partsOfTriangles(mesh);
  final ends = Uint32List(2 * sorted.length), parts = Uint32List(sorted.length);
  final a = Float64List(3), b = Float64List(3);
  var count = 0;
  var inOrder = true;
  for (var from = 0, to = 0; from < sorted.length; from = to) {
    final first = sorted[from], from1 = low(first), from2 = high(first), part = partOf[first ~/ 3];
    // Those of one edge are still in the order of their parts.
    bool isSame(int corner) => low(corner) == from1 && high(corner) == from2 && partOf[corner ~/ 3] == part;
    for (to = from + 1; to < sorted.length && isSame(sorted[to]); to++) {}
    if (to - from == 2) {
      final second = sorted[from + 1];
      _normal(mesh, first ~/ 3, a);
      _normal(mesh, second ~/ 3, b);
      // Neighbors that are turned the same way run along their edge in
      // opposite directions.
      final way = corners[first] == corners[second] ? -1 : 1;
      if (way * (a[0] * b[0] + a[1] * b[1] + a[2] * b[2]) > _sharp) continue;
    }
    ends[2 * count] = from1;
    ends[2 * count + 1] = from2;
    if (count > 0 && part < parts[count - 1]) inOrder = false;
    parts[count++] = part;
  }
  if (inOrder) return SharpEdges(ends: ends.sublist(0, 2 * count), parts: parts.sublist(0, count));
  // Only parts that share corners are mixed.
  final byPart = _sorted(count, mesh.parts.length, (i) => parts[i], (i) => i);
  return SharpEdges(
    ends: Uint32List.fromList([
      for (final i in byPart) ...[ends[2 * i], ends[2 * i + 1]],
    ]),
    parts: Uint32List.fromList([for (final i in byPart) parts[i]]),
  );
}

/// The items `itemAt(0)` to `itemAt(length - 1)` by their [key], which is below
/// [keys]; items with one key stay in their order.
Uint32List _sorted(int length, int keys, int Function(int item) key, int Function(int index) itemAt) {
  final starts = Uint32List(keys + 1);
  for (var i = 0; i < length; i++) {
    starts[key(i) + 1]++;
  }
  for (var i = 0; i < keys; i++) {
    starts[i + 1] += starts[i];
  }
  final out = Uint32List(length);
  for (var i = 0; i < length; i++) {
    final item = itemAt(i);
    out[starts[key(item)]++] = item;
  }
  return out;
}

/// The index of the part of each triangle.
Uint32List _partsOfTriangles(ModelMesh mesh) {
  final out = Uint32List(mesh.triangleCount);
  for (final (i, part) in mesh.parts.indexed) {
    out.fillRange(part.firstTriangle, part.firstTriangle + part.triangles, i);
  }
  return out;
}

/// The direction [triangle] faces, of length 1.
void _normal(ModelMesh mesh, int triangle, Float64List out) {
  final p = mesh.positions;
  final a = 3 * mesh.corners[3 * triangle], b = 3 * mesh.corners[3 * triangle + 1];
  final c = 3 * mesh.corners[3 * triangle + 2];
  final ux = p[b] - p[a], uy = p[b + 1] - p[a + 1], uz = p[b + 2] - p[a + 2];
  final vx = p[c] - p[a], vy = p[c + 1] - p[a + 1], vz = p[c + 2] - p[a + 2];
  final x = uy * vz - uz * vy, y = uz * vx - ux * vz, z = ux * vy - uy * vx;
  final length = math.sqrt(x * x + y * y + z * z);
  out[0] = x / length;
  out[1] = y / length;
  out[2] = z / length;
}

/// The sine of the turn below which two edges are in line, about 0.1 degrees:
/// more than the rounding in a file, less than the finest round shape.
const double _inLine = 0.002;

/// The vertices a measurement snaps to. One that parts share is there for each
/// part it is a corner of.
final class SnapCorners {
  const SnapCorners({required this.vertices, required this.parts});

  final Uint32List vertices;

  /// The index of each one's part.
  final Uint32List parts;

  int get length => vertices.length;
}

/// The corners of [mesh], in the order of its parts and then their own: the
/// vertices where three or more of a part's sharp [edges] meet, or two that
/// aren't in line.
SnapCorners snapCornersOf(ModelMesh mesh, SharpEdges edges) {
  final count = Uint32List(mesh.vertexCount);
  // The other ends of the first two edges at each vertex.
  final others = Uint32List(2 * mesh.vertexCount);
  void meet(int vertex, int other) {
    if (count[vertex] < 2) others[2 * vertex + count[vertex]] = other;
    count[vertex]++;
  }

  bool isCorner(int vertex) =>
      count[vertex] > 2 ||
      (count[vertex] == 2 && !_areInLine(mesh, vertex, others[2 * vertex], others[2 * vertex + 1]));
  final vertices = <int>[], parts = <int>[];
  for (var from = 0, to = 0; from < edges.length; from = to) {
    final part = edges.parts[from];
    for (; to < edges.length && edges.parts[to] == part; to++) {
      meet(edges.ends[2 * to], edges.ends[2 * to + 1]);
      meet(edges.ends[2 * to + 1], edges.ends[2 * to]);
    }
    final found = <int>[];
    for (var i = 2 * from; i < 2 * to; i++) {
      final vertex = edges.ends[i];
      if (isCorner(vertex)) found.add(vertex);
      // Looked at, and free for the next part.
      count[vertex] = 0;
    }
    vertices.addAll(found..sort());
    parts.addAll(Iterable.generate(found.length, (_) => part));
  }
  return SnapCorners(vertices: Uint32List.fromList(vertices), parts: Uint32List.fromList(parts));
}

/// Whether the way from [a] over [vertex] to [b] is straight.
bool _areInLine(ModelMesh mesh, int vertex, int a, int b) {
  final p = mesh.positions;
  final ux = p[3 * a] - p[3 * vertex], uy = p[3 * a + 1] - p[3 * vertex + 1], uz = p[3 * a + 2] - p[3 * vertex + 2];
  final vx = p[3 * b] - p[3 * vertex], vy = p[3 * b + 1] - p[3 * vertex + 1], vz = p[3 * b + 2] - p[3 * vertex + 2];
  if (ux * vx + uy * vy + uz * vz >= 0) return false;
  final x = uy * vz - uz * vy, y = uz * vx - ux * vz, z = ux * vy - uy * vx;
  final lengths = math.sqrt(ux * ux + uy * uy + uz * uz) * math.sqrt(vx * vx + vy * vy + vz * vz);
  return math.sqrt(x * x + y * y + z * z) < _inLine * lengths;
}
