// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

/// Which features are where: grids of 1, 4, 16 and more cells over the layer,
/// each feature in the finest one in which it touches at most two cells each
/// way. So it is listed at most four times however large it is, and what a
/// small area asks for doesn't grow with what is elsewhere.
///
/// [boxes] holds four numbers per feature (west, north, east, south in Web
/// Mercator); one that isn't a box (a feature without a place) is in no cell.
final class MapFeatureIndex {
  MapFeatureIndex._(this._boxes, this._x, this._y, this._side, this._placed, this._starts, this._entries);

  factory MapFeatureIndex(Float64List boxes) {
    final count = boxes.length ~/ 4;
    final placed = Int32List(count);
    var used = 0;
    var west = double.infinity, north = double.infinity, east = -double.infinity, south = -double.infinity;
    for (var f = 0; f < count; f++) {
      if (!(boxes[4 * f] <= boxes[4 * f + 2])) continue;
      placed[used++] = f;
      west = math.min(west, boxes[4 * f]);
      north = math.min(north, boxes[4 * f + 1]);
      east = math.max(east, boxes[4 * f + 2]);
      south = math.max(south, boxes[4 * f + 3]);
    }
    final side = used == 0 ? 1.0 : math.max(1e-12, math.max(east - west, south - north));
    var deepest = 0;
    while (deepest < _deepest && (1 << (2 * deepest)) * 4 < used) {
      deepest++;
    }
    final levelOf = Uint8List(used);
    final starts = [for (var k = 0; k <= deepest; k++) Int32List((1 << (2 * k)) + 1)];
    final x = used == 0 ? 0.0 : west, y = used == 0 ? 0.0 : north;
    for (var i = 0; i < used; i++) {
      final f = placed[i];
      var k = deepest;
      while (k > 0 &&
          (_cell(boxes[4 * f + 2], x, side, k) - _cell(boxes[4 * f], x, side, k) > 1 ||
              _cell(boxes[4 * f + 3], y, side, k) - _cell(boxes[4 * f + 1], y, side, k) > 1)) {
        k--;
      }
      levelOf[i] = k;
      _cellsOf(boxes, f, x, y, side, k, (cell) => starts[k][cell + 1]++);
    }
    for (final level in starts) {
      for (var i = 1; i < level.length; i++) {
        level[i] += level[i - 1];
      }
    }
    final entries = [for (final level in starts) Int32List(level.last)];
    final next = [for (final level in starts) Int32List.fromList(level)];
    for (var i = 0; i < used; i++) {
      final f = placed[i], k = levelOf[i];
      _cellsOf(boxes, f, x, y, side, k, (cell) => entries[k][next[k][cell]++] = f);
    }
    return MapFeatureIndex._(boxes, x, y, side, Int32List.sublistView(placed, 0, used), starts, entries);
  }

  static const int _deepest = 8;

  static int _cell(double value, double origin, double side, int level) =>
      ((value - origin) / side * (1 << level)).floor().clamp(0, (1 << level) - 1);

  static void _cellsOf(
    Float64List boxes,
    int f,
    double x,
    double y,
    double side,
    int level,
    void Function(int cell) visit,
  ) {
    final left = _cell(boxes[4 * f], x, side, level), right = _cell(boxes[4 * f + 2], x, side, level);
    final top = _cell(boxes[4 * f + 1], y, side, level), bottom = _cell(boxes[4 * f + 3], y, side, level);
    for (var row = top; row <= bottom; row++) {
      for (var column = left; column <= right; column++) {
        visit((row << level) + column);
      }
    }
  }

  /// How many boxes were tested, for the tests that count work.
  static int looks = 0;

  final Float64List _boxes;
  final double _x, _y, _side;

  /// Every feature with a place, ascending.
  final Int32List _placed;
  final List<Int32List> _starts;
  final List<Int32List> _entries;

  int get heldBytes =>
      [..._starts, ..._entries].fold(_placed.buffer.lengthInBytes, (s, list) => s + list.lengthInBytes);

  /// The features whose box touches the area, ascending: the order they are
  /// drawn in. The list isn't to be changed.
  Int32List query(double west, double north, double east, double south) {
    if (_placed.isEmpty || !(west <= east && north <= south)) return Int32List(0);
    if (west <= _x && north <= _y && east >= _x + _side && south >= _y + _side) return _placed;
    if (west > _x + _side || north > _y + _side || east < _x || south < _y) return Int32List(0);
    final seen = Uint8List(_boxes.length ~/ 4);
    var found = 0, first = seen.length, last = -1;
    for (var k = 0; k < _starts.length; k++) {
      final starts = _starts[k], entries = _entries[k];
      final right = _cell(east, _x, _side, k), bottom = _cell(south, _y, _side, k);
      final left = _cell(west, _x, _side, k);
      for (var row = _cell(north, _y, _side, k); row <= bottom; row++) {
        // The cells of one row follow each other.
        final from = starts[(row << k) + left], to = starts[(row << k) + right + 1];
        for (var i = from; i < to; i++) {
          final f = entries[i];
          if (seen[f] != 0) continue;
          looks++;
          if (_boxes[4 * f] > east || _boxes[4 * f + 2] < west) continue;
          if (_boxes[4 * f + 1] > south || _boxes[4 * f + 3] < north) continue;
          seen[f] = 1;
          found++;
          if (f < first) first = f;
          if (f > last) last = f;
        }
      }
    }
    final result = Int32List(found);
    for (var f = first, at = 0; f <= last; f++) {
      if (seen[f] != 0) result[at++] = f;
    }
    return result;
  }
}
