// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;
import 'package:flutter/painting.dart' show TextDirection, TextPainter, TextSpan, TextStyle, FontWeight;

import 'package:noted_core/noted_core.dart';

import 'layered_layout.dart';
import 'link_router.dart';
import 'tracker_support.dart';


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

/// One link as drawn: an orthogonal route from [points.first] to
/// [points.last]. Links of a bundle (the same two items, same kind) share one
/// route, drawn once, by the [lead] link.
final class FlowchartEdge {
  const FlowchartEdge(
    this.link,
    this.points, {
    required this.back,
    this.lead = true,
    this.arrowEnd = true,
    this.arrowStart = false,
    this.label,
    this.labelRect,
  });

  final FlowLink link;
  final List<Offset> points;

  /// The layout reversed this link to break a cycle (it is still drawn in
  /// its own direction).
  final bool back;

  /// This link's bundle is drawn through it; the others of the bundle are
  /// not drawn again.
  final bool lead;

  /// The route has an arrowhead at its end, and at its start (a link runs
  /// each way).
  final bool arrowEnd;
  final bool arrowStart;

  /// The bundle's labels joined with " · ", where the label goes, or null.
  final String? label;
  final Rect? labelRect;

  /// Where a label goes: its placed rectangle's centre, else the middle of
  /// the middle segment.
  Offset get labelAt {
    final r = labelRect;
    if (r != null) return r.center;
    if (points.length < 2) return points.first;
    final i = (points.length - 1) ~/ 2;
    return (points[i] + points[i + 1]) / 2;
  }
}

/// Where everything of a flowchart goes, computed from the data alone, so the
/// same data always gives the same layout. Coordinates are page-free "world"
/// units: an item's `pos` is its shape's top-left corner.
final class FlowchartLayout {
  FlowchartLayout._({
    required this.nodes,
    required this.edges,
    required this.order,
    required this.bounds,
    this.frames = const [],
    this.direction = FlowDirection.tb,
    this.crossings = 0,
  });

  /// Each item's shape.
  final Map<String, Rect> nodes;

  /// Each link whose two items exist and differ.
  final List<FlowchartEdge> edges;

  /// The items in drawing order (the last drawn on top).
  final List<String> order;

  /// The items and connectors with [flowchartMargin] around them.
  final Rect bounds;

  /// The group frames of an Auto layout.
  final List<LayeredFrame> frames;

  /// The direction an Auto layout used (lr or tb); tb for Manual.
  final FlowDirection direction;

  /// The crossings of the layers' order (an Auto layout), before routing.
  final int crossings;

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

  /// This layout with the items [moving] drawn moved by [shift] (a drag in
  /// progress). The links that touch a moved item are drawn as simple
  /// connectors ([flowConnector]); every other route is reused as it is, so
  /// a drag costs no routing. The full route is made when the drag ends.
  FlowchartLayout dragged(Set<String> moving, Offset shift) {
    if (moving.isEmpty || shift == Offset.zero) return this;
    final moved = {for (final e in nodes.entries) e.key: moving.contains(e.key) ? e.value.shift(shift) : e.value};
    final drawn = [
      for (final e in edges)
        if (moving.contains(e.link.from) || moving.contains(e.link.to))
          _simple(e, moved[e.link.from], moved[e.link.to])
        else
          e,
    ];
    Rect? all;
    for (final r in moved.values) {
      all = all == null ? r : all.expandToInclude(r);
    }
    for (final e in drawn) {
      for (final p in e.points) {
        all = all!.expandToInclude(Rect.fromCenter(center: p, width: 0, height: 0));
      }
    }
    return FlowchartLayout._(
      nodes: moved,
      edges: drawn,
      order: order,
      bounds: (all ?? Rect.zero).inflate(flowchartMargin),
      frames: [
        for (final f in frames)
          if (_memberRects(f, moved).isNotEmpty && _memberRects(f, moved).every((id) => moving.contains(id)))
            LayeredFrame(f.group, f.rect.shift(shift))
          else
            f,
      ],
      direction: direction,
      crossings: crossings,
    );
  }

  // The ids of the items inside [f].
  static List<String> _memberRects(LayeredFrame f, Map<String, Rect> nodes) => [
    for (final e in nodes.entries)
      if (f.rect.contains(e.value.center)) e.key,
  ];

  static FlowchartEdge _simple(FlowchartEdge e, Rect? a, Rect? b) {
    if (a == null || b == null) return e;
    return FlowchartEdge(e.link, flowConnector(a, b), back: e.back, lead: e.lead, arrowEnd: e.arrowEnd, arrowStart: e.arrowStart, label: e.label);
  }
}

