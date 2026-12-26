// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'model_geometry.dart';
import 'model_mesh.dart';
import 'model_raster.dart';

/// The most triangles and lines drawn while a model turns. 30 frames a second
/// leave 33 ms for one. A release build on one core of a 2.1 GHz server draws
/// 100,000 triangles at 800 by 600 pixels in about 16 ms with the other cores
/// busy, which leaves room for a processor half as fast.
const int mostMovingTriangles = 100000;
const int mostMovingEdges = 50000;

/// A model like [shape] with at most [mostTriangles] triangles, for while it
/// turns: corners that are close together become one. The parts keep their
/// places in the list, and none goes missing. Gives [shape] itself when it is
/// small enough.
///
/// A part with few triangles is kept as it is. The others share what is left:
/// their corners are joined where they lie in one cell of a grid, which is as
/// fine as [mostTriangles] allows.
ModelShape lighterShape(ModelShape shape, {int mostTriangles = mostMovingTriangles, int mostEdges = mostMovingEdges}) {
  final mesh = shape.mesh;
  if (mesh.triangleCount <= mostTriangles && shape.edges.length <= mostEdges) return shape;
  if (mostTriangles < _fewest * mesh.parts.length) {
    throw ArgumentError.value(mostTriangles, 'mostTriangles', 'is too few for the parts');
  }
  // Only the lines are too many.
  if (mesh.triangleCount <= mostTriangles) return _Lighter(shape, mostTriangles, mostEdges).capLines();
  final apart = shape.hasVerticesByPart ? shape : _withVerticesByPart(shape);
  return _Lighter(apart, mostTriangles, mostEdges).make();
}

/// Room for the box around a part: what it becomes when it is smaller than a
/// cell.
const int _fewest = 12;

/// The most cells along a side of the grid, so that the number of a cell has 30
/// bits.
const int _mostCells = 1023;

/// [shape] with a copy of each vertex for each part that has it, numbered part
/// by part. The work is that of its triangles and lines, whatever numbers the
/// vertices of a part have.
ModelShape _withVerticesByPart(ModelShape shape) {
  final mesh = shape.mesh, edges = shape.edges;
  final corners = Uint32List(mesh.corners.length), ends = Uint32List(edges.ends.length);
  // For each vertex the last part that had it, plus 1, and its number there;
  // for each new vertex the one it is a copy of.
  final owner = Uint32List(mesh.vertexCount), number = Uint32List(mesh.vertexCount);
  final from = Uint32List(corners.length);
  var count = 0, edge = 0;
  for (final (i, part) in mesh.parts.indexed) {
    final end = 3 * (part.firstTriangle + part.triangles);
    for (var at = 3 * part.firstTriangle; at < end; at++) {
      final vertex = mesh.corners[at];
      if (owner[vertex] != i + 1) {
        owner[vertex] = i + 1;
        number[vertex] = count;
        from[count++] = vertex;
      }
      corners[at] = number[vertex];
    }
    // The ends of a part's lines are corners of its triangles.
    for (; edge < edges.length && edges.parts[edge] == i; edge++) {
      ends[2 * edge] = number[edges.ends[2 * edge]];
      ends[2 * edge + 1] = number[edges.ends[2 * edge + 1]];
    }
  }
  final positions = Float64List(3 * count);
  for (var vertex = 0; vertex < count; vertex++) {
    for (var axis = 0; axis < 3; axis++) {
      positions[3 * vertex + axis] = mesh.positions[3 * from[vertex] + axis];
    }
  }
  return ModelShape(
    ModelMesh(
      format: mesh.format,
      unit: mesh.unit,
      positions: positions,
      corners: corners,
      parts: mesh.parts,
      skipped: mesh.skipped,
      notes: mesh.notes,
    ),
    SharpEdges(ends: ends, parts: edges.parts),
  );
}

/// The most vertices of a lighter mesh: the corners of its triangles, and the
/// ends of lines without one.
const int mostMovingVertices = 3 * mostMovingTriangles + 2 * mostMovingEdges;

/// Joins the corners of a shape whose vertices are numbered part by part.
final class _Lighter {
  _Lighter(ModelShape shape, this._mostTriangles, this._mostEdges)
    : _mesh = shape.mesh,
      _edges = shape.edges,
      _joined = Uint32List(shape.mesh.vertexCount),
      _cells = Uint32List(shape.mesh.vertexCount);

  final ModelMesh _mesh;
  final SharpEdges _edges;
  final int _mostTriangles;
  final int _mostEdges;

  /// The new vertex of each vertex.
  final Uint32List _joined;

