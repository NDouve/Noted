// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'flow_data.dart';

/// One item in the tree, at [depth] (0 for a root).
final class FlowTreeRow {
  const FlowTreeRow(this.item, this.depth, {this.loop = false});

  final FlowItem item;
  final int depth;

  /// The item is a root only because its `parent` chain loops back to it:
  /// it had the smallest id in the loop. Shown with a "Loop" badge.
  final bool loop;
}

/// The rows of one lane: a group, or the items without a (known) group.
final class FlowTreeLane {
  const FlowTreeLane(this.group, this.rows);

  /// Null for the items whose root names no group, or one that is missing.
  final FlowGroup? group;
  final List<FlowTreeRow> rows;
}

/// The one tree walk of a flow, used by the snapshot, the list, the views,
/// Find and export.
///
/// Hierarchy is `parent` only. A `parent` naming a missing item is treated as
/// absent (the value stays stored). Each `parent` loop is broken at its
/// smallest id, which becomes a root with [FlowTreeRow.loop]. Every item
/// appears exactly once, and the walk ends however the data loops.
///
/// Roots are grouped into lanes by their own `group`, in group order, then
/// the lane of items without a known group. Children follow their parent,
/// whatever their own group. Every group has a lane, even an empty one; the
/// lane without a group is listed only when it has rows. Siblings are in
/// `order`, then id.
List<FlowTreeLane> flowTree(FlowData data) {
  final byId = data.itemsById;
  final children = <String, List<FlowItem>>{};
  final roots = <FlowItem>[];
  for (final item in data.items) {
    final p = item.parent;
    if (p != null && p != item.id && byId.containsKey(p)) {
      (children[p] ??= []).add(item);
    } else {
      roots.add(item);
    }
  }

  final visited = <String>{};
  final rowsByRoot = <String, List<FlowTreeRow>>{};
  final loopRoots = <FlowItem>[];

  List<FlowTreeRow> walk(FlowItem root, {required bool loop}) {
    final out = <FlowTreeRow>[];
    // Iterative pre-order walk; the stack holds (item, depth).
    final stack = <(FlowItem, int)>[(root, 0)];
    while (stack.isNotEmpty) {
      final (item, depth) = stack.removeLast();
      if (!visited.add(item.id)) continue;
      out.add(FlowTreeRow(item, depth, loop: loop && identical(item, root)));
      final kids = children[item.id];
      if (kids == null) continue;
      for (var i = kids.length - 1; i >= 0; i--) {
        if (!visited.contains(kids[i].id)) stack.add((kids[i], depth + 1));
      }
    }
    return out;
  }

  for (final r in roots) {
    rowsByRoot[r.id] = walk(r, loop: false);
  }

  // What is left is in a loop or below one. Break each loop at its smallest
  // id, taking the unvisited items in id order so the result is fixed.
  final rest = [for (final i in data.items) if (!visited.contains(i.id)) i]
    ..sort((a, b) => a.id.compareTo(b.id));
  for (final start in rest) {
    if (visited.contains(start.id)) continue;
    // Follow the parent chain until an item repeats: that is the loop.
    final seenAt = <String, int>{};
    final chain = <FlowItem>[];
    var cur = start;
    while (!seenAt.containsKey(cur.id)) {
      seenAt[cur.id] = chain.length;
      chain.add(cur);
      final p = byId[cur.parent]!; // every unvisited item has a known parent
      if (visited.contains(p.id)) break; // cannot happen; guard anyway
      cur = p;
    }
    final loop = seenAt.containsKey(cur.id) ? chain.sublist(seenAt[cur.id]!) : chain;
    var smallest = loop.first;
    for (final i in loop) {
      if (i.id.compareTo(smallest.id) < 0) smallest = i;
    }
    loopRoots.add(smallest);
    rowsByRoot[smallest.id] = walk(smallest, loop: true);
  }

  final allRoots = [...roots, ...loopRoots];
  allRoots.sort((a, b) {
    final c = a.order.compareTo(b.order);
    return c != 0 ? c : a.id.compareTo(b.id);
  });
  final lanes = <FlowTreeLane>[];
  final groupIds = data.groupsById;
  for (final g in data.groups) {
    lanes.add(FlowTreeLane(g, [
      for (final r in allRoots)
        if (r.group == g.id) ...rowsByRoot[r.id]!,
    ]));
  }
  final loose = [
    for (final r in allRoots)
      if (!groupIds.containsKey(r.group)) ...rowsByRoot[r.id]!,
  ];
  if (loose.isNotEmpty) lanes.add(FlowTreeLane(null, loose));
  return lanes;
}

/// [flowTree]'s rows in order, lane after lane.
List<FlowTreeRow> flowTreeRows(FlowData data) => [
  for (final lane in flowTree(data)) ...lane.rows,
];

/// The ids of [id]'s descendants through `parent` (not [id] itself),
/// stopping at loops.
Set<String> flowDescendants(FlowData data, String id) {
  final children = <String, List<String>>{};
  for (final item in data.items) {
    final p = item.parent;
    if (p != null) (children[p] ??= []).add(item.id);
  }
  final out = <String>{};
  final stack = [...?children[id]];
  while (stack.isNotEmpty) {
    final c = stack.removeLast();
    if (c == id || !out.add(c)) continue;
    stack.addAll(children[c] ?? const []);
  }
  return out;
}

/// [phase] and its descendants: what a drill-down from the Roadmap shows.
Set<String> flowScopeOf(FlowData data, String phase) => {phase, ...flowDescendants(data, phase)};

/// [data] with only the items in [ids] and the links whose two ends are both
/// among them; statuses, groups and the top-level fields are kept. A view
/// filter: never stored.
FlowData flowOnly(FlowData data, Set<String> ids) => FlowData(
  top: data.top,
  statuses: data.statuses,
  groups: data.groups,
  items: [
    for (final i in data.items)
      if (ids.contains(i.id)) i,
  ],
  links: [
    for (final l in data.links)
      if (ids.contains(l.from) && ids.contains(l.to)) l,
  ],
);

/// How many links have exactly one end among [ids] (drawn nowhere while a
/// drill-down shows [ids]).
int flowLinksLeaving(FlowData data, Set<String> ids) =>
    data.links.where((l) => ids.contains(l.from) != ids.contains(l.to)).length;