/// Where a group's name is drawn in its [frame]: the name's own size (10 px
/// text on one line, as the painter sets it) 8 px in and 3 down, and 2 px more
/// around. Labels keep clear of it and the painter draws it over the links.
Rect flowFrameTitleRect(Rect frame, String name) {
  final tp = TextPainter(
    text: TextSpan(text: name, style: flowFrameTitleStyle),
    textDirection: TextDirection.ltr,
    maxLines: 1,
    ellipsis: '…',
  )..layout(maxWidth: math.max(1.0, frame.width - 16));
  return ((frame.topLeft + const Offset(8, 3)) & tp.size).inflate(2);
}

/// The text style of a group's name (the colour is the painter's).
const TextStyle flowFrameTitleStyle = TextStyle(fontSize: 10, fontWeight: FontWeight.w600);

/// Whether [name] is cut short (ends in an ellipsis) in [frame].
bool flowFrameTitleCut(Rect frame, String name) {
  final tp = TextPainter(text: TextSpan(text: name, style: flowFrameTitleStyle), textDirection: TextDirection.ltr, maxLines: 1)..layout();
  return tp.width > math.max(1.0, frame.width - 16);
}

/// The frame titles of [frames] that have a name in [data].
List<Rect> flowFrameTitles(FlowData data, List<LayeredFrame> frames) => [
  for (final f in frames)
    if ((data.groupsById[f.group]?.name ?? '').isNotEmpty) flowFrameTitleRect(f.rect, data.groupsById[f.group]!.name),
];

/// Lays out [data]'s flowchart.
///
/// In an Auto box ([FlowData.layoutMode]) every item is placed by the layered
/// layout ([layeredLayout]) over leads and depends links and `pos` is
/// ignored. In a Manual box an item with a `pos` is drawn there, and the
/// others are placed as they always were: back-edges found by a depth-first
/// search in id order and reversed for the layout only, each item's layer its
/// longest path from a source, and the items of a layer left to right in
/// `order`, then id. Links are then routed around the boxes ([routeLinks]).
/// With [only] (a drill-down) just those items and the links between them
/// are laid out. [previousDirection] is the direction an automatic direction
/// last came to, so a small edit doesn't turn the chart.
FlowchartLayout layoutFlowchart(FlowData data, {Set<String>? only, FlowTrackerSort sort = FlowTrackerSort.stored, FlowDirection? previousDirection, RouteCache? routeCache}) {
  data = flowViewData(data, only: only, sort: sort);
  final items = data.items;
  final edgesIn = _layoutEdges(data);

  final nodes = <String, Rect>{};
  final Set<String> back;
  var direction = FlowDirection.tb;
  var crossings = 0;
  var frames = const <LayeredFrame>[];
  if (data.layoutMode == FlowLayoutMode.auto) {
    final r = layeredLayout(
      nodes: [for (final i in items) i.id],
      edges: edgesIn,
      groups: {
        for (final i in items)
          if (i.group != null && data.groupsById.containsKey(i.group)) i.id: i.group!,
      },
      direction: data.direction,
      previous: previousDirection,
      nodeWidth: flowNodeWidth,
      nodeHeight: flowNodeHeight,
      layerGap: flowLayerGap,
      nodeGap: flowNodeGap,
    );
    nodes.addAll(r.nodes);
    back = r.reversed;
    direction = r.direction;
    crossings = r.crossings;
    frames = r.frames;
  } else {
    back = _legacy(items, edgesIn, nodes);
    direction = data.direction == FlowDirection.auto ? FlowDirection.auto : data.direction;
  }

  final violated = flowViolatedLinks(data);
  final routed = routeLinks(
    nodes,
    [
      for (final l in data.links)
        if (l.from != null && l.to != null && l.from != l.to && nodes.containsKey(l.from) && nodes.containsKey(l.to))
          RouteLink(
            id: l.id,
            from: l.from!,
            to: l.to!,
            kind: l.shownKind,
            violated: violated.contains(l.id),
            label: l.label,
          ),
    ],
    hint: direction,
    cache: routeCache,
    keepClear: flowFrameTitles(data, frames),
    shapes: {
      for (final i in items)
        if (i.shape case final String s) i.id: s,
    },
  );
  final bundleOf = <String, RoutedEdge>{for (final b in routed) for (final id in b.linkIds) id: b};
  final edges = <FlowchartEdge>[];
  for (final l in data.links) {
    final b = bundleOf[l.id];
    if (b == null) continue;
    final lead = b.leadId == l.id;
    edges.add(
      FlowchartEdge(
        l,
        b.points,
        back: back.contains(l.id),
        lead: lead,
        arrowEnd: b.arrowEnd,
        arrowStart: b.arrowStart,
        label: lead ? b.label : null,
        labelRect: lead ? b.labelRect : null,
      ),
    );
  }

  Rect? all;
  void grow(Rect r) => all = all == null ? r : all!.expandToInclude(r);
  nodes.values.forEach(grow);
  for (final e in edges) {
    for (final p in e.points) {
      grow(Rect.fromCenter(center: p, width: 0, height: 0));
    }
    if (e.labelRect != null) grow(e.labelRect!);
  }
  for (final f in frames) {
    grow(f.rect);
  }
  final bounds = (all ?? Rect.zero).inflate(flowchartMargin);
  return FlowchartLayout._(
    nodes: nodes,
    edges: edges,
    order: [for (final i in items) i.id],
    bounds: bounds,
    frames: frames,
    direction: direction == FlowDirection.auto ? FlowDirection.tb : direction,
    crossings: crossings,
  );
}


