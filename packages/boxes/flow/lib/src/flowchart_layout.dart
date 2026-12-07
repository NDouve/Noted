// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:noted_core/noted_core.dart';

/// The size of an item's shape on the flowchart.
const double flowNodeWidth = 160;
const double flowNodeHeight = 56;

/// The gaps of the automatic layout: between layers (down) and between the
/// items of one layer (across).
const double flowLayerGap = 56;
const double flowNodeGap = 32;

/// The empty space kept around the items, so the view can scroll past them.
const double flowchartMargin = 48;

/// The radius of an edge handle, drawn on the four sides of a selected item.
const double flowNodeHandleRadius = 5;

/// One link as drawn: an orthogonal connector from [points.first] to
/// [points.last], with its arrow at the end.
final class FlowchartEdge {
  const FlowchartEdge(this.link, this.points, {required this.back});

  final FlowLink link;
  final List<Offset> points;

  /// The layout reversed this link to break a cycle (it is still drawn in
  /// its own direction).
  final bool back;

  /// Where a label goes: the middle of the middle segment.
  Offset get labelAt {
    if (points.length < 2) return points.first;
    final i = (points.length - 1) ~/ 2;
    return (points[i] + points[i + 1]) / 2;
  }
}

/// Where everything of a flowchart goes, computed from the data alone, so the
/// same data always gives the same layout. Coordinates are page-free "world"
/// units: an item's `pos` is its shape's top-left corner.
final class FlowchartLayout {
  FlowchartLayout._({required this.nodes, required this.edges, required this.order, required this.bounds});

  /// Each item's shape.
  final Map<String, Rect> nodes;

  /// Each link whose two items exist and differ.
  final List<FlowchartEdge> edges;

  /// The items in drawing order (the last drawn on top).
  final List<String> order;

  /// The items and connectors with [flowchartMargin] around them.
  final Rect bounds;

  /// The ids of the links reversed for the layout.
  Set<String> get backEdges => {
    for (final e in edges)
      if (e.back) e.link.id,
  };

  /// The topmost item at [p], if any.
  String? itemAt(Offset p) {
    for (var i = order.length - 1; i >= 0; i--) {
      final r = nodes[order[i]]!;
      if (r.inflate(2).contains(p)) return order[i];
    }
    return null;
  }

  /// The edge handles of item [id]: the middles of its top, right, bottom
  /// and left sides.
  List<Offset> handlesOf(String id) {
    final r = nodes[id];
    if (r == null) return const [];
    return [r.topCenter, r.centerRight, r.bottomCenter, r.centerLeft];
  }

  /// The status badge of item [id], below its title.
  Rect? badgeOf(String id) {
    final r = nodes[id];
    if (r == null) return null;
    final w = math.min(r.width * 0.6, 100.0);
    return Rect.fromCenter(center: Offset(r.center.dx, r.center.dy + 12), width: w, height: 16);
  }
}

