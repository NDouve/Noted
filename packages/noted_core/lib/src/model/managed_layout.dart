// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'bounds.dart';
import 'box_layout.dart';
import 'ids.dart';
import 'page.dart';

/// Whether a layout box's file `x` or `width` differs from its columns by more
/// than 1 px: something that doesn't know the layout moved it (an older build
/// or another JSON Canvas app).
bool layoutMismatch(BoxRecord box, BoxLayout layout) =>
    (box.bounds.x - layout.x).abs() > 1 || (box.bounds.width - layout.width).abs() > 1;

double _ceilUnit(double v) => (v / layoutUnit).ceil() * layoutUnit;

// Whether a box at ([x], [y], [w], [h]) comes within the gap of [o].
bool _near(double x, double y, double w, double h, Bounds o) =>
    x < o.right + layoutGutter &&
    o.x < x + w + layoutGutter &&
    y < o.bottom + layoutRowGap &&
    o.y < y + h + layoutRowGap;

// The smallest y on the grid at or above [from] where a box at [x] of size
// [w] x [h] keeps its gap from every one of [obstacles].
double _firstFreeY(double x, double w, double h, double from, List<Bounds> obstacles) {
  var y = _ceilUnit(from);
  var moved = true;
  while (moved) {
    moved = false;
    for (final o in obstacles) {
      if (_near(x, y, w, h, o)) {
        y = _ceilUnit(o.bottom + layoutRowGap);
        moved = true;
      }
    }
  }
  return y;
}

int _byOrder((BoxRecord, BoxLayout) a, (BoxRecord, BoxLayout) b) {
  final c = compareOrderKeys(a.$2.order, b.$2.order);
  return c != 0 ? c : a.$1.id.compareTo(b.$1.id);
}

/// Reflows the boxes the layout owns on a managed page and returns the result;
/// the same page when it isn't managed or nothing moves.
///
/// A box is movable when this page's own bytes say so: it has a well-formed
/// `layout` and isn't pinned. Everything else with geometry is an obstacle:
/// held and pinned boxes and nodes Noted doesn't own. Nothing else is read, so
/// the same bytes reflow the same on every build and device, and a box whose
/// module is off or whose type is disallowed is never decoded: only its
/// core-owned geometry changes.
///
/// Movable boxes are taken in `(order, id)`. Each gets `x` and `width` from its
/// columns and the smallest `y` on the 8 px grid that is at least 24 px below
/// every movable box already placed in a column it shares (0 if none) and keeps
/// its 24 px gap from every obstacle. It reads `order`, `col`, `span`, `height`
/// and the obstacles, never a movable box's current `y`, so reflowing twice
/// changes nothing. It mints no revision.
///
/// A layout box whose `x` or `width` no longer fits its columns (moved by an
/// older build or another app) loses its whole `layout`: the box becomes held
/// instead of being snapped back, under a new revision.
NotedPage reflowManaged(NotedPage page) {
  if (!page.meta.isManaged) return page;
  final replace = <String, BoxRecord>{};
  final movable = <(BoxRecord, BoxLayout)>[];
  final obstacles = <Bounds>[];
  for (final n in page.nodes) {
    if (n is! BoxRecord) {
      final b = n.bounds;
      if (b != null) obstacles.add(b);
      continue;
    }
    var box = n;
    var layout = box.layout;
    if (layout != null && layoutMismatch(box, layout)) {
      box = box.withLayoutChange(null, newRev: newId());
      replace[box.id] = box;
      layout = null;
    }
    if (layout == null || layout.pinned) {
      obstacles.add(box.bounds);
    } else {
      movable.add((box, layout));
    }
  }
  movable.sort(_byOrder);

  final placed = <(BoxLayout, Bounds)>[];
  for (final (box, layout) in movable) {
    final b = box.bounds;
    var from = 0.0;
    for (final (pl, pb) in placed) {
      if (pl.sharesColumn(layout)) from = max(from, pb.bottom + layoutRowGap);
    }
    final y = _firstFreeY(layout.x, layout.width, b.height, from, obstacles);
    final next = Bounds(layout.x, y, layout.width, b.height);
    placed.add((layout, next));
    final moved = (replace[box.id] ?? box).withBounds(next);
    if (!identical(moved, box)) replace[box.id] = moved;
  }
  if (replace.isEmpty) return page;
  var out = page;
  for (final r in replace.values) {
    out = out.replaceNode(r);
  }
  return out;
}

