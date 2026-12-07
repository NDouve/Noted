// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';
import 'roadmap_layout_test.dart' show roadmapFlow;

void main() {
  late FakeFlowBox box;
  late FlowModule module;

  FlowModule newModule() => FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);

  Future<void> pump(WidgetTester t, {bool editable = true, FlowData? data, bool whole = false}) async {
    t.view.physicalSize = const Size(1000, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    box = FakeFlowBox(data ?? roadmapFlow(), readOnly: !editable);
    module = newModule();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 900,
              height: 400,
              child: whole
                  ? FlowBoxView(module: module, box: box, editable: editable)
                  : RoadmapView(module: module, box: box, editable: editable),
            ),
          ),
        ),
      ),
    );
  }

  RoadmapViewState state(WidgetTester t) => t.state<RoadmapViewState>(find.byType(RoadmapView));

  Offset onChart(WidgetTester t, Offset content) {
    final r = t.renderObject<RenderBox>(find.byKey(const ValueKey('flow-roadmap')));
    return r.localToGlobal(state(t).contentToLocal(content));
  }

  RoadmapRow row(WidgetTester t, String id) => state(t).layout.byRow[id]!.$2;
  Offset rowAt(WidgetTester t, String id) => onChart(t, Offset(row(t, id).textLeft + 20, row(t, id).rect.center.dy));

  // A tap waits out the double-tap timeout before it counts.
  Future<void> tapAt(WidgetTester t, Offset at) async {
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> drag(WidgetTester t, Offset from, Offset to, {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
    final g = await t.startGesture(from, kind: kind);
    for (var i = 1; i <= 10; i++) {
      await g.moveTo(Offset.lerp(from, to, i / 10)!);
      await t.pump();
    }
    await g.up();
    await t.pump();
    // The double-tap recognizer's countdown (kDoubleTapMinTime) runs out.
    await t.pump(const Duration(milliseconds: 500));
  }

  Future<void> withKey(WidgetTester t, LogicalKeyboardKey modifier, LogicalKeyboardKey key) async {
    await t.sendKeyDownEvent(modifier);
    await t.sendKeyEvent(key);
    await t.sendKeyUpEvent(modifier);
    await t.pump();
  }

  FlowItem itemOf(String id) => box.data.itemsById[id]!;

  testWidgets('columns and the current label come from the roll-up', (t) async {
    await pump(t);
    final l = state(t).layout;
    expect(l.columns.map((c) => c.id), ['p1', 'p2', 'p3']);
    expect(l.columns.first.phase.current, isTrue);
  });

  testWidgets('quick status from a badge and with Ctrl+number', (t) async {
    await pump(t);
    await tapAt(t, onChart(t, row(t, 's3').badge.center));
    await t.pumpAndSettle();
    expect(t.getSize(find.byKey(const ValueKey('flow-status-item-done')).last).height, NotedMetrics.of(t.element(find.byType(RoadmapView))).row, reason: 'a Menu item is one row high');
    await t.tap(find.byKey(const ValueKey('flow-status-item-done')).last);
    await t.pumpAndSettle();
    expect(itemOf('s3').status, 'done');
    expect(box.commits, hasLength(1));
    await tapAt(t, rowAt(t, 's1'));
    await withKey(t, LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.digit2);
    expect(itemOf('s1').status, 'doing');
    expect(box.commits, hasLength(2));
  });

  testWidgets('add a step with Enter: one commit, and the next empty row opens', (t) async {
    await pump(t);
    await tapAt(t, onChart(t, state(t).layout.byPhase['p2']!.addRow.center));
    expect(find.byKey(const ValueKey('flow-roadmap-editor')), findsOneWidget);
    await t.enterText(find.byKey(const ValueKey('flow-roadmap-editor')), 'Review');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(box.commits, hasLength(1));
    final added = box.data.items.singleWhere((i) => i.title == 'Review');
    expect(added.parent, 'p2');
    expect(state(t).layout.byPhase['p2']!.rows.map((r) => r.item.id), ['s3', added.id]);
    expect(find.byKey(const ValueKey('flow-roadmap-editor')), findsOneWidget);
    expect(t.widget<TextField>(find.byKey(const ValueKey('flow-roadmap-editor'))).controller!.text, isEmpty);
  });

  testWidgets('+ Add step focuses its editor at once, so typing lands without a click', (t) async {
    await pump(t);
    await tapAt(t, onChart(t, state(t).layout.byPhase['p2']!.addRow.center));
    final field = t.widget<EditableText>(find.descendant(of: find.byKey(const ValueKey('flow-roadmap-editor')), matching: find.byType(EditableText)));
    expect(field.focusNode.hasPrimaryFocus, isTrue);
    t.testTextInput.enterText('Typed');
    await t.pump();
    expect(t.widget<TextField>(find.byKey(const ValueKey('flow-roadmap-editor'))).controller!.text, 'Typed');
  });

  testWidgets('a drag across columns is one move', (t) async {
    await pump(t);
    final target = row(t, 's3');
    await drag(t, rowAt(t, 's1'), onChart(t, Offset(target.rect.left + 8, target.rect.center.dy)));
    expect(box.commits, hasLength(1));
    expect(itemOf('s1').parent, 'p2');
    expect(state(t).layout.byPhase['p2']!.rows.map((r) => r.item.id), ['s3', 's1']);
  });

  testWidgets('a drag into the own subtree, or back where it was, commits nothing', (t) async {
    await pump(t);
    final child = row(t, 's2a');
    await drag(t, rowAt(t, 's2'), onChart(t, Offset(child.textLeft + roadmapDropIndent + 6, child.rect.center.dy)));
    expect(box.commits, isEmpty);
    final own = row(t, 's1');
    await drag(t, rowAt(t, 's1'), onChart(t, Offset(own.rect.left + 6, own.rect.center.dy + 4)));
    expect(box.commits, isEmpty, reason: 'onto its own row');
  });

  testWidgets('Alt+Right and Alt+Left move the selected step to the end of the next or previous column', (t) async {
    await pump(t);
    await tapAt(t, rowAt(t, 's1'));
    await withKey(t, LogicalKeyboardKey.altLeft, LogicalKeyboardKey.arrowRight);
    expect(itemOf('s1').parent, 'p2');
    expect(state(t).layout.byPhase['p2']!.rows.map((r) => r.item.id), ['s3', 's1']);
    await withKey(t, LogicalKeyboardKey.altLeft, LogicalKeyboardKey.arrowLeft);
    expect(itemOf('s1').parent, 'p1');
    expect(state(t).layout.byPhase['p1']!.rows.where((r) => r.depth == 1).map((r) => r.item.id), ['s2', 's1']);
    expect(box.commits, hasLength(2));
  });

  testWidgets('collapse adds no commit and changes no data', (t) async {
    await pump(t);
    final before = box.data;
    await tapAt(t, onChart(t, row(t, 's2').chevron.center));
    expect(state(t).collapsed, {'s2'});
    expect(state(t).layout.byRow.containsKey('s2a'), isFalse);
    expect(box.commits, isEmpty);
    expect(identical(box.data, before), isTrue);
  });

  testWidgets('dragging a column header reorders the phases', (t) async {
    await pump(t);
    final l = state(t).layout;
    final from = l.columns[0].header;
    final to = l.columns[1].rect;
    await drag(t, onChart(t, Offset(from.left + 20, from.top + 40)), onChart(t, Offset(to.right - 10, from.top + 40)));
    expect(box.commits, hasLength(1));
    expect(flowRollup(box.data).map((p) => p.item.id), ['p2', 'p1', 'p3']);
  });

  testWidgets('drill-down: switches the view, filters to the subtree, leaves the items, and the chip clears it', (t) async {
    await pump(t, whole: true);
    final before = box.data;
    final title = state(t).layout.byPhase['p1']!.title;
    await tapAt(t, onChart(t, title.center));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('flow-drill-timeline')).last);
    await t.pumpAndSettle();
    final s = t.state<FlowBoxViewState>(find.byType(FlowBoxView));
    expect(s.scope, 'p1');
    expect(s.layout.rows, isNotEmpty, reason: 'the Timeline is shown');
    expect(box.data.view, FlowView.roadmap, reason: 'the drill-down view is memory only (0243)');
    expect(box.commits, isEmpty, reason: 'a drill-down saves nothing (0243)');
    for (final k in FlowKind.values) {
      expect(box.data.records(k), before.records(k));
    }
    expect(s.layout.rows.map((r) => r.item?.id).nonNulls.toSet(), {'p1', 's1', 's2', 's2a', 's2b'});
    expect(find.byKey(const ValueKey('flow-scope')), findsOneWidget);
    await t.ensureVisible(find.byKey(const ValueKey('flow-scope-clear')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('flow-scope-clear')));
    await t.pump();
    expect(s.scope, isNull);
    expect(find.byType(RoadmapView), findsOneWidget, reason: 'back to the saved view');
    expect(box.commits, isEmpty);
  });

  testWidgets('the drill-down chip: short, counts are the subtree\'s, and a tap on the visible × clears it', (t) async {
    await pump(t, whole: true);
    final s = t.state<FlowBoxViewState>(find.byType(FlowBoxView));
    s.drill('p1', FlowView.timeline);
    await t.pump();
    expect(find.text('Phase: Core'), findsOneWidget);
    expect(find.text('5 of 8 items:'), findsOneWidget, reason: 'the summary counts what the view shows');
    expect(find.byTooltip('Clear filter'), findsOneWidget);
    final size = t.getSize(find.byKey(const ValueKey('flow-scope-clear')));
    expect(size.width, greaterThanOrEqualTo(36));
    expect(size.height, greaterThanOrEqualTo(36));
    await t.tapAt(t.getCenter(find.byIcon(Icons.close)));
    await t.pump();
    expect(s.scope, isNull);
    expect(find.text('8 items:'), findsOneWidget);
  });

  testWidgets('removing the drilled phase clears the drill-down', (t) async {
    await pump(t, whole: true);
    final s = t.state<FlowBoxViewState>(find.byType(FlowBoxView));
    s.drill('p2', FlowView.flowchart);
    await t.pump();
    expect(s.scope, 'p2');
    final gone = (applyFlowOps(box.data, [FlowWireOp.removeItem('p2')]) as FlowOpsApplied).data;
    final next = FakeFlowBox(gone);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 900, height: 400, child: FlowBoxView(module: module, box: next, editable: true)),
          ),
        ),
      ),
    );
    expect(s.scope, isNull);
    expect(find.byKey(const ValueKey('flow-scope')), findsNothing);
  });

  testWidgets('the read view takes no input', (t) async {
    await pump(t, editable: false);
    await tapAt(t, rowAt(t, 's1'));
    await drag(t, rowAt(t, 's1'), rowAt(t, 's3'));
    expect(state(t).selected, isEmpty);
    expect(box.commits, isEmpty);
    expect(find.byKey(const ValueKey('flow-roadmap-editor')), findsNothing);
  });

  testWidgets('touch: one finger on empty space scrolls, on a row drags; a pen does neither', (t) async {
    final wide = roadmapFlow().withRecords(FlowKind.item, [
      ...roadmapFlow().items,
      for (var i = 0; i < 6; i++) FlowItem({'id': 'x$i', 'title': 'Extra $i', 'status': 'todo', 'order': 'd$i'.replaceAll('0', '5')}),
    ]);
    await pump(t, data: wide);
    final s = state(t);
    final target = row(t, 's3');
    await drag(t, rowAt(t, 's2b'), onChart(t, Offset(target.rect.left + 8, target.rect.center.dy)), kind: PointerDeviceKind.stylus);
    expect(box.commits, isEmpty, reason: 'the pen inks over the box');
    await drag(t, rowAt(t, 's1'), onChart(t, Offset(target.rect.left + 8, target.rect.center.dy)), kind: PointerDeviceKind.touch);
    expect(box.commits, hasLength(1), reason: 'a finger on a row drags it');
    expect(itemOf('s1').parent, 'p2');
    final empty = onChart(t, Offset(s.layout.columns[1].rect.center.dx, s.layout.columns[1].rect.bottom + 40));
    await drag(t, empty, empty - const Offset(300, 0), kind: PointerDeviceKind.touch);
    expect(s.scroll.dx, greaterThan(0));
    expect(box.commits, hasLength(1), reason: 'scrolling commits nothing');
  });

  testWidgets('on a page: add, drag and collapse; each edit is one undo step and undo restores parent and order', (t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    const codec = FlowCodec();
    final flow = newModule();
    final record = commitBox(createBox(codec, const Bounds(40, 40, 900, 400)), codec, roadmapFlow());
    final c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(record),
      ModuleRegistry()..register(flow),
    );
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c))));
    await t.pump();
    FlowData saved() => codec.decode((c.page.node(record.id)! as BoxRecord).data!.decode(), 1);
    final s = t.state<RoadmapViewState>(find.byType(RoadmapView));
    expect(c.canUndo, isFalse);

    expect(s.addStep('p2', 'Review'), isTrue);
    await t.pump();
    expect(saved().items.where((i) => i.title == 'Review'), hasLength(1));
    c.undo();
    await t.pump();
    expect(saved().items.where((i) => i.title == 'Review'), isEmpty);
    expect(c.canUndo, isFalse, reason: 'the add was one step');

    final order = saved().itemsById['s1']!.order;
    final drop = s.layout.dropAt(saved(), 's1', Offset(s.layout.byPhase['p2']!.rows.first.rect.left + 8, s.layout.byPhase['p2']!.rows.first.rect.center.dy))!;
    expect(s.apply([s.dropOp('s1', drop)!]), isTrue);
    await t.pump();
    expect(saved().itemsById['s1']!.parent, 'p2');
    s.toggleCollapsed('s2');
    await t.pump();
    c.undo();
    await t.pump();
    expect(saved().itemsById['s1']!.parent, 'p1');
    expect(saved().itemsById['s1']!.order, order);
    expect(c.canUndo, isFalse, reason: 'the move was one step, and collapse none');
  });
}
