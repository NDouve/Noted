// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';
import 'roadmap_layout_test.dart' show roadmapFlow;
import 'tracker_test_support.dart' show trackerFlow;

// An unsubmitted draft in any of the flow box's inline editors is put in the
// page when the host asks the canvas to commit its open editors (a keyboard
// page switch, a close, an exit), and is a no-op when no editor is open.
void main() {
  const codec = FlowCodec();

  Future<(CanvasController, String)> pump(WidgetTester t, FlowData data) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final module = FlowModule(
      clock: FixedFlowClock(DateTime(2026, 12, 6, 12)),
      weekStart: DateTime.monday,
    );
    final box = commitBox(
      createBox(codec, const Bounds(0, 0, 1000, 500)),
      codec,
      data,
    );
    final c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0))
          .insertNode(box),
      ModuleRegistry()..register(module),
    );
    addTearDown(c.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    await t.pump();
    return (c, box.id);
  }

  FlowData saved(CanvasController c, String id) =>
      codec.decode((c.page.node(id)! as BoxRecord).data!.decode(), 1);

  Future<void> doubleTap(WidgetTester t, Offset at) async {
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 50));
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 400));
  }

  testWidgets('a timeline cell draft is committed once', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await doubleTap(
      t,
      t.getCenter(find.byKey(const ValueKey('flow-cell-a-title'))),
    );
    await t.enterText(
      find.byKey(const ValueKey('flow-cell-editor')),
      'Typed draft',
    );
    expect(saved(c, id).itemsById['a']!.title, 'Design');
    c.commitOpenEditors();
    await t.pump();
    expect(saved(c, id).itemsById['a']!.title, 'Typed draft');
    expect(find.byKey(const ValueKey('flow-cell-editor')), findsNothing);
    final undoable = c.canUndo;
    c.commitOpenEditors();
    expect(c.canUndo, undoable, reason: 'nothing is left to commit');
    c.undo();
    await t.pump();
    expect(
      saved(c, id).itemsById['a']!.title,
      'Design',
      reason: 'the draft is one undo step',
    );
  });

  testWidgets('a flowchart title draft is committed', (t) async {
    final (c, id) = await pump(t, sampleFlow().withTop({'view': 'flow'}));
    final s = t.state<FlowBoxViewState>(find.byType(FlowBoxView));
    final chart = t.renderObject<RenderBox>(
      find.byKey(const ValueKey('flow-flowchart')),
    );
    final at = chart.localToGlobal(
      s.flowchart.nodes['a']!.center - s.flowchartScroll,
    );
    await doubleTap(t, at);
    await t.enterText(
      find.byKey(const ValueKey('flow-node-editor')),
      'Typed node',
    );
    c.commitOpenEditors();
    await t.pump();
    expect(saved(c, id).itemsById['a']!.title, 'Typed node');
    expect(find.byKey(const ValueKey('flow-node-editor')), findsNothing);
  });

  testWidgets('a roadmap step draft is committed, and no next step opens', (
    t,
  ) async {
    final (c, id) = await pump(t, roadmapFlow());
    final s = t.state<RoadmapViewState>(find.byType(RoadmapView));
    final chart = t.renderObject<RenderBox>(
      find.byKey(const ValueKey('flow-roadmap')),
    );
    await t.tapAt(
      chart.localToGlobal(
        s.contentToLocal(s.layout.byPhase['p2']!.addRow.center),
      ),
    );
    await t.pump(const Duration(milliseconds: 400));
    await t.enterText(
      find.byKey(const ValueKey('flow-roadmap-editor')),
      'Review',
    );
    c.commitOpenEditors();
    await t.pump();
    expect(
      saved(c, id).items.where((i) => i.title == 'Review' && i.parent == 'p2'),
      hasLength(1),
    );
    expect(find.byKey(const ValueKey('flow-roadmap-editor')), findsNothing);
  });

  // A widget outside the canvas that rebuilds on every notification, as the
  // toolbar does: a notification while the tree unmounts asserts.
  Widget withListener(CanvasController c, {required bool canvas}) => MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          ListenableBuilder(listenable: c, builder: (_, _) => const SizedBox.shrink()),
          if (canvas) Expanded(child: PageCanvas(controller: c)),
        ],
      ),
    ),
  );

  testWidgets('closing the page with a draft open notifies nobody while the tree unmounts (Box API 0.24)', (
    t,
  ) async {
    final (c, _) = await pump(t, sampleFlow());
    await t.pumpWidget(withListener(c, canvas: true));
    await t.pump();
    await doubleTap(
      t,
      t.getCenter(find.byKey(const ValueKey('flow-cell-a-title'))),
    );
    await t.enterText(
      find.byKey(const ValueKey('flow-cell-editor')),
      'Typed draft',
    );
    expect(c.hasOpenEditorCommits, isTrue);
    // The view's dispose unregisters its commit while the tree unmounts.
    await t.pumpWidget(withListener(c, canvas: false));
    await t.pump();
    expect(t.takeException(), isNull);
    expect(c.hasOpenEditorCommits, isFalse);
  });

  Command cmd(WidgetTester t, String id) =>
      t.state<PageCanvasState>(find.byType(PageCanvas)).commands[id]!;

  testWidgets('Undo with a cell draft open undoes the draft; Redo brings it back', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await doubleTap(
      t,
      t.getCenter(find.byKey(const ValueKey('flow-cell-a-title'))),
    );
    await t.enterText(
      find.byKey(const ValueKey('flow-cell-editor')),
      'Typed draft',
    );
    expect(c.canUndo, isFalse);
    expect(cmd(t, CanvasCommands.undo).enabled, isTrue);
    expect(cmd(t, CanvasCommands.redo).enabled, isFalse);
    await cmd(t, CanvasCommands.undo).run();
    await t.pump();
    expect(saved(c, id).itemsById['a']!.title, 'Design');
    expect(cmd(t, CanvasCommands.redo).enabled, isTrue);
    await cmd(t, CanvasCommands.redo).run();
    await t.pump();
    expect(saved(c, id).itemsById['a']!.title, 'Typed draft');
  });

  testWidgets('Redo is disabled while a flow editor is open and the redo history survives', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await doubleTap(
      t,
      t.getCenter(find.byKey(const ValueKey('flow-cell-a-title'))),
    );
    await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'First');
    c.commitOpenEditors();
    await t.pump();
    await cmd(t, CanvasCommands.undo).run();
    await t.pump();
    expect(cmd(t, CanvasCommands.redo).enabled, isTrue);
    await doubleTap(
      t,
      t.getCenter(find.byKey(const ValueKey('flow-cell-b-title'))),
    );
    await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'Second');
    expect(c.hasOpenEditorCommits, isTrue);
    expect(cmd(t, CanvasCommands.redo).enabled, isFalse);
    expect(await cmd(t, CanvasCommands.redo).run(), isFalse);
    expect(c.canRedo, isTrue);
    expect(saved(c, id).itemsById['a']!.title, 'Design');
  });

  testWidgets('a read-only canvas commits nothing', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await doubleTap(
      t,
      t.getCenter(find.byKey(const ValueKey('flow-cell-a-title'))),
    );
    await t.enterText(
      find.byKey(const ValueKey('flow-cell-editor')),
      'Typed draft',
    );
    c.readOnly = true;
    c.commitOpenEditors();
    expect(saved(c, id).itemsById['a']!.title, 'Design');
  });

  // A sync merge replaces the record at once; the view learns of it at its
  // next build (R-1). Changes [id]'s data by [ops], as another device would.
  void syncChange(CanvasController c, String id, List<FlowOp> ops) {
    final node = c.page.node(id)! as BoxRecord;
    final r = applyFlowOps(saved(c, id), ops) as FlowOpsApplied;
    c.applyExternal(c.page.replaceNode(commitBox(node, codec, r.data)));
  }

  Future<void> openCellDraft(WidgetTester t, String key, String text) async {
    await doubleTap(t, t.getCenter(find.byKey(ValueKey(key))));
    await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), text);
  }

  // Reproduction (fails without the fix): Undo reverted the synced change.
  testWidgets('Undo of a draft over a synced change keeps the synced change', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await openCellDraft(t, 'flow-cell-a-title', 'Typed draft');
    syncChange(c, id, [FlowWireOp.updateItem('b', {'title': 'Synced'})]);
    await cmd(t, CanvasCommands.undo).run();
    await t.pump();
    expect(saved(c, id).itemsById['b']!.title, 'Synced');
    expect(saved(c, id).itemsById['a']!.title, 'Design');
  });

  // Reproduction (fails without the fix): the commit wrote the stale copy.
  testWidgets('a draft commit keeps a change synced meanwhile', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await openCellDraft(t, 'flow-cell-a-title', 'Typed draft');
    syncChange(c, id, [FlowWireOp.updateItem('b', {'title': 'Synced'})]);
    c.commitOpenEditors();
    await t.pump();
    expect(saved(c, id).itemsById['a']!.title, 'Typed draft');
    expect(saved(c, id).itemsById['b']!.title, 'Synced');
  });

  // Reproduction (fails without the fix).
  testWidgets('a Roadmap step draft keeps a change synced meanwhile; undo removes only the step', (t) async {
    final (c, id) = await pump(t, roadmapFlow());
    final s = t.state<RoadmapViewState>(find.byType(RoadmapView));
    final chart = t.renderObject<RenderBox>(find.byKey(const ValueKey('flow-roadmap')));
    await t.tapAt(chart.localToGlobal(s.contentToLocal(s.layout.byPhase['p2']!.addRow.center)));
    await t.pump(const Duration(milliseconds: 400));
    await t.enterText(find.byKey(const ValueKey('flow-roadmap-editor')), 'Review');
    syncChange(c, id, [FlowWireOp.updateItem('s1', {'title': 'Synced'})]);
    c.commitOpenEditors();
    await t.pump();
    expect(saved(c, id).itemsById['s1']!.title, 'Synced');
    expect(saved(c, id).items.where((i) => i.title == 'Review'), hasLength(1));
    c.undo();
    await t.pump();
    expect(saved(c, id).itemsById['s1']!.title, 'Synced');
    expect(saved(c, id).items.where((i) => i.title == 'Review'), isEmpty);
  });

  // Guard: the live record is the tracker rules' `before`, so a synced
  // second Active phase is not the user's change.
  testWidgets('a title draft commits over a synced second Active phase', (t) async {
    final (c, id) = await pump(t, trackerFlow());
    await openCellDraft(t, 'flow-cell-w1-title', 'Fix the crash');
    syncChange(c, id, [FlowWireOp.updateItem('p2', {'state': 'active'})]);
    expect(saved(c, id).itemsById['p2']!.fields['state'], 'active');
    c.commitOpenEditors();
    await t.pump();
    expect(saved(c, id).itemsById['w1']!.title, 'Fix the crash');
    expect(saved(c, id).itemsById['p2']!.fields['state'], 'active');
  });

  // Reproduction (fails without the fix): the deactivate commit.
  testWidgets('a draft saved as the view goes keeps a change synced meanwhile', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await openCellDraft(t, 'flow-cell-a-title', 'Typed draft');
    syncChange(c, id, [FlowWireOp.updateItem('b', {'title': 'Synced'})]);
    await t.pumpWidget(const MaterialApp(home: SizedBox()));
    await t.pump();
    expect(saved(c, id).itemsById['a']!.title, 'Typed draft');
    expect(saved(c, id).itemsById['b']!.title, 'Synced');
    c.undo();
    expect(saved(c, id).itemsById['b']!.title, 'Synced');
    expect(saved(c, id).itemsById['a']!.title, 'Design');
  });

  // Guard (reaches step 4): the sync set the same value the draft types.
  testWidgets('a draft equal to a synced value changes nothing and records no undo step', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await openCellDraft(t, 'flow-cell-a-title', 'Same');
    syncChange(c, id, [FlowWireOp.updateItem('a', {'title': 'Same'})]);
    final rev = (c.page.node(id)! as BoxRecord).rev;
    c.commitOpenEditors();
    await t.pump();
    expect((c.page.node(id)! as BoxRecord).rev, rev);
    expect(c.canUndo, isFalse);
    expect(saved(c, id).itemsById['a']!.title, 'Same');
  });

  // Reproduction (fails without the fix): an untouched editor held the old
  // value and committed it over the synced one.
  testWidgets('an untouched cell editor keeps a same-field synced edit', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await doubleTap(t, t.getCenter(find.byKey(const ValueKey('flow-cell-a-title'))));
    expect(find.byKey(const ValueKey('flow-cell-editor')), findsOneWidget);
    syncChange(c, id, [FlowWireOp.updateItem('a', {'title': 'Review'})]);
    await t.pump();
    expect(saved(c, id).itemsById['a']!.title, 'Review');
    final rev = (c.page.node(id)! as BoxRecord).rev;
    c.commitOpenEditors();
    await t.pump();
    expect(saved(c, id).itemsById['a']!.title, 'Review');
    expect((c.page.node(id)! as BoxRecord).rev, rev);
    await t.pumpWidget(const MaterialApp(home: SizedBox()));
    await t.pump();
    expect(saved(c, id).itemsById['a']!.title, 'Review');
  });

  // Reproduction (fails without the fix): the same bug in the flowchart title.
  testWidgets('an untouched flowchart title editor keeps a same-field synced edit', (t) async {
    final (c, id) = await pump(t, sampleFlow().withTop({'view': 'flow'}));
    final s = t.state<FlowBoxViewState>(find.byType(FlowBoxView));
    final chart = t.renderObject<RenderBox>(find.byKey(const ValueKey('flow-flowchart')));
    await doubleTap(t, chart.localToGlobal(s.flowchart.nodes['a']!.center - s.flowchartScroll));
    expect(find.byKey(const ValueKey('flow-node-editor')), findsOneWidget);
    syncChange(c, id, [FlowWireOp.updateItem('a', {'title': 'Review'})]);
    await t.pump();
    final rev = (c.page.node(id)! as BoxRecord).rev;
    c.commitOpenEditors();
    await t.pump();
    expect(saved(c, id).itemsById['a']!.title, 'Review');
    expect((c.page.node(id)! as BoxRecord).rev, rev);
  });

  // Reproduction (fails without the fix): the same bug in a Roadmap title.
  testWidgets('an untouched Roadmap title editor keeps a same-field synced edit', (t) async {
    final (c, id) = await pump(t, roadmapFlow());
    final s = t.state<RoadmapViewState>(find.byType(RoadmapView));
    final chart = t.renderObject<RenderBox>(find.byKey(const ValueKey('flow-roadmap')));
    await doubleTap(t, chart.localToGlobal(s.contentToLocal(s.layout.byRow['s1']!.$2.rect.center)));
    expect(find.byKey(const ValueKey('flow-roadmap-editor')), findsOneWidget);
    syncChange(c, id, [FlowWireOp.updateItem('s1', {'title': 'Review'})]);
    await t.pump();
    final rev = (c.page.node(id)! as BoxRecord).rev;
    c.commitOpenEditors();
    await t.pump();
    expect(saved(c, id).itemsById['s1']!.title, 'Review');
    expect((c.page.node(id)! as BoxRecord).rev, rev);
  });

  // Guard: the item is gone from the live record.
  testWidgets('a draft on an item a sync deleted is refused and commits nothing', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await openCellDraft(t, 'flow-cell-b-title', 'Typed draft');
    syncChange(c, id, [FlowWireOp.removeItem('b')]);
    final rev = (c.page.node(id)! as BoxRecord).rev;
    c.commitOpenEditors();
    await t.pump();
    expect((c.page.node(id)! as BoxRecord).rev, rev);
    expect(c.canUndo, isFalse);
    expect(saved(c, id).itemsById.containsKey('b'), isFalse);
  });

  // Guard: a sealed record is refused with the box's notice.
  testWidgets('a draft on a record sealed meanwhile is refused and commits nothing', (t) async {
    final (c, id) = await pump(t, sampleFlow());
    await openCellDraft(t, 'flow-cell-a-title', 'Typed draft');
    final node = c.page.node(id)! as BoxRecord;
    c.applyExternal(c.page.replaceNode(node.withSeal(BoxSeal(rev: node.rev, at: 1, by: 'test'))));
    final rev = (c.page.node(id)! as BoxRecord).rev;
    c.commitOpenEditors();
    await t.pump();
    expect((c.page.node(id)! as BoxRecord).rev, rev);
    expect(c.canUndo, isFalse);
    expect(saved(c, id).itemsById['a']!.title, 'Design');
    expect(find.text('This box can\'t be changed now.'), findsOneWidget);
  });
}
