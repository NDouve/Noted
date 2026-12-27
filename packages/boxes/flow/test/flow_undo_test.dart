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

  // Each way of showing the box differently, and what the saved data says then.
  final switches = <String, (void Function(FlowBoxViewState), Object? Function(FlowData), Object)>{
    'another view': ((s) => s.setView(FlowView.roadmap), (d) => d.view, FlowView.roadmap),
    'another zoom': ((s) => s.setZoom(FlowZoom.month), (d) => d.zoom, FlowZoom.month),
    'another direction': ((s) => s.setDirection(FlowDirection.lr), (d) => d.direction, FlowDirection.lr),
    'Auto to Manual': ((s) => s.setLayoutMode(FlowLayoutMode.manual), (d) => (d.layoutMode, d.itemsById['b']!.pos != null), (FlowLayoutMode.manual, true)),
    'Manual to Auto': ((s) => s.setLayoutMode(FlowLayoutMode.auto), (d) => d.layoutMode, FlowLayoutMode.auto),
  };
  switches.forEach((name, how) {
    final (turn, shown, now) = how;
    for (final whole in [false, true]) {
      testWidgets('undo, $name, redo: ${whole ? 'a version chosen in a conflict' : 'the edit'} is back, shown the new way', (t) async {
        t.view.physicalSize = const Size(1400, 900);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
        final start = sampleFlow().withTop({'view': 'flowchart', 'layout': name == 'Manual to Auto' ? 'manual' : 'auto'});
        FlowData titled(String title) {
          final r = applyFlowOps(start, [
            FlowWireOp.updateItem('a', {'title': title}),
            FlowWireOp.removeItem('c'),
          ]);
          return (r as FlowOpsApplied).data;
        }

        final mine = commitBox(createBox(codec, const Bounds(40, 40, 900, 400)), codec, start);
        final box = whole ? mine.withConflict(BoxConflict.other(node: commitBox(mine, codec, titled('New')).toRaw(), at: 5)) : mine;
        final refused = <bool>[];
        final c = CanvasController(
          NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
          ModuleRegistry()..register(module),
        )..onHistoryRefused = refused.add;
        await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c))));
        await t.pump();
        BoxRecord live() => c.page.node(box.id)! as BoxRecord;
        FlowData saved() => codec.decode(live().data!.decode(), 1);
        FlowBoxViewState view() => t.state<FlowBoxViewState>(find.byType(FlowBoxView));

        if (whole) {
          c.resolveKeepTheirs(box.id);
        } else {
          view().apply([
            FlowWireOp.updateItem('a', {'title': 'New'}),
            FlowWireOp.removeItem('c'),
          ]);
        }
        await t.pump();
        expect((saved().itemsById['a']!.title, saved().itemsById['c']), ('New', null));
        c.undo();
        await t.pump();
        expect((saved().itemsById['a']!.title, live().isConflicted), ('Design', whole));
        turn(view());
        await t.pump();
        expect(shown(saved()), now);
        expect(c.canRedo, isTrue);
        c.redo();
        await t.pump();
        expect((saved().itemsById['a']!.title, saved().itemsById['c'], live().isConflicted), ('New', null, false));
        expect(shown(saved()), now);
        expect(refused, isEmpty);
        c.undo();
        await t.pump();
        expect((saved().itemsById['a']!.title, shown(saved())), ('Design', now));
        expect(t.takeException(), isNull);
      });
    }
  });
}