  /// The cell of each new vertex; [_whole] of one that is kept as it is.
  final Uint32List _cells;
  static const int _whole = 0xFFFFFFFF;
  int _count = 0;

  /// New vertices by their cell, plus 1; open addressing. An entry of an
  /// earlier part counts as free.
  late Uint32List _table;
  final int _seed = math.Random().nextInt(0x100000000);

  late final ModelBounds _bounds = boundsOf(_mesh)!;

  /// The most triangles of a part that is kept as it is.
  late final int _few = math.max(_fewest, _mostTriangles ~/ (4 * _mesh.parts.length));

  /// The shape with its longest lines.
  ModelShape capLines() {
    for (var vertex = 0; vertex < _joined.length; vertex++) {
      _joined[vertex] = vertex;
    }
    return ModelShape(_mesh, _joinEdges(_mesh.positions));
  }

  ModelShape make() {
    var size = 1024;
    while (size < 2 * _mesh.vertexCount) {
      size *= 2;
    }
    _table = Uint32List(size);
    final cells = _finest();
    _join(cells);
    _table = Uint32List(0);
    final positions = _middles();
    return _build(positions, _joinEdges(positions));
  }

  /// The cells along a side of the grid that leaves most triangles within the
  /// cap, of those tried. Their number mostly grows with the square of the
  /// cells, so the first tries follow that. For a shape where it jumps, the rest
  /// halve what is left. A grid of one cell is always within the cap.
  int _finest() {
    var best = 1, most = 0;
    var low = 1, high = _mostCells + 1;
    var cells = math.sqrt(_mostTriangles / 12).round().clamp(1, _mostCells);
    for (var tries = 0; tries < 12 && high - low > 1; tries++) {
      final triangles = _join(cells);
      if (triangles <= _mostTriangles) {
        low = cells;
        if (triangles > most) {
          best = cells;
          most = triangles;
        }
        if (triangles > 0.85 * _mostTriangles) break;
      } else {
        high = cells;
      }
      final guess = tries < 3
          ? cells * math.sqrt(0.95 * _mostTriangles / math.max(1, triangles))
          : math.sqrt(low * high);
      cells = guess >= high ? high - 1 : (guess <= low + 1 ? low + 1 : guess.toInt());
    }
    return best;
  }

  /// Joins the corners on a grid with [cells] along its longest side, and
  /// counts the triangles that are left.
  int _join(int cells) {
    final corners = _mesh.corners, joined = _joined;
    final step = math.max(_bounds.width, math.max(_bounds.depth, _bounds.height)) / cells;
    _table.fillRange(0, _table.length, 0);
    _count = 0;
    var triangles = 0;
    for (final part in _mesh.parts) {
      final from = 3 * part.firstTriangle, end = from + 3 * part.triangles;
      if (part.triangles <= _few) {
        _keepWhole(from, end);
        triangles += part.triangles;
        continue;
      }
      final partVertex = _count;
      for (var i = from; i < end; i++) {
        joined[corners[i]] = _newVertex(corners[i], partVertex, step, cells);
      }
      var kept = 0;
      for (var i = from; i < end; i += 3) {
        final a = joined[corners[i]], b = joined[corners[i + 1]], c = joined[corners[i + 2]];
        if (a != b && b != c && c != a) kept++;
      }
      triangles += math.max(kept, _fewest);
    }
    return triangles;
  }

  void _keepWhole(int from, int end) {
    final corners = _mesh.corners;
    var low = corners[from], high = low;
    for (var i = from; i < end; i++) {
      low = math.min(low, corners[i]);
      high = math.max(high, corners[i]);
    }
    for (var vertex = low; vertex <= high; vertex++) {
      _joined[vertex] = _count;
      _cells[_count++] = _whole;
    }
  }

  int _newVertex(int vertex, int partVertex, double step, int cells) {
    final p = _mesh.positions, low = _bounds.min;
    final x = _cellAt(p[3 * vertex] - low.x, step, cells);
    final y = _cellAt(p[3 * vertex + 1] - low.y, step, cells);
    final z = _cellAt(p[3 * vertex + 2] - low.z, step, cells);
    final cell = (x << 20) | (y << 10) | z;
    final mask = _table.length - 1;
    for (var slot = _hash(cell) & mask; ; slot = (slot + 1) & mask) {
      final found = _table[slot] - 1;
      if (found < partVertex) {
        _table[slot] = _count + 1;
        _cells[_count] = cell;
        return _count++;
      }
      if (_cells[found] == cell) return found;
    }
  }

