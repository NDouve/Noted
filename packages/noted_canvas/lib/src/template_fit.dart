// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ui' show Size;

import 'package:noted_core/noted_core.dart';

import 'module_registry.dart';

/// The largest a frame may be made by [fitTemplateBoxes], in page units.
const Size templateFitMaxSize = Size(1600, 1000);

/// [page], a page just made from a template (any template, bundled or
/// saved), with each box's frame sized by its module's `templateSize` (Box
/// API 0.23), each side bounded by [templateFitMaxSize]; the size may grow or
/// shrink the frame. A box whose module answers null, is switched off, isn't
/// registered, doesn't decode or throws keeps its frame. Only geometry
/// changes: no content or revision.
///
/// A box with a managed layout (`layout` present) takes only the height: its
/// `x` and width belong to its columns, so it stays in the layout, and the
/// reflow of the page moves the boxes below it. On any other box the width
/// and height both change, the position is kept, and the other boxes that
/// would be covered move: a box whose top is at or below the old bottom edge
/// and that overlaps the old frame horizontally moves down by the growth in
/// height; one whose left is at or right of the old right edge and that
/// overlaps it vertically moves right by the growth in width (a box in both
/// moves both ways). A frame that shrinks pulls nothing. Boxes with a layout
/// are never moved by it.
///
/// Call it once, on a page made by `instantiatePage` or `instantiateBinder`,
/// before it is first saved. It runs on no other page.
NotedPage fitTemplateBoxes(NotedPage page, ModuleRegistry registry) {
  final boxes = [for (final n in page.nodes) if (n is BoxRecord) n];
  final fitted = <String, Bounds>{};
  for (final box in boxes) {
    final b = box.bounds;
    final module = registry.moduleFor(box.typeId);
    if (module == null) continue;
    final Object? data;
    switch (registry.codecs.resolve(box)) {
      case LiveBox(data: final d):
        data = d;
      default:
        continue;
    }
    final Size? want;
    try {
      want = module.hostTemplateSize(data, Size(b.width, b.height));
    } on Object {
      continue;
    }
    if (want == null) continue;
    final h = want.height.clamp(1.0, templateFitMaxSize.height);
    final w = box.layout != null ? b.width : want.width.clamp(1.0, templateFitMaxSize.width);
    fitted[box.id] = Bounds(b.x, b.y, w, h);
  }
  if (fitted.isEmpty) return page;

  // The moves of the boxes the fits would cover, from the frames as they were.
  final dx = <String, double>{};
  final dy = <String, double>{};
  for (final box in boxes) {
    final to = fitted[box.id];
    if (to == null || box.layout != null) continue;
    final o = box.bounds;
    final growW = to.width - o.width;
    final growH = to.height - o.height;
    for (final other in boxes) {
      if (other.id == box.id || other.layout != null) continue;
      final p = other.bounds;
      final overlapX = p.x < o.right && o.x < p.right;
      final overlapY = p.y < o.bottom && o.y < p.bottom;
      if (growH > 0 && p.y >= o.bottom && overlapX) dy[other.id] = (dy[other.id] ?? 0) + growH;
      if (growW > 0 && p.x >= o.right && overlapY) dx[other.id] = (dx[other.id] ?? 0) + growW;
    }
  }

  var out = page;
  for (final box in boxes) {
    final to = fitted[box.id] ?? box.bounds;
    final next = Bounds(to.x + (dx[box.id] ?? 0), to.y + (dy[box.id] ?? 0), to.width, to.height);
    if (next != box.bounds) out = out.replaceNode(box.withBounds(next));
  }
  return out;
}