/// Lays out [data]'s flowchart. An item with a `pos` is drawn there; the
/// others are placed by a layered layout over leads and depends links:
/// back-edges are found by a depth-first search in id order and reversed for
/// the layout only, each item's layer is its longest path from a source, and
/// the items of a layer go left to right in `order`, then id. The items in
/// [shifted] are drawn moved by [shift] (a drag in progress). With [only] (a
/// drill-down) just those items and the links between them are laid out.
FlowchartLayout layoutFlowchart(
  FlowData data, {
  Set<String> shifted = const {},
  Offset shift = Offset.zero,
  Set<String>? only,
}) {
  if (only != null) data = flowOnly(data, only);
  final items = data.items;
  final byId = data.itemsById;

  // The layout graph: leads and depends links between two different items.
  final out = <String, List<(String, String)>>{}; // from -> (to, link id)
  for (final l in data.links) {
    final k = l.shownKind;
    if (k != FlowLinkKind.leads && k != FlowLinkKind.depends) continue;
    final f = l.from, t = l.to;
    if (f == null || t == null || f == t || !byId.containsKey(f) || !byId.containsKey(t)) continue;
    (out[f] ??= []).add((t, l.id));
  }
  for (final list in out.values) {
    list.sort((a, b) {
      final c = a.$1.compareTo(b.$1);
      return c != 0 ? c : a.$2.compareTo(b.$2);
    });
  }

  // Back-edges: a depth-first search from each item in id order.
  final back = <String>{};
  final state = <String, int>{}; // 1 on the stack, 2 done
  final ids = [for (final i in items) i.id]..sort();
  for (final root in ids) {
    if (state.containsKey(root)) continue;
    final stack = <(String, int)>[(root, 0)];
    state[root] = 1;
    while (stack.isNotEmpty) {
      final (node, next) = stack.last;
      final outs = out[node] ?? const <(String, String)>[];
      if (next >= outs.length) {
        stack.removeLast();
        state[node] = 2;
        continue;
      }
      stack[stack.length - 1] = (node, next + 1);
      final (to, link) = outs[next];
      final s = state[to];
      if (s == 1) {
        back.add(link);
      } else if (s == null) {
        state[to] = 1;
        stack.add((to, 0));
      }
    }
  }

  // Layers: the longest path over the graph with back-edges reversed.
  final succ = <String, List<String>>{};
  final indegree = <String, int>{for (final id in ids) id: 0};
  out.forEach((from, outs) {
    for (final (to, link) in outs) {
      final (a, b) = back.contains(link) ? (to, from) : (from, to);
      (succ[a] ??= []).add(b);
      indegree[b] = indegree[b]! + 1;
    }
  });
  final layer = <String, int>{for (final id in ids) id: 0};
  final ready = [for (final id in ids) if (indegree[id] == 0) id];
  var head = 0;
  while (head < ready.length) {
    final n = ready[head++];
    for (final m in succ[n] ?? const <String>[]) {
      layer[m] = math.max(layer[m]!, layer[n]! + 1);
      indegree[m] = indegree[m]! - 1;
      if (indegree[m] == 0) ready.add(m);
    }
  }

  // Placement: each layer left to right in item order.
  final nodes = <String, Rect>{};
  final used = <int, int>{};
  for (final item in items) {
    final p = item.pos;
    Rect r;
    if (p != null) {
      r = Rect.fromLTWH(p.$1.toDouble(), p.$2.toDouble(), flowNodeWidth, flowNodeHeight);
    } else {
      final l = layer[item.id]!;
      final i = used[l] ?? 0;
      used[l] = i + 1;
      r = Rect.fromLTWH(i * (flowNodeWidth + flowNodeGap), l * (flowNodeHeight + flowLayerGap), flowNodeWidth, flowNodeHeight);
    }
    if (shifted.contains(item.id)) r = r.shift(shift);
    nodes[item.id] = r;
  }

  final edges = <FlowchartEdge>[];
  for (final l in data.links) {
    final a = nodes[l.from], b = nodes[l.to];
    if (a == null || b == null || l.from == l.to) continue;
    edges.add(FlowchartEdge(l, flowConnector(a, b), back: back.contains(l.id)));
  }

  Rect? all;
  for (final r in nodes.values) {
    all = all == null ? r : all.expandToInclude(r);
  }
  for (final e in edges) {
    for (final p in e.points) {
      all = all == null ? Rect.fromCenter(center: p, width: 0, height: 0) : all.expandToInclude(Rect.fromCenter(center: p, width: 0, height: 0));
    }
  }
  final bounds = (all ?? Rect.zero).inflate(flowchartMargin);
  return FlowchartLayout._(nodes: nodes, edges: edges, order: [for (final i in items) i.id], bounds: bounds);
}

/// The orthogonal connector from shape [a] to shape [b]: down or up between
/// their bottom and top middles when one is clear above the other, else
/// across between their sides, else around the right of both.
List<Offset> flowConnector(Rect a, Rect b) {
  const clear = 8.0;
  if (b.top >= a.bottom + clear) {
    final s = a.bottomCenter, e = b.topCenter;
    final y = (a.bottom + b.top) / 2;
    return [s, Offset(s.dx, y), Offset(e.dx, y), e];
  }
  if (b.bottom <= a.top - clear) {
    final s = a.topCenter, e = b.bottomCenter;
    final y = (a.top + b.bottom) / 2;
    return [s, Offset(s.dx, y), Offset(e.dx, y), e];
  }
  if (b.left >= a.right + clear) {
    final s = a.centerRight, e = b.centerLeft;
    final x = (a.right + b.left) / 2;
    return [s, Offset(x, s.dy), Offset(x, e.dy), e];
  }
  if (b.right <= a.left - clear) {
    final s = a.centerLeft, e = b.centerRight;
    final x = (a.left + b.right) / 2;
    return [s, Offset(x, s.dy), Offset(x, e.dy), e];
  }
  final s = a.centerRight, e = b.centerRight;
  final x = math.max(a.right, b.right) + 24;
  return [s, Offset(x, s.dy), Offset(x, e.dy), e];
}