  static int _cellAt(double place, double step, int cells) {
    final cell = place / step;
    return cell < cells ? cell.toInt() : cells - 1;
  }

  /// Bob Jenkins' hash of one number (public domain), with additions and
  /// shifts only, which are exact on every platform.
  int _hash(int cell) {
    const m = 0xFFFFFFFF;
    var a = (cell ^ _seed) & m;
    a = (a + 0x7ed55d16 + ((a << 12) & m)) & m;
    a = (a ^ 0xc761c23c ^ (a >>> 19)) & m;
    a = (a + 0x165667b1 + ((a << 5) & m)) & m;
    a = ((a + 0xd3a2646c) & m) ^ ((a << 9) & m);
    a = (a + 0xfd7046c5 + ((a << 3) & m)) & m;
    return (a ^ 0xb55a4f09 ^ (a >>> 16)) & m;
  }

  /// The new shape: only the vertices that are still used, in their order.
  ModelShape _build(Float64List positions, SharpEdges edges) {
    final corners = _mesh.corners;
    var length = 0;
    // The parts that are smaller than a cell get a box, with vertices of its own.
    final boxes = <ModelPart, ModelBounds>{};
    final kept = <int>[];
    for (final part in _mesh.parts) {
      final triangles = _keptOf(part);
      kept.add(triangles);
      length += triangles == 0 ? _fewest : triangles;
      if (triangles == 0) boxes[part] = boundsOf(_mesh, shown: {part.key})!;
    }
    final out = Uint32List(3 * length);
    final parts = <ModelPart>[];
    var triangle = 0, boxVertex = _count;
    for (final (i, part) in _mesh.parts.indexed) {
      final first = triangle;
      if (boxes.containsKey(part)) {
        for (final (j, corner) in _boxCorners.indexed) {
          out[3 * triangle + j] = boxVertex + corner;
        }
        boxVertex += 8;
        triangle += _fewest;
      } else {
        final end = 3 * (part.firstTriangle + part.triangles);
        final isWhole = kept[i] == part.triangles;
        for (var at = 3 * part.firstTriangle; at < end; at += 3) {
          final a = _joined[corners[at]], b = _joined[corners[at + 1]], c = _joined[corners[at + 2]];
          if (!isWhole && (a == b || b == c || c == a)) continue;
          out[3 * triangle] = a;
          out[3 * triangle + 1] = b;
          out[3 * triangle + 2] = c;
          triangle++;
        }
      }
      parts.add(ModelPart(key: part.key, name: part.name, firstTriangle: first, triangles: triangle - first));
    }
    // The number of each vertex among those that are used, plus 1.
    final numbers = Uint32List(boxVertex);
    for (final list in [out, edges.ends]) {
      for (final vertex in list) {
        numbers[vertex] = 1;
      }
    }
    var used = 0;
    for (var vertex = 0; vertex < boxVertex; vertex++) {
      if (numbers[vertex] != 0) numbers[vertex] = ++used;
    }
    final places = Float64List(3 * used);
    for (var vertex = 0; vertex < _count; vertex++) {
      if (numbers[vertex] == 0) continue;
      places.setRange(3 * numbers[vertex] - 3, 3 * numbers[vertex], positions, 3 * vertex);
    }
    var at = 3 * (used - 8 * boxes.length);
    for (final box in boxes.values) {
      for (var corner = 0; corner < 8; corner++) {
        places[at++] = corner & 1 == 0 ? box.min.x : box.max.x;
        places[at++] = corner & 2 == 0 ? box.min.y : box.max.y;
        places[at++] = corner & 4 == 0 ? box.min.z : box.max.z;
      }
    }
    for (final list in [out, edges.ends]) {
      for (var i = 0; i < list.length; i++) {
        list[i] = numbers[list[i]] - 1;
      }
    }
    final mesh = ModelMesh(
      format: _mesh.format,
      unit: _mesh.unit,
      positions: places,
      corners: out,
      parts: parts,
      skipped: _mesh.skipped,
      notes: _mesh.notes,
    );
    return ModelShape(mesh, edges);
  }

  int _keptOf(ModelPart part) {
    final corners = _mesh.corners, end = 3 * (part.firstTriangle + part.triangles);
    var kept = 0;
    for (var i = 3 * part.firstTriangle; i < end; i += 3) {
      final a = _joined[corners[i]], b = _joined[corners[i + 1]], c = _joined[corners[i + 2]];
      if (a != b && b != c && c != a) kept++;
    }
    return kept;
  }

