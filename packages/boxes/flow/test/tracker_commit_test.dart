// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';
import 'tracker_test_support.dart';

// What the tracker's rules do to the user's own edits, the Roadmap's order and
// the chips. Only API that existed before the tracker UI is used here.
void main() {
  Future<void> expectRefused(WidgetTester t, TrackerPage p, List<FlowOp> ops, String reason) async {
    final before = p.saved;
    expect(p.s.apply(ops), isFalse);
    await t.pump();
    expect(find.text(reason), findsOneWidget);
    expect(p.saved.toJson(), before.toJson(), reason: 'nothing changed');
    expect(p.c.canUndo, isFalse, reason: 'and no undo step was made');
    ScaffoldMessenger.of(t.element(find.byType(FlowBoxView))).clearSnackBars();
  }

  group('the user commit path runs the tracker rules', () {
    testWidgets('a second Active phase is refused with the other phase named', (t) async {
      final p = await pumpTracker(t, trackerFlow());
      await expectRefused(t, p, [FlowWireOp.updateItem('p2', {'state': 'active'})], 'Finish or move Phase one first.');
    });

    testWidgets('Done needs the exit line confirmed, then every item closed', (t) async {
      var p = await pumpTracker(t, trackerFlow(p1Closed: true));
      await expectRefused(t, p, [FlowWireOp.updateItem('p1', {'state': 'done'})], 'Confirm Phase one\'s exit line before marking it Done.');
      p = await pumpTracker(t, trackerFlow(p1Confirmed: true));
      await expectRefused(t, p, [FlowWireOp.updateItem('p1', {'state': 'done'})], 'Close or move 2 items first.');
    });

    testWidgets('a confirmed phase with closed items goes Done: one undo step, undo and redo are not checked', (t) async {
      final p = await pumpTracker(t, trackerFlow(p1Closed: true, p1Confirmed: true));
      expect(p.s.apply([FlowWireOp.updateItem('p1', {'state': 'done'})]), isTrue);
      await t.pump();
      expect(p.saved.itemsById['p1']!.trackerState, 'done');
      await expectUndoRedo(t, p,
          before: (d) => expect(d.itemsById['p1']!.trackerState, 'active'),
          after: (d) => expect(d.itemsById['p1']!.trackerState, 'done'));
    });

    testWidgets('Inbox and Triage can\'t be removed', (t) async {
      final p = await pumpTracker(t, trackerFlow(briefs: false));
      await expectRefused(t, p, [FlowWireOp.removeItem('inbox')], 'A tracker keeps its Inbox.');
    });

    testWidgets('a newer tracker keeps its structure', (t) async {
      final p = await pumpTracker(t, trackerFlow(mark: const {'v': 2}));
      await expectRefused(t, p, [FlowWireOp.updateItem('p1', {'exit': 'Other'})], 'This tracker was made by a newer version of Noted, so its structure can only be read.');
    });
  });

  group('the Roadmap', () {
    test('columns run Inbox, Triage, the Active phase, Later phases, then Done phases', () {
      final d = trackerFlow(view: 'roadmap');
      // Stored in a different order: Done and Later first.
      final shuffled = d.withRecords(FlowKind.item, [
        for (final i in d.items)
          if (i.id == 'p3') i.withFields({'order': '0'}) else if (i.id == 'p2') i.withFields({'order': '1'}) else i,
      ]);
      expect(layoutRoadmap(shuffled).columns.map((c) => c.id), ['inbox', 'triage', 'p1', 'p2', 'p3']);
      expect(layoutRoadmap(shuffled).columns.singleWhere((c) => c.phase.current).id, 'p1', reason: 'the Active phase is the current one');
    });

    test('a box that is not a tracker keeps its stored order', () {
      expect(layoutRoadmap(sampleFlow()).columns.map((c) => c.id), ['a', 'b']);
    });
  });

  group('chips', () {
    testWidgets('a tracker\'s work items show their Type and Priority in the list, with plain titles', (t) async {
      await pumpTracker(t, trackerFlow());
      // The column is narrow: the Type chip is short (Feat, Bug, Clean, Flaky) and shows with the Priority (see tracker_chips_test).
      expect(find.byKey(const ValueKey('flow-chip-w1-P1')), findsOneWidget);
      expect(find.byKey(const ValueKey('flow-chip-w2-P0')), findsOneWidget);
      expect(find.byKey(const ValueKey('flow-chip-w2-Feature')), findsOneWidget);
      expect(find.text('Feat'), findsWidgets);
      expect(find.byTooltip('Priority: P0, most urgent'), findsOneWidget);
      expect(find.byTooltip('Type: Flaky test'), findsNothing);
    });

    testWidgets('a box that is not a tracker has no chip and no tracker control', (t) async {
      await pumpTracker(t, sampleFlow());
      for (final k in const ['flow-chip-a-Feature', 'flow-review', 'flow-filter-type', 'flow-filter-priority', 'flow-sort', 'flow-edit-item', 'flow-checks-strip', 'flow-proposal-count']) {
        expect(find.byKey(ValueKey(k)), findsNothing, reason: k);
      }
      expect(t.getSize(find.byType(FlowHeader)).height, flowHeaderHeight);
    });
  });
}
