// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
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
/// would be covered by the new frame move, whatever they are (boxes, text
/// nodes, groups; diagonal ones too): a node whose top is at or below the old
/// bottom edge moves down, else one whose left is at or right of the old right
/// edge moves right, by the growth; what that pushes is pushed in turn until
/// nothing moves. A frame that shrinks pulls nothing. Boxes with a layout are
/// never moved by it.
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

  // The frames now, by node id; every node with a place counts, a box Noted
  // owns or not (text nodes, groups). A node with a layout never moves.
  final cur = <String, Bounds>{};
  final first = <String, Bounds>{};
  final movable = <String>{};
  for (final n in page.nodes) {
    final b = n.bounds;
    if (b == null) continue;
    final to = n is BoxRecord ? fitted[n.id] : null;
    cur[n.id] = to ?? b;
    first[n.id] = b;
    if (!(n is BoxRecord && n.layout != null)) movable.add(n.id);
  }

  // Push what a changed frame covers, again for what that pushes, until
  // nothing moves (at most one pass for each node). A node whose top is at or
  // below the pusher's old bottom moves down; else one whose left is at or
  // right of the pusher's old right edge moves right; one that already
  // overlapped the old frame stays. A shrinking frame pulls nothing.
  const eps = 1.0;
  for (var pass = 0; pass <= cur.length; pass++) {
    var moved = false;
    for (final p in [...cur.keys]) {
      if (!movable.contains(p)) continue;
      final o = first[p]!;
      final c = cur[p]!;
      if (c == o) continue;
      for (final m in movable) {
        if (m == p) continue;
        final r = cur[m]!;
        final covered = r.x < c.right && c.x < r.right && r.y < c.bottom && c.y < r.bottom;
        if (!covered) continue;
        if (r.y >= o.bottom - eps) {
          cur[m] = Bounds(r.x, r.y + math.max(c.bottom - o.bottom, c.bottom - r.y), r.width, r.height);
        } else if (r.x >= o.right - eps) {
          cur[m] = Bounds(r.x + math.max(c.right - o.right, c.right - r.x), r.y, r.width, r.height);
        } else {
          continue;
        }
        moved = true;
      }
    }
    if (!moved) break;
  }

  var out = page;
  for (final n in page.nodes) {
    final to = cur[n.id];
    if (to == null || to == n.bounds) continue;
    switch (n) {
      case BoxRecord():
        out = out.replaceNode(n.withBounds(to));
      case ForeignNode():
        final o = RawObject.parse(n.raw.text)
            .set('x', RawJson.encode(to.x.round()))
            .set('y', RawJson.encode(to.y.round()));
        out = out.replaceNode(ForeignNode.read(o.toRaw(), fallbackId: n.id));
    }
  }
  return out;
}
