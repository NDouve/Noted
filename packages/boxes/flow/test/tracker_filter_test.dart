// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';
import 'tracker_test_support.dart';

// What a tracker's filter and sort do to the commands: no action reaches an
// item the view hides, an added item is never lost to the filter, and a
// position is never saved from the rows shown.
void main() {
  Finder key(String k) => find.byKey(ValueKey(k));

  // The place of a Roadmap row's title on the screen (rows are painted).
  Offset roadmapRow(WidgetTester t, String id) {
    final rm = t.state<RoadmapViewState>(find.byType(RoadmapView));
    final row = rm.layout.byRow[id]!.$2;
    return t.renderObject<RenderBox>(key('flow-roadmap')).localToGlobal(rm.contentToLocal(Offset(row.textLeft + 20, row.rect.center.dy)));
  }

  const features = FlowTrackerView(type: 'feature');

  group('a filter leaves hidden items selected', () {
    testWidgets(
      'Roadmap: Delete, set status and Edit item act on nothing hidden',
      (t) async {
        final p = await pumpTracker(t, trackerFlow(view: 'roadmap'));
        final rm = t.state<RoadmapViewState>(find.byType(RoadmapView));
        final r = t.renderObject<RenderBox>(key('flow-roadmap'));
        final row = rm.layout.byRow['w1']!.$2;
        await t.tapAt(
          r.localToGlobal(
            rm.contentToLocal(Offset(row.textLeft + 20, row.rect.center.dy)),
          ),
        );
        await t.pump(const Duration(milliseconds: 400));
        expect(rm.selected, {'w1'});
        p.s.setTrackerView(features);
        await t.pump();
        expect(
          rm.layout.byRow.containsKey('w1'),
          isFalse,
          reason: 'the filter hides it',
        );
        expect(rm.selected, isEmpty, reason: 'and it is no longer selected');
        expect(rm.hasSelection, isFalse);
        await t.sendKeyEvent(LogicalKeyboardKey.delete);
        await t.pump();
        rm.setStatusAt(1);
        p.s.editSelectedItem();
        await t.pumpAndSettle();
        expect(p.saved.itemsById.containsKey('w1'), isTrue);
        expect(p.saved.itemsById['w1']!.status, 'todo');
        expect(key('flow-item-dialog'), findsNothing);
        expect(p.c.canUndo, isFalse, reason: 'nothing was written');
        expect(p.c.page.node(p.boxId), isNotNull, reason: 'and the box stays');
      },
    );

    testWidgets('Org chart: the same', (t) async {
      final p = await pumpTracker(t, trackerFlow(view: 'org'));
      final oc = t.state<OrgChartViewState>(find.byType(OrgChartView));
      final r = t.renderObject<RenderBox>(key('flow-org-chart'));
      await t.tapAt(
        r.localToGlobal(oc.contentToLocal(oc.layout.cards['w1']!.center)),
      );
      await t.pump(const Duration(milliseconds: 400));
      expect(oc.selected, {'w1'});
      p.s.setTrackerView(features);
      await t.pump();
      expect(oc.layout.cards.containsKey('w1'), isFalse);
      expect(oc.selected, isEmpty);
      expect(oc.hasSelection, isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      oc.setStatusAt(1);
      p.s.editSelectedItem();
      await t.pumpAndSettle();
      expect(p.saved.itemsById['w1']!.status, 'todo');
      expect(key('flow-item-dialog'), findsNothing);
      expect(p.c.canUndo, isFalse);
    });
  });
  FlowData withItems(FlowData d, List<FlowItem> more) =>
      d.withRecords(FlowKind.item, [...d.items, ...more]);

  List<String> newIds(TrackerPage p, FlowData before) => [
    for (final i in p.saved.items)
      if (!before.itemsById.containsKey(i.id)) i.id,
  ];

  group('an item added under a filter stays in view', () {
    testWidgets(
      'Timeline: the new row has the filter\'s Type and Priority, is selected and edited',
      (t) async {
        final before = trackerFlow();
        final p = await pumpTracker(t, before);
        p.s.setTrackerView(const FlowTrackerView(type: 'bug', priority: 'p1'));
        await t.pump();
        await t.tap(key('flow-cell-w1-title'));
        await t.pump(const Duration(milliseconds: 400));
        p.s.addRowBelow();
        await t.pump();
        final id = newIds(p, before).single;
        final item = p.saved.itemsById[id]!;
        expect((item.type, item.priority), ('bug', 'p1'));
        expect(
          p.s.layout.rowOf(id),
          isNonNegative,
          reason: 'the filter shows it',
        );
        expect(p.s.selected, {id});
        expect(
          key('flow-cell-editor'),
          findsOneWidget,
          reason: 'the editor has its row',
        );
        expect(p.s.trackerView.type, 'bug', reason: 'the filter stays');
      },
    );

    testWidgets('Timeline: a filter that names one Type only gives that Type', (
      t,
    ) async {
      final before = trackerFlow();
      final p = await pumpTracker(t, before);
      p.s.setTrackerView(const FlowTrackerView(priority: 'p0'));
      await t.pump();
      p.s.addRowBelow();
      await t.pump();
      final item = p.saved.itemsById[newIds(p, before).single]!;
      expect((item.type, item.priority), (null, 'p0'));
      expect(p.s.layout.rowOf(item.id), isNonNegative);
    });

    testWidgets(
      'Timeline drilled into a phase, nothing focused: the new row is inside the phase',
      (t) async {
        final before = trackerFlow();
        final p = await pumpTracker(t, before);
        p.s.drill('p1', FlowView.timeline);
        await t.pump();
        p.s.addRowBelow();
        await t.pump();
        final id = newIds(p, before).single;
        expect(p.saved.itemsById[id]!.parent, 'p1');
        expect(
          p.s.layout.rowOf(id),
          isNonNegative,
          reason: 'inside the drill-down, so shown',
        );
        expect(p.s.scope, 'p1');
        expect(key('flow-cell-editor'), findsOneWidget);
        // At the end of the phase's children, in the stored order.
        final kids = [
          for (final i in p.saved.items)
            if (i.parent == 'p1') i.id,
        ];
        expect(kids.last, id);
      },
    );

    testWidgets(
      'Roadmap: a step and a row added under a filter get its Type and are shown',
      (t) async {
        final before = trackerFlow(view: 'roadmap');
        final p = await pumpTracker(t, before);
        p.s.setTrackerView(const FlowTrackerView(type: 'bug'));
        await t.pump();
        final rm = t.state<RoadmapViewState>(find.byType(RoadmapView));
        expect(rm.addStep('p1', 'A new bug'), isTrue);
        await t.pump();
        final id = newIds(p, before).single;
        expect(p.saved.itemsById[id]!.type, 'bug');
        expect(rm.layout.byRow.containsKey(id), isTrue);
      },
    );
  });
  testWidgets('Roadmap: Ctrl+Enter under a filter adds one row in view, with its editor open', (t) async {
    final before = trackerFlow(view: 'roadmap');
    final p = await pumpTracker(t, before);
    p.s.setTrackerView(const FlowTrackerView(type: 'bug'));
    await t.pump();
    final rm = t.state<RoadmapViewState>(find.byType(RoadmapView));
    await t.tapAt(roadmapRow(t, 'w7'));
    await t.pump(const Duration(milliseconds: 400));
    expect(rm.selected, {'w7'});
    rm.addBelow();
    await t.pump();
    await t.pump();
    final id = newIds(p, before).single;
    expect(p.saved.itemsById[id]!.type, 'bug');
    expect(rm.selected, {id});
    expect(find.descendant(of: find.byType(RoadmapView), matching: find.byType(EditableText)), findsOneWidget, reason: 'the editor has its row');
  });

  testWidgets('Roadmap: a step dropped in its own phase under a sort stays, with the notice', (t) async {
    final p = await pumpTracker(t, trackerFlow(view: 'roadmap'));
    p.s.setTrackerView(const FlowTrackerView(sort: FlowTrackerSort.priority));
    await t.pump();
    final from = roadmapRow(t, 'w2');
    final to = roadmapRow(t, 'w6') + const Offset(0, 12);
    final g = await t.startGesture(from);
    for (var n = 1; n <= 8; n++) {
      await g.moveTo(Offset.lerp(from, to, n / 8)!);
      await t.pump();
    }
    await g.up();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('Clear the filter or sort to move items'), findsOneWidget);
    expect(p.c.canUndo, isFalse);
  });

  group('positions and ends come from the stored order', () {
    // Drags the first item that is in view.
    Future<void> dragChart(WidgetTester t, TrackerPage p) async {
      final r = t.renderObject<RenderBox>(key('flow-flowchart'));
      final area = t.getRect(key('flow-flowchart')).deflate(40);
      final at = [
        for (final n in p.s.flowchart.nodes.values)
          r.localToGlobal(n.center - p.s.flowchartScroll),
      ].firstWhere(area.contains);
      final g = await t.startGesture(at);
      for (var n = 1; n <= 8; n++) {
        await g.moveBy(const Offset(10, 6));
        await t.pump();
      }
      await g.up();
      await t.pump(const Duration(milliseconds: 400));
    }

    for (final v in [
      const FlowTrackerView(type: 'bug'),
      const FlowTrackerView(sort: FlowTrackerSort.priority),
    ]) {
      testWidgets(
        'Flowchart: a drag is refused while a ${v.filtering ? 'filter' : 'sort'} is on; nothing is saved',
        (t) async {
          final before = trackerFlow(view: 'flow');
          final p = await pumpTracker(t, before);
          p.s.setTrackerView(v);
          await t.pump();
          await dragChart(t, p);
          await t.pump();
          expect(
            find.text('Clear the filter or sort to move items'),
            findsOneWidget,
          );
          expect(p.c.canUndo, isFalse);
          expect(p.saved.toJson(), before.toJson());
          // Without it the same drag moves the items.
          p.s.setTrackerView(FlowTrackerView.none);
          await t.pump();
          await t.pumpAndSettle(const Duration(seconds: 5));
          await dragChart(t, p);
          expect(p.c.canUndo, isTrue);
        },
      );
    }

    testWidgets(
      'Roadmap: add at the end and a column shift use the stored order, whatever the sort shows',
      (t) async {
        final before = withItems(trackerFlow(view: 'roadmap'), [
          FlowItem(const {
            'id': 't1',
            'title': 'Triage low',
            'parent': 'triage',
            'status': 'todo',
            'priority': 'p2',
            'type': 'bug',
            'order': 'a',
          }),
          FlowItem(const {
            'id': 't2',
            'title': 'Triage urgent',
            'parent': 'triage',
            'status': 'todo',
            'priority': 'p0',
            'type': 'bug',
            'order': 'b',
          }),
        ]);
        final p = await pumpTracker(t, before);
        p.s.setTrackerView(
          const FlowTrackerView(sort: FlowTrackerSort.priority),
        );
        await t.pump();
        final rm = t.state<RoadmapViewState>(find.byType(RoadmapView));
        expect(
          [for (final r in rm.layout.byPhase['triage']!.rows) r.item.id],
          ['t2', 't1'],
          reason: 'the sort shows the urgent one first',
        );
        expect(rm.addStep('triage', 'At the end'), isTrue);
        await t.pump();
        List<String> kids(String parent) => [
          for (final i in p.saved.items)
            if (i.parent == parent) i.id,
        ];
        final added = newIds(p, before).single;
        expect(kids('triage'), [
          't1',
          't2',
          added,
        ], reason: 'after the stored last, not the one shown last');
        // Shift a step of Phase one back into Triage.
        final r = t.renderObject<RenderBox>(key('flow-roadmap'));
        final row = rm.layout.byRow['w6']!.$2;
        await t.tapAt(
          r.localToGlobal(
            rm.contentToLocal(Offset(row.textLeft + 20, row.rect.center.dy)),
          ),
        );
        await t.pump(const Duration(milliseconds: 400));
        rm.shiftColumn(false);
        await t.pump();
        expect(kids('triage'), ['t1', 't2', added, 'w6']);
      },
    );
  });

  group('Make this a phase', () {
    FlowData withTop() => withItems(trackerFlow(view: 'roadmap'), [
      FlowItem(const {
        'id': 'old',
        'title': 'Old column',
        'status': 'todo',
        'order': 'z',
      }),
    ]);

    testWidgets('Add phase in a tracker makes a Later phase', (t) async {
      final before = trackerFlow(view: 'roadmap');
      final p = await pumpTracker(t, before);
      final rm = t.state<RoadmapViewState>(find.byType(RoadmapView));
      expect(rm.addPhase('Next'), isTrue);
      await t.pump();
      final i = p.saved.itemsById[newIds(p, before).single]!;
      expect((i.trackerKind, i.trackerState), ('phase', 'later'));
    });

    testWidgets(
      'the title menu turns a top-level item into a phase, one undo step',
      (t) async {
        final p = await pumpTracker(t, withTop(), width: 1300);
        final rm = t.state<RoadmapViewState>(find.byType(RoadmapView));
        final r = t.renderObject<RenderBox>(key('flow-roadmap'));
        await t.tapAt(
          r.localToGlobal(
            rm.contentToLocal(rm.layout.byPhase['old']!.title.center),
          ),
        );
        await t.pump(const Duration(milliseconds: 400));
        await t.pumpAndSettle();
        expect(key('flow-make-phase'), findsOneWidget);
        await t.tap(key('flow-make-phase'));
        await t.pumpAndSettle();
        expect(
          (
            p.saved.itemsById['old']!.trackerKind,
            p.saved.itemsById['old']!.trackerState,
          ),
          ('phase', 'later'),
        );
        await expectUndoRedo(
          t,
          p,
          before: (d) => expect(d.itemsById['old']!.trackerKind, isNull),
          after: (d) => expect(d.itemsById['old']!.trackerKind, 'phase'),
        );
      },
    );

    testWidgets('the menu has no such entry for a section or a phase', (
      t,
    ) async {
      await pumpTracker(t, withTop());
      final rm = t.state<RoadmapViewState>(find.byType(RoadmapView));
      final r = t.renderObject<RenderBox>(key('flow-roadmap'));
      await t.tapAt(
        r.localToGlobal(
          rm.contentToLocal(rm.layout.byPhase['p2']!.title.center),
        ),
      );
      await t.pump(const Duration(milliseconds: 400));
      await t.pumpAndSettle();
      expect(
        key('flow-drill-timeline'),
        findsOneWidget,
        reason: 'the menu is open',
      );
      expect(key('flow-make-phase'), findsNothing);
    });

    testWidgets(
      'the item editor has it too, and then shows the phase\'s controls',
      (t) async {
        final p = await pumpTracker(t, withTop(), width: 1300);
        p.s.editItem('old');
        await t.pumpAndSettle();
        await t.tap(key('flow-make-phase'));
        await t.pumpAndSettle();
        expect(p.saved.itemsById['old']!.trackerKind, 'phase');
        expect(key('flow-phase-active'), findsOneWidget);
        expect(key('flow-make-phase'), findsNothing);
        await expectUndoRedo(
          t,
          p,
          before: (d) => expect(d.itemsById['old']!.trackerKind, isNull),
          after: (d) => expect(d.itemsById['old']!.trackerKind, 'phase'),
        );
        // Not for a phase's step.
        expect(flowCanMakePhase(p.saved, p.saved.itemsById['w1']!), isFalse);
      },
    );
  });

  group('Tab and Delete in a tracker', () {
    bool inBox(WidgetTester t) {
      final f = FocusManager.instance.primaryFocus?.context;
      if (f == null) return false;
      var found = false;
      f.visitAncestorElements((a) {
        if (a.widget is FlowBoxView) found = true;
        return !found;
      });
      return found || f.widget is FlowBoxView;
    }

    Future<void> toLastCell(WidgetTester t) async {
      await t.tap(key('flow-cell-w1-title'));
      await t.pump(const Duration(milliseconds: 400));
      for (var n = 0; n < 40; n++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      }
      for (var n = 0; n < 10; n++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      }
      await t.pump();
    }

    testWidgets(
      'a tracker: Tab past the last cell lands on a control of the box; Delete never reaches the page',
      (t) async {
        final p = await pumpTracker(t, trackerFlow());
        await toLastCell(t);
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
        expect(inBox(t), isTrue, reason: 'still inside the box');
        expect(
          FocusManager.instance.primaryFocus?.context?.widget is FlowBoxView,
          isFalse,
          reason: 'on a control, not the list',
        );
        await t.sendKeyEvent(LogicalKeyboardKey.delete);
        await t.sendKeyEvent(LogicalKeyboardKey.backspace);
        await t.pump();
        expect(
          p.c.page.node(p.boxId),
          isNotNull,
          reason: 'the box is still on the page',
        );
        expect(p.saved.items.length, trackerFlow().items.length);
      },
    );

    for (final view in ['timeline', 'roadmap']) {
      testWidgets('a tracker: Backspace and Delete edit a title in the $view', (t) async {
        final p = await pumpTracker(t, trackerFlow(view: view));
        if (view == 'timeline') {
          await t.tap(key('flow-cell-w1-title'));
          await t.pump(const Duration(milliseconds: 400));
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
        } else {
          await t.tapAt(roadmapRow(t, 'w1'));
          await t.pump(const Duration(milliseconds: 400));
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
        }
        await t.pumpAndSettle();
        final field = find.descendant(of: find.byType(FlowBoxView), matching: find.byType(EditableText));
        expect(field, findsOneWidget);
        final c = t.widget<EditableText>(field).controller;
        c.value = const TextEditingValue(text: 'abcdef', selection: TextSelection.collapsed(offset: 3));
        await t.pump();
        await t.sendKeyEvent(LogicalKeyboardKey.backspace);
        await t.pump();
        expect(c.text, 'abdef');
        await t.sendKeyEvent(LogicalKeyboardKey.delete);
        await t.pump();
        expect(c.text, 'abef');
        expect(p.c.page.node(p.boxId), isNotNull);
      });
    }

    testWidgets(
      'a tracker: Delete with a control focused in the Roadmap leaves the box',
      (t) async {
        final p = await pumpTracker(t, trackerFlow(view: 'roadmap'));
        await t.tap(key('flow-filter-type'));
        await t.pumpAndSettle();
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pumpAndSettle();
        await t.sendKeyEvent(LogicalKeyboardKey.delete);
        await t.pump();
        expect(p.c.page.node(p.boxId), isNotNull);
      },
    );

    testWidgets(
      'a box that is no tracker keeps the old behaviour: Tab past the last cell stays in the list',
      (t) async {
        final p = await pumpTracker(t, sampleFlow());
        await t.tap(key('flow-cell-a-title'));
        await t.pump(const Duration(milliseconds: 400));
        for (var n = 0; n < 10; n++) {
          await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        }
        for (var n = 0; n < 10; n++) {
          await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        }
        final focus = FocusManager.instance.primaryFocus;
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
        expect(
          FocusManager.instance.primaryFocus,
          same(focus),
          reason: 'the list keeps focus',
        );
        expect(p.c.page.node(p.boxId), isNotNull);
      },
    );
  });
  group('smaller findings', () {
    test('N4: Cut leaves an idea that is closed already alone', () {
      final d = trackerFlow();
      final closed = d.withRecords(FlowKind.item, [
        for (final i in d.items)
          i.id == 'i1' ? i.withFields({'status': 'done'}) : i,
      ]);
      final r = trackerBriefOps(closed, 'b1', 'cut');
      final op = r.ops!.first as FlowWireOp;
      expect(op.op, 'setStatus');
      expect(op.args['ids'], [
        'b1',
        'i2',
      ], reason: 'i1 is closed: it keeps the status it was closed with');
    });

    test('N5: a Done phase is folded only where it can be opened', () {
      final d = trackerFlow(view: 'roadmap');
      expect(layoutRoadmap(d).byPhase['p3']!.rows, isEmpty);
      expect(
        layoutRoadmap(
          d,
          foldDone: false,
        ).byPhase['p3']!.rows.map((r) => r.item.id),
        ['w0'],
      );
    });

    testWidgets('N5: the read view shows a Done phase\'s items', (t) async {
      t.view.physicalSize = const Size(1400, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final module = FlowModule(
        clock: FixedFlowClock(DateTime(2026, 12, 13, 12)),
        weekStart: DateTime.monday,
      );
      Widget view(bool editable) => MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 1300,
            height: 500,
            child: FlowBoxView(
              module: module,
              box: FakeFlowBox(trackerFlow(view: 'roadmap')),
              editable: editable,
            ),
          ),
        ),
      );
      await t.pumpWidget(view(false));
      expect(
        t
            .state<RoadmapViewState>(find.byType(RoadmapView))
            .layout
            .byPhase['p3']!
            .rows
            .map((r) => r.item.id),
        ['w0'],
      );
      await t.pumpWidget(view(true));
      expect(
        t
            .state<RoadmapViewState>(find.byType(RoadmapView))
            .layout
            .byPhase['p3']!
            .rows,
        isEmpty,
        reason: 'the editor folds it',
      );
    });

    testWidgets(
      'N6: the panel shows a few lines of a long reason and a one-line label',
      (t) async {
        final reason = [for (var k = 0; k < 40; k++) 'line $k of the reason']
            .join('\n');
        final record = TrackerProposal.filed(
          id: 'p00000000000001',
          page: 'p',
          box: trackerBoxId,
          by: TrackerProposalBy(
            steward: 's',
            code: 'c',
            label: 'Steward\nwith ${'a long label ' * 20}',
          ),
          at: 1,
          reason: reason,
          ops: [
            {
              'op': 'addItem',
              'id': 'n1',
              'title': 'New',
              'parent': 'inbox',
              'type': 'bug',
              'priority': 'p1',
            },
          ],
        );
        final src = FlowProposals(
          recordsFor: (_) => ValueNotifier([record]),
          reject: (box, p) async => null,
          approve: (box, p, exits, commit) async => null,
        );
        await pumpTracker(
          t,
          trackerFlow(),
          boxId: trackerBoxId,
          module: FlowModule(
            clock: FixedFlowClock(DateTime(2026, 12, 13, 12)),
            proposals: src,
          ),
        );
        await t.tap(key('flow-review'));
        await t.pumpAndSettle();
        final text = t.widget<Text>(
          key('flow-proposal-reason-p00000000000001'),
        );
        expect(text.maxLines, flowProposalReasonLines);
        expect(
          t.getSize(key('flow-proposal-reason-p00000000000001')).height,
          lessThan(80),
          reason: '40 lines are cut to a few',
        );
        final label = t.widget<Text>(find.textContaining('· 1 change'));
        expect(label.maxLines, 1);
        expect(
          label.data,
          startsWith('Steward⏎with '),
          reason: 'a line break in the label is shown as a mark, on one line',
        );
      },
    );

    group('N8: Make tracker through the module\'s command list', () {
      Command makeTracker(FlowModule module, CanvasController c) => module
          .commands(_Host(c))
          .singleWhere((x) => x.id == FlowCommands.makeTracker);

      testWidgets('has an icon of its own: not the checklist the Home tab uses, not the Review button\'s', (t) async {
        final p = await pumpTracker(t, sampleFlow());
        final icon = makeTracker(p.module, p.c).icon;
        expect(icon, Icons.track_changes);
        expect(icon, isNot(Icons.checklist_rounded));
        expect(icon, isNot(Icons.fact_check_outlined));
      });

      testWidgets(
        'enabled for a focused box that is no tracker; invoking makes it one, in one undo step',
        (t) async {
          final p = await pumpTracker(t, sampleFlow());
          final cmd = makeTracker(p.module, p.c);
          expect(cmd.enabled, isFalse, reason: 'no flow box has focus yet');
          await t.tap(key('flow-cell-a-title'));
          await t.pump(const Duration(milliseconds: 400));
          expect(p.module.focused.value, same(p.s));
          expect(cmd.enabled, isTrue);
          expect(await cmd.run(), isTrue);
          await t.pump();
          expect(p.saved.isTracker, isTrue);
          expect(cmd.enabled, isFalse, reason: 'a tracker already');
          await expectUndoRedo(
            t,
            p,
            before: (d) => expect(d.isTracker, isFalse),
            after: (d) => expect(d.isTracker, isTrue),
          );
        },
      );

      testWidgets(
        'disabled on a tracker, on a read-only page, and with no focused box',
        (t) async {
          final p = await pumpTracker(t, trackerFlow());
          final cmd = makeTracker(p.module, p.c);
          await t.tap(key('flow-cell-w1-title'));
          await t.pump(const Duration(milliseconds: 400));
          expect(p.module.focused.value, same(p.s));
          expect(cmd.enabled, isFalse, reason: 'a tracker already');
          final q = await pumpTracker(t, sampleFlow());
          final cmd2 = makeTracker(q.module, q.c);
          await t.tap(key('flow-cell-a-title'));
          await t.pump(const Duration(milliseconds: 400));
          expect(cmd2.enabled, isTrue);
          q.c.readOnly = true;
          expect(cmd2.enabled, isFalse, reason: 'a read-only page');
          expect(
            await cmd2.run(),
            isFalse,
            reason: 'a disabled command does not run',
          );
          await t.pump();
          expect(q.saved.isTracker, isFalse);
        },
      );
    });
  });
}

/// A command host with only what the flow commands read.
final class _Host implements CommandHost {
  _Host(this.controller);

  @override
  final CanvasController controller;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
