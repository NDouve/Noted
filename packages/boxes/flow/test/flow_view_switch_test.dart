// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';
import 'roadmap_layout_test.dart' show roadmapFlow;

// Switching views on a page canvas: the child view starts from the box's
// current data, not the data the box context was built with. (The real
// binding's commit doesn't rebuild the canvas, which FakeFlowBox masks.)
void main() {
  const codec = FlowCodec();

  Future<(CanvasController, BoxRecord)> pumpPage(WidgetTester t, FlowData data) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
    final box = commitBox(createBox(codec, const Bounds(40, 40, 900, 400)), codec, data);
    final c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(module),
    );
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c))));
    await t.pump();
    return (c, box);
  }

  FlowData saved(CanvasController c, BoxRecord box) => codec.decode((c.page.node(box.id)! as BoxRecord).data!.decode(), 1);

  testWidgets('Timeline to Org chart: a dragged card lands and the box stays in Org chart', (t) async {
    final (c, box) = await pumpPage(t, sampleFlow());
    t.state<FlowBoxViewState>(find.byType(FlowBoxView)).setView(FlowView.orgChart);
    await t.pump();
    final s = t.state<OrgChartViewState>(find.byType(OrgChartView));
    expect(s.data.view, FlowView.orgChart, reason: 'the child starts from the current data');
    Offset centre(String id) {
      final r = t.renderObject<RenderBox>(find.byKey(const ValueKey('flow-org-chart')));
      return r.localToGlobal(s.contentToLocal(s.layout.cards[id]!.center));
    }

    final from = centre('c'), to = centre('a');
    final g = await t.startGesture(from, kind: PointerDeviceKind.mouse);
    for (var i = 1; i <= 10; i++) {
      await g.moveTo(Offset.lerp(from, to, i / 10)!);
      await t.pump();
    }
    await g.up();
    await t.pump();
    expect(saved(c, box).view, FlowView.orgChart);
    expect(saved(c, box).itemsById['c']!.parent, 'a');
  });

  testWidgets('Timeline to Roadmap: an edit lands and the box stays in Roadmap', (t) async {
    final (c, box) = await pumpPage(t, roadmapFlow().withTop(const {'view': 'timeline'}));
    t.state<FlowBoxViewState>(find.byType(FlowBoxView)).setView(FlowView.roadmap);
    await t.pump();
    final s = t.state<RoadmapViewState>(find.byType(RoadmapView));
    expect(s.data.view, FlowView.roadmap);
    expect(s.addStep('p2', 'Review'), isTrue);
    await t.pump();
    expect(saved(c, box).view, FlowView.roadmap);
    expect(saved(c, box).items.where((i) => i.title == 'Review'), hasLength(1));
  });

  testWidgets('an edit in the child view is kept by a later switch', (t) async {
    final (c, box) = await pumpPage(t, sampleFlow());
    final parent = t.state<FlowBoxViewState>(find.byType(FlowBoxView));
    parent.setView(FlowView.orgChart);
    await t.pump();
    expect(t.state<OrgChartViewState>(find.byType(OrgChartView)).reparent('c', 'a'), isTrue);
    await t.pump();
    parent.setView(FlowView.timeline);
    await t.pump();
    expect(saved(c, box).itemsById['c']!.parent, 'a');
    expect(saved(c, box).view, FlowView.timeline);
  });
}