/// The layout and bounds a new box of [area] and [height] gets on the managed
/// [page], for a writer that doesn't run the reflow (the steward through the
/// link when the page isn't open, the MCP server while Noted is closed).
///
/// `order` follows the last box of the flow, or goes by [hintY]: before the
/// first box that sits at or below it. `y` is the first on the grid below
/// every box in its columns, so nothing else moves; the reflow settles it when
/// the app opens the page.
({BoxLayout layout, Bounds bounds}) placeManagedNew(
  NotedPage page, {
  required LayoutArea area,
  required double height,
  double? hintY,
  Random? random,
}) {
  final order = _orderFor(page, hintY, null, random);
  final x = area.x, w = area.width;
  var from = 0.0;
  for (final n in page.nodes) {
    final b = n.bounds;
    if (b == null) continue;
    if (x < b.right + layoutGutter && b.x < x + w + layoutGutter) {
      from = max(from, b.bottom + layoutRowGap);
    }
  }
  return (
    layout: BoxLayout(area: area, order: order),
    bounds: Bounds(x, _ceilUnit(from), w, height),
  );
}

/// Moves the layout box [box] of the managed [page] to [area] (null: keeps its
/// own) and to the place [hintY] gives in the flow, for a writer that doesn't
/// run the reflow (a closed `move_box`). Its `x` and `width` follow the area;
/// `y` is the first free one at or after the hint, moving no other box. The
/// layout is kept as it was but for `col`, `span` and `order` (`pinned` and
/// unknown keys stay), under a new revision. Null when [box] has no well-formed
/// layout.
BoxRecord? placeManagedMove(
  NotedPage page,
  BoxRecord box, {
  LayoutArea? area,
  double? hintY,
  Random? random,
}) {
  final layout = box.layout;
  if (layout == null) return null;
  final a = area ?? layout.area;
  var next = layout;
  if (area != null) next = next.withArea(area);
  next = next.withOrder(_orderFor(page, hintY, box.id, random));
  final x = a?.x ?? next.x, w = a?.width ?? next.width;
  final others = [
    for (final n in page.nodes)
      if (n.id != box.id && n.bounds != null) n.bounds!,
  ];
  final y = _firstFreeY(x, w, box.bounds.height, hintY ?? box.bounds.y, others);
  return box
      .withLayoutChange(next.toRaw(), newRev: newId())
      .withBounds(Bounds(x, y, w, box.bounds.height));
}

// A new order key for a box in [page]'s flow, ignoring [exceptId]: after the
// last box, or before the first box at or below [hintY].
String _orderFor(NotedPage page, double? hintY, String? exceptId, Random? random) {
  final flow = <(BoxRecord, BoxLayout)>[];
  for (final n in page.nodes) {
    if (n is! BoxRecord || n.id == exceptId) continue;
    final l = n.layout;
    if (l != null && !l.pinned) flow.add((n, l));
  }
  flow.sort(_byOrder);
  var at = flow.length;
  if (hintY != null) {
    final i = flow.indexWhere((e) => e.$1.bounds.y >= hintY);
    if (i >= 0) at = i;
  }
  return orderKeyBetween(
    at == 0 ? null : flow[at - 1].$2.order,
    at == flow.length ? null : flow[at].$2.order,
    random: random,
  );
}

/// The order key for a box whose top is at [y] among the boxes of the flow of
/// [page], ignoring [exceptId]: before the first one at or below [y], else
/// after the last. For a click-created box and "Return to layout".
String orderKeyForY(NotedPage page, double y, {String? exceptId, Random? random}) =>
    _orderFor(page, y, exceptId, random);

/// A guess at the height of a note whose text is [markdown] in a box [width]
/// wide, for a writer that can't measure (the server while Noted is closed,
/// or a link create before the page is shown): the wrapped line count times
/// the line height plus padding, rounded up to the 8 px unit. The app measures
/// the real height when it opens the page.
double estimateNoteHeight(String markdown, double width) {
  const lineHeight = 24.0, padding = 16.0, charWidth = 8.0;
  final perLine = max(1, ((width - 2 * padding) / charWidth).floor());
  var lines = 0;
  for (final line in markdown.split(RegExp(r'\r\n|\n|\r'))) {
    lines += max(1, (line.length / perLine).ceil());
  }
  return _ceilUnit(max(1, lines) * lineHeight + padding);
}