  /// Two triangles for each side; bit 0 of a corner is its place along X, bit 1
  /// along Y, bit 2 along Z.
  static const List<int> _boxCorners = [
    ...[0, 2, 3, 0, 3, 1],
    ...[4, 5, 7, 4, 7, 6],
    ...[0, 1, 5, 0, 5, 4],
    ...[2, 6, 7, 2, 7, 3],
    ...[0, 4, 6, 0, 6, 2],
    ...[1, 3, 7, 1, 7, 5],
  ];

  /// The place of each new vertex: the middle of those it is made of. Where
  /// some of them are on a sharp edge only these count, and where some are
  /// corners of the shape only those, so that edges stay where they are.
  Float64List _middles() {
    final ranks = _ranks(), best = Uint8List(_count), counts = Uint32List(_count);
    final used = Uint8List(_mesh.vertexCount);
    for (final vertex in _mesh.corners) {
      used[vertex] = 1;
    }
    final p = _mesh.positions, out = Float64List(3 * _count);
    for (var vertex = 0; vertex < _mesh.vertexCount; vertex++) {
      if (used[vertex] == 0) continue;
      final to = _joined[vertex];
      if (ranks[vertex] > best[to]) best[to] = ranks[vertex];
    }
    for (var vertex = 0; vertex < _mesh.vertexCount; vertex++) {
      final to = _joined[vertex];
      if (used[vertex] == 0 || ranks[vertex] < best[to]) continue;
      // The mean so far, moved: a sum would lose the last digits.
      final count = ++counts[to];
      for (var axis = 0; axis < 3; axis++) {
        out[3 * to + axis] += (p[3 * vertex + axis] - out[3 * to + axis]) / count;
      }
    }
    return out;
  }

  /// 2 for a corner of the shape, 1 for another vertex on a sharp edge.
  Uint8List _ranks() {
    final ranks = Uint8List(_mesh.vertexCount);
    for (final vertex in _edges.ends) {
      ranks[vertex] = 1;
    }
    final corners = snapCornersOf(_mesh, _edges);
    for (final vertex in corners.vertices) {
      ranks[vertex] = 2;
    }
    return ranks;
  }

  /// The sharp edges between the new vertices at [positions], each once in a
  /// part; the longest when there are too many. Made from the edges of [_mesh], since joining corners
  /// makes edges sharp that weren't.
  SharpEdges _joinEdges(Float64List positions) {
    final ends = Uint32List(_edges.ends.length), parts = Uint32List(_edges.length);
    var size = 1024;
    while (size < 2 * _edges.length) {
      size *= 2;
    }
    final table = Uint32List(size), mask = size - 1;
    var count = 0;
    for (var i = 0; i < _edges.length; i++) {
      final a = _joined[_edges.ends[2 * i]], b = _joined[_edges.ends[2 * i + 1]];
      if (a == b) continue;
      final low = math.min(a, b), high = math.max(a, b), part = _edges.parts[i];
      for (var slot = _hash(_hash(_hash(low) ^ high) ^ part) & mask; ; slot = (slot + 1) & mask) {
        final found = table[slot] - 1;
        if (found >= 0) {
          if (ends[2 * found] == low && ends[2 * found + 1] == high && parts[found] == part) break;
          continue;
        }
        table[slot] = count + 1;
        ends[2 * count] = low;
        ends[2 * count + 1] = high;
        parts[count++] = part;
        break;
      }
    }
    if (count > _mostEdges) count = _keepLongest(positions, ends, parts, count);
    return SharpEdges(ends: ends.sublist(0, 2 * count), parts: parts.sublist(0, count));
  }

  /// Keeps [_mostEdges] of the [count] edges, in their order.
  int _keepLongest(Float64List p, Uint32List ends, Uint32List parts, int count) {
    final lengths = Float64List(count);
    for (var i = 0; i < count; i++) {
      final a = 3 * ends[2 * i], b = 3 * ends[2 * i + 1];
      final x = p[a] - p[b], y = p[a + 1] - p[b + 1], z = p[a + 2] - p[b + 2];
      lengths[i] = x * x + y * y + z * z;
    }
    final sorted = Float64List.fromList(lengths)..sort();
    final least = sorted[count - _mostEdges];
    var kept = 0;
    // First those that are longer, then as many of that length as fit.
    var room = _mostEdges;
    for (var i = 0; i < count; i++) {
      if (lengths[i] > least) room--;
    }
    for (var i = 0; i < count; i++) {
      if (lengths[i] < least || (lengths[i] == least && room-- <= 0)) continue;
      ends[2 * kept] = ends[2 * i];
      ends[2 * kept + 1] = ends[2 * i + 1];
      parts[kept++] = parts[i];
    }
    return kept;
  }
}
