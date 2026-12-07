// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';

// On a page canvas a flow edit is one page undo step (a FlowEdit), and a
// view or zoom change is saved without one.
void main() {
  const codec = FlowCodec();

  testWidgets('an edit is one undo step; a view or zoom change adds none', (t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
    final box = commitBox(createBox(codec, const Bounds(40, 40, 900, 400)), codec, sampleFlow());
    final c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(module),
    );
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c))));
    await t.pump();
    FlowData saved() => codec.decode((c.page.node(box.id)! as BoxRecord).data!.decode(), 1);
    final s = t.state<FlowBoxViewState>(find.byType(FlowBoxView));
    expect(c.canUndo, isFalse);

    expect(s.apply([FlowWireOp.setStatus(['a'], 'done'), FlowWireOp.removeItem('c')]), isTrue);
    await t.pump();
    expect(saved().itemsById['a']!.status, 'done');
    expect(c.canUndo, isTrue);

    s.setZoom(FlowZoom.month);
    s.setView(FlowView.flowchart);
    await t.pump();
    expect(saved().zoom, FlowZoom.month);
    expect(saved().view, FlowView.flowchart);

    c.undo();
    await t.pump();
    final back = saved();
    expect(back.itemsById['a']!.status, 'doing');
    expect(back.itemsById['c']!.parent, 'b', reason: 'the removed item comes back as it was');
    expect(back.zoom, FlowZoom.month, reason: 'the zoom change was no undo step');
    expect(back.view, FlowView.flowchart, reason: 'the view switch was no undo step');
    expect(c.canUndo, isFalse);
  });
}
