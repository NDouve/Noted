// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What is typed in the item editor is in the box when its page locks.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'tracker_test_support.dart';

void main() {
  Future<TrackerPage> typeGoal(WidgetTester t) async {
    final p = await pumpTracker(t, trackerFlow());
    p.s.editItem('b1');
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('flow-brief-goal')), 'Typed goal');
    await t.pump();
    return p;
  }

  String? goal(FlowData d) => d.itemsById['b1']!.brief!['goal'] as String?;

  testWidgets('the page turns read-only: the text is in the box', (t) async {
    final p = await typeGoal(t);
    p.c.readOnly = true;
    await t.pumpAndSettle();
    expect(goal(p.saved), 'Typed goal');
  });

  testWidgets('the page is left: the text is in the box', (t) async {
    final p = await typeGoal(t);
    p.c.commitOpenEditors();
    await t.pumpAndSettle();
    expect(goal(p.saved), 'Typed goal');
  });

  Future<void> outside(WidgetTester t, TrackerPage p, List<FlowOp> ops) async {
    final r = applyFlowOps(p.saved, ops) as FlowOpsApplied;
    p.c.applyExternal(p.c.page.replaceNode(commitBox(p.c.page.node(p.boxId)! as BoxRecord, codec, r.data)), save: false);
    await t.pumpAndSettle();
  }

  Finder k(String id) => find.byKey(ValueKey(id));

  testWidgets('another device deletes the box: it is kept with the text', (t) async {
    final p = await typeGoal(t);
    p.c.applyExternal(p.c.page.removeNode(p.boxId), save: false);
    await t.pumpAndSettle();
    expect(goal(p.saved), 'Typed goal');
  });

  testWidgets('it stays open, and what is typed after goes with Save', (t) async {
    final p = await typeGoal(t);
    p.c.commitOpenEditors(); // the app went off the screen and came back
    await t.pumpAndSettle();
    expect(p.c.hasOpenEditorCommits, isFalse);
    await t.enterText(k('flow-brief-goal'), 'Typed goal and more');
    await t.pump();
    expect(p.c.hasOpenEditorCommits, isTrue);
    await t.tap(k('flow-item-save'));
    await t.pumpAndSettle();
    expect(k('flow-item-dialog'), findsNothing);
    expect(goal(p.saved), 'Typed goal and more');
    expect(p.c.hasOpenEditorCommits, isFalse);
  });

  testWidgets('a field changed elsewhere: the others are kept, and it is said', (t) async {
    final p = await typeGoal(t);
    await t.enterText(k('flow-brief-outcome'), 'Typed outcome');
    await t.tap(k('flow-priority-p0'));
    await outside(t, p, [FlowWireOp.setBrief('b1', {'goal': 'Theirs'})]);
    p.c.commitOpenEditors();
    await t.pumpAndSettle();
    final b1 = p.saved.itemsById['b1']!;
    expect((goal(p.saved), b1.brief!['outcome'], b1.priority), ('Theirs', 'Typed outcome', 'p0'));
    expect(t.widget<Text>(k('flow-item-error')).data, contains('Goal: it changed elsewhere'));
    expect(find.text('Typed goal'), findsOneWidget, reason: 'the text stays');
    expect(p.c.hasOpenEditorCommits, isTrue);
  });

  testWidgets('a cap that is not a number: the exit line is kept, and it is said', (t) async {
    final p = await pumpTracker(t, trackerFlow());
    p.s.editItem('p1');
    await t.pumpAndSettle();
    await t.enterText(k('flow-phase-exit'), 'Typed exit');
    await t.enterText(k('flow-phase-cap'), 'two');
    p.c.commitOpenEditors();
    await t.pumpAndSettle();
    final p1 = p.saved.itemsById['p1']!;
    expect((p1.exit, p1.fields['cap']), ('Typed exit', 1));
    expect(t.widget<Text>(k('flow-item-error')).data, contains('Cap: it is a whole number.'));
  });

  testWidgets('the item is deleted elsewhere: the dialog shows what was typed', (t) async {
    final p = await typeGoal(t);
    await outside(t, p, [FlowWireOp.removeItem('b1')]);
    p.c.commitOpenEditors();
    await t.pumpAndSettle();
    expect(k('flow-item-gone'), findsOneWidget);
    expect(t.widget<SelectableText>(k('flow-item-typed')).data, 'Typed goal');
  });

  testWidgets('Close drops the text: nothing is registered or stored after it', (t) async {
    final p = await typeGoal(t);
    expect(p.c.hasOpenEditorCommits, isTrue);
    await t.tap(k('flow-item-close'));
    await t.pump();
    p.c.commitOpenEditors(); // while the dialog is still drawn closing
    await t.pumpAndSettle();
    expect(goal(p.saved), 'Be faster');
    expect(p.c.hasOpenEditorCommits, isFalse);
  });

  testWidgets('text put back as it was is no draft', (t) async {
    final p = await typeGoal(t);
    await t.enterText(k('flow-brief-goal'), 'Be faster');
    await t.pump();
    expect(p.c.hasOpenEditorCommits, isFalse);
  });

  for (final how in ['minimised', 'locked and unlocked']) {
    testWidgets('Close after the page was $how puts the fields back as they were', (t) async {
      final p = await typeGoal(t);
      final before = p.saved;
      await t.enterText(k('flow-brief-outcome'), 'Typed outcome');
      await t.tap(k('flow-priority-p0'));
      if (how == 'minimised') {
        p.c.commitOpenEditors();
      } else {
        p.c.readOnly = true;
        await t.pumpAndSettle();
        p.c.readOnly = false;
      }
      await t.pumpAndSettle();
      expect((goal(p.saved), p.saved.itemsById['b1']!.priority), ('Typed goal', 'p0'));
      await t.enterText(k('flow-brief-goal'), 'Typed goal and more');
      await t.tap(k('flow-item-close'));
      await t.pumpAndSettle();
      expect(codec.encode(p.saved), codec.encode(before));
      expect(find.byType(SnackBar), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('Close: a field changed elsewhere since is left, and it is said', (t) async {
    final p = await typeGoal(t);
    await t.enterText(k('flow-brief-outcome'), 'Typed outcome');
    p.c.commitOpenEditors();
    await t.pumpAndSettle();
    await outside(t, p, [FlowWireOp.setBrief('b1', {'goal': 'Theirs'})]);
    await t.tap(k('flow-item-close'));
    await t.pumpAndSettle();
    expect((goal(p.saved), p.saved.itemsById['b1']!.brief!.containsKey('outcome')), ('Theirs', false));
    expect(find.textContaining('Goal: not put back as before'), findsOneWidget);
  });

  testWidgets('Close while the page is locked says what stays', (t) async {
    final p = await typeGoal(t);
    p.c.readOnly = true;
    await t.pumpAndSettle();
    await t.tap(k('flow-item-close'));
    await t.pumpAndSettle();
    expect(goal(p.saved), 'Typed goal');
    expect(find.textContaining('Goal: not put back as before'), findsOneWidget);
  });

  testWidgets('Save after a draft was stored keeps it', (t) async {
    final p = await typeGoal(t);
    p.c.commitOpenEditors();
    await t.pumpAndSettle();
    await t.tap(k('flow-item-save'));
    await t.pumpAndSettle();
    expect((goal(p.saved), k('flow-item-dialog').evaluate().isEmpty), ('Typed goal', true));
  });
}
