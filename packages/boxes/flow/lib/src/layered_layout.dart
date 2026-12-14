// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:noted_core/noted_core.dart' show FlowDirection;

// The Flowchart's automatic layout (task 9): a layered drawing of a directed
// graph. Pure Dart over ids and numbers, deterministic: every tie breaks by
// the order of `nodes` and then by id, every pass count is fixed, and nothing
// is random.
//
//  1. Cycles: a depth-first search in id order reverses back-edges.
//  2. Layers: longest path, then a bounded promotion pass (at most 4n moves)
//     that moves a node toward its successors while the links get shorter.
//  3. Long links get one dummy node per layer crossed (`<link id>:<layer>`).
//  4. Crossings: up to 24 down and up sweeps by median (barycenter breaks
//     ties), the best order kept, then adjacent transposes until none helps.
//     The members of a group stay contiguous in each layer.
//  5. Coordinates: sweeps that pull each node toward its neighbours (dummies
//     weigh more, so long links run straight), each layer solved exactly for
//     the node gaps by isotonic regression.
//  6. Direction, group frames, and pinned rectangles the others flow around.

/// A link of the layout graph.
final class LayeredEdge {
  const LayeredEdge(this.id, this.from, this.to);

  final String id;
  final String from;
  final String to;
}

/// A group's frame: one around all its members, or one per layer when that
/// frame would enclose an item that is not a member.
final class LayeredFrame {
  const LayeredFrame(this.group, this.rect);

  final String group;
  final Rect rect;
}

/// What [layeredLayout] computed.
final class LayeredResult {
  const LayeredResult({
    required this.nodes,
    required this.frames,
    required this.direction,
    required this.layers,
    required this.widest,
    required this.crossings,
    required this.reversed,
    required this.layerOf,
  });

  /// Each laid-out node's rectangle (the pinned ones are not here).
  final Map<String, Rect> nodes;
  final List<LayeredFrame> frames;

  /// [FlowDirection.lr] or [FlowDirection.tb].
  final FlowDirection direction;

  /// How many layers, and how many real nodes the widest one holds.
  final int layers;
  final int widest;

  /// The crossings of the layered order (dummies included), before routing.
  final int crossings;

  /// The ids of the links reversed to break a cycle.
  final Set<String> reversed;

  /// Each node's layer.
  final Map<String, int> layerOf;
}

/// The margin of a group's frame around its members.
const double layeredFrameMargin = 12;

/// The room a frame's name takes above its members.
const double layeredFrameTitle = 14;

const double _dummyAcross = 6;
const double _dummyGap = 16;

/// The direction [FlowDirection.auto] resolves to: left to right when there
/// are more [layers] than the [widest] layer holds nodes, else top down. With
/// a [previous] answer the ratio must pass 1 by a quarter (25%) to change it,
/// so a small edit doesn't turn the chart.
FlowDirection resolveAutoDirection(int layers, int widest, {FlowDirection? previous}) {
  if (widest <= 0) return previous ?? FlowDirection.tb;
  final r = layers / widest;
  if (previous == FlowDirection.lr) return r < 1 / 1.25 ? FlowDirection.tb : FlowDirection.lr;
  if (previous == FlowDirection.tb) return r > 1.25 ? FlowDirection.lr : FlowDirection.tb;
  return r > 1 ? FlowDirection.lr : FlowDirection.tb;
}

class _G {
  final List<String> id = [];
  final List<bool> dummy = [];
  final List<int> layer = [];
  final List<String?> group = [];
  // The sort rank: a real node's index in the caller's order; a dummy takes
  // its link's first end's rank plus a half.
  final List<double> rank = [];
  final List<List<int>> up = [];
  final List<List<int>> down = [];
  final List<double> across = [];
  final List<double> along = [];

  int add(String i, bool d, int l, String? g, double r, double acr, double alo) {
    id.add(i);
    dummy.add(d);
    layer.add(l);
    group.add(g);
    rank.add(r);
    up.add([]);
    down.add([]);
    across.add(acr);
    along.add(alo);
    return id.length - 1;
  }
}

