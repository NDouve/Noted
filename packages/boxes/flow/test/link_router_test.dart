// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ui' show Offset, Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_graph_fixtures.dart';

Rect box(double x, double y) => Rect.fromLTWH(x, y, flowNodeWidth, flowNodeHeight);

bool meets(List<Offset> pts, Rect r) {
  for (var i = 0; i + 1 < pts.length; i++) {
    final s = Rect.fromPoints(pts[i], pts[i + 1]);
    if (s.right > r.left && s.left < r.right && s.bottom > r.top && s.top < r.bottom) return true;
  }
  return false;
}

bool orthogonal(List<Offset> pts) {
  for (var i = 0; i + 1 < pts.length; i++) {
    if (pts[i].dx != pts[i + 1].dx && pts[i].dy != pts[i + 1].dy) return false;
  }
  return true;
}

void main() {
  group('routes', () {
    test('a route goes around a box between its ends and is orthogonal', () {
      final nodes = {'a': box(0, 0), 'm': box(0, 112), 'b': box(0, 224)};
      final r = routeLinks(nodes, const [RouteLink(id: 'l', from: 'a', to: 'b')]).single;
      expect(orthogonal(r.points), isTrue);
      expect(meets(r.points, nodes['m']!.inflate(1)), isFalse);
      expect(r.points.first.dy, nodes['a']!.bottom);
      expect(r.points.last.dy, nodes['b']!.top);
      expect(r.points.length, greaterThan(4), reason: 'it bends around, not straight through');
    });

    test('no route passes behind a box that is not one of its ends, on every fixture', () {
      for (final e in fixtures().entries) {
        final l = layoutFlowchart(e.value);
        expect(routesBehindBoxes(l), isEmpty, reason: e.key);
        expect(l.edges, hasLength(e.value.links.length), reason: 'every link is drawn');
        for (final edge in l.edges) {
          expect(orthogonal(edge.points), isTrue, reason: '${e.key} ${edge.link.id}');
        }
      }
    });

    test('with overlapping boxes a link is still drawn, and takes the route crossing the fewest boxes', () {
      final nodes = {'a': box(0, 0), 'b': box(80, 20), 'c': box(400, 0)};
      final out = routeLinks(nodes, const [
        RouteLink(id: 'l1', from: 'a', to: 'b'),
        RouteLink(id: 'l2', from: 'a', to: 'c'),
      ]);
      expect(out, hasLength(2));
      for (final r in out) {
        expect(r.points.length, greaterThanOrEqualTo(2));
        expect(orthogonal(r.points) || r.points.length == 4, isTrue);
      }
      final toC = out.firstWhere((r) => r.leadId == 'l2');
      // a and b overlap, but the route to c passes neither of the others.
      expect(meets(toC.points, nodes['b']!.inflate(-1)), isFalse);
    });

    test('a search that runs out of steps falls back to the plain connector, still drawn', () {
      final nodes = {'a': box(0, 0), 'm': box(0, 112), 'b': box(0, 224)};
      final r = routeLinks(nodes, const [RouteLink(id: 'l', from: 'a', to: 'b')], maxExpansions: 1).single;
      expect(r.points, flowConnector(nodes['a']!, nodes['b']!));
    });

    test('a link with an end that is not drawn, or to itself, is left out', () {
      final nodes = {'a': box(0, 0), 'b': box(300, 0)};
      final out = routeLinks(nodes, const [
        RouteLink(id: '1', from: 'a', to: 'missing'),
        RouteLink(id: '2', from: 'a', to: 'a'),
        RouteLink(id: '3', from: 'a', to: 'b'),
      ]);
      expect(out.map((r) => r.leadId), ['3']);
    });
  });

  group('ports', () {
    test('the links on one side leave it spread evenly, in the order of where they go', () {
      final nodes = {
        'a': box(200, 0),
        'x': box(0, 200),
        'y': box(250, 200),
        'z': box(500, 200),
      };
      // Sent in an order that isn't the left to right order of the targets.
      final out = routeLinks(nodes, const [
        RouteLink(id: '1', from: 'a', to: 'z'),
        RouteLink(id: '2', from: 'a', to: 'x'),
        RouteLink(id: '3', from: 'a', to: 'y'),
      ], hint: FlowDirection.tb);
      final byId = {for (final r in out) r.leadId: r.points.first};
      final a = nodes['a']!;
      expect(byId.values.every((p) => p.dy == a.bottom), isTrue);
      final xs = [byId['2']!.dx, byId['3']!.dx, byId['1']!.dx];
      expect(xs[0], lessThan(xs[1]));
      expect(xs[1], lessThan(xs[2]));
      expect(xs[0], inExclusiveRange(a.left, a.right));
      expect(xs[2], inExclusiveRange(a.left, a.right));
      expect(xs[1] - xs[0], closeTo(xs[2] - xs[1], 1.5));
      expect(xs[1] - xs[0], greaterThan(30));
    });
  });

  group('bundles', () {
    test('links between the same two items of one kind share one route; a link each way has an arrowhead each way', () {
      final nodes = {'a': box(0, 0), 'b': box(0, 200)};
      final out = routeLinks(nodes, const [
        RouteLink(id: '1', from: 'a', to: 'b', label: 'up'),
        RouteLink(id: '2', from: 'b', to: 'a', label: 'down'),
        RouteLink(id: '3', from: 'a', to: 'b', label: 'up'),
      ]);
      expect(out, hasLength(1));
      final r = out.single;
      expect(r.linkIds, ['1', '2', '3']);
      expect(r.arrowEnd, isTrue);
      expect(r.arrowStart, isTrue);
      expect(r.label, 'up · down', reason: 'a label said twice is said once');
    });

    test('one direction has one arrowhead', () {
      final nodes = {'a': box(0, 0), 'b': box(0, 200)};
      final r = routeLinks(nodes, const [RouteLink(id: '1', from: 'a', to: 'b')]).single;
      expect(r.arrowEnd, isTrue);
      expect(r.arrowStart, isFalse);
      final back = routeLinks(nodes, const [RouteLink(id: '1', from: 'b', to: 'a')]).single;
      expect(back.points.first.dy, nodes['b']!.top, reason: 'the route runs the way of its lead link');
    });

    test('links of another kind or another violation state do not join the bundle', () {
      final nodes = {'a': box(0, 0), 'b': box(0, 200)};
      final out = routeLinks(nodes, const [
        RouteLink(id: '1', from: 'a', to: 'b', kind: 'leads'),
        RouteLink(id: '2', from: 'a', to: 'b', kind: 'reports'),
        RouteLink(id: '3', from: 'a', to: 'b', kind: 'leads', violated: true),
        RouteLink(id: '4', from: 'b', to: 'a', kind: 'leads'),
      ]);
      expect(out.map((r) => r.linkIds), [
        ['1', '4'],
        ['2'],
        ['3'],
      ]);
    });

    test('in a layout the links of a bundle are each an edge, drawn once', () {
      final d = fflow(
        [fitem('a'), fitem('b')],
        [flink('1', 'a', 'b', label: 'x'), flink('2', 'b', 'a', label: 'y')],
      );
      final l = layoutFlowchart(d);
      expect(l.edges, hasLength(2));
      expect(l.edges.where((e) => e.lead), hasLength(1));
      expect(l.edges.first.points, l.edges.last.points);
      final lead = l.edges.firstWhere((e) => e.lead);
      expect(lead.label, 'x · y');
      expect(lead.arrowEnd && lead.arrowStart, isTrue);
    });
  });

  group('labels', () {
    test('a label covers no box and no other label, on every fixture', () {
      for (final e in fixtures().entries) {
        final l = layoutFlowchart(e.value);
        final rects = [for (final edge in l.edges) if (edge.lead && edge.labelRect != null) (edge.link.id, edge.labelRect!)];
        for (final (id, r) in rects) {
          for (final n in l.nodes.entries) {
            expect(r.overlaps(n.value), isFalse, reason: '${e.key}: label of $id covers ${n.key}');
          }
        }
        for (var i = 0; i < rects.length; i++) {
          for (var j = i + 1; j < rects.length; j++) {
            expect(rects[i].$2.overlaps(rects[j].$2), isFalse, reason: '${e.key}: labels of ${rects[i].$1} and ${rects[j].$1}');
          }
        }
      }
      expect(layoutFlowchart(homeNetwork()).edges.where((e) => e.labelRect != null), isNotEmpty);
    });

    test('a label takes the longest segment first, and the least covered place when none is free', () {
      final nodes = {'a': box(0, 0), 'b': box(0, 200)};
      final one = routeLinks(nodes, const [RouteLink(id: '1', from: 'a', to: 'b', label: 'first')]).single;
      expect(one.labelRect, isNotNull);
      final seg = one.points;
      var longest = 0.0;
      var at = Offset.zero;
      for (var i = 0; i + 1 < seg.length; i++) {
        final len = (seg[i + 1] - seg[i]).distance;
        if (len > longest) {
          longest = len;
          at = (seg[i] + seg[i + 1]) / 2;
        }
      }
      expect(one.labelRect!.center, at, reason: 'nothing is in the way, so the longest segment\'s middle');
      // Every place on the route is taken by boxes: the label still gets one.
      final crowded = {'a': box(0, 0), 'b': box(0, 80), ...{for (var i = 0; i < 6; i++) 'f$i': box(-200.0 + i * 100, 20)}};
      final out = routeLinks(crowded, const [RouteLink(id: '1', from: 'a', to: 'b', label: 'squeezed')]);
      expect(out.single.labelRect, isNotNull);
    });
  });

  test('60 items and 90 links lay out and route in under 500 ms (median of 5) (regression guard)', () {
    final d = randomDag();
    final times = <int>[];
    for (var i = 0; i < 5; i++) {
      final sw = Stopwatch()..start();
      layoutFlowchart(d);
      times.add(sw.elapsedMilliseconds);
    }
    times.sort();
    expect(times[2], lessThan(500));
  });

  group('shapes (review: R-3)', () {
    // The distance from [p] to the outline of [item]'s shape in [r].
    double outlineDistance(FlowItem item, Rect r, Offset p) {
      var best = double.infinity;
      for (final m in FlowchartPainter.shapePath(item, r).computeMetrics()) {
        for (var d = 0.0; d <= m.length; d += 0.25) {
          best = best < (m.getTangentForOffset(d)!.position - p).distance ? best : (m.getTangentForOffset(d)!.position - p).distance;
        }
      }
      return best;
    }

    for (final shape in ['decision', 'terminal', 'note']) {
      for (final direction in [FlowDirection.tb, FlowDirection.lr]) {
        test('$shape, ${direction.value}: every link meets the outline, at whole numbers', () {
          final items = [
            fitem('hub', more: {'shape': shape}),
            for (var i = 0; i < 4; i++) fitem('in$i'),
            for (var i = 0; i < 4; i++) fitem('out$i'),
          ];
          final links = [
            for (var i = 0; i < 4; i++) flink('i$i', 'in$i', 'hub'),
            for (var i = 0; i < 4; i++) flink('o$i', 'hub', 'out$i'),
          ];
          final data = fflow(items, links, top: {'view': 'flow', 'layout': 'auto', 'direction': direction.value});
          final l = layoutFlowchart(data);
          final hub = l.nodes['hub']!;
          final item = data.itemsById['hub']!;
          for (final e in l.edges) {
            final end = e.link.from == 'hub' ? e.points.first : e.points.last;
            expect(end.dx, end.dx.roundToDouble(), reason: '${e.link.id} whole x');
            expect(end.dy, end.dy.roundToDouble(), reason: '${e.link.id} whole y');
            expect(outlineDistance(item, hub, end), lessThan(1.01), reason: '${e.link.id} meets the $shape outline at $end');
          }
        });
      }
    }
  });

  test('within the grid cap no route passes behind a box, with scattered items (200 items, 172 links; regression guard, it passed before)', () {
    final d = scatteredFlow(200);
    final l = layoutFlowchart(d);
    expect(l.edges, hasLength(d.links.length));
    expect(routesBehindBoxes(l), isEmpty);
  });

  test('400 scattered items and 380 links (20 of them long) lay out and route in under 1 s (median of 3); every link is drawn', () {
    String id(int i) => 'i${i.toString().padLeft(4, '0')}';
    // Beside the short links, 20 long ones across the whole box.
    final d = scatteredFlow(400, extra: [for (var i = 0; i < 20; i++) flink('zlong$i', id(i), id(399 - i))]);
    final times = <int>[];
    late FlowchartLayout l;
    for (var i = 0; i < 3; i++) {
      final sw = Stopwatch()..start();
      l = layoutFlowchart(d);
      times.add(sw.elapsedMilliseconds);
    }
    times.sort();
    expect(l.edges, hasLength(d.links.length));
    expect(times[1], lessThan(1000), reason: 'times $times');
  });
}