// The layout graph: leads and depends links between two different items.
List<LayeredEdge> _layoutEdges(FlowData data) {
  final byId = data.itemsById;
  return [
    for (final l in data.links)
      if ((l.shownKind == FlowLinkKind.leads || l.shownKind == FlowLinkKind.depends) &&
          l.from != null &&
          l.to != null &&
          l.from != l.to &&
          byId.containsKey(l.from) &&
          byId.containsKey(l.to))
        LayeredEdge(l.id, l.from!, l.to!),
  ];
}

// The Manual placement: an item with a `pos` is drawn there; the others by
// longest path layers, left to right. Fills [nodes]; returns the back-edges.
Set<String> _legacy(List<FlowItem> items, List<LayeredEdge> edges, Map<String, Rect> nodes) {
  final out = <String, List<(String, String)>>{}; // from -> (to, link id)
  for (final e in edges) {
    (out[e.from] ??= []).add((e.to, e.id));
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
    nodes[item.id] = r;
  }
  return back;
}

/// The positions Auto-arrange gives the items of a Manual [data]: every item
/// that isn't pinned, placed by the layered layout with the pinned items as
/// fixed obstacles, starting where the drawn items start. Whole numbers.
Map<String, (int, int)> flowArrangePositions(FlowData data) {
  final drawn = layoutFlowchart(data);
  final pinned = {for (final i in data.items) if (i.pinned) i.id};
  Rect? area;
  for (final i in data.items) {
    if (pinned.contains(i.id)) continue;
    final r = drawn.nodes[i.id]!;
    area = area == null ? r : area.expandToInclude(r);
  }
  final r = layeredLayout(
    nodes: [for (final i in data.items) i.id],
    edges: _layoutEdges(data),
    groups: {
      for (final i in data.items)
        if (i.group != null && data.groupsById.containsKey(i.group)) i.id: i.group!,
    },
    fixed: {for (final id in pinned) id: drawn.nodes[id]!},
    direction: data.direction,
    origin: area == null ? Offset.zero : Offset(area.left.roundToDouble(), area.top.roundToDouble()),
    nodeWidth: flowNodeWidth,
    nodeHeight: flowNodeHeight,
    layerGap: flowLayerGap,
    nodeGap: flowNodeGap,
  );
  return {for (final e in r.nodes.entries) e.key: (e.value.left.round(), e.value.top.round())};
}

/// The ops of Auto-arrange in a Manual box: each unpinned item's computed
/// `pos`, skipping the ones already there. Empty when nothing moves.
List<FlowOp> flowArrangeOps(FlowData data) {
  final at = flowArrangePositions(data);
  return [
    for (final e in at.entries)
      if (data.itemsById[e.key]?.pos != e.value)
        FlowWireOp.updateItem(e.key, {
          'pos': [e.value.$1, e.value.$2],
        }),
  ];
}

