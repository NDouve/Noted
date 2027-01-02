// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_box_flow/src/tracker_words.dart' show trackerWordsRunsForTest;
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';
import 'tracker_test_support.dart';

// The tracker's UI on a page canvas: Make tracker, filter and sort, the item
// editor and phase commands, brief decisions, the Review panel and every
// control's reason when it is off. Each command is checked for undo and redo.
void main() {
  Finder key(String k) => find.byKey(ValueKey(k));
  FlowModule trackerModule(FlowProposals p) => FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 13, 12)), weekStart: DateTime.monday, proposals: p);
  Finder inPanel(String text) => find.descendant(of: key('flow-review-panel'), matching: find.text(text));

  Future<void> tap(WidgetTester t, String k) async {
    await t.ensureVisible(key(k));
    await t.tap(key(k));
    await t.pumpAndSettle();
  }

  Future<void> openReview(WidgetTester t) async {
    await tap(t, 'flow-review');
    expect(key('flow-review-panel'), findsOneWidget);
  }

  group('Make tracker', () {
    testWidgets('one undo step through setTracker; a tracker offers none', (t) async {
      final p = await pumpTracker(t, sampleFlow());
      expect(p.s.makeTrackerBlocked, isNull);
      p.s.makeTracker();
      await t.pump();
      final d = p.saved;
      expect(d.isTracker, isTrue);
      expect(d.inbox, isNotNull);
      expect(d.triage, isNotNull);
      expect(d.statuses.any((s) => s.id == 'cut'), isTrue);
      expect(p.s.makeTrackerBlocked, 'This box is a tracker already');
      await expectUndoRedo(t, p, before: (d) => expect(d.isTracker, isFalse), after: (d) => expect(d.isTracker, isTrue));
      expect(find.byKey(const ValueKey('flow-review')), findsOneWidget, reason: 'the controls appear once it is a tracker');
    });

    testWidgets('the command is enabled for a focused box without the mark only', (t) async {
      final p = await pumpTracker(t, sampleFlow());
      expect(flowMakeTrackerBlocked(p.s.data, editable: true), isNull);
      expect(flowMakeTrackerBlocked(p.s.data, editable: false), isNotNull);
      expect(FlowCommands.makeTracker, 'noted.flow.makeTracker');
    });
  });

  group('filter and sort', () {
    testWidgets('a Type filter and a Priority filter narrow every view; sort reorders; neither is saved', (t) async {
      final p = await pumpTracker(t, trackerFlow());
      expect(key('flow-row-w1'), findsOneWidget);
      await tap(t, 'flow-filter-type');
      await tap(t, 'flow-filter-type-bug');
      expect(p.s.trackerView.type, 'bug');
      expect(key('flow-row-w1'), findsOneWidget);
      expect(key('flow-row-w7'), findsOneWidget);
      expect(key('flow-row-w2'), findsNothing, reason: 'a feature is hidden');
      expect(key('flow-row-w4'), findsNothing);
      expect(key('flow-row-p1'), findsOneWidget, reason: 'phases stay, with the matches under them');
      await tap(t, 'flow-filter-priority');
      await tap(t, 'flow-filter-priority-p1');
      expect(key('flow-row-w1'), findsOneWidget);
      p.s.setTrackerView(FlowTrackerView.none);
      await t.pump();
      expect(key('flow-row-w2'), findsOneWidget);
      expect(p.c.canUndo, isFalse, reason: 'a view setting is no undo step');
      expect(p.saved.toJson(), trackerFlow().toJson(), reason: 'and is not saved');
    });

    testWidgets('the filter holds in the Roadmap and the Org chart too', (t) async {
      final p = await pumpTracker(t, trackerFlow(view: 'roadmap'));
      final rm = t.state<RoadmapViewState>(find.byType(RoadmapView));
      expect(rm.layout.byRow.containsKey('w2'), isTrue);
      p.s.setTrackerView(const FlowTrackerView(type: 'bug'));
      await t.pump();
      expect(rm.layout.byRow.containsKey('w2'), isFalse);
      expect(rm.layout.byRow.containsKey('w7'), isTrue);
      p.s.setView(FlowView.orgChart);
      await t.pump();
      final oc = t.state<OrgChartViewState>(find.byType(OrgChartView));
      expect(oc.layout.cards.containsKey('w2'), isFalse);
      expect(oc.layout.cards.containsKey('w1'), isTrue);
    });

    testWidgets('sort by Priority puts P0 first under a parent; sections and phases keep their place', (t) async {
      final p = await pumpTracker(t, trackerFlow());
      List<String> rows() => [for (final r in p.s.layout.rows) ?r.item?.id];
      expect(rows().indexOf('w2'), lessThan(rows().indexOf('w6')));
      p.s.setTrackerView(const FlowTrackerView(sort: FlowTrackerSort.priority));
      await t.pump();
      final r = rows();
      expect(r.indexOf('w2'), lessThan(r.indexOf('w7')), reason: 'P0 before P1');
      expect(r.indexOf('w7'), lessThan(r.indexOf('w6')), reason: 'P1 before P2');
      expect(r.indexOf('inbox'), lessThan(r.indexOf('triage')));
      p.s.setTrackerView(const FlowTrackerView(sort: FlowTrackerSort.type));
      await t.pump();
      final byType = rows();
      expect(byType.indexOf('w7'), lessThan(byType.indexOf('w2')), reason: 'a bug before a feature');
    });
  });

  group('the header counts', () {
    testWidgets('the Inbox, Triage, phases and briefs are not items; an empty tracker says 0 items', (t) async {
      await pumpTracker(t, trackerFlow());
      expect(find.textContaining('9 items'), findsOneWidget, reason: 'the work items only');
      final empty = trackerFlow().withRecords(FlowKind.item, [for (final i in trackerFlow().items) if (i.trackerKind != null) i]);
      await pumpTracker(t, empty);
      expect(find.textContaining('0 items'), findsOneWidget);
    });

    testWidgets('a filter without a match says 0 of N, "No items match the filter." and clears with a button', (t) async {
      final p = await pumpTracker(t, trackerFlow());
      p.s.setTrackerView(const FlowTrackerView(type: 'flake'));
      await t.pump();
      expect(find.textContaining('0 of 9 items'), findsOneWidget);
      expect(key('flow-no-match'), findsOneWidget);
      await tap(t, 'flow-clear-filter');
      expect(key('flow-no-match'), findsNothing);
      expect(p.s.trackerView.type, isNull);
      expect(find.textContaining('9 items'), findsOneWidget);
    });

    testWidgets('an ordinary flow box counts every item, as before', (t) async {
      final plain = FlowData.empty().withRecords(FlowKind.item, [
        FlowItem(const {'id': 'a', 'title': 'A', 'status': 'todo', 'order': 'a'}),
        FlowItem(const {'id': 'b', 'title': 'B', 'status': 'todo', 'order': 'b', 'brief': {'goal': 'g'}}),
      ]);
      await pumpTracker(t, plain);
      expect(find.textContaining('2 items'), findsOneWidget);
    });
  });

  group('the item editor', () {
    testWidgets('Type, Priority and the suggested phase save as one undo step; undo and redo', (t) async {
      final p = await pumpTracker(t, trackerFlow());
      p.s.setTrackerView(FlowTrackerView.none);
      // Select the loose idea in the list and open the editor from the bar.
      await t.tap(key('flow-cell-w4-title'));
      await t.pump(const Duration(milliseconds: 400));
      await tap(t, 'flow-edit-item');
      expect(key('flow-item-dialog'), findsOneWidget);
      await tap(t, 'flow-type-cleanup');
      await tap(t, 'flow-priority-p1');
      await tap(t, 'flow-suggested-p2');
      await tap(t, 'flow-item-save');
      expect(key('flow-item-dialog'), findsNothing);
      final w = p.saved.itemsById['w4']!;
      expect((w.type, w.priority, w.suggestedPhase), ('cleanup', 'p1', 'p2'));
      expect(p.c.canUndo, isTrue);
      await expectUndoRedo(t, p,
          before: (d) => expect(d.itemsById['w4']!.type, isNull),
          after: (d) => expect(d.itemsById['w4']!.type, 'cleanup'));
    });

    testWidgets('a brief\'s fields save with setBrief in the same step', (t) async {
      final p = await pumpTracker(t, trackerFlow());
      p.s.editItem('b1');
      await t.pumpAndSettle();
      await t.enterText(key('flow-brief-goal'), 'Be much faster');
      await tap(t, 'flow-brief-size-M');
      await tap(t, 'flow-item-save');
      final b = p.saved.itemsById['b1']!.brief!;
      expect((b['goal'], b['size']), ('Be much faster', 'M'));
      await expectUndoRedo(t, p,
          before: (d) => expect(d.itemsById['b1']!.brief!['goal'], 'Be faster'),
          after: (d) => expect(d.itemsById['b1']!.brief!['goal'], 'Be much faster'));
    });

    testWidgets('the exit line and cap of a phase are edited and saved', (t) async {
      final p = await pumpTracker(t, trackerFlow());
      p.s.editItem('p2');
      await t.pumpAndSettle();
      await t.enterText(key('flow-phase-exit'), 'Docs and tests done');
      await t.enterText(key('flow-phase-cap'), '4');
      await tap(t, 'flow-item-save');
      final d = p.saved.itemsById['p2']!;
      expect((d.exit, d.cap), ('Docs and tests done', 4));
      await expectUndoRedo(t, p, before: (d) => expect(d.itemsById['p2']!.exit, 'Docs done'), after: (d) => expect(d.itemsById['p2']!.cap, 4));
    });
  });

  group('the item editor and changes made elsewhere', () {
    testWidgets('Save writes only what was changed in the dialog: a field changed elsewhere is not written back stale', (t) async {
      final p = await pumpTracker(t, trackerFlow());
      p.s.editItem('w4');
      await t.pumpAndSettle();
      await tap(t, 'flow-type-cleanup');
      expect(p.s.apply([FlowWireOp.updateItem('w4', {'priority': 'p0'})]), isTrue, reason: 'an outside change to another field');
      await t.pumpAndSettle();
      await tap(t, 'flow-item-save');
      expect(key('flow-item-dialog'), findsNothing);
      final w = p.saved.itemsById['w4']!;
      expect((w.type, w.priority), ('cleanup', 'p0'), reason: 'the dialog still showed no Priority, and left it alone');
    });

    testWidgets('a field changed in the dialog and elsewhere refuses the save, says so and keeps the text', (t) async {
      final p = await pumpTracker(t, trackerFlow());
      p.s.editItem('b1');
      await t.pumpAndSettle();
      await tap(t, 'flow-type-cleanup');
      await t.enterText(key('flow-brief-goal'), 'My goal');
      p.s.apply([FlowWireOp.updateItem('b1', {'type': 'bug'})]);
      await t.pumpAndSettle();
      await tap(t, 'flow-item-save');
      expect(key('flow-item-dialog'), findsOneWidget);
      expect(t.widget<Text>(key('flow-item-error')).data, 'Type changed elsewhere, so nothing was saved. Close this and open the item again.');
      expect(t.widget<TextField>(key('flow-brief-goal')).controller!.text, 'My goal');
      expect(t.widget<ChoiceChip>(key('flow-type-cleanup')).selected, isTrue, reason: 'the choice is kept');
      final b = p.saved.itemsById['b1']!;
      expect((b.type, b.brief!['goal']), ('bug', 'Be faster'), reason: 'nothing of the dialog was written');
    });

    testWidgets('an item that is gone meanwhile says so on Save', (t) async {
      final p = await pumpTracker(t, trackerFlow());
      p.s.editItem('w4');
      await t.pumpAndSettle();
      await tap(t, 'flow-type-cleanup');
      p.s.apply([FlowWireOp.removeItem('w4')]);
      await t.pumpAndSettle();
      await tap(t, 'flow-item-save');
      expect(t.takeException(), isNull);
      expect(find.text('The item is gone.'), findsOneWidget);
      expect(key('flow-item-save'), findsNothing);
      await tap(t, 'flow-item-close');
      expect(key('flow-item-dialog'), findsNothing);
    });

    testWidgets('a dialog whose box is gone returns a reason', (t) async {
      final p = await pumpTracker(t, trackerFlow());
      p.s.editItem('w4');
      await t.pumpAndSettle();
      await tap(t, 'flow-type-cleanup');
      await t.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
      await tap(t, 'flow-item-save');
      expect(t.takeException(), isNull);
      expect(t.widget<Text>(key('flow-item-error')).data, 'This box is gone.');
    });
  });

  group('phase commands', () {
    testWidgets('Activate while another phase is Active is refused with the reason shown, then works after Later', (t) async {
      final p = await pumpTracker(t, trackerFlow());
      p.s.editItem('p2');
      await t.pumpAndSettle();
      await tap(t, 'flow-phase-active');
      expect(find.text('Finish or move the other active phase first.'), findsOneWidget);
      expect(p.saved.itemsById['p2']!.trackerState, 'later');
      expect(p.c.canUndo, isFalse);
      await tap(t, 'flow-item-close');
      p.s.editItem('p1');
      await t.pumpAndSettle();
      await tap(t, 'flow-phase-later');
      expect(p.saved.itemsById['p1']!.trackerState, 'later');
      await expectUndoRedo(t, p,
          before: (d) => expect(d.itemsById['p1']!.trackerState, 'active'),
          after: (d) => expect(d.itemsById['p1']!.trackerState, 'later'));
      await tap(t, 'flow-item-close');
      p.s.editItem('p2');
      await t.pumpAndSettle();
      await tap(t, 'flow-phase-active');
      expect(p.saved.itemsById['p2']!.trackerState, 'active');
      await expectUndoRedo(t, p,
          before: (d) => expect(d.itemsById['p2']!.trackerState, 'later'),
          after: (d) => expect(d.itemsById['p2']!.trackerState, 'active'));
    });

    testWidgets('Done: the exit line is shown in full and starts unticked; Mark Done says why it is refused', (t) async {
      final p = await pumpTracker(t, trackerFlow(p1Closed: true));
      p.s.editItem('p1');
      await t.pumpAndSettle();
      expect(t.widget<TextField>(key('flow-phase-exit')).controller!.text, 'Ship it');
      expect(t.widget<CheckboxListTile>(key('flow-phase-exit-met')).value, isFalse);
      await tap(t, 'flow-phase-done');
      expect(find.text('Confirm the phase\'s exit line before marking it Done.'), findsOneWidget);
      expect(p.c.canUndo, isFalse);
      // Ticking confirms the line: one undo step that sets the hash.
      await tap(t, 'flow-phase-exit-met');
      expect(p.saved.itemsById['p1']!.exitConfirmed, isTrue);
      await expectUndoRedo(t, p,
          before: (d) => expect(d.itemsById['p1']!.exitConfirmed, isFalse),
          after: (d) => expect(d.itemsById['p1']!.exitConfirmed, isTrue));
      await tap(t, 'flow-phase-done');
      expect(p.saved.itemsById['p1']!.trackerState, 'done');
      await expectUndoRedo(t, p,
          before: (d) => expect(d.itemsById['p1']!.trackerState, 'active'),
          after: (d) => expect(d.itemsById['p1']!.trackerState, 'done'));
    });

    testWidgets('Done with open items says how many to close or move', (t) async {
      final p = await pumpTracker(t, trackerFlow(p1Confirmed: true));
      p.s.editItem('p1');
      await t.pumpAndSettle();
      await tap(t, 'flow-phase-done');
      expect(find.text('Close or move its open items first.'), findsOneWidget);
      expect(p.saved.itemsById['p1']!.trackerState, 'active');
    });

    testWidgets('changing the exit line unticks "Exit line met" with no extra write', (t) async {
      final p = await pumpTracker(t, trackerFlow(p1Confirmed: true));
      p.s.editItem('p1');
      await t.pumpAndSettle();
      expect(t.widget<CheckboxListTile>(key('flow-phase-exit-met')).value, isTrue);
      await t.enterText(key('flow-phase-exit'), 'Ship it today');
      await t.pump();
      expect(t.widget<CheckboxListTile>(key('flow-phase-exit-met')).onChanged, isNull, reason: 'save the text first');
      await tap(t, 'flow-item-save');
      expect(p.saved.itemsById['p1']!.exitConfirmed, isFalse);
    });
  });

  group('brief decisions', () {
    testWidgets('Now moves the ideas into the Active phase: one undo step; refused without one', (t) async {
      var p = await pumpTracker(t, trackerFlow());
      await openReview(t);
      await tap(t, 'flow-brief-now-b1');
      expect(p.saved.itemsById['i1']!.parent, 'p1');
      expect(p.saved.itemsById['i2']!.parent, 'p1');
      expect(p.saved.itemsById['b1']!.briefDecision, 'now');
      await expectUndoRedo(t, p,
          before: (d) => expect((d.itemsById['i1']!.parent, d.itemsById['b1']!.briefDecision), ('b1', 'open')),
          after: (d) => expect(d.itemsById['i2']!.parent, 'p1'));
      // Without an Active phase.
      final noActive = trackerFlow().withRecords(FlowKind.item, [
        for (final i in trackerFlow().items) i.id == 'p1' ? i.withFields({'state': 'later'}) : i,
      ]);
      p = await pumpTracker(t, noActive);
      await openReview(t);
      await tap(t, 'flow-brief-now-b1');
      expect(find.text('Make a phase Active first.'), findsOneWidget);
      expect(p.saved.itemsById['i1']!.parent, 'b1');
    });

    testWidgets('Later goes to a Later phase, and is refused when there is none', (t) async {
      var p = await pumpTracker(t, trackerFlow());
      await openReview(t);
      await tap(t, 'flow-brief-later-b1');
      expect(p.saved.itemsById['i1']!.parent, 'p2');
      await expectUndoRedo(t, p,
          before: (d) => expect(d.itemsById['i1']!.parent, 'b1'),
          after: (d) => expect(d.itemsById['i1']!.parent, 'p2'));
      p = await pumpTracker(t, trackerFlow(later: false));
      await openReview(t);
      await tap(t, 'flow-brief-later-b1');
      expect(find.text('Add a Later phase first.'), findsOneWidget);
      expect(p.saved.itemsById['i1']!.parent, 'b1');
    });

    testWidgets('with several Later phases the user picks one', (t) async {
      final two = trackerFlow();
      final data = two.withRecords(FlowKind.item, [
        ...two.items,
        FlowItem(const {'id': 'p4', 'title': 'Phase four', 'kind': 'phase', 'state': 'later', 'status': 'todo', 'order': 'f'}),
      ]);
      final p = await pumpTracker(t, data);
      await openReview(t);
      await tap(t, 'flow-brief-later-b1');
      await t.tap(find.text('Phase four').last);
      await t.pumpAndSettle();
      expect(p.saved.itemsById['i2']!.parent, 'p4');
    });

    testWidgets('Cut sets Cut on the brief and its ideas', (t) async {
      final p = await pumpTracker(t, trackerFlow());
      await openReview(t);
      await tap(t, 'flow-brief-cut-b1');
      final d = p.saved;
      expect([d.itemsById['b1']!.status, d.itemsById['i1']!.status, d.itemsById['i2']!.status], ['cut', 'cut', 'cut']);
      expect(d.itemsById['b1']!.briefDecision, 'cut');
      await expectUndoRedo(t, p,
          before: (d) => expect(d.itemsById['i1']!.status, 'todo'),
          after: (d) => expect(d.itemsById['i1']!.status, 'cut'));
    });
  });

  group('the Review panel', () {
    testWidgets('lists closed, blocked, stalled, the exit line, promotions, briefs and the last review as plain text', (t) async {
      final withReview = trackerFlow().withTop({
        'review': {'at': DateTime(2026, 12, 11).millisecondsSinceEpoch, 'by': 'Steward', 'text': '**bold** and [a link](https://example.com) stay text'},
      });
      final p = await pumpTracker(t, withReview);
      await openReview(t);
      expect(inPanel('Write docs (2026-12-10)'), findsNothing, reason: 'closed before the last review (11 December)');
      expect(inPanel('Build chips'), findsNothing);
      expect(inPanel('Blocked thing'), findsOneWidget);
      // In progress since 1 November: stalled (more than 14 days).
      expect(inPanel('Build chips (since 2026-11-01)'), findsOneWidget);
      expect(find.text('Phase one: exit line not met (not confirmed)'), findsOneWidget);
      expect(inPanel('Ship it'), findsOneWidget);
      expect(find.text('Promote me → Phase two'), findsOneWidget);
      expect(inPanel('Brief: 2 ideas'), findsOneWidget);
      expect(find.text('**bold** and [a link](https://example.com) stay text'), findsOneWidget);
      expect(p.c.canUndo, isFalse);
    });

    testWidgets('closed items since the last review, and the exit line met', (t) async {
      final d = trackerFlow(p1Closed: true, p1Confirmed: true).withTop({
        'review': {'at': DateTime(2026, 12, 9).millisecondsSinceEpoch, 'by': 's', 'text': 'x'},
      });
      await pumpTracker(t, d);
      await openReview(t);
      expect(inPanel('Write docs (2026-12-10)'), findsOneWidget);
      expect(inPanel('Build chips (2026-12-12)'), findsOneWidget);
      expect(find.text('Phase one: exit line met'), findsOneWidget);
    });

    testWidgets('a suggested promotion has a Move button: one undo step', (t) async {
      final p = await pumpTracker(t, trackerFlow());
      await openReview(t);
      await tap(t, 'flow-move-w5');
      expect(p.saved.itemsById['w5']!.parent, 'p2');
      await expectUndoRedo(t, p,
          before: (d) => expect(d.itemsById['w5']!.parent, 'inbox'),
          after: (d) => expect(d.itemsById['w5']!.parent, 'p2'));
    });

    testWidgets('Escape closes it; it works in a 640 px box, in dark mode', (t) async {
      await pumpTracker(t, trackerFlow(), width: 640, theme: ThemeData.dark());
      await openReview(t);
      expect(t.takeException(), isNull);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(key('flow-review-panel'), findsNothing);
    });
  });

  group('the checks strip', () {
    testWidgets('shows what flowTrackerChecks finds', (t) async {
      await pumpTracker(t, trackerFlow());
      expect(key('flow-checks-strip'), findsOneWidget);
      expect(find.textContaining('has 2 open items; its cap is 1'), findsOneWidget);
      expect(find.textContaining('no Type or no Priority'), findsOneWidget);
    });

    testWidgets('is computed once per data, not per build', (t) async {
      final before = trackerChecksRuns;
      final p = await pumpTracker(t, trackerFlow());
      final first = trackerChecksRuns;
      expect(first, greaterThan(before));
      // Unrelated rebuilds: a filter change, the Review panel opening.
      p.s.setTrackerView(const FlowTrackerView(sort: FlowTrackerSort.type));
      await t.pump();
      await openReview(t);
      await t.pump();
      expect(trackerChecksRuns, first, reason: 'no recompute for an unrelated rebuild');
      p.s.apply([FlowWireOp.updateItem('w4', {'type': 'bug', 'priority': 'p2'})]);
      await t.pump();
      expect(trackerChecksRuns, greaterThan(first), reason: 'new data, new checks');
      expect(find.textContaining('no Type or no Priority'), findsNothing);
    });
  });

  group('when the controls are off', () {
    testWidgets('a newer tracker.v shows the structure and turns every tracker control off', (t) async {
      final p = await pumpTracker(t, trackerFlow(mark: const {'v': 2}));
      expect(find.textContaining('made by a newer version of Noted'), findsOneWidget);
      expect(t.widget<InkWell>(find.descendant(of: key('flow-edit-item'), matching: find.byType(InkWell))).onTap, isNull);
      await tap(t, 'flow-review');
      expect(t.widget<TextButton>(key('flow-brief-now-b1')).onPressed, isNull);
      expect(t.widget<TextButton>(key('flow-move-w5')).onPressed, isNull);
      expect(key('flow-row-p1'), findsOneWidget, reason: 'the structure shows');
      p.s.editItem('p1');
      await t.pumpAndSettle();
      expect(find.textContaining('made by a newer version of Noted'), findsWidgets);
      expect(t.widget<FilledButton>(key('flow-item-save')).onPressed, isNull);
      expect(t.widget<OutlinedButton>(key('flow-phase-later')).onPressed, isNull);
    });

    test('each reason has its own words', () {
      final d = trackerFlow();
      final newer = trackerFlow(mark: const {'v': 3});
      expect(flowTrackerOffReason(d, editable: true), isNull);
      expect(flowTrackerOffReason(newer, editable: true), contains('newer version of Noted'));
      expect(flowTrackerOffReason(d, editable: true, readOnly: true), 'This page is read-only.');
      expect(flowTrackerOffReason(d, editable: false), 'This box is shown read-only.');
    });

    testWidgets('a read-only box turns them off with its reason', (t) async {
      t.view.physicalSize = const Size(1000, 600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      Future<void> pumpBox(FakeFlowBox box) => t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(width: 900, height: 400, child: FlowBoxView(module: FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 13, 12))), box: box, editable: true)),
          ),
        ),
      );
      await pumpBox(FakeFlowBox(trackerFlow(), readOnly: true));
      expect(find.text('This page is read-only.'), findsOneWidget);
      expect(t.widget<InkWell>(find.descendant(of: key('flow-edit-item'), matching: find.byType(InkWell))).onTap, isNull);
    });
  });

  group('the keyboard', () {
    testWidgets('Tab reaches the bar\'s controls in order, Enter opens a menu and picks, Space presses a button', (t) async {
      final p = await pumpTracker(t, trackerFlow());
      Future<void> tabTo(String k) async {
        for (var n = 0; n < 40; n++) {
          final f = FocusManager.instance.primaryFocus?.context;
          final e = key(k).evaluate().firstOrNull;
          if (f != null && e != null && (f == e || _inside(f, e))) return;
          await t.sendKeyEvent(LogicalKeyboardKey.tab);
          await t.pump();
        }
        fail('Tab never reached $k');
      }

      await tabTo('flow-filter-type');
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(key('flow-filter-type-bug'), findsOneWidget);
      await t.tap(key('flow-filter-type-bug'));
      await t.pumpAndSettle();
      expect(p.s.trackerView.type, 'bug');
      await tabTo('flow-review');
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      await t.pumpAndSettle();
      expect(p.s.reviewOpen, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(p.s.reviewOpen, isFalse);
    });

    testWidgets('every control names itself in a tooltip', (t) async {
      await pumpTracker(t, trackerFlow());
      for (final tip in const ['Show only one Type', 'Show only one Priority', 'Sort the items under each parent', 'Open the Review panel']) {
        expect(find.byTooltip(tip), findsOneWidget, reason: tip);
      }
      expect(find.byTooltip('Edit the selected item: Type, Priority and more'), findsOneWidget);
    });
  });

  group('the Roadmap', () {
    testWidgets('Done phases are collapsed and open from the title menu', (t) async {
      final p = await pumpTracker(t, trackerFlow(view: 'roadmap'));
      final rm = t.state<RoadmapViewState>(find.byType(RoadmapView));
      expect(rm.layout.columns.map((c) => c.id), ['inbox', 'triage', 'p1', 'p2', 'p3']);
      expect(rm.layout.byPhase['p3']!.rows, isEmpty, reason: 'collapsed');
      expect(rm.layout.byPhase['p3']!.addRow.height, 0);
      rm.toggleDone('p3');
      await t.pump();
      expect(rm.layout.byPhase['p3']!.rows.map((r) => r.item.id), ['w0']);
      expect(p.c.canUndo, isFalse);
    });

    testWidgets('the title menu has Edit phase for a tracker\'s phase', (t) async {
      final p = await pumpTracker(t, trackerFlow(view: 'roadmap'));
      final rm = t.state<RoadmapViewState>(find.byType(RoadmapView));
      final r = t.renderObject<RenderBox>(key('flow-roadmap'));
      final at = r.localToGlobal(rm.contentToLocal(rm.layout.byPhase['p2']!.title.center));
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 400));
      await t.pumpAndSettle();
      await tap(t, 'flow-phase-edit');
      expect(key('flow-item-dialog'), findsOneWidget);
      expect(p.c.canUndo, isFalse);
    });
  });

  group('proposals', () {
    TrackerProposal proposal(String id, List<Object?> ops, {String reason = 'Add what the steward found'}) => TrackerProposal.filed(
      id: id,
      page: 'p',
      box: trackerBoxId,
      by: const TrackerProposalBy(steward: 's', code: 'c', label: 'Steward'),
      at: 1,
      reason: reason,
      ops: ops,
    );
    Map<String, Object?> add(String id, String title) => {'op': 'addItem', 'id': id, 'title': title, 'parent': 'inbox', 'type': 'bug', 'priority': 'p1'};

    FlowProposals source(ValueNotifier<List<TrackerProposal>> n, List<String> rejected, {String? Function(String)? approveBlocked}) => FlowProposals(
      approveBlocked: approveBlocked,
      approve: trackerApproveSource(n, blocked: () => approveBlocked?.call(trackerBoxId)),
      recordsFor: (_) => n,
      reject: (box, p) async {
        rejected.add(p.id);
        return null;
      },
    );

    testWidgets('a box in conflict: Approve is off with the reason, Reject is on', (t) async {
      const why = 'This box is in conflict. Resolve it first.';
      final n = ValueNotifier([proposal('pr1', [add('n1', 'New one')])]);
      final rejected = <String>[];
      await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, rejected, approveBlocked: (_) => why)));
      await openReview(t);
      await t.ensureVisible(key('flow-proposal-approve-pr1'));
      expect(t.widget<FilledButton>(key('flow-proposal-approve-pr1')).onPressed, isNull);
      expect(find.text(why), findsOneWidget);
      await t.tap(key('flow-proposal-reject-pr1'));
      await t.pump();
      expect(rejected, ['pr1']);
    });

    testWidgets('a conflict that arrives while the question is open: nothing is approved', (t) async {
      String? why;
      final n = ValueNotifier([proposal('pr1', [add('n1', 'New one')])]);
      final p = await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [], approveBlocked: (_) => why)));
      await openReview(t);
      await t.ensureVisible(key('flow-proposal-approve-pr1'));
      await t.tap(key('flow-proposal-approve-pr1'));
      await t.pumpAndSettle();
      why = 'This box is in conflict. Resolve it first.';
      await t.tap(key('flow-approval-approve'));
      await t.pumpAndSettle();
      expect(p.saved.itemsById.containsKey('n1'), isFalse);
    });

    for (final (what, change) in [
      ('withdrawn', (ValueNotifier<List<TrackerProposal>> n) => n.value = const []),
      ('replaced by other ops', (ValueNotifier<List<TrackerProposal>> n) => n.value = [proposal('pr1', [add('n2', 'Another')])]),
    ]) {
      testWidgets('a proposal $what while its question is open is not approved', (t) async {
        final n = ValueNotifier([proposal('pr1', [add('n1', 'New one')])]);
        final p = await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
        await openReview(t);
        await tap(t, 'flow-proposal-approve-pr1');
        change(n);
        await t.pump();
        await t.tap(key('flow-approval-approve'));
        await t.pumpAndSettle();
        expect(p.saved.itemsById.keys, isNot(anyOf(contains('n1'), contains('n2'))));
        expect(p.c.canUndo, isFalse);
      });
    }

    testWidgets('a new list of the same records derives nothing again', (t) async {
      final r = proposal('pr1', [add('n1', 'New one')]);
      final n = ValueNotifier([r]);
      await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      final runs = trackerProposalDerivations;
      for (var k = 0; k < 5; k++) {
        n.value = [r];
        await t.pump();
      }
      expect(trackerProposalDerivations, runs);
    });

    for (final (size, scale) in [(const Size(400, 625), 1.0), (const Size(640, 480), 1.0), (const Size(640, 480), 2.0), (const Size(800, 600), 2.0), (const Size(1280, 720), 2.0)]) {
      testWidgets('the changes show in a ${size.width.round()} x ${size.height.round()} window at text size $scale, and the tick can be reached', (t) async {
        final data = trackerFlow(p1Closed: true, p1Confirmed: true);
        final long = data.withRecords(FlowKind.item, [for (final i in data.items) i.id == 'p1' ? i.withFields({'exit': 'Exit ${'y ' * 900}', 'exitConfirmed': null}) : i]);
        final ops = [
          for (var k = 0; k < 10; k++) add('m$k', 'Item $k'),
          {'op': 'updateItem', 'id': 'p1', 'fields': {'state': 'done'}, 'expect': {'state': 'active'}},
        ];
        final n = ValueNotifier([proposal('p00000000000001', ops, reason: 'r ' * 900)]);
        await pumpTracker(t, long, boxId: trackerBoxId, module: trackerModule(source(n, [])));
        await openReview(t);
        await t.ensureVisible(key('flow-proposal-approve-p00000000000001'));
        await t.tap(key('flow-proposal-approve-p00000000000001'));
        t.view.physicalSize = size;
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await t.pumpAndSettle();
        final dialog = t.getRect(key('flow-approval-dialog'));
        expect(dialog.bottom, lessThanOrEqualTo(size.height));
        final first = t.getRect(find.textContaining('1. Add "Item 0"').first);
        final approve = t.getRect(key('flow-approval-approve'));
        expect(first.top, greaterThan(0));
        expect(first.top + 20, lessThan(approve.top), reason: 'the first change is in view, above the buttons');
        expect(t.widget<FilledButton>(key('flow-approval-approve')).onPressed, isNull);
        await t.ensureVisible(key('flow-approval-met-p1'));
        await t.pumpAndSettle();
        await t.tap(key('flow-approval-met-p1'));
        await t.pump();
        expect(t.widget<FilledButton>(key('flow-approval-approve')).onPressed, isNotNull);
        expect(key('flow-approval-approve').hitTestable(), findsOneWidget);
      });
    }

    testWidgets('a record of another box is neither listed, counted nor approvable', (t) async {
      final other = TrackerProposal.filed(
        id: 'p00000000000009',
        page: 'p',
        box: 'another-box',
        by: const TrackerProposalBy(steward: 's', code: 'c', label: 'Steward'),
        at: 1,
        reason: 'For another box',
        ops: [add('n9', 'Not here')],
      );
      final n = ValueNotifier([other, proposal('p00000000000001', [add('n1', 'New bug')])]);
      await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      expect(find.text('1 proposal'), findsOneWidget);
      await openReview(t);
      expect(find.text('For another box'), findsNothing);
      expect(key('flow-proposal-p00000000000009'), findsNothing);
      expect(key('flow-proposal-p00000000000001'), findsOneWidget);
    });

    group('an ordinary flow box with a proposal that makes it a tracker', () {
      final make = [
        {'op': 'setTracker'},
      ];

      testWidgets('shows the count and Review only, and a panel with the proposals only', (t) async {
        final n = ValueNotifier([proposal('pm1', make, reason: 'Make this a tracker')]);
        await pumpTracker(t, FlowData.empty(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
        expect(find.text('1 proposal'), findsOneWidget);
        expect(key('flow-review'), findsOneWidget);
        expect(key('flow-filter-type'), findsNothing);
        expect(key('flow-sort'), findsNothing);
        expect(key('flow-edit-item'), findsNothing);
        await openReview(t);
        expect(key('flow-review-proposals'), findsOneWidget);
        expect(key('flow-review-closed'), findsNothing);
        expect(key('flow-review-last'), findsNothing);
        expect(find.text('Make this a tracker'), findsOneWidget);
      });

      testWidgets('a box without such a record has no tracker row', (t) async {
        final n = ValueNotifier([proposal('pm1', [add('n1', 'x')])]);
        await pumpTracker(t, FlowData.empty(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
        expect(key('flow-review'), findsNothing);
        expect(find.text('1 proposal'), findsNothing);
      });

      testWidgets('Approve makes the box a tracker in one undo step; Undo gives the plain box and the proposal waits again', (t) async {
        final n = ValueNotifier([proposal('pm1', make, reason: 'Make this a tracker')]);
        final p = await pumpTracker(t, FlowData.empty(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
        await openReview(t);
        await tap(t, 'flow-proposal-approve-pm1');
        await tap(t, 'flow-approval-approve');
        expect(p.saved.isTracker, isTrue);
        expect(p.saved.trackerAppliedIds, {'pm1'});
        expect(key('flow-filter-type'), findsOneWidget, reason: 'a tracker now: the whole row');
        p.c.undo();
        await t.pump();
        await t.pump();
        expect(p.saved.isTracker, isFalse);
        expect(key('flow-proposal-approve-pm1'), findsOneWidget);
        expect(key('flow-filter-type'), findsNothing);
      });

      testWidgets('when the last such record is rejected the panel closes, and a later Make tracker does not open it', (t) async {
        final n = ValueNotifier([proposal('pm1', make, reason: 'Make this a tracker')]);
        final p = await pumpTracker(t, FlowData.empty(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
        await openReview(t);
        expect(p.s.reviewOpen, isTrue);
        n.value = [proposal('pm1', make, reason: 'Make this a tracker').rejectedAt(2)];
        await t.pump();
        await t.pump();
        expect(p.s.reviewOpen, isFalse);
        expect(key('flow-review'), findsNothing);
      });
    });

    testWidgets('a draft in a cell is kept as its own undo step before the approval, which is another', (t) async {
      final n = ValueNotifier([proposal('pd1', [add('n1', 'New bug')])]);
      final p = await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      p.s.setTrackerView(FlowTrackerView.none);
      await openReview(t);
      await t.tap(key('flow-cell-w4-title'));
      await t.pump(const Duration(milliseconds: 400));
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      await t.enterText(key('flow-cell-editor'), 'Typed draft');
      expect(p.saved.itemsById['w4']!.title, 'Loose idea', reason: 'still a draft');
      // Approve is pressed with the editor still open (no pointer, no frame in between).
      t.widget<FilledButton>(key('flow-proposal-approve-pd1')).onPressed!();
      expect(p.saved.itemsById['w4']!.title, 'Typed draft', reason: 'the draft is kept before anything else, not left to a blur');
      await t.pump();
      await tap(t, 'flow-approval-approve');
      expect(p.saved.itemsById['n1']!.title, 'New bug');
      p.c.undo();
      await t.pump();
      await t.pump();
      expect(p.saved.itemsById.containsKey('n1'), isFalse, reason: 'one undo step took the approval back');
      expect(p.saved.itemsById['w4']!.title, 'Typed draft', reason: 'and left the draft kept');
      p.c.undo();
      await t.pump();
      await t.pump();
      expect(p.saved.itemsById['w4']!.title, 'Loose idea', reason: 'the draft was a step of its own');
    });

    // R-2: the Roadmap has drafts of its own (a step title, a new step); the
    // view's commitDraft commits them too, before the approval is decided.
    Future<void> openRoadmapEditor(WidgetTester t, TrackerPage p, Offset Function(RoadmapViewState rm) where, {bool twice = true}) async {
      final rm = t.state<RoadmapViewState>(find.byType(RoadmapView));
      final r = t.renderObject<RenderBox>(key('flow-roadmap'));
      final at = r.localToGlobal(rm.contentToLocal(where(rm)));
      await t.tapAt(at);
      if (twice) {
        await t.pump(const Duration(milliseconds: 50));
        await t.tapAt(at);
      }
      await t.pump(const Duration(milliseconds: 400));
    }

    testWidgets('a Roadmap title draft is kept before the approval, which then sees the box as it is', (t) async {
      // The proposal expects the title the draft is about to change.
      final n = ValueNotifier([
        proposal('pr1', [
          {'op': 'updateItem', 'id': 'w1', 'fields': {'title': 'Crash fixed'}, 'expect': {'title': 'Fix crash'}},
        ]),
      ]);
      final p = await pumpTracker(t, trackerFlow(view: 'roadmap'), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      await openRoadmapEditor(t, p, (rm) {
        final row = rm.layout.byRow['w1']!.$2;
        return Offset(row.textLeft + 20, row.rect.center.dy);
      });
      await t.enterText(key('flow-roadmap-editor'), 'Typed title');
      expect(p.saved.itemsById['w1']!.title, 'Fix crash', reason: 'still a draft');
      await t.ensureVisible(key('flow-proposal-approve-pr1'));
      t.widget<FilledButton>(key('flow-proposal-approve-pr1')).onPressed!();
      expect(p.saved.itemsById['w1']!.title, 'Typed title', reason: 'kept before anything else, not left to a blur');
      await t.pump();
      await tap(t, 'flow-approval-approve');
      expect(p.saved.itemsById['w1']!.title, 'Typed title', reason: 'the proposal expected the old title: nothing of it is applied');
    });

    testWidgets('a Flowchart title draft is kept before the approval, and the approval is checked against it', (t) async {
      final n = ValueNotifier([
        proposal('pf1', [
          {'op': 'updateItem', 'id': 'w1', 'fields': {'title': 'Crash fixed'}, 'expect': {'title': 'Fix crash'}},
        ]),
      ]);
      final p = await pumpTracker(t, trackerFlow(view: 'flow'), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      final chart = t.renderObject<RenderBox>(key('flow-flowchart'));
      final at = chart.localToGlobal(p.s.flowchart.nodes['w1']!.center - p.s.flowchartScroll);
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 50));
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 400));
      await t.enterText(key('flow-node-editor'), 'Typed node');
      // The panel opens with no pointer: a tap on it would blur the editor.
      p.s.setReview(true);
      await t.pump();
      expect(p.saved.itemsById['w1']!.title, 'Fix crash', reason: 'still a draft');
      await t.ensureVisible(key('flow-proposal-approve-pf1'));
      t.widget<FilledButton>(key('flow-proposal-approve-pf1')).onPressed!();
      expect(p.saved.itemsById['w1']!.title, 'Typed node', reason: 'kept before anything else, not left to a blur');
      await t.pump();
      await tap(t, 'flow-approval-approve');
      expect(p.saved.itemsById['w1']!.title, 'Typed node', reason: 'the proposal expected the old title: nothing of it is applied');
    });


    testWidgets('a Roadmap new-step draft is kept before the approval', (t) async {
      final n = ValueNotifier([proposal('pr1', [add('n1', 'New bug')])]);
      final p = await pumpTracker(t, trackerFlow(view: 'roadmap'), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      await openRoadmapEditor(t, p, (rm) => rm.layout.byPhase['p1']!.addRow.centerLeft.translate(8, 0), twice: false);
      await t.enterText(key('flow-roadmap-editor'), 'Typed step');
      expect(p.saved.items.where((i) => i.title == 'Typed step'), isEmpty, reason: 'still a draft');
      await t.ensureVisible(key('flow-proposal-approve-pr1'));
      t.widget<FilledButton>(key('flow-proposal-approve-pr1')).onPressed!();
      expect(p.saved.items.where((i) => i.title == 'Typed step' && i.parent == 'p1'), hasLength(1));
      await t.pump();
      expect(key('flow-roadmap-editor'), findsNothing);
    });

    testWidgets('U-1: a status renamed while the question is open stops the approval: "The box changed. Look at it again."', (t) async {
      final n = ValueNotifier([
        proposal('pu1', [
          {'op': 'setStatus', 'ids': ['w1'], 'status': 'doing', 'expect': 'todo'},
        ]),
      ]);
      final p = await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      await t.ensureVisible(key('flow-proposal-approve-pu1'));
      await tap(t, 'flow-proposal-approve-pu1');
      expect(key('flow-approval-approve'), findsOneWidget);
      // The status the question names gets another name, from outside.
      final data = p.saved;
      final renamed = data.withRecords(FlowKind.status, [
        for (final s in data.statuses) s.id == 'doing' ? FlowStatus({...s.fields, 'label': 'Under way'}) : s,
      ]);
      expect(p.c.editBox(trackerBoxId, renamed), isNotNull);
      await t.pump();
      await tap(t, 'flow-approval-approve');
      expect(find.text('The box changed. Look at it again.'), findsOneWidget);
      expect(p.saved.itemsById['w1']!.status, 'todo', reason: 'nothing was applied');
    });

    // The question is open on `ops`; [change] edits the box from outside; then
    // Approve is pressed [immediately] (no frame between) or after a frame.
    Future<TrackerPage> askThenChange(
      WidgetTester t,
      List<Object?> ops,
      FlowData Function(FlowData) change, {
      bool immediately = false,
    }) async {
      final n = ValueNotifier([proposal('pv1', ops)]);
      final p = await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      await t.ensureVisible(key('flow-proposal-approve-pv1'));
      await tap(t, 'flow-proposal-approve-pv1');
      expect(key('flow-approval-approve'), findsOneWidget);
      expect(p.c.editBox(trackerBoxId, change(p.saved)), isNotNull);
      if (immediately) {
        t.widget<FilledButton>(key('flow-approval-approve')).onPressed!();
        await t.pumpAndSettle();
      } else {
        await t.pump();
        await tap(t, 'flow-approval-approve');
      }
      return p;
    }

    testWidgets('V-2: a status that becomes Done under the question stops the approval', (t) async {
      final p = await askThenChange(
        t,
        [
          {'op': 'setStatus', 'ids': ['w4'], 'status': 'doing', 'expect': 'todo'},
        ],
        (d) => d.withRecords(FlowKind.status, [for (final s in d.statuses) s.id == 'doing' ? FlowStatus({...s.fields, 'done': true}) : s]),
      );
      expect(find.text('The box changed. Look at it again.'), findsOneWidget);
      expect(p.saved.itemsById['w4']!.status, 'todo', reason: 'nothing was applied');
    });

    testWidgets("V-2: an item's parent that moved under the question stops the approval", (t) async {
      final p = await askThenChange(
        t,
        [
          {'op': 'setStatus', 'ids': ['w4'], 'status': 'doing', 'expect': 'todo'},
        ],
        (d) => d.withRecords(FlowKind.item, [for (final i in d.items) i.id == 'w4' ? i.withFields({'parent': 'p2'}) : i]),
      );
      expect(find.text('The box changed. Look at it again.'), findsOneWidget);
      expect(p.saved.itemsById['w4']!.status, 'todo', reason: 'nothing was applied');
    });

    testWidgets('a proposal with a writeReview, on a box that did not change, is approved and the review is written', (t) async {
      final p = await askThenChange(
        t,
        [
          {'op': 'setStatus', 'ids': ['w4'], 'status': 'doing', 'expect': 'todo'},
          {'op': 'writeReview', 'text': 'Reviewed'},
        ],
        (d) => d,
      );
      expect(find.text('The box changed. Look at it again.'), findsNothing);
      expect(p.saved.itemsById['w4']!.status, 'doing');
      expect(p.saved.trackerReview?.text, 'Reviewed');
    });

    testWidgets('V-2: a proposal with a writeReview is checked too (the review is stamped by Noted, not stored)', (t) async {
      final p = await askThenChange(
        t,
        [
          {'op': 'setStatus', 'ids': ['w4'], 'status': 'doing', 'expect': 'todo'},
          {'op': 'writeReview', 'text': 'Reviewed'},
        ],
        (d) => d.withRecords(FlowKind.status, [for (final s in d.statuses) s.id == 'doing' ? FlowStatus({...s.fields, 'done': true}) : s]),
      );
      expect(find.text('The box changed. Look at it again.'), findsOneWidget);
      expect(p.saved.itemsById['w4']!.status, 'todo', reason: 'nothing was applied');
    });

    testWidgets("V-2: the parent of the changed item's parent that moved stops the approval (the whole chain is looked at)", (t) async {
      final p = await askThenChange(
        t,
        [
          {'op': 'setStatus', 'ids': ['w4'], 'status': 'doing', 'expect': 'todo'},
        ],
        (d) => d.withRecords(FlowKind.item, [for (final i in d.items) i.id == 'inbox' ? i.withFields({'parent': 'p2'}) : i]),
      );
      expect(find.text('The box changed. Look at it again.'), findsOneWidget);
      expect(p.saved.itemsById['w4']!.status, 'todo', reason: 'nothing was applied');
    });

    testWidgets('V-3: a change in the last frame, before the view has taken it, stops the approval', (t) async {
      final p = await askThenChange(
        t,
        [
          {'op': 'setStatus', 'ids': ['w1'], 'status': 'doing', 'expect': 'todo'},
        ],
        (d) => d.withRecords(FlowKind.status, [for (final s in d.statuses) s.id == 'doing' ? FlowStatus({...s.fields, 'label': 'Under way'}) : s]),
        immediately: true,
      );
      expect(find.text('The box changed. Look at it again.'), findsOneWidget);
      expect(p.saved.itemsById['w1']!.status, 'todo', reason: 'nothing was applied');
    });

    testWidgets('the Proposals section comes first when one waits; sections with nothing to say share one muted line at the end', (t) async {
      final n = ValueNotifier([proposal('po1', [add('n1', 'New bug')])]);
      await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      final proposals = t.getTopLeft(key('flow-review-proposals')).dy;
      expect(proposals, lessThan(t.getTopLeft(key('flow-review-exit')).dy), reason: 'a proposal waits: first');
      expect(proposals, lessThan(t.getTopLeft(key('flow-review-last')).dy));
      n.value = [];
      await t.pump();
      await t.pump();
      expect(key('flow-review-proposals'), findsNothing, reason: 'nothing waits: no section, a line at the end');
      final line = t.widget<Text>(key('flow-review-nothing')).data!;
      expect(line, contains('No proposals waiting.'));
      expect(t.getTopLeft(key('flow-review-nothing')).dy, greaterThan(t.getTopLeft(key('flow-review-last')).dy));
    });

    testWidgets('without a source there is no count and no proposals section', (t) async {
      await pumpTracker(t, trackerFlow());
      expect(key('flow-proposal-count'), findsNothing);
      await openReview(t);
      expect(key('flow-review-proposals'), findsNothing);
    });

    testWidgets('a count in the header and the section in the panel; Reject goes to the app', (t) async {
      final n = ValueNotifier([proposal('p00000000000001', [add('n1', 'New bug')])]);
      final rejected = <String>[];
      await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, rejected)));
      expect(find.text('1 proposal'), findsOneWidget);
      await openReview(t);
      expect(find.text('Add what the steward found'), findsOneWidget);
      expect(find.text('Waiting for your decision'), findsOneWidget);
      await tap(t, 'flow-proposal-reject-p00000000000001');
      expect(rejected, ['p00000000000001']);
    });

    testWidgets('Approve changes the box only, as one undo step with the id in applied; undo reopens it', (t) async {
      final n = ValueNotifier([proposal('p00000000000001', [add('n1', 'New bug')])]);
      final p = await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      await tap(t, 'flow-proposal-approve-p00000000000001');
      expect(find.text('1. Add "New bug" to "Inbox": Type Bug, Priority P1, status "Not started", the first'), findsOneWidget);
      await tap(t, 'flow-approval-approve');
      expect(p.saved.itemsById['n1']!.title, 'New bug');
      expect(p.saved.trackerAppliedIds, {'p00000000000001'});
      expect(key('flow-proposal-p00000000000001'), findsNothing, reason: 'applied: no longer waiting');
      await expectUndoRedo(t, p,
          before: (d) {
            expect(d.itemsById.containsKey('n1'), isFalse);
            expect(d.trackerAppliedIds, isEmpty);
          },
          after: (d) => expect(d.trackerAppliedIds, {'p00000000000001'}));
      p.c.undo();
      await t.pump();
      await t.pump();
      expect(key('flow-proposal-p00000000000001'), findsOneWidget, reason: 'open again');
    });

    for (final h in [900.0, 700.0]) {
      testWidgets('a long reason and a long exit line leave the list of changes its room, in a ${h.round()} px window', (t) async {
        // A 2,000-character reason whose lines look like a list of changes, and an exit line of 2,000 characters.
        final fake = [for (var k = 1; k <= 30; k++) '$k. addItem: title = "Fake change $k"'].join('\n');
        final reason = '$fake\n${'x' * (2000 - fake.length - 1)}';
        final data = trackerFlow(p1Closed: true, p1Confirmed: true);
        final long = data.withRecords(FlowKind.item, [for (final i in data.items) i.id == 'p1' ? i.withFields({'exit': 'Exit ${'y' * 2000}', 'exitConfirmed': null}) : i]);
        final ops = [
          for (var k = 0; k < 40; k++) add('m$k', 'Item number $k'),
          {'op': 'updateItem', 'id': 'p1', 'fields': {'state': 'done'}, 'expect': {'state': 'active'}},
        ];
        final n = ValueNotifier([proposal('p00000000000001', ops, reason: reason)]);
        await pumpTracker(t, long, boxId: trackerBoxId, module: trackerModule(source(n, [])));
        t.view.physicalSize = Size(1400, h);
        await openReview(t);
        await tap(t, 'flow-proposal-approve-p00000000000001');
        expect(t.takeException(), isNull, reason: 'nothing overflows');
        expect(t.getSize(key('flow-approval-lines')).height, greaterThanOrEqualTo(flowApprovalListMinHeight));
        // Where the window has the room the parts scroll each in its own area, within
        // their caps; where it has not (the list would keep under its five lines) the
        // whole question scrolls as one.
        final whole = find.byKey(const ValueKey('flow-approval-all')).evaluate().isNotEmpty;
        if (h >= 900) expect(whole, isFalse, reason: 'the window has the room');
        if (!whole) {
          expect(t.getSize(key('flow-approval-reason-area')).height, lessThanOrEqualTo(120));
          expect(t.getSize(key('flow-approval-exit-area')).height, lessThanOrEqualTo(170));
        }
        expect(t.getRect(key('flow-approval-dialog')).bottom, lessThanOrEqualTo(h));
        expect(find.text('40 changes, all shown:'), findsNothing, reason: 'the proposal has 41 ops');
        expect(find.text('41 changes, all shown:'), findsOneWidget);
        // The fake lines are inside the reason's own area, not among the changes.
        expect(find.descendant(of: key('flow-approval-lines'), matching: find.textContaining('Fake change')), findsNothing);
        // The tick and Approve stay reachable.
        await tap(t, 'flow-approval-met-p1');
        expect(t.widget<FilledButton>(key('flow-approval-approve')).onPressed, isNotNull);
      });
    }

    // Seven changes whose sentences wrap, a long reason and a long exit line: the
    // list keeps room for its first five lines wherever the window allows, and
    // the question always fits the window.
    for (final (size, scale, five) in [
      (const Size(1400, 900), 1.0, true),
      (const Size(1400, 760), 1.0, true),
      (const Size(1400, 640), 1.0, false),
      (const Size(1400, 600), 1.0, false),
      (const Size(800, 900), 1.0, true),
      (const Size(1400, 900), 2.0, false),
      (const Size(640, 480), 2.0, false),
    ]) {
      testWidgets('seven long changes in a ${size.width.round()} x ${size.height.round()} window at text size $scale: ${five ? 'the first five lines show' : 'it fits and scrolls'}', (t) async {
        final data = trackerFlow(p1Closed: true, p1Confirmed: true);
        final long = data.withRecords(FlowKind.item, [for (final i in data.items) i.id == 'p1' ? i.withFields({'exit': 'Exit ${'y' * 1500}', 'exitConfirmed': null}) : i]);
        final ops = [
          for (var k = 0; k < 6; k++) {...add('m$k', 'A rather long new title number $k for this item'), 'notes': 'Some notes that are long enough to wrap onto more lines $k', 'owner': 'Somebody $k'},
          {'op': 'updateItem', 'id': 'p1', 'fields': {'state': 'done'}, 'expect': {'state': 'active'}},
        ];
        final n = ValueNotifier([proposal('p00000000000001', ops, reason: 'r ' * 1000)]);
        await pumpTracker(t, long, boxId: trackerBoxId, module: trackerModule(source(n, [])));
        await openReview(t);
        await tap(t, 'flow-proposal-approve-p00000000000001');
        t.view.physicalSize = size;
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull, reason: 'nothing overflows');
        expect(find.text('7 changes, all shown:'), findsOneWidget);
        expect(t.getRect(key('flow-approval-dialog')).bottom, lessThanOrEqualTo(size.height));
        expect(t.getRect(key('flow-approval-count')).bottom, lessThanOrEqualTo(t.getRect(key('flow-approval-dialog')).bottom), reason: 'the count stays above the list');
        if (five) {
          final list = t.getRect(key('flow-approval-lines'));
          for (var k = 1; k <= 5; k++) {
            final r = t.getRect(find.textContaining('$k. Add "A rather').first);
            expect(r.top, greaterThanOrEqualTo(list.top - 0.5), reason: 'line $k starts inside the list');
            expect(r.bottom, lessThanOrEqualTo(list.bottom + 0.5), reason: 'line $k ends inside the list');
          }
        }
        // However it is laid out, the tick and Approve stay reachable.
        await t.ensureVisible(key('flow-approval-met-p1'));
        await t.pumpAndSettle();
        await tap(t, 'flow-approval-met-p1');
        expect(t.widget<FilledButton>(key('flow-approval-approve')).onPressed, isNotNull);
      });
    }

    testWidgets('the approval lists every change, scrollable, and says how many', (t) async {
      final ops = [for (var k = 0; k < 40; k++) add('m$k', 'Item number $k')];
      final n = ValueNotifier([proposal('p00000000000001', ops)]);
      await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      await tap(t, 'flow-proposal-approve-p00000000000001');
      expect(find.text('40 changes, all shown:'), findsOneWidget);
      await t.scrollUntilVisible(find.textContaining('40. Add "Item number 39"'), 100, scrollable: find.descendant(of: key('flow-approval-lines'), matching: find.byType(Scrollable)));
      expect(find.textContaining('40. Add "Item number 39"'), findsOneWidget);
    });

    testWidgets('items with the same title are told apart by their parent', (t) async {
      final twin = trackerFlow().withRecords(FlowKind.item, [
        ...trackerFlow().items,
        FlowItem(const {'id': 'x1', 'title': 'Fix crash', 'parent': 'p1', 'status': 'todo', 'order': 'z'}),
      ]);
      final n = ValueNotifier([
        proposal('p00000000000001', [
          {'op': 'updateItem', 'id': 'x1', 'fields': {'priority': 'p0'}, 'expect': {'priority': null}},
        ]),
      ]);
      await pumpTracker(t, twin, boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      await tap(t, 'flow-proposal-approve-p00000000000001');
      expect(find.textContaining('(under "Phase one")'), findsOneWidget);
    });

    testWidgets('a double click decides one: Reject, Approve and Move ignore a second click for 500 ms', (t) async {
      final n = ValueNotifier([
        proposal('p00000000000001', [add('n1', 'First')]),
        proposal('p00000000000002', [add('n2', 'Second')]),
        proposal('p00000000000003', [add('n3', 'Third')]),
      ]);
      final rejected = <String>[];
      final src = FlowProposals(
        recordsFor: (_) => n,
        approve: trackerApproveSource(n),
        reject: (box, p) async {
          rejected.add(p.id);
          n.value = [for (final x in n.value) if (x.id != p.id) x];
          return null;
        },
      );
      final p = await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(src));
      await openReview(t);
      await t.ensureVisible(key('flow-proposal-reject-p00000000000001'));
      await t.tap(key('flow-proposal-reject-p00000000000001'));
      await t.pump();
      // The next row is under the pointer now: the second click is ignored.
      await t.tap(key('flow-proposal-reject-p00000000000002'));
      await t.pump();
      expect(rejected, ['p00000000000001']);
      await t.pump(flowDecisionCooldown);
      await t.tap(key('flow-proposal-reject-p00000000000002'));
      await t.pump();
      expect(rejected, ['p00000000000001', 'p00000000000002']);
      await t.pump(flowDecisionCooldown);
      // Approve opens the question and decides.
      await tap(t, 'flow-proposal-approve-p00000000000003');
      await tap(t, 'flow-approval-approve');
      expect(p.saved.itemsById.containsKey('n3'), isTrue);
      // Move, right after the decision.
      await t.ensureVisible(key('flow-move-w5'));
      await t.tap(key('flow-move-w5'));
      await t.pump();
      expect(p.saved.itemsById['w5']!.parent, 'inbox', reason: 'ignored: a decision was just made');
      await t.pump(flowDecisionCooldown);
      await t.tap(key('flow-move-w5'));
      await t.pump();
      expect(p.saved.itemsById['w5']!.parent, 'p2');
      // A brief's decision is guarded the same way.
      await t.ensureVisible(key('flow-brief-cut-b1'));
      await t.tap(key('flow-brief-cut-b1'));
      await t.pump();
      expect(p.saved.itemsById['b1']!.briefDecision, 'open');
      await t.pump(flowDecisionCooldown);
      await t.tap(key('flow-brief-cut-b1'));
      await t.pump();
      expect(p.saved.itemsById['b1']!.briefDecision, 'cut');
    });

    testWidgets('a twin is told apart wherever it is named: parent, after, ids, and an item the proposal adds', (t) async {
      final twin = trackerFlow().withRecords(FlowKind.item, [
        ...trackerFlow().items,
        FlowItem(const {'id': 'x1', 'title': 'Fix crash', 'parent': 'p1', 'status': 'todo', 'order': 'z'}),
      ]);
      final n = ValueNotifier([
        proposal('p00000000000001', [
          {'op': 'move', 'id': 'w5', 'parent': 'inbox', 'after': 'w1', 'expect': {'parent': 'inbox', 'order': 'c'}},
          {'op': 'setStatus', 'ids': ['w1', 'x1'], 'status': 'doing', 'expect': 'todo'},
          {'op': 'addItem', 'id': 'n1', 'title': 'Loose idea', 'parent': 'triage'},
          {'op': 'move', 'id': 'w4', 'parent': 'x1', 'expect': {'parent': 'inbox', 'order': 'b'}},
          {'op': 'move', 'id': 'n1', 'parent': 'p2'},
        ]),
      ]);
      await pumpTracker(t, twin, boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      await tap(t, 'flow-proposal-approve-p00000000000001');
      expect(find.textContaining('after "Fix crash" (under "Inbox")'), findsOneWidget);
      expect(find.textContaining('"Fix crash" (under "Inbox"), "Fix crash" (under "Phase one")'), findsOneWidget);
      expect(find.textContaining('Move the existing "Loose idea" to "Fix crash" (under "Phase one")'), findsOneWidget);
      expect(find.textContaining('Move the new "Loose idea" to "Phase two"'), findsOneWidget, reason: 'the added item counts, and is told from the one that was there');
      expect(find.textContaining('Add the new "Loose idea" to "Triage"'), findsOneWidget, reason: 'the line that adds it carries the mark');
    });

    testWidgets('a phase becoming Done shows its exit line; Approve stays off until "Exit line met" is ticked', (t) async {
      final n = ValueNotifier([
        proposal('p00000000000001', [
          {'op': 'updateItem', 'id': 'p1', 'fields': {'state': 'done'}, 'expect': {'state': 'active'}},
        ]),
      ]);
      final p = await pumpTracker(t, trackerFlow(p1Closed: true), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      await tap(t, 'flow-proposal-approve-p00000000000001');
      expect(find.text('Ship it'), findsWidgets);
      expect(t.widget<CheckboxListTile>(key('flow-approval-met-p1')).value, isFalse);
      expect(t.widget<FilledButton>(key('flow-approval-approve')).onPressed, isNull);
      await tap(t, 'flow-approval-met-p1');
      expect(t.widget<FilledButton>(key('flow-approval-approve')).onPressed, isNotNull);
      await tap(t, 'flow-approval-approve');
      final d = p.saved.itemsById['p1']!;
      expect((d.trackerState, d.exitConfirmed), ('done', true), reason: 'the tick set exitConfirmed in the same step');
      await expectUndoRedo(t, p,
          before: (d) => expect((d.itemsById['p1']!.trackerState, d.itemsById['p1']!.exitConfirmed), ('active', false)),
          after: (d) => expect(d.itemsById['p1']!.trackerState, 'done'));
    });

    // U-4: wording is the cost of the question (each op is tried on the whole
    // box, about 25 ms at 1,900 items). Counted, not timed: the changes are
    // worded once when the question opens, and not again at Approve while the
    // box is as shown.
    testWidgets('Type and Priority changes are one group with a count, opened on a tap; the other changes stay lines', (t) async {
      final ops = <Object?>[
        add('n1', 'New one'),
        {'op': 'updateItem', 'id': 'w1', 'fields': {'type': 'feature'}, 'expect': {'type': 'bug'}},
        {'op': 'updateItem', 'id': 'w4', 'fields': {'type': 'cleanup', 'priority': 'p0'}, 'expect': {'type': null, 'priority': null}},
        {'op': 'updateItem', 'id': 'w5', 'fields': {'priority': 'p0'}, 'expect': {'priority': 'p2'}},
        {'op': 'updateItem', 'id': 'w2', 'fields': {'type': 'bug', 'priority': 'p1'}, 'expect': {'type': 'feature', 'priority': 'p0'}},
        {'op': 'updateItem', 'id': 'w6', 'fields': {'title': 'Docs written'}, 'expect': {'title': 'Write docs'}},
        {'op': 'updateItem', 'id': 'w7', 'fields': {'priority': 'p0', 'notes': 'x'}, 'expect': {'priority': 'p1', 'notes': null}},
      ];
      final n = ValueNotifier([proposal('pg1', ops)]);
      await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      await tap(t, 'flow-proposal-approve-pg1');
      expect(find.text('7 changes, 4 of them Type and Priority:'), findsOneWidget);
      expect(find.text('4 Type and Priority changes'), findsOneWidget);
      expect(find.textContaining('6. Change "Write docs"'), findsOneWidget, reason: 'a change of another field is a line of its own');
      expect(find.textContaining('7. Change "Blocked thing"'), findsOneWidget, reason: 'so is one that sets more than Type and Priority');
      expect(find.textContaining('2. Change'), findsNothing, reason: 'the grouped lines are closed');
      await t.tap(key('flow-approval-group'));
      await t.pump();
      expect(find.textContaining('2. Change "Fix crash"'), findsOneWidget, reason: 'the group keeps the numbers of its changes');
      expect(find.textContaining('5. Change "Build chips"'), findsOneWidget);
      await t.tap(key('flow-approval-group'));
      await t.pump();
      expect(find.textContaining('2. Change'), findsNothing);
    });

    testWidgets('a closed Type and Priority group leaves no blank band: the list is as tall as its rows', (t) async {
      final ops = <Object?>[
        {'op': 'updateItem', 'id': 'w1', 'fields': {'type': 'feature'}, 'expect': {'type': 'bug'}},
        {'op': 'updateItem', 'id': 'w4', 'fields': {'type': 'cleanup', 'priority': 'p0'}, 'expect': {'type': null, 'priority': null}},
        {'op': 'updateItem', 'id': 'w5', 'fields': {'priority': 'p0'}, 'expect': {'priority': 'p2'}},
      ];
      final n = ValueNotifier([proposal('pg2', ops)]);
      await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      await tap(t, 'flow-proposal-approve-pg2');
      expect(t.getSize(key('flow-approval-lines')).height, lessThan(flowApprovalListMinHeight), reason: 'one row, not a 96 px band');
      await t.tap(key('flow-approval-group'));
      await t.pump();
      expect(t.getSize(key('flow-approval-lines')).height, greaterThan(flowApprovalListMinHeight), reason: 'opened, the three lines show');
    });

    testWidgets('U-4: the changes are worded once when the question opens, and not again at Approve', (t) async {
      final n = ValueNotifier([proposal('pw1', [add('n1', 'New one'), add('n2', 'New two')])]);
      final p = await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      final before = trackerWordsRunsForTest;
      await tap(t, 'flow-proposal-approve-pw1');
      expect(trackerWordsRunsForTest - before, 1, reason: 'one wording for the whole question');
      final opened = trackerWordsRunsForTest;
      await tap(t, 'flow-approval-approve');
      expect(p.saved.itemsById.containsKey('n1'), isTrue, reason: 'approved');
      expect(trackerWordsRunsForTest, opened, reason: 'the box was as shown: nothing worded again');
    });

    testWidgets('T-4: the sentences and the out-of-date reason are worded once, not on each rebuild', (t) async {
      final stale = proposal('p00000000000002', [
        {'op': 'updateItem', 'id': 'w1', 'fields': {'priority': 'p0'}, 'expect': {'priority': 'p2'}},
      ]);
      final closing = proposal('p00000000000001', [
        add('m1', 'Item 1'),
        {'op': 'updateItem', 'id': 'p1', 'fields': {'state': 'done'}, 'expect': {'state': 'active'}},
      ]);
      final n = ValueNotifier([closing, stale]);
      final data = trackerFlow(p1Closed: true, p1Confirmed: true);
      await pumpTracker(t, data, boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      expect(find.textContaining('Out of date:'), findsOneWidget);
      final afterPanel = trackerWordsRunsForTest;
      // The list changes (the same records): the panel is built again, and the reason is not worded again.
      n.value = [...n.value];
      await t.pump();
      n.value = [...n.value];
      await t.pump();
      expect(find.textContaining('Out of date:'), findsOneWidget);
      expect(trackerWordsRunsForTest, afterPanel, reason: 'the reason is cached for this proposal and these data');
      await tap(t, 'flow-proposal-approve-p00000000000001');
      final afterOpen = trackerWordsRunsForTest;
      expect(afterOpen, greaterThan(afterPanel), reason: 'the sentences were worded when the question opened');
      await t.ensureVisible(key('flow-approval-met-p1'));
      await t.tap(key('flow-approval-met-p1'));
      await t.pump();
      await t.tap(key('flow-approval-met-p1'));
      await t.pump();
      expect(trackerWordsRunsForTest, afterOpen, reason: 'a tick rebuilds the question, and nothing is worded again');
    });

    testWidgets('an out-of-date proposal says why and offers Reject only', (t) async {
      final n = ValueNotifier([
        proposal('p00000000000001', [
          {'op': 'updateItem', 'id': 'w1', 'fields': {'priority': 'p0'}, 'expect': {'priority': 'p2'}},
        ]),
      ]);
      await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      expect(find.text('Out of date: "Fix crash": Priority is P1 now, not P2'), findsOneWidget, reason: 'the item and the field in words, no ids or op names');
      expect(key('flow-proposal-approve-p00000000000001'), findsNothing);
      expect(key('flow-proposal-reject-p00000000000001'), findsOneWidget);
    });

    testWidgets('a steward\'s text is plain: markdown and links are shown as typed', (t) async {
      final n = ValueNotifier([proposal('p00000000000001', [add('n1', '**Big** [x](http://e.example)')], reason: 'Do **this** [now](http://e.example)')]);
      await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      await openReview(t);
      expect(find.text('Do **this** [now](http://e.example)'), findsOneWidget);
      await tap(t, 'flow-proposal-approve-p00000000000001');
      expect(find.textContaining('"**Big** [x](http://e.example)"'), findsOneWidget);
    });

    testWidgets('the count and the states are derived once per data and list', (t) async {
      final n = ValueNotifier([proposal('p00000000000001', [add('n1', 'New bug')])]);
      final p = await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      final first = trackerProposalDerivations;
      p.s.setTrackerView(const FlowTrackerView(sort: FlowTrackerSort.type));
      await t.pump();
      await openReview(t);
      expect(trackerProposalDerivations, first, reason: 'an unrelated rebuild derives nothing');
      n.value = [...n.value, proposal('p00000000000002', [add('n2', 'Another')])];
      await t.pump();
      await t.pump();
      expect(trackerProposalDerivations, first + 1);
      expect(find.text('2 proposals'), findsOneWidget);
    });

    testWidgets('derived after the frame, once per change, and not at all for a zoom, a view switch or the panel', (t) async {
      final n = ValueNotifier([proposal('p00000000000001', [add('n1', 'New bug')]), proposal('p00000000000002', [add('n2', 'Another')])]);
      final before = trackerProposalDerivations;
      final p = await pumpTracker(t, trackerFlow(), boxId: trackerBoxId, module: trackerModule(source(n, [])));
      expect(trackerProposalDerivations, before + 1, reason: 'once for the first data, after the first frame');
      expect(find.text('2 proposals'), findsOneWidget);
      final count = trackerProposalDerivations;
      p.s.setZoom(FlowZoom.week);
      await t.pump();
      p.s.setView(FlowView.roadmap);
      await t.pump();
      p.s.setView(FlowView.flowchart);
      await t.pump();
      p.s.setView(FlowView.orgChart);
      await t.pump();
      await openReview(t);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(trackerProposalDerivations, count, reason: 'no zoom, view switch or panel derives');
      expect(find.text('2 proposals'), findsOneWidget);
      // An edit is one change: one derivation, after its frame.
      expect(p.s.apply([FlowWireOp.updateItem('w4', {'title': 'Renamed'})]), isTrue);
      await t.pump();
      await t.pump();
      expect(trackerProposalDerivations, count + 1);
      await t.pump();
      expect(trackerProposalDerivations, count + 1);
    });
  });
}

bool _inside(BuildContext focus, Element e) {
  var found = false;
  focus.visitAncestorElements((a) {
    if (a == e) found = true;
    return !found;
  });
  return found;
}
