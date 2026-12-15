// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_box_flow/src/flowchart_layout.dart';
import 'package:noted_box_flow/src/flowchart_painter.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_graph_fixtures.dart';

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
            if (isArrow(px, w, (p.dx + 30).floor(), (p.dy + 30).floor()))
              covered++;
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
}