/// The `pos` every item that needs one gets when the user changes a Manual
/// box (a drag, a pin) or turns an Auto box Manual, so nothing moves but what
/// the user moved and no two boxes end up on each other. Whole numbers.
///
/// [drawn] is the layout of the whole box. In a drill-down, [shown] is the
/// layout drawn (of the shown items only): the shown items take their
/// positions from it, and the hidden ones from [drawn] moved as one block
/// clear of the shown block: right of it by two item gaps in a top-down chart,
/// below it by two layer gaps in a left-to-right one, and further on past a
/// hidden item that has a `pos`. The items [moving] are moved by [shift] and
/// always written, but a hidden one (still selected from before) never moves.
/// With [all] (Auto, where `pos` is ignored) every item is written; otherwise
/// (Manual) only an item without a `pos` and the ones moving, since the others
/// are already where they are drawn. A drill-down whose shown items all have a
/// `pos` writes the moving ones only. Hidden items that have a `pos` stay put,
/// so a shown item without one can be saved on top of one of them.
Map<String, (int, int)> flowMaterializedPositions(
  FlowData data,
  FlowchartLayout drawn, {
  FlowchartLayout? shown,
  Set<String> moving = const {},
  Offset shift = Offset.zero,
  bool all = false,
}) {
  final move = Offset(shift.dx.roundToDouble(), shift.dy.roundToDouble());
  final moved = shown == null ? moving : moving.where(shown.nodes.containsKey).toSet();
  final bare = shown == null || data.items.any((i) => i.pos == null && shown.nodes.containsKey(i.id));
  bool written(FlowItem i) => all || (bare && i.pos == null) || moved.contains(i.id);
  Rect? shownBlock, hiddenBlock;
  final inTheWay = <Rect>[];
  var apart = Offset.zero;
  if (shown != null) {
    for (final i in data.items) {
      final s = shown.nodes[i.id];
      if (s != null) {
        final r = moved.contains(i.id) ? s.shift(move) : s;
        shownBlock = shownBlock?.expandToInclude(r) ?? r;
      } else if (written(i)) {
        final r = drawn.nodes[i.id];
        if (r == null) continue;
        hiddenBlock = hiddenBlock?.expandToInclude(r) ?? r;
      } else if (drawn.nodes[i.id] case final Rect r) {
        inTheWay.add(r);
      }
    }
    if (shownBlock != null && hiddenBlock != null) {
      final down = drawn.direction == FlowDirection.lr;
      Offset past(Rect r) => down
          ? Offset(0, (r.bottom + 2 * flowLayerGap - hiddenBlock!.top).roundToDouble())
          : Offset((r.right + 2 * flowNodeGap - hiddenBlock!.left).roundToDouble(), 0);
      apart = past(shownBlock);
      // Nearest first, so one pass clears them all: the block only moves on.
      inTheWay.sort((a, b) => down ? a.top.compareTo(b.top) : a.left.compareTo(b.left));
      for (final r in inTheWay) {
        if (hiddenBlock.shift(apart).overlaps(r)) apart = past(r);
      }
    }
  }
  final out = <String, (int, int)>{};
  for (final i in data.items) {
    if (!written(i)) continue;
    final dx = moved.contains(i.id) ? move.dx.round() : 0, dy = moved.contains(i.id) ? move.dy.round() : 0;
    if (shown?.nodes[i.id] case final Rect r) {
      out[i.id] = (r.left.round() + dx, r.top.round() + dy);
    } else if (drawn.nodes[i.id] case final Rect r) {
      out[i.id] = (r.left.round() + dx + apart.dx.round(), r.top.round() + dy + apart.dy.round());
    }
  }
  return out;
}

/// The ops that write [flowMaterializedPositions], one `updateItem` each.
List<FlowOp> flowMaterializeOps(
  FlowData data,
  FlowchartLayout drawn, {
  FlowchartLayout? shown,
  Set<String> moving = const {},
  Offset shift = Offset.zero,
  bool all = false,
}) => [
  for (final e in flowMaterializedPositions(data, drawn, shown: shown, moving: moving, shift: shift, all: all).entries)
    FlowWireOp.updateItem(e.key, {
      'pos': [e.value.$1, e.value.$2],
    }),
];

/// The ops that turn an Auto box Manual with nothing jumping: `layout:
/// manual` and every item's drawn position (see [flowMaterializedPositions]).
/// One undo step restores the layout key and the positions (and nothing else).
List<FlowOp> flowManualOps(
  FlowData data,
  FlowchartLayout drawn, {
  FlowchartLayout? shown,
  Set<String> moving = const {},
  Offset shift = Offset.zero,
}) => [
  FlowWireOp.setLayout(FlowLayoutMode.manual),
  ...flowMaterializeOps(data, drawn, shown: shown, moving: moving, shift: shift, all: true),
];
