// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Long links across a crowded Manual chart: no route passes behind a box
// (the search has no budget of its own), and an edit that changes no geometry
// reuses the routes.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_graph_fixtures.dart';
import 'flow_test_support.dart';

void main() {
  group('long links', () {
    for (final (n, k) in [(40, 60), (60, 90), (100, 150)]) {
      test('$n items and $k random long links: every link is drawn and no route passes behind a box', () {
        final d = longLinkFlow(n, k);
        expect(d.links, hasLength(k), reason: 'the fixture made every link');
        final l = layoutFlowchart(d);
        expect(l.edges, hasLength(k));
        expect(routesBehindBoxes(l), isEmpty);
      });
    }
  });

  group('close boxes', () {
    // Boxes [gap] apart on a grid, links to near neighbours only.
    FlowData tight(int n, int links, double gap) {
      final r = math.Random(5);
      const w = 12;
      String id(int i) => 'i${i.toString().padLeft(4, '0')}';
      final out = <FlowLink>[], made = <String>{};
      while (out.length < links) {
        final a = r.nextInt(n), b = a + [1, 2, w, w + 1, 2 * w][r.nextInt(5)];
        if (b >= n || !made.add('$a-$b')) continue;
        out.add(flink('l${out.length.toString().padLeft(3, '0')}', id(a), id(b)));
      }
      return fflow(
        [
          for (var i = 0; i < n; i++)
            fitem(id(i), more: {
              'pos': [((i % w) * (flowNodeWidth + gap)).round(), ((i ~/ w) * (flowNodeHeight + gap)).round()],
            }),
        ],
        out,
        top: {'view': 'flow', 'layout': 'manual'},
      );
    }

    for (final gap in [16.0, 22.0, 3.0, 1.0]) {
      test('boxes ${gap.round()} px apart: no route passes behind a box, and the searches stay short', () {
        final cache = RouteCache();
        final l = layoutFlowchart(tight(100, 130, gap), routeCache: cache);
        expect(l.edges, hasLength(130));
        expect(routesBehindBoxes(l, by: 0), isEmpty);
        // Counted, not timed: the search that went through boxes took millions.
        expect(cache.stats.expansions, lessThan(600000));
      });
    }

    test('links to a box walled in by overlapping boxes do not search the whole grid', () {
      // A ring of overlapping boxes around one box, beside a large chart.
      final ring = <FlowItem>[
        for (final (k, (x, y)) in [(-100, -40), (40, -40), (-100, 20), (40, 20), (-100, 60), (40, 60), (-150, 0), (150, 0)].indexed)
          fitem('r$k', more: {'pos': [x - 2000, y]}),
        fitem('walled', more: {'pos': [-2000, 10]}),
      ];
      final base = longLinkFlow(100, 10);
      final d = fflow(
        [...base.items, ...ring],
        [...base.links, for (var i = 0; i < 40; i++) flink('w${i.toString().padLeft(2, '0')}', base.items[i].id, 'walled')],
        top: {'view': 'flow', 'layout': 'manual'},
      );
      final cache = RouteCache();
      final l = layoutFlowchart(d, routeCache: cache);
      expect(l.edges, hasLength(50), reason: 'every link is drawn');
      expect(cache.stats.expansions, lessThan(1500000));
    });
  });

  group('reusing routes', () {
    test('an edit that changes no geometry reuses the routes; one that moves a box routes again', () {
      final d = longLinkFlow(30, 40);
      final cache = RouteCache();
      final first = layoutFlowchart(d, routeCache: cache);
      expect((cache.computed, cache.reused), (1, 0));
      expect(cache.stats.searches, greaterThan(0));
      final searches = cache.stats.searches;

      // A title and a status change: another FlowData, the same boxes and links.
      final first0 = d.items.first;
      final edited = d.withRecords(FlowKind.item, [
        first0.withFields({'title': 'Another title', 'status': 'done'}) as FlowItem,
        ...d.items.skip(1),
      ]);
      final second = layoutFlowchart(edited, routeCache: cache);
      expect((cache.computed, cache.reused), (1, 1));
      expect(cache.stats.searches, searches, reason: 'no search ran');
      for (var i = 0; i < first.edges.length; i++) {
        expect(second.edges[i].points, first.edges[i].points);
      }

      // A box that moves, a link that is added, a label that changes: routed again.
      final moved = d.withRecords(FlowKind.item, [
        first0.withFields({'pos': [-300, -300]}) as FlowItem,
        ...d.items.skip(1),
      ]);
      layoutFlowchart(moved, routeCache: cache);
      expect(cache.computed, 2);
      layoutFlowchart(d.withRecords(FlowKind.link, [...d.links, flink('lz', d.items.first.id, d.items.last.id)]), routeCache: cache);
      expect(cache.computed, 3);
      layoutFlowchart(d.withRecords(FlowKind.link, [d.links.first.withFields({'label': 'x'}) as FlowLink, ...d.links.skip(1)]), routeCache: cache);
      expect(cache.computed, 4);
    });

    testWidgets('in the box, a title edit reuses the routes and a drag does not', (t) async {
      t.view.physicalSize = const Size(1000, 600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final box = FakeFlowBox(longLinkFlow(20, 25));
      final module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(alignment: Alignment.topLeft, child: SizedBox(width: 900, height: 400, child: FlowBoxView(module: module, box: box, editable: true))),
          ),
        ),
      );
      final s = t.state<FlowBoxViewState>(find.byType(FlowBoxView));
      expect(s.flowchart.edges, isNotEmpty);
      final before = (s.routeCache.computed, s.routeCache.stats.searches);
      expect(before.$1, 1);
      s.apply([FlowWireOp.updateItem(box.data.items.first.id, {'title': 'Renamed'})]);
      await t.pump();
      expect(s.flowchart.nodes, isNotEmpty);
      expect(s.routeCache.computed, 1, reason: 'a title changes no geometry');
      expect(s.routeCache.reused, greaterThan(0));
      expect(s.routeCache.stats.searches, before.$2);
      s.apply([FlowWireOp.updateItem(box.data.items.first.id, {'pos': [-300, -300]})]);
      await t.pump();
      expect(s.flowchart.nodes, isNotEmpty);
      expect(s.routeCache.computed, 2, reason: 'a moved box routes again');
    });
  });
}
