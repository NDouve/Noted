// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_graph_fixtures.dart';

LayeredResult layered(
  FlowData d, {
  FlowDirection direction = FlowDirection.auto,
  FlowDirection? previous,
  Map<String, Rect> fixed = const {},
  List<String>? nodes,
}) => layeredLayout(
  nodes: nodes ?? [for (final i in d.items) i.id],
  edges: [
    for (final l in d.links)
      if (l.shownKind == FlowLinkKind.leads || l.shownKind == FlowLinkKind.depends) LayeredEdge(l.id, l.from!, l.to!),
  ],
  groups: {
    for (final i in d.items)
      if (i.group != null) i.id: i.group!,
  },
  fixed: fixed,
  direction: direction,
  previous: previous,
  nodeWidth: flowNodeWidth,
  nodeHeight: flowNodeHeight,
  layerGap: flowLayerGap,
  nodeGap: flowNodeGap,
);

void main() {
  group('layers', () {
    test('a chain takes one layer per item, in order', () {
      final r = layered(chain(8));
      expect([for (var i = 0; i < 8; i++) r.layerOf['c0$i']], [0, 1, 2, 3, 4, 5, 6, 7]);
      expect(r.layers, 8);
      expect(r.widest, 1);
      expect(r.crossings, 0);
    });

    test('every link points forward through the layers, except those reversed to break a cycle', () {
      for (final e in fixtures().entries) {
        final r = layered(e.value);
        for (final l in e.value.links) {
          if (l.shownKind == FlowLinkKind.reports) continue;
          final a = r.layerOf[l.from]!, b = r.layerOf[l.to]!;
          if (r.reversed.contains(l.id)) {
            expect(a, greaterThan(b), reason: '${e.key} ${l.id}');
          } else {
            expect(a, lessThan(b), reason: '${e.key} ${l.id}');
          }
        }
      }
    });

    test('cycles are broken at back-edges found by a depth-first search in id order', () {
      final r = layered(cyclic());
      expect(r.reversed, {'l3', 'l6', 'l9'});
    });

    test('a node moves toward its successors when that makes the links shorter', () {
      // x has no predecessor and one link to a node three layers down; the
      // longest-path layer 0 would stretch the link, so x is promoted.
      final d = fflow(
        [for (final i in ['a', 'b', 'c', 'd', 'x']) fitem(i)],
        [flink('1', 'a', 'b'), flink('2', 'b', 'c'), flink('3', 'c', 'd'), flink('4', 'x', 'd')],
      );
      final r = layered(d);
      expect(r.layerOf['x'], 2);
    });
  });

  group('crossings (recorded bounds)', () {
    // The layered order's crossings, dummies included, found on these
    // fixtures. A change that raises one must say why.
    const bounds = {
      'chain': 0,
      'diamond lattice': 0,
      'random DAG of 60': 27,
      'cycles': 0,
      'grouped clusters': 0,
      'home network': 4,
    };
    for (final e in fixtures().entries) {
      test('${e.key}: at most ${bounds[e.key]}', () {
        expect(layered(e.value).crossings, lessThanOrEqualTo(bounds[e.key]!));
      });
    }
  });

  group('determinism', () {
    test('identical input gives identical coordinates, and shuffled link order does too (regression guard)', () {
      for (final e in fixtures().entries) {
        final a = layered(e.value), b = layered(e.value);
        expect(b.nodes, a.nodes, reason: e.key);
        expect(b.frames.map((f) => f.rect).toList(), a.frames.map((f) => f.rect).toList(), reason: e.key);
        final shuffled = e.value.withRecords(FlowKind.link, e.value.links.reversed);
        // FlowData sorts links by id, so the same data comes back.
        expect(layered(shuffled).nodes, a.nodes, reason: e.key);
        final r = math.Random(3);
        final edges = [
          for (final l in e.value.links)
            if (l.shownKind != FlowLinkKind.reports) LayeredEdge(l.id, l.from!, l.to!),
        ]..shuffle(r);
        final c = layeredLayout(
          nodes: [for (final i in e.value.items) i.id],
          edges: edges,
          groups: {
            for (final i in e.value.items)
              if (i.group != null) i.id: i.group!,
          },
          nodeWidth: flowNodeWidth,
          nodeHeight: flowNodeHeight,
          layerGap: flowLayerGap,
          nodeGap: flowNodeGap,
        );
        expect(c.nodes, a.nodes, reason: '${e.key}: shuffled link order');
      }
    });

    test('coordinates are whole numbers and no two boxes overlap (regression guard)', () {
      for (final e in fixtures().entries) {
        final r = layered(e.value);
        final rects = r.nodes.values.toList();
        for (final x in rects) {
          expect(x.left, x.left.roundToDouble(), reason: e.key);
          expect(x.top, x.top.roundToDouble(), reason: e.key);
        }
        for (var i = 0; i < rects.length; i++) {
          for (var j = i + 1; j < rects.length; j++) {
            expect(rects[i].overlaps(rects[j]), isFalse, reason: '${e.key}: $i and $j');
          }
        }
      }
    });
  });

  group('direction', () {
    test('auto is left to right when there are more layers than the widest layer holds', () {
      expect(layered(chain(6)).direction, FlowDirection.lr);
      final wide = fflow([for (var i = 0; i < 8; i++) fitem('w$i')], [flink('l', 'w0', 'w1')]);
      expect(layered(wide).direction, FlowDirection.tb);
      expect(layered(chain(6), direction: FlowDirection.tb).direction, FlowDirection.tb);
      expect(layered(wide, direction: FlowDirection.lr).direction, FlowDirection.lr);
    });

    test('a layer goes along the direction: top down puts layers in rows, left to right in columns', () {
      final tb = layered(chain(4), direction: FlowDirection.tb);
      expect(tb.nodes['c00']!.top, lessThan(tb.nodes['c01']!.top));
      expect(tb.nodes['c00']!.left, tb.nodes['c01']!.left);
      final lr = layered(chain(4), direction: FlowDirection.lr);
      expect(lr.nodes['c00']!.left, lessThan(lr.nodes['c01']!.left));
      expect(lr.nodes['c00']!.top, lr.nodes['c01']!.top);
    });

    test('auto has hysteresis: the ratio must pass 1 by a quarter to turn the chart', () {
      // Layers over the widest layer: 5 / 4 = 1.25 is not past by a quarter.
      expect(resolveAutoDirection(5, 4), FlowDirection.lr);
      expect(resolveAutoDirection(5, 4, previous: FlowDirection.tb), FlowDirection.tb);
      expect(resolveAutoDirection(6, 4, previous: FlowDirection.tb), FlowDirection.lr);
      expect(resolveAutoDirection(4, 5, previous: FlowDirection.lr), FlowDirection.lr);
      expect(resolveAutoDirection(4, 6, previous: FlowDirection.lr), FlowDirection.tb);
      expect(resolveAutoDirection(3, 4), FlowDirection.tb);
    });
  });

  group('groups and pins', () {
    test('the members of a group are contiguous in each layer (regression guard)', () {
      final d = grouped();
      final r = layered(d, direction: FlowDirection.tb);
      final byLayer = <int, List<String>>{};
      for (final i in d.items) {
        (byLayer[r.layerOf[i.id]!] ??= []).add(i.id);
      }
      for (final ids in byLayer.values) {
        ids.sort((a, b) => r.nodes[a]!.left.compareTo(r.nodes[b]!.left));
        final seen = <String>[];
        for (final id in ids) {
          final g = d.itemsById[id]!.group!;
          if (seen.isNotEmpty && seen.last != g) {
            expect(seen.contains(g), isFalse, reason: 'group $g is split in $ids');
          }
          if (seen.isEmpty || seen.last != g) seen.add(g);
        }
      }
    });

    test('a group frame wraps its members, or is drawn per layer when it would enclose another item', () {
      final d = grouped();
      final r = layered(d, direction: FlowDirection.tb);
      final members = {
        for (final g in ['g1', 'g2', 'g3']) g: [for (final i in d.items) if (i.group == g) i.id],
      };
      for (final f in r.frames) {
        final inside = [for (final e in r.nodes.entries) if (f.rect.overlaps(e.value)) e.key];
        expect(inside.every((id) => members[f.group]!.contains(id)), isTrue, reason: '${f.group} frame holds only members');
      }
      for (final g in members.keys) {
        for (final id in members[g]!) {
          expect(r.frames.any((f) => f.group == g && f.rect.contains(r.nodes[id]!.center)), isTrue, reason: id);
        }
      }
    });

    test('pinned boxes are fixed: the others flow around them and never overlap them', () {
      final d = diamondLattice();
      final free = layered(d, direction: FlowDirection.tb);
      // Pin n10 in the middle of where n11 would go.
      final pinned = free.nodes['n11']!.shift(const Offset(10, 0));
      final r = layered(d, direction: FlowDirection.tb, fixed: {'n11': pinned});
      expect(r.nodes.containsKey('n11'), isFalse, reason: 'a pinned item is not laid out');
      for (final e in r.nodes.entries) {
        expect(e.value.overlaps(pinned), isFalse, reason: e.key);
      }
      expect(r.nodes.length, d.items.length - 1);
    });
  });

  test('60 items and 90 links lay out in under 500 ms (median of 5) (regression guard)', () {
    final d = randomDag();
    final times = <int>[];
    for (var i = 0; i < 5; i++) {
      final sw = Stopwatch()..start();
      layered(d);
      times.add(sw.elapsedMilliseconds);
    }
    times.sort();
    expect(times[2], lessThan(500));
  });
}
