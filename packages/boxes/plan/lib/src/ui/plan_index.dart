// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show Rect;

/// Finds the rectangles that touch an area without looking at the others.
final class PlanIndex {
  PlanIndex(this._bounds) {
    // Strips from left to right, each from top to bottom, so entries next to
    // each other in the order are near each other in the plan.
    final byX = [for (var i = 0; i < _bounds.length; i++) i]
      ..sort((a, b) => _bounds[a].center.dx.compareTo(_bounds[b].center.dx));
    final strip = _width * math.sqrt(byX.length / _width).ceil();
    for (var from = 0; from < byX.length; from += strip) {
      _order.addAll(
        byX.sublist(from, math.min(from + strip, byX.length))
          ..sort((a, b) => _bounds[a].center.dy.compareTo(_bounds[b].center.dy)),
      );
    }
    var below = [for (final item in _order) _bounds[item]];
    while (below.length > 1) {
      below = [
        for (var from = 0; from < below.length; from += _width)
          below.sublist(from, math.min(from + _width, below.length)).reduce((a, b) => a.expandToInclude(b)),
      ];
      _levels.add(below);
    }
  }

  /// How many entries one rectangle of a level covers.
  static const int _width = 8;

  /// How many rectangles were looked at, for the tests that count work.
  static int looks = 0;

  final List<Rect> _bounds;
  final List<int> _order = [];

  /// The rectangles around each [_width] entries, then around each [_width] of
  /// those, up to a single one.
  final List<List<Rect>> _levels = [];

  /// Calls [found] with each entry that touches [area], until it returns true.
  /// Whether it did.
  bool any(Rect area, bool Function(int entry) found) => _visit(_levels.length, 0, area, found);

  bool _visit(int level, int at, Rect area, bool Function(int entry) found) {
    if (level == 0) return at < _order.length && _touches(_bounds[_order[at]], area) && found(_order[at]);
    if (!_touches(_levels[level - 1][at], area)) return false;
    final below = level == 1 ? _order.length : _levels[level - 2].length;
    for (var i = at * _width; i < math.min((at + 1) * _width, below); i++) {
      if (_visit(level - 1, i, area, found)) return true;
    }
    return false;
  }

  static bool _touches(Rect a, Rect b) {
    looks++;
    return a.left <= b.right && b.left <= a.right && a.top <= b.bottom && b.top <= a.bottom;
  }
}