/// Lays out [nodes] (ids, in the order that breaks ties) joined by [edges].
///
/// [groups] maps a node to its group; [fixed] holds pinned rectangles: those
/// nodes are not laid out, and the others flow around them. [direction] is
/// resolved as [resolveAutoDirection] says, with [previous] for its
/// hysteresis. Coordinates are whole numbers, the top-left of the laid-out
/// nodes at [origin].
LayeredResult layeredLayout({
  required List<String> nodes,
  required List<LayeredEdge> edges,
  Map<String, String> groups = const {},
  Map<String, Rect> fixed = const {},
  FlowDirection direction = FlowDirection.auto,
  FlowDirection? previous,
  Offset origin = Offset.zero,
  required double nodeWidth,
  required double nodeHeight,
  required double layerGap,
  required double nodeGap,
}) {
  final ids = [for (final n in nodes) if (!fixed.containsKey(n)) n];
  final rankOf = {for (final (i, n) in ids.indexed) n: i};
  if (ids.isEmpty) {
    return const LayeredResult(
      nodes: {},
      frames: [],
      direction: FlowDirection.tb,
      layers: 0,
      widest: 0,
      crossings: 0,
      reversed: {},
      layerOf: {},
    );
  }

  // 1. The graph: unique links between two different laid-out nodes.
  final sorted = [
    for (final e in edges)
      if (e.from != e.to && rankOf.containsKey(e.from) && rankOf.containsKey(e.to)) e,
  ]..sort((a, b) {
      var c = a.from.compareTo(b.from);
      if (c == 0) c = a.to.compareTo(b.to);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
  final outs = <String, List<LayeredEdge>>{};
  for (final e in sorted) {
    (outs[e.from] ??= []).add(e);
  }
  final reversed = <String>{};
  final state = <String, int>{};
  final byId = [...ids]..sort();
  for (final root in byId) {
    if (state.containsKey(root)) continue;
    final stack = <(String, int)>[(root, 0)];
    state[root] = 1;
    while (stack.isNotEmpty) {
      final (node, next) = stack.last;
      final list = outs[node] ?? const <LayeredEdge>[];
      if (next >= list.length) {
        stack.removeLast();
        state[node] = 2;
        continue;
      }
      stack[stack.length - 1] = (node, next + 1);
      final e = list[next];
      final s = state[e.to];
      if (s == 1) {
        reversed.add(e.id);
      } else if (s == null) {
        state[e.to] = 1;
        stack.add((e.to, 0));
      }
    }
  }
  // The oriented, unique links (a link and its reverse share one).
  final oriented = <String, LayeredEdge>{};
  for (final e in sorted) {
    final (a, b) = reversed.contains(e.id) ? (e.to, e.from) : (e.from, e.to);
    oriented.putIfAbsent('$a\u0000$b', () => LayeredEdge(e.id, a, b));
  }
  final dag = oriented.values.toList()
    ..sort((x, y) {
      var c = x.from.compareTo(y.from);
      if (c == 0) c = x.to.compareTo(y.to);
      return c != 0 ? c : x.id.compareTo(y.id);
    });

  // 2. Layers.
  final succ = <String, List<String>>{};
  final pred = <String, List<String>>{};
  final indegree = <String, int>{for (final n in byId) n: 0};
  for (final e in dag) {
    (succ[e.from] ??= []).add(e.to);
    (pred[e.to] ??= []).add(e.from);
    indegree[e.to] = indegree[e.to]! + 1;
  }
  final layer = <String, int>{for (final n in byId) n: 0};
  final ready = [for (final n in byId) if (indegree[n] == 0) n];
  for (var head = 0; head < ready.length; head++) {
    final n = ready[head];
    for (final m in succ[n] ?? const <String>[]) {
      layer[m] = math.max(layer[m]!, layer[n]! + 1);
      indegree[m] = indegree[m]! - 1;
      if (indegree[m] == 0) ready.add(m);
    }
  }
  var moves = 0;
  final maxMoves = 4 * ids.length;
  for (var changed = true; changed && moves < maxMoves;) {
    changed = false;
    for (final n in byId) {
      final s = succ[n];
      if (s == null || s.length <= (pred[n]?.length ?? 0)) continue;
      final target = s.map((m) => layer[m]!).reduce(math.min) - 1;
      if (target > layer[n]!) {
        layer[n] = target;
        moves++;
        changed = true;
        if (moves >= maxMoves) break;
      }
    }
  }
  final lowest = layer.values.reduce(math.min);
  if (lowest != 0) layer.updateAll((_, v) => v - lowest);
  final layerCount = layer.values.reduce(math.max) + 1;

  // Direction, from the real nodes per layer.
  final perLayer = List<int>.filled(layerCount, 0);
  for (final n in ids) {
    perLayer[layer[n]!]++;
  }
  final widest = perLayer.reduce(math.max);
  final resolved = direction == FlowDirection.auto
      ? resolveAutoDirection(layerCount, widest, previous: previous)
      : direction;
  final tb = resolved == FlowDirection.tb;
  final realAcross = tb ? nodeWidth : nodeHeight;
  final realAlong = tb ? nodeHeight : nodeWidth;

  // 3. Dummies.
  final g = _G();
  final index = <String, int>{};
  for (final n in ids) {
    index[n] = g.add(n, false, layer[n]!, groups[n], rankOf[n]!.toDouble(), realAcross, realAlong);
  }
  for (final e in dag) {
    var prev = index[e.from]!;
    final lo = layer[e.from]!, hi = layer[e.to]!;
    for (var l = lo + 1; l < hi; l++) {
      final d = g.add('${e.id}:$l', true, l, null, rankOf[e.from]! + 0.5, _dummyAcross, 1);
      g.down[prev].add(d);
      g.up[d].add(prev);
      prev = d;
    }
    final to = index[e.to]!;
    g.down[prev].add(to);
    g.up[to].add(prev);
  }

  // 4. Order within each layer.
  final order = List.generate(layerCount, (_) => <int>[]);
  final pos = List<int>.filled(g.id.length, 0);
  for (var n = 0; n < g.id.length; n++) {
    order[g.layer[n]].add(n);
  }
  int byRank(int a, int b) {
    final c = g.rank[a].compareTo(g.rank[b]);
    return c != 0 ? c : g.id[a].compareTo(g.id[b]);
  }

  void setPos(int l) {
    for (var i = 0; i < order[l].length; i++) {
      pos[order[l][i]] = i;
    }
  }

  // Puts [layerNodes] in order of [key] with each group's members together:
  // a group is one block, placed by the mean of its members' keys.
  List<int> arrange(List<int> layerNodes, double Function(int) key) {
    final blocks = <String, List<int>>{};
    final units = <List<int>>[];
    for (final n in layerNodes) {
      final grp = g.group[n];
      if (grp == null) {
        units.add([n]);
      } else {
        final b = blocks[grp];
        if (b == null) {
          final created = <int>[n];
          blocks[grp] = created;
          units.add(created);
        } else {
          b.add(n);
        }
      }
    }
    int cmp(int a, int b) {
      final c = key(a).compareTo(key(b));
      if (c != 0) return c;
      final p = pos[a].compareTo(pos[b]);
      return p != 0 ? p : byRank(a, b);
    }

    double unitKey(List<int> u) => u.map(key).reduce((a, b) => a + b) / u.length;
    for (final u in units) {
      u.sort(cmp);
    }
    final keyed = [for (final u in units) (unitKey(u), u)]
      ..sort((a, b) {
        final c = a.$1.compareTo(b.$1);
        return c != 0 ? c : cmp(a.$2.first, b.$2.first);
      });
    return [for (final k in keyed) ...k.$2];
  }

  // The first order: layer by layer, by the barycenter of the layer above.
  order[0] = arrange(order[0], (n) => g.rank[n]);
  setPos(0);
  for (var l = 1; l < layerCount; l++) {
    order[l] = arrange(order[l], (n) {
      final u = g.up[n];
      if (u.isEmpty) return g.rank[n];
      return u.map((x) => pos[x]).reduce((a, b) => a + b) / u.length;
    });
    setPos(l);
  }

  int crossingsBetween(int l) {
    // The edges from layer l to l+1 as a sequence of lower positions, in
    // order of the upper position; the crossings are its inversions.
    final seq = <int>[];
    for (final u in order[l]) {
      final lows = [for (final d in g.down[u]) pos[d]]..sort();
      seq.addAll(lows);
    }
    final size = order[l + 1].length + 1;
    final tree = List<int>.filled(size + 1, 0);
    var count = 0;
    for (var j = 0; j < seq.length; j++) {
      var i = seq[j] + 1, le = 0;
      for (var k = i; k > 0; k -= k & -k) {
        le += tree[k];
      }
      count += j - le;
      for (; i <= size; i += i & -i) {
        tree[i]++;
      }
    }
    return count;
  }

  int totalCrossings() {
    var c = 0;
    for (var l = 0; l + 1 < layerCount; l++) {
      c += crossingsBetween(l);
    }
    return c;
  }

  double medianOf(List<int> positions) {
    final p = [...positions]..sort();
    final m = p.length;
    if (m.isOdd) return p[m ~/ 2].toDouble();
    if (m == 2) return (p[0] + p[1]) / 2;
    final left = p[m ~/ 2 - 1] - p[0], right = p[m - 1] - p[m ~/ 2];
    if (left + right == 0) return (p[m ~/ 2 - 1] + p[m ~/ 2]) / 2;
    return (p[m ~/ 2 - 1] * right + p[m ~/ 2] * left) / (left + right);
  }

  for (var l = 0; l < layerCount; l++) {
    setPos(l);
  }
  var best = [for (final o in order) [...o]];
  var bestCount = totalCrossings();
  for (var iter = 0; iter < 24 && bestCount > 0; iter++) {
    final down = iter.isEven;
    final layersToDo = down ? [for (var l = 1; l < layerCount; l++) l] : [for (var l = layerCount - 2; l >= 0; l--) l];
    for (final l in layersToDo) {
      final ref = down ? l - 1 : l + 1;
      final scale = order[ref].isEmpty ? 1.0 : order[ref].length / order[l].length;
      order[l] = arrange(order[l], (n) {
        final nb = down ? g.up[n] : g.down[n];
        if (nb.isEmpty) return pos[n] * scale;
        final p = [for (final x in nb) pos[x]];
        return medianOf(p) + (p.reduce((a, b) => a + b) / p.length) / 1e6;
      });
      setPos(l);
    }
    final c = totalCrossings();
    if (c < bestCount) {
      bestCount = c;
      best = [for (final o in order) [...o]];
    }
  }
  for (var l = 0; l < layerCount; l++) {
    order[l] = [...best[l]];
    setPos(l);
  }

  // Transpose: swap adjacent nodes while it lowers the crossings they make.
  int pairCrossings(int u, int v) {
    var c = 0;
    for (final a in g.up[u]) {
      for (final b in g.up[v]) {
        if (pos[a] > pos[b]) c++;
      }
    }
    for (final a in g.down[u]) {
      for (final b in g.down[v]) {
        if (pos[a] > pos[b]) c++;
      }
    }
    return c;
  }

  for (var pass = 0; pass < 20; pass++) {
    var improved = false;
    for (var l = 0; l < layerCount; l++) {
      for (var i = 0; i + 1 < order[l].length; i++) {
        final u = order[l][i], v = order[l][i + 1];
        if (g.group[u] != g.group[v]) continue;
        final before = pairCrossings(u, v);
        final after = pairCrossings(v, u);
        if (after < before) {
          order[l][i] = v;
          order[l][i + 1] = u;
          pos[v] = i;
          pos[u] = i + 1;
          improved = true;
        }
      }
    }
    if (!improved) break;
  }
  final crossings = totalCrossings();

  // 5. Coordinates across the layers.
  double gapOf(int u, int v) {
    if (g.dummy[u] || g.dummy[v]) return _dummyGap;
    var gap = nodeGap;
    if (g.group[u] != g.group[v]) gap += 2 * layeredFrameMargin;
    return gap;
  }

  final x = List<double>.filled(g.id.length, 0);
  final offsets = <List<double>>[];
  for (var l = 0; l < layerCount; l++) {
    final o = <double>[];
    var at = 0.0;
    for (var i = 0; i < order[l].length; i++) {
      final n = order[l][i];
      if (i > 0) at += g.across[order[l][i - 1]] / 2 + gapOf(order[l][i - 1], n) + g.across[n] / 2;
      o.add(at);
    }
    final shift = o.isEmpty ? 0 : o.last / 2;
    for (var i = 0; i < o.length; i++) {
      o[i] -= shift;
      x[order[l][i]] = o[i];
    }
    offsets.add(o);
  }

  void solve(int l, List<int> Function(int) neighbours) {
    final list = order[l];
    if (list.isEmpty) return;
    final c = List<double>.filled(list.length, 0);
    for (var i = 1; i < list.length; i++) {
      c[i] = c[i - 1] + g.across[list[i - 1]] / 2 + gapOf(list[i - 1], list[i]) + g.across[list[i]] / 2;
    }
    // Blocks of equal mean, merged while they are out of order.
    final sumWz = <double>[], sumW = <double>[], count = <int>[];
    for (var i = 0; i < list.length; i++) {
      final n = list[i];
      final nb = neighbours(n);
      final target = nb.isEmpty ? x[n] : nb.map((m) => x[m]).reduce((a, b) => a + b) / nb.length;
      final w = (nb.isEmpty ? 0.5 : (g.dummy[n] ? 4.0 : 1.0) * math.min(nb.length, 4));
      sumWz.add(w * (target - c[i]));
      sumW.add(w);
      count.add(1);
      while (sumW.length > 1 && sumWz[sumW.length - 2] / sumW[sumW.length - 2] > sumWz.last / sumW.last) {
        final k = sumW.length - 1;
        sumWz[k - 1] += sumWz[k];
        sumW[k - 1] += sumW[k];
        count[k - 1] += count[k];
        sumWz.removeLast();
        sumW.removeLast();
        count.removeLast();
      }
    }
    var i = 0;
    for (var b = 0; b < sumW.length; b++) {
      final mean = sumWz[b] / sumW[b];
      for (var k = 0; k < count[b]; k++, i++) {
        x[list[i]] = mean + c[i];
      }
    }
  }

  for (var it = 0; it < 8; it++) {
    for (var l = 1; l < layerCount; l++) {
      solve(l, (n) => g.up[n]);
    }
    for (var l = layerCount - 2; l >= 0; l--) {
      solve(l, (n) => g.down[n]);
    }
  }
  for (var l = 0; l < layerCount; l++) {
    solve(l, (n) => [...g.up[n], ...g.down[n]]);
  }

  // Layer positions along the other axis.
  final thickness = List<double>.filled(layerCount, 0);
  for (var n = 0; n < g.id.length; n++) {
    thickness[g.layer[n]] = math.max(thickness[g.layer[n]], g.dummy[n] ? 1.0 : realAlong);
  }
  final start = List<double>.filled(layerCount, 0);
  for (var l = 1; l < layerCount; l++) {
    start[l] = start[l - 1] + thickness[l - 1] + layerGap;
  }

  // The real nodes' rectangles, whole numbers, from the origin.
  var minAcross = double.infinity;
  for (var n = 0; n < ids.length; n++) {
    minAcross = math.min(minAcross, x[n] - g.across[n] / 2);
  }
  final rects = <String, Rect>{};
  for (var n = 0; n < ids.length; n++) {
    final a = (x[n] - g.across[n] / 2 - minAcross).roundToDouble();
    final l = start[g.layer[n]];
    final left = tb ? a : l;
    final top = tb ? l : a;
    rects[g.id[n]] = Rect.fromLTWH(left + origin.dx, top + origin.dy, nodeWidth, nodeHeight);
  }

  // Pinned items are fixed: a node that overlaps one (or a node already
  // placed) moves along the layer, the nearest free place first.
  if (fixed.isNotEmpty) {
    final placed = <Rect>[for (final r in fixed.values) r.inflate(nodeGap / 2)];
    final step = (tb ? nodeWidth : nodeHeight) / 2 + nodeGap / 2;
    for (var l = 0; l < layerCount; l++) {
      for (final n in order[l]) {
        if (g.dummy[n]) continue;
        final id = g.id[n];
        var r = rects[id]!;
        for (var k = 0; k < 400; k++) {
          final blocked = placed.any((p) => p.overlaps(r.inflate(nodeGap / 2 - 0.5)));
          if (!blocked) break;
          final s = ((k + 2) ~/ 2) * step * (k.isEven ? 1 : -1);
          r = rects[id]!.shift(tb ? Offset(s, 0) : Offset(0, s));
        }
        rects[id] = r;
        placed.add(r);
      }
    }
  }

  return LayeredResult(
    nodes: rects,
    frames: _frames(rects, groups, layer, tb),
    direction: resolved,
    layers: layerCount,
    widest: widest,
    crossings: crossings,
    reversed: reversed,
    layerOf: {for (final n in ids) n: layer[n]!},
  );
}

// One frame per group around its members, or one per layer when that frame
// would enclose an item that is not a member.
List<LayeredFrame> _frames(Map<String, Rect> rects, Map<String, String> groups, Map<String, int> layer, bool tb) {
  final members = <String, List<String>>{};
  for (final e in rects.entries) {
    final g = groups[e.key];
    if (g != null) (members[g] ??= []).add(e.key);
  }
  Rect frameOf(Iterable<String> ids) {
    var u = rects[ids.first]!;
    for (final id in ids) {
      u = u.expandToInclude(rects[id]!);
    }
    return Rect.fromLTRB(
      u.left - layeredFrameMargin,
      u.top - layeredFrameMargin - layeredFrameTitle,
      u.right + layeredFrameMargin,
      u.bottom + layeredFrameMargin,
    );
  }

  final out = <LayeredFrame>[];
  final names = members.keys.toList()..sort();
  for (final gname in names) {
    final ids = members[gname]!..sort();
    final whole = frameOf(ids);
    final set = ids.toSet();
    final encloses = rects.entries.any((e) => !set.contains(e.key) && e.value.overlaps(whole));
    if (!encloses) {
      out.add(LayeredFrame(gname, whole));
      continue;
    }
    final byLayer = <int, List<String>>{};
    for (final id in ids) {
      (byLayer[layer[id] ?? 0] ??= []).add(id);
    }
    for (final l in byLayer.keys.toList()..sort()) {
      out.add(LayeredFrame(gname, frameOf(byLayer[l]!)));
    }
  }
  return out;
}
