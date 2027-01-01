// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show Rect, Size;

import 'package:noted_core/noted_core.dart';

import 'geometry.dart';

/// Space left between a new box and the box it was moved clear of.
const double newBoxGap = 16;

// The Drawing module's type id. The canvas can't import the module.
const String _drawingType = 'noted.drawing';

/// Where a new box meant for [at] goes on [page]: there if it would lie on no
/// other box, else straight below or straight right of what is in the way,
/// whichever is nearer (below when they are equal).
///
/// A drawing box both wider and higher than half of [view], the size the view
/// shows of the page, doesn't count: it can span the whole page with little ink
/// in it, and the new box would go beyond all of it.
Bounds freePlaceFor(NotedPage page, Bounds at, {required Size view}) {
  bool counts(CanvasNode n, Bounds b) =>
      n is! BoxRecord || n.typeId != _drawingType || b.width <= view.width / 2 || b.height <= view.height / 2;
  final taken = [
    for (final n in page.nodes)
      if (n.bounds case final b? when counts(n, b)) b.rect,
  ];
  final start = at.rect;
  // Each step clears at least one box for good, so this ends.
  double step(double Function(Rect hit) edge, Rect Function(double by) moved) {
    var by = 0.0;
    while (true) {
      final hits = taken.where(moved(by).overlaps);
      if (hits.isEmpty) return by;
      by = hits.map(edge).reduce(math.min) + newBoxGap;
    }
  }

  final down = step((r) => r.bottom - start.top, (by) => start.translate(0, by));
  if (down == 0) return at;
  final right = step((r) => r.right - start.left, (by) => start.translate(by, 0));
  return down <= right
      ? Bounds(at.x, at.y + down, at.width, at.height)
      : Bounds(at.x + right, at.y, at.width, at.height);
}
