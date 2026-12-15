// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_graph_fixtures.dart';
import 'tracker_test_support.dart';

// Run 2026-12-14-02, task 8 item 8: the Flowchart's links keep clear of a
// group's title. (Arrowheads at gaps of a few pixels and a new row in a drilled
// Timeline were tried and did not reproduce: see the run report.)
void main() {
  const arrowColor = Color(0xFFD32F2F);
  const palette = FlowPalette(
    brightness: Brightness.light,
    background: Colors.white,
    axis: Colors.grey,
    grid: Colors.grey,
    weekend: Colors.grey,
    lane: Colors.grey,
    text: Colors.black,
    mutedText: arrowColor,
    accent: Colors.blue,
    today: Colors.orange,
    warning: Colors.red,
    defaults: {
      'todo': Colors.grey,
      'doing': Colors.blue,
      'blocked': Colors.red,
      'done': Colors.green,
    },
  );

  // The painted chart as RGBA pixels, [w] by [h], at scroll zero.
  Future<(Uint8List, int)> paint(
    WidgetTester t,
    FlowData data, {
    int w = 500,
    int h = 140,
    Offset offset = Offset.zero,
  }) async {
    final layout = layoutFlowchart(data);
    final recorder = ui.PictureRecorder();
    FlowchartPainter(
      layout: layout,
      data: data,
      palette: palette,
      scroll: -offset,
    ).paint(Canvas(recorder), Size(w.toDouble(), h.toDouble()));
    final bytes = await t.runAsync(() async {
      final image = await recorder.endRecording().toImage(w, h);
      return image.toByteData(format: ui.ImageByteFormat.rawRgba);
    });
    return (bytes!.buffer.asUint8List(), w);
  }

  bool isArrow(Uint8List px, int w, int x, int y) {
    final o = (y * w + x) * 4;
    return (px[o] - 0xD3).abs() < 40 &&
        (px[o + 1] - 0x2F).abs() < 40 &&
        (px[o + 2] - 0x2F).abs() < 40;
  }

  // A group's frame and the title above its first member. Item x above the
  // group links into it, its route turns inside the frame's top band.
  FlowData grouped({bool labels = true}) => fflow(
    [
      fitem('x'),
      fitem('a', group: 'g'),
      fitem('b', group: 'g'),
      fitem('c', group: 'g'),
    ],
    [
      flink('l1', 'x', 'a', label: labels ? 'depends on' : null),
      flink('l2', 'x', 'b', label: labels ? 'then' : null),
      flink('l3', 'a', 'c', label: labels ? 'x' : null),
    ],
    groups: [
      FlowGroup(const {
        'id': 'g',
        'name': 'Backend services group',
        'order': 'a',
      }),
    ],
    top: const {'view': 'flow', 'layout': 'auto', 'direction': 'tb'},
  );

  // The title as the painter draws it (10 px text, 8 px in and 3 down from the
  // frame's corner); about 5.5 px a letter.
  Rect titleOf(Rect frame, String name) =>
      Rect.fromLTWH(frame.left + 8, frame.top + 3, name.length * 5.5, 12);

  group('a group title', () {
    testWidgets('is not under a link label', (t) async {
      final layout = layoutFlowchart(grouped());
      final title = titleOf(
        layout.frames.single.rect,
        'Backend services group',
      );
      for (final e in layout.edges) {
        final r = e.labelRect;
        if (r == null) continue;
        expect(
          r.overlaps(title),
          isFalse,
          reason: 'label of ${e.link.id} $r over the title $title',
        );
        expect(
          r.overlaps(
            flowFrameTitleRect(
              layout.frames.single.rect,
              'Backend services group',
            ),
          ),
          isFalse,
          reason: 'label of ${e.link.id} over the measured title',
        );
      }
    });

    testWidgets('is drawn over the lines, not under them', (t) async {
      final data = grouped(labels: false);
      final layout = layoutFlowchart(data);
      final frame = layout.frames.single.rect;
      final title = titleOf(frame, 'Backend services group');
      final (px, w) = await paint(
        t,
        data,
        w: 500,
        h: 360,
        offset: const Offset(30, 30),
      );
      // Every line pixel of a route that runs through the title's band: none is
      // red where the title is.
      var covered = 0, crossing = 0;
      for (final e in layout.edges) {
        for (var i = 0; i + 1 < e.points.length; i++) {
          final a = e.points[i], b = e.points[i + 1];
          for (var s = 0.0; s <= 1; s += 0.02) {
            final p = Offset.lerp(a, b, s)!;
            if (!title.contains(p)) continue;
            crossing++;
            if (isArrow(px, w, (p.dx + 30).floor(), (p.dy + 30).floor())) {
              covered++;
            }
          }
        }
      }
      expect(
        crossing,
        greaterThan(0),
        reason: 'a route runs through the title',
      );
      expect(covered, 0, reason: 'the title is painted over the line');
    });
  });
  testWidgets(
    'a group renamed, with the same route cache, has its labels placed again',
    (t) async {
      final cache = RouteCache();
      FlowData named(String n) => grouped().withRecords(FlowKind.group, [
        FlowGroup({'id': 'g', 'name': n, 'order': 'a'}),
      ]);
      layoutFlowchart(named('B'), routeCache: cache);
      final long = layoutFlowchart(
        named('Backend services group'),
        routeCache: cache,
      );
      expect(
        cache.computed,
        2,
        reason: 'the title is part of what the routing depends on',
      );
      final title = flowFrameTitleRect(
        long.frames.single.rect,
        'Backend services group',
      );
      for (final e in long.edges) {
        final r = e.labelRect;
        if (r != null) {
          expect(r.overlaps(title), isFalse, reason: 'label of ${e.link.id}');
        }
      }
    },
  );

  // The arrowhead is drawn at every gap and offset tried (the router goes
  // around a gap too small for a straight line), 8 px long over a gap of 8 or
  // more. Read from the pixels: the head's flanks, off the line's own axis.
  group('arrowheads', () {
    for (final vertical in [false, true]) {
      for (final off in [0, 30]) {
        for (final gap in [0, 1, 2, 3, 5, 7, 8, 9, 12]) {
          testWidgets(
            '${vertical ? 'stacked' : 'side by side'}, offset $off, a gap of $gap px',
            (t) async {
              final data = fflow(
                [
                  fitem(
                    'a',
                    more: {
                      'pos': [10, 20],
                    },
                  ),
                  fitem(
                    'b',
                    more: {
                      'pos': vertical
                          ? [10 + off, 20 + flowNodeHeight.toInt() + gap]
                          : [10 + flowNodeWidth.toInt() + gap, 20 + off],
                    },
                  ),
                ],
                [flink('l', 'a', 'b')],
                top: const {'view': 'flow', 'layout': 'manual'},
              );
              final (px, w) = await paint(t, data, w: 500, h: 200);
              final pts = layoutFlowchart(data).edges.single.points;
              final tip = pts.last,
                  u =
                      (tip - pts[pts.length - 2]) /
                      (tip - pts[pts.length - 2]).distance;
              final n = Offset(-u.dy, u.dx);
              var flank = 0;
              for (var y = tip.dy.floor() - 10; y <= tip.dy.ceil() + 10; y++) {
                for (
                  var x = tip.dx.floor() - 10;
                  x <= tip.dx.ceil() + 10;
                  x++
                ) {
                  final rel = Offset(x + 0.5, y + 0.5) - tip;
                  final back = -(rel.dx * u.dx + rel.dy * u.dy),
                      side = (rel.dx * n.dx + rel.dy * n.dy).abs();
                  if (back > 0.5 &&
                      back < 8 &&
                      side >= 0.9 &&
                      side <= 4 &&
                      isArrow(px, w, x, y)) {
                    flank++;
                  }
                }
              }
              expect(flank, greaterThanOrEqualTo(3), reason: 'route $pts');
            },
          );
        }
      }
    }
  });
  // A group name cut short in its frame is read on hover; the name takes no
  // click, drag or tap of its own: they reach the chart.
  group('a cut group name', () {
    const long = 'Payments, refunds, invoices and reconciliation';
    FlowData data() => fflow(
      [fitem('a', group: 'g'), fitem('b', group: 'h')],
      [flink('l', 'a', 'b')],
      groups: [
        FlowGroup(const {'id': 'g', 'name': long, 'order': 'a'}),
        FlowGroup(const {'id': 'h', 'name': 'UI', 'order': 'b'}),
      ],
    );

    Offset titleCentre(WidgetTester t, TrackerPage p) {
      final l = p.s.flowchart;
      final frame = l.frames.firstWhere((f) => f.group == 'g').rect;
      final origin = t.getTopLeft(find.byKey(const ValueKey('flow-flowchart')));
      return origin +
          flowFrameTitleRect(frame, long).center -
          p.s.flowchartScroll;
    }

    testWidgets(
      'shows the whole name on hover, and a name that fits shows nothing',
      (t) async {
        final p = await pumpTracker(t, data(), boxId: trackerBoxId);
        expect(find.text(long), findsNothing);
        final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(titleCentre(t, p));
        await t.pump();
        expect(find.text(long), findsOneWidget);
        await mouse.moveTo(const Offset(5, 5));
        await t.pump();
        expect(find.text(long), findsNothing);
      },
    );

    testWidgets(
      'takes no tap: a tap on it reaches the chart and clears the selection',
      (t) async {
        final p = await pumpTracker(t, data(), boxId: trackerBoxId);
        final origin = t.getTopLeft(
          find.byKey(const ValueKey('flow-flowchart')),
        );
        await t.tapAt(
          origin + p.s.flowchart.nodes['a']!.center - p.s.flowchartScroll,
        );
        await t.pump(const Duration(milliseconds: 400));
        expect(p.s.selected, {'a'});
        await t.tapAt(titleCentre(t, p));
        await t.pump(const Duration(milliseconds: 400));
        expect(
          p.s.selected,
          isEmpty,
          reason: 'the tap went through the name to the chart',
        );
      },
    );
  });
}
