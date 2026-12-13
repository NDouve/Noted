// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Flowchart in an Auto and a Manual box: layout from the data alone,
// routes around boxes, Auto-arrange and the first drag.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_graph_fixtures.dart';

void main() {
  group('routes on the fixtures', () {
    // How many times the drawn routes cross, found on these fixtures; a
    // change that raises one must say why.
    const bounds = {
      'chain': 0,
      'diamond lattice': 0,
      'random DAG of 60': 16,
      'cycles': 0,
      'grouped clusters': 0,
      'home network': 4,
    };
    for (final e in fixtures().entries) {
      test('${e.key}: routes cross at most ${bounds[e.key]} times, none behind a box', () {
        final l = layoutFlowchart(e.value);
        expect(routeCrossings(l), lessThanOrEqualTo(bounds[e.key]!));
        expect(routesBehindBoxes(l), isEmpty);
        expect(nodesOverlap(l), isFalse);
      });
    }
  });

  group('Auto and Manual', () {
    final items = [
      fitem('a', more: {'pos': [900, 700]}),
      fitem('b', more: {'pos': [20, 10]}),
      fitem('c'),
    ];
    final links = [flink('l1', 'a', 'b'), flink('l2', 'b', 'c')];

    test('Auto ignores pos but keeps it; Manual draws from it', () {
      final auto = fflow(items, links);
      final manual = fflow(items, links, top: const {'view': 'flow', 'layout': 'manual'});
      expect(layoutFlowchart(manual).nodes['a']!.topLeft, const Offset(900, 700));
      expect(layoutFlowchart(auto).nodes['a']!.topLeft, isNot(const Offset(900, 700)));
      expect(auto.itemsById['a']!.pos, (900, 700));
      expect(layoutFlowchart(auto).nodes['b']!.topLeft, isNot(const Offset(20, 10)));
    });

    // Regression guards: they pass without the change.
    test('a box with no layout key draws from pos, as before (regression guard)', () {
      final old = fflow(items, links, top: const {'view': 'flow'});
      expect(old.layoutMode, FlowLayoutMode.manual);
      expect(layoutFlowchart(old).nodes['a']!.topLeft, const Offset(900, 700));
      expect(layoutFlowchart(old).nodes['b']!.topLeft, const Offset(20, 10));
    });

    test('in Manual an item without pos keeps today\'s placement, by layers from the first row (regression guard)', () {
      final manual = fflow(items, links, top: const {'view': 'flow', 'layout': 'manual'});
      final c = layoutFlowchart(manual).nodes['c']!;
      expect(c.topLeft, const Offset(0, 2 * (flowNodeHeight + flowLayerGap)));
    });

    test('identical data gives identical coordinates and routes, however the lists were built (regression guard)', () {
      for (final e in fixtures().entries) {
        final a = layoutFlowchart(e.value);
        final shuffled = e.value
            .withRecords(FlowKind.item, e.value.items.reversed)
            .withRecords(FlowKind.link, e.value.links.reversed);
        final b = layoutFlowchart(shuffled);
        expect(b.nodes, a.nodes, reason: e.key);
        expect([for (final x in b.edges) x.points], [for (final x in a.edges) x.points], reason: e.key);
        expect([for (final x in b.edges) x.labelRect], [for (final x in a.edges) x.labelRect], reason: e.key);
        expect(b.bounds, a.bounds, reason: e.key);
      }
    });

    test('node coordinates are whole numbers, and so are the ports of the routes (regression guard)', () {
      final l = layoutFlowchart(homeNetwork());
      for (final r in l.nodes.values) {
        expect(r.topLeft.dx, r.topLeft.dx.roundToDouble());
        expect(r.topLeft.dy, r.topLeft.dy.roundToDouble());
      }
      for (final e in l.edges) {
        expect(e.points.first.dx, e.points.first.dx.roundToDouble());
        expect(e.points.first.dy, e.points.first.dy.roundToDouble());
      }
    });

    test('an automatic direction keeps its last answer until the ratio passes by a quarter', () {
      // 5 layers, widest 4: a ratio of 1.25.
      final d = fflow(
        [for (var i = 0; i < 5; i++) fitem('n$i'), for (var i = 0; i < 3; i++) fitem('s$i')],
        [
          for (var i = 0; i < 4; i++) flink('c$i', 'n$i', 'n${i + 1}'),
          for (var i = 0; i < 3; i++) flink('f$i', 'n0', 's$i'),
        ],
      );
      expect(layoutFlowchart(d).direction, FlowDirection.lr);
      expect(layoutFlowchart(d, previousDirection: FlowDirection.tb).direction, FlowDirection.tb);
      expect(layoutFlowchart(d.withTop({'direction': 'tb'}), previousDirection: FlowDirection.lr).direction, FlowDirection.tb);
    });

    test('an Auto layout draws a frame around each group', () {
      final l = layoutFlowchart(grouped());
      expect({for (final f in l.frames) f.group}, {'g1', 'g2', 'g3'});
      expect(layoutFlowchart(grouped().withTop({'layout': 'manual'})).frames, isEmpty);
    });
  });

  group('a drag', () {
    test('the links that touch a moved item are plain connectors; every other route is reused as it is', () {
      final d = homeNetwork();
      final base = layoutFlowchart(d);
      final dragged = base.dragged({'files'}, const Offset(30, 20));
      expect(dragged.nodes['files'], base.nodes['files']!.shift(const Offset(30, 20)));
      expect(dragged.nodes['router'], base.nodes['router']);
      for (var i = 0; i < base.edges.length; i++) {
        final b = base.edges[i], x = dragged.edges[i];
        final touches = b.link.from == 'files' || b.link.to == 'files';
        if (touches) {
          expect(x.points, flowConnector(dragged.nodes[b.link.from]!, dragged.nodes[b.link.to]!), reason: b.link.id);
        } else {
          expect(identical(x, b), isTrue, reason: '${b.link.id} is reused');
        }
      }
    });

    test('60 items and 90 links: a drag frame costs nothing like a full layout (regression guard)', () {
      final base = layoutFlowchart(randomDag());
      final sw = Stopwatch()..start();
      for (var i = 0; i < 20; i++) {
        base.dragged({'r10', 'r11'}, Offset(i.toDouble(), 3));
      }
      expect(sw.elapsedMilliseconds / 20, lessThan(50));
    });
  });

  group('Auto-arrange and the first drag, as ops', () {
    FlowData manual() => fflow(
      [
        fitem('a', more: {'pos': [500, 500]}),
        fitem('b', more: {'pos': [10, 20]}),
        fitem('c', more: {'pos': [700, 40], 'pin': true}),
        fitem('d'),
      ],
      [flink('1', 'a', 'b'), flink('2', 'b', 'c'), flink('3', 'c', 'd')],
      top: const {'view': 'flow', 'layout': 'manual'},
    );

    test('Auto-arrange writes a position for the items that are not pinned, and leaves the pinned one', () {
      final d = manual();
      final r = applyFlowOps(d, flowArrangeOps(d)) as FlowOpsApplied;
      expect(r.data.itemsById['c']!.pos, (700, 40));
      expect(r.data.itemsById['c']!.pinned, isTrue);
      for (final id in ['a', 'b', 'd']) {
        expect(r.data.itemsById[id]!.pos, isNotNull, reason: id);
      }
      expect(r.data.layoutMode, FlowLayoutMode.manual, reason: 'Auto-arrange never changes layout');
      // The drawn result has no overlap, and nothing sits on the pinned item.
      final l = layoutFlowchart(r.data);
      expect(nodesOverlap(l), isFalse);
      // One undo step restores the earlier positions.
      final back = applyFlowOps(r.data, r.inverse) as FlowOpsApplied;
      expect(back.data, d);
    });

    test('Auto-arrange is the same layout twice: a second run writes nothing (regression guard)', () {
      final d = manual();
      final once = (applyFlowOps(d, flowArrangeOps(d)) as FlowOpsApplied).data;
      expect(flowArrangeOps(once), isEmpty);
    });

    test('the first drag in an Auto box writes layout manual, every item\'s drawn position, and the moved one\'s new position', () {
      final d = homeNetwork();
      final drawn = layoutFlowchart(d);
      final ops = flowManualOps(d, drawn, moving: {'files'}, shift: const Offset(40, -16));
      final r = applyFlowOps(d, ops) as FlowOpsApplied;
      expect(r.data.layoutMode, FlowLayoutMode.manual);
      final after = layoutFlowchart(r.data);
      for (final e in drawn.nodes.entries) {
        final want = e.key == 'files' ? e.value.shift(const Offset(40, -16)) : e.value;
        expect(after.nodes[e.key], want, reason: '${e.key} did not jump');
      }
      // One undo step: back to Auto, and the stored positions as they were (none).
      final back = (applyFlowOps(r.data, r.inverse) as FlowOpsApplied).data;
      expect(back.layoutMode, FlowLayoutMode.auto);
      expect(back.items.every((i) => i.pos == null), isTrue);
      expect(back, d);
    });

    test('the undo of the first drag restores only layout and positions, not a later direction (regression guard; the rule itself is tested in noted_core)', () {
      final d = homeNetwork();
      final r = applyFlowOps(d, flowManualOps(d, layoutFlowchart(d))) as FlowOpsApplied;
      final later = r.data.withTop({'direction': 'tb'});
      final back = (applyFlowOps(later, r.inverse) as FlowOpsApplied).data;
      expect(back.layoutMode, FlowLayoutMode.auto);
      expect(back.direction, FlowDirection.tb);
    });
  });
}

