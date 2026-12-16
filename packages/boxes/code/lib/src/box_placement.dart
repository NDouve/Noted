// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ui' show Offset, Size;

import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// Where a new box of [size] goes: centred on [centre] (the middle of the
/// view), or else below the selected box or the page's content. [index] stacks
/// several new boxes, one below the other.
Bounds newBoxBounds(CanvasController c, Offset? centre, Size size, {int index = 0}) {
  const gap = 16.0;
  const margin = 40.0;
  final step = index * (size.height + gap);
  if (centre != null) {
    return Bounds(centre.dx - size.width / 2, centre.dy - size.height / 2 + step, size.width, size.height);
  }
  Bounds? sel;
  for (final n in c.page.nodes) {
    if (n.id == c.selectedId) sel = n.bounds;
  }
  var x = margin, y = margin;
  if (sel != null) {
    x = sel.x;
    y = sel.bottom + gap;
  } else {
    final all = c.page.nodes.map((n) => n.bounds).nonNulls.toList();
    if (all.isNotEmpty) {
      final u = all.reduce((a, b) => a.union(b));
      x = u.x;
      y = u.bottom + gap;
    }
  }
  return Bounds(x, y + step, size.width, size.height);
}
