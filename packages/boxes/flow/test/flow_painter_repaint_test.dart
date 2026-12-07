// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';
import 'roadmap_layout_test.dart' show roadmapFlow;

// The views mutate one selection set in place and build a painter from it
// each frame. A painter must keep its own snapshot, or shouldRepaint sees the
// same (already updated) set on both sides and misses a selection-only change.
void main() {
  const palette = FlowPalette(
    brightness: Brightness.light,
    background: Colors.white,
    axis: Colors.grey,
    grid: Colors.grey,
    weekend: Colors.grey,
    lane: Colors.grey,
    text: Colors.black,
    mutedText: Colors.grey,
    accent: Colors.blue,
    today: Colors.orange,
    warning: Colors.red,
    defaults: {},
  );
  final data = sampleFlow();
  final timeline = layoutTimeline(data, zoom: FlowZoom.day, today: 20000);
  final flowchart = layoutFlowchart(data);
  final org = layoutOrgChart(data);
  final roadmapData = roadmapFlow();
  final roadmap = layoutRoadmap(roadmapData);

  // Builds a painter from [live], changes [live] in place, builds the next.
  void check(String name, CustomPainter Function(Set<String>) make) {
    test('$name repaints when only the selection changes', () {
      final live = <String>{'a'};
      final before = make(live);
      live
        ..clear()
        ..add('b');
      final after = make(live);
      expect(after.shouldRepaint(before), isTrue);
      expect(make({'b'}).shouldRepaint(after), isFalse);
      live.add('c');
      expect(make(live).shouldRepaint(after), isTrue, reason: 'a painter keeps the set it was given');
    });
  }

  check(
    'TimelinePainter',
    (s) => TimelinePainter(layout: timeline, data: data, palette: palette, scroll: Offset.zero, today: 20000, weekStart: 1, zoom: FlowZoom.day, selected: s),
  );
  check('FlowchartPainter', (s) => FlowchartPainter(layout: flowchart, data: data, palette: palette, scroll: Offset.zero, selected: s));
  check(
    'OrgChartPainter',
    (s) => OrgChartPainter(layout: org, data: data, palette: palette, scroll: Offset.zero, scale: 1, origin: Offset.zero, selected: s),
  );
  check('RoadmapPainter', (s) => RoadmapPainter(layout: roadmap, data: roadmapData, palette: palette, scroll: Offset.zero, selected: s));
}
