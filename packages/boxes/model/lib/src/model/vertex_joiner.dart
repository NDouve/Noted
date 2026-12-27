// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:noted_core/foreign_files.dart' show ImportException;

import 'model_file_unit.dart';
import 'model_limits.dart';
import 'model_mesh.dart';
import 'model_read_meter.dart';
import 'model_words.dart';
import 'number_buffers.dart';

/// The farthest a corner may be from zero on an axis: the largest number a
/// binary STL can write. Areas and lengths of such numbers are still finite.
const double farthestCorner = 3.4028234663852886e38;

/// Builds a mesh, triangle by triangle and part by part: joins the corners of a
/// part, or of parts that share theirs, that are at the same place, and leaves
/// out triangles without an area.
/// The caps on triangles are the reader's to check; the one on corners is
/// checked here.
final class VertexJoiner {
  VertexJoiner(this._limits, this._meter)
    : _positions = DoubleBuffer(_meter),
      _corners = IndexBuffer(_meter),
      _seed = math.Random().nextInt(0x100000000);

  final ModelLimits _limits;
  final ModelReadMeter? _meter;
  final DoubleBuffer _positions;
  final IndexBuffer _corners;
  final List<ModelPart> _parts = [];
  int _skipped = 0;

  /// The nine coordinates of the next triangle, for [addTriangle].
  final Float64List triangle = Float64List(9);

  /// Vertices by their place, plus 1; open addressing. An entry of an earlier
  /// part, at or below [_partVertex], counts as free, so that beginning a part
  /// costs nothing. Parts that share their corners begin at the same one.
  Uint32List _table = Uint32List(1024);
  int _partVertex = 0;
  int _partTriangle = 0;

  /// Different each time, so that no file can be made to fill one place.
  final int _seed;

  /// The entries looked at to find or place a corner, for tests.
  int probes = 0;

  int get partCount => _parts.length;

  /// Adds [triangle], which is changed. Refuses the file for a corner too far
  /// away to calculate with.
  void addTriangle() {
    _meter?.steps++;
    final t = triangle;
    var largest = 0.0;
    for (var i = 0; i < 9; i++) {
      final size = t[i].abs();
      // Also true for NaN.
      if (!(size <= farthestCorner)) throw const ImportException('has a corner too far away to be shown');
      if (size > largest) largest = size;
      // -0 becomes 0.
      t[i] += 0.0;
    }
    if (_isFlat(t, largest)) {
      _skipped++;
      return;
    }
    _corners.add3(_vertex(t[0], t[1], t[2]), _vertex(t[3], t[4], t[5]), _vertex(t[6], t[7], t[8]));
  }

  /// Ends the part of the triangles added since the last one. A part without
  /// any isn't kept; the result says whether it was. An empty [name] becomes
  /// "Part n". With [sharesNext] the next part shares the corners of this one.
  bool endPart(String key, String name, {bool sharesNext = false}) {
    if (!sharesNext) _partVertex = _positions.length ~/ 3;
    final triangles = _corners.length ~/ 3 - _partTriangle;
    if (triangles == 0) return false;
    if (_parts.length == ModelLimits.parts) throw tooManyParts();
    _parts.add(
      ModelPart(
        key: key,
        name: name.isEmpty ? 'Part ${_parts.length + 1}' : name,
        firstTriangle: _partTriangle,
        triangles: triangles,
      ),
    );
    _partTriangle += triangles;
    return true;
  }

  ModelMesh finish(ModelFormat format, ModelFileUnit? unit, Set<String> notes) => ModelMesh(
    format: format,
    unit: unit,
    positions: _positions.take(),
    corners: _corners.take(),
    parts: List.unmodifiable(_parts),
    skipped: _skipped,
    notes: List.unmodifiable(notes),
  );

  int _vertex(double x, double y, double z) {
    final mask = _table.length - 1;
    for (var slot = _hash(x, y, z) & mask; ; slot = (slot + 1) & mask) {
      probes++;
      final vertex = _table[slot] - 1;
      if (vertex < _partVertex) {
        final added = _positions.length ~/ 3;
        if (added >= _limits.vertices) throw tooManyCorners(null, _limits.vertices);
        _positions.add3(x, y, z);
        _table[slot] = added + 1;
        // At most half full.
        if (2 * (added + 1 - _partVertex) > _table.length) _grow();
        return added;
      }
      final at = 3 * vertex;
      if (_positions[at] == x && _positions[at + 1] == y && _positions[at + 2] == z) return vertex;
    }
  }

  void _grow() {
    _table = Uint32List(2 * _table.length);
    _meter?.taken += _table.lengthInBytes;
    final mask = _table.length - 1;
    for (var vertex = _partVertex; 3 * vertex < _positions.length; vertex++) {
      var slot = _hash(_positions[3 * vertex], _positions[3 * vertex + 1], _positions[3 * vertex + 2]) & mask;
      while (_table[slot] != 0) {
        slot = (slot + 1) & mask;
      }
      _table[slot] = vertex + 1;
    }
  }

  final Float64List _bits = Float64List(3);
  late final Uint32List _words = Uint32List.sublistView(_bits);

  /// Mixes the bits of the three numbers as Bob Jenkins' lookup3 does (public
  /// domain), with additions and shifts only, which are exact on every platform.
  int _hash(double x, double y, double z) {
    const m = 0xFFFFFFFF;
    _bits[0] = x;
    _bits[1] = y;
    _bits[2] = z;
    var a = (_seed + _words[0]) & m, b = (_seed + _words[1]) & m, c = (_seed + _words[2]) & m;
    a = (a - c) & m;
    a ^= ((c << 4) & m) | (c >>> 28);
    c = (c + b) & m;
    b = (b - a) & m;
    b ^= ((a << 6) & m) | (a >>> 26);
    a = (a + c) & m;
    c = (c - b) & m;
    c ^= ((b << 8) & m) | (b >>> 24);
    b = (b + a) & m;
    a = (a - c) & m;
    a ^= ((c << 16) & m) | (c >>> 16);
    c = (c + b) & m;
    b = (b - a) & m;
    b ^= ((a << 19) & m) | (a >>> 13);
    a = (a + c) & m;
    c = (c - b) & m;
    c ^= ((b << 4) & m) | (b >>> 28);
    b = (b + a) & m;
    a = (a + _words[3]) & m;
    b = (b + _words[4]) & m;
    c = (c + _words[5]) & m;
    c ^= b;
    c = (c - (((b << 14) & m) | (b >>> 18))) & m;
    a ^= c;
    a = (a - (((c << 11) & m) | (c >>> 21))) & m;
    b ^= a;
    b = (b - (((a << 25) & m) | (a >>> 7))) & m;
    c ^= b;
    c = (c - (((b << 16) & m) | (b >>> 16))) & m;
    a ^= c;
    a = (a - (((c << 4) & m) | (c >>> 28))) & m;
    b ^= a;
    b = (b - (((a << 14) & m) | (a >>> 18))) & m;
    c ^= b;
    return (c - (((b << 24) & m) | (b >>> 8))) & m;
  }
}

/// Whether the triangle [t] has no area: two corners are equal, or it is no
/// higher than the rounding of its [largest] coordinate.
bool _isFlat(Float64List t, double largest) {
  final ux = t[3] - t[0], uy = t[4] - t[1], uz = t[5] - t[2];
  final vx = t[6] - t[0], vy = t[7] - t[1], vz = t[8] - t[2];
  final wx = vx - ux, wy = vy - uy, wz = vz - uz;
  final longest = math.sqrt(
    math.max(ux * ux + uy * uy + uz * uz, math.max(vx * vx + vy * vy + vz * vz, wx * wx + wy * wy + wz * wz)),
  );
  final cx = uy * vz - uz * vy, cy = uz * vx - ux * vz, cz = ux * vy - uy * vx;
  // Twice the area is the longest side times the height on it.
  return math.sqrt(cx * cx + cy * cy + cz * cz) <= longest * largest * _rounding;
}

/// Four times the relative rounding of a double.
const double _rounding = 8.881784197001252e-16;
