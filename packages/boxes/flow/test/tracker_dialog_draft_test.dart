// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What is typed in the item editor is in the box when its page locks.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'tracker_test_support.dart';

void main() {
  String? copied;
  setUp(() {
    copied = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
  });

  // The notice says [message], stays, and copies [text].
  Future<void> expectNotice(WidgetTester t, String message, String text) async {
    await t.pump(const Duration(minutes: 5));
    await t.pumpAndSettle();
    expect(find.text(message), findsOneWidget);
    await t.tap(find.text('Copy'));
    await t.pumpAndSettle();
    expect((copied, find.byType(SnackBar).evaluate().length), (text, 0));
  }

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
    expect(t.widget<Text>(k('flow-item-error')).data, "Goal changed elsewhere, so it wasn't saved. Copy your text, close this and open the item again. Saved: Priority, Outcome.");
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
    expect(t.widget<Text>(k('flow-item-error')).data, "Cap isn't a whole number, so it wasn't saved. Saved: Exit line.");
  });

  testWidgets('a newer version of the box arrives over a refused cap: the dialog keeps it, and it can still be saved', (t) async {
    final p = await pumpTracker(t, trackerFlow());
    p.s.editItem('p1');
    await t.pumpAndSettle();
    await t.enterText(k('flow-phase-exit'), 'Typed exit');
    await t.enterText(k('flow-phase-cap'), 'two');
    final box = p.c.page.node(p.boxId)! as BoxRecord;
    final newer = box.withContent(
      device: 'other',
      at: 1900000000000,
      data: RawJson.encode({'items': 'x', 'more': 1}),
      dataVersion: codec.dataVersion + 1,
      snapshotText: 'theirs',
      newRev: newId(),
    );
    p.c.applyExternal(p.c.page.replaceNode(newer), save: false);
    await t.pumpAndSettle();
    expect(p.c.page.nodes, hasLength(1), reason: 'the dialog has the text');
    expect((p.c.page.node(p.boxId)! as BoxRecord).conflicts.single.node, newer.toRaw());
    expect(p.saved.itemsById['p1']!.exit, 'Typed exit');
    expect(find.widgetWithText(TextField, 'two'), findsOneWidget);
    await t.enterText(k('flow-phase-cap'), '2');
    await t.tap(k('flow-item-save'));
    await t.pumpAndSettle();
    expect(k('flow-item-dialog'), findsNothing);
    expect(p.saved.itemsById['p1']!.fields['cap'], 2);
  });

  testWidgets('the item is deleted elsewhere: the dialog shows what was typed', (t) async {
    final p = await typeGoal(t);
    await outside(t, p, [FlowWireOp.removeItem('b1')]);
    p.c.commitOpenEditors();
    await t.pumpAndSettle();
    expect(t.widget<Text>(k('flow-item-gone')).data, "The item is gone, so what you typed isn't saved. Copy it if you need it:");
    await t.tap(k('flow-item-copy'));
    await t.pump();
    expect(copied, 'Typed goal');
    expect(t.widget<SelectableText>(k('flow-item-typed')).data, 'Typed goal');
    await t.tap(k('flow-item-close'));
    await t.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing, reason: 'it was copied');
  });

  for (final how in ['Close', 'Escape', 'a tap outside', 'a page change']) {
    testWidgets('the item is deleted elsewhere: closed by $how, the text not copied is in a notice', (t) async {
      final p = await typeGoal(t);
      await outside(t, p, [FlowWireOp.removeItem('b1')]);
      p.c.commitOpenEditors();
      await t.pumpAndSettle();
      expect(k('flow-item-gone'), findsOneWidget);
      switch (how) {
        case 'Close':
          await t.tap(k('flow-item-close'));
        case 'Escape':
          await t.sendKeyEvent(LogicalKeyboardKey.escape);
        case 'a tap outside':
          await t.tapAt(const Offset(5, 5));
        case _:
          Navigator.of(t.element(k('flow-item-gone'))).popUntil((r) => r.isFirst);
      }
      await t.pumpAndSettle();
      expect(k('flow-item-dialog'), findsNothing);
      await expectNotice(t, "The item is gone, so what you typed isn't saved. Copy it if you need it:", 'Typed goal');
    });
  }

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
    await expectNotice(t, 'Goal changed elsewhere, so closing left it as it is now. You typed:', 'Typed goal');
  });

  testWidgets('Close while the page is locked says what stays', (t) async {
    final p = await typeGoal(t);
    p.c.readOnly = true;
    await t.pumpAndSettle();
    await t.tap(k('flow-item-close'));
    await t.pumpAndSettle();
    expect(goal(p.saved), 'Typed goal');
    await t.pump(const Duration(minutes: 5));
    expect(find.text("This page is locked, so closing couldn't take back what you entered: Goal."), findsOneWidget);
    expect(find.descendant(of: find.byType(SnackBar), matching: find.textContaining('Typed goal')), findsNothing, reason: 'it is in the item');
    expect(find.text('Copy'), findsNothing);
  });

  testWidgets('Save after a draft was stored keeps it', (t) async {
    final p = await typeGoal(t);
    p.c.commitOpenEditors();
    await t.pumpAndSettle();
    await t.tap(k('flow-item-save'));
    await t.pumpAndSettle();
    expect((goal(p.saved), k('flow-item-dialog').evaluate().isEmpty), ('Typed goal', true));
  });

  group('on a phone the message is in sight:', () {
    // The dialog as a phone shows it: 390 wide, the keyboard open, large text.
    Future<void> phone(WidgetTester t, {double keyboard = 0, double text = 1}) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.viewInsets = FakeViewPadding(bottom: keyboard);
      t.platformDispatcher.textScaleFactorTestValue = text;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await t.pumpAndSettle();
    }

    // Its first line can be read: it is not clipped by the scrolled fields, and it
    // is above the buttons.
    void expectInSight(WidgetTester t) {
      final error = k('flow-item-error');
      expect(error.hitTestable(at: const Alignment(-0.95, -0.95)), findsOneWidget, reason: 'clipped or covered');
      expect(find.ancestor(of: error, matching: find.byWidgetPredicate((w) => w is Semantics && (w.properties.liveRegion ?? false))), findsOneWidget);
      final said = t.getRect(error);
      expect(said.top, greaterThanOrEqualTo(t.getRect(k('flow-brief-goal')).top.clamp(0, said.top)));
      expect(said.top, lessThan(t.getRect(k('flow-item-close')).top));
      expect(t.takeException(), isNull);
    }

    for (final (how, keyboard, text) in [('plain', 0.0, 1.0), ('keyboard', 336.0, 1.0), ('large text', 0.0, 2.0), ('keyboard and large text', 336.0, 2.0)]) {
      testWidgets('kept by a save of the page, and refused by Save ($how)', (t) async {
        final p = await typeGoal(t);
        await phone(t, keyboard: keyboard, text: text);
        await outside(t, p, [FlowWireOp.setBrief('b1', {'goal': 'Theirs'})]);
        p.c.commitOpenEditors();
        await t.pumpAndSettle();
        expectInSight(t);
        await t.tap(k('flow-item-save'));
        await t.pumpAndSettle();
        expect(t.widget<Text>(k('flow-item-error')).data, 'Goal changed elsewhere, so nothing was saved. Copy your text, close this and open the item again.');
        expectInSight(t);
      });
    }
  });

  testWidgets('Save on a locked page says it is locked, and to copy the text', (t) async {
    final p = await typeGoal(t);
    p.c.readOnly = true;
    await t.pumpAndSettle();
    await t.enterText(k('flow-brief-goal'), 'Typed goal and more');
    await t.tap(k('flow-item-save'));
    await t.pumpAndSettle();
    expect(t.widget<Text>(k('flow-item-error')).data, 'This page is locked, so nothing was saved. Copy your text before you close this.');
  });

  testWidgets('the item is deleted elsewhere after its text was stored: it can still be copied', (t) async {
    final p = await typeGoal(t);
    p.c.commitOpenEditors();
    await t.pumpAndSettle();
    await outside(t, p, [FlowWireOp.removeItem('b1')]);
    await t.enterText(k('flow-brief-outcome'), 'Typed outcome');
    await t.tap(k('flow-item-close'));
    await expectNotice(t, "The item is gone, so what you typed isn't saved. Copy it if you need it:", 'Typed goal\nTyped outcome');
  });

  testWidgets('a long text of an item that is gone scrolls under what is said', (t) async {
    final p = await typeGoal(t);
    await t.enterText(k('flow-brief-goal'), 'long text ' * 400);
    await outside(t, p, [FlowWireOp.removeItem('b1')]);
    t.view.physicalSize = const Size(390, 844);
    p.c.commitOpenEditors();
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(k('flow-item-gone').hitTestable(), findsOneWidget);
    t.view.physicalSize = const Size(1500, 950);
    await t.pumpAndSettle();
    expect(t.getSize(find.descendant(of: k('flow-item-dialog'), matching: find.byType(Material)).first).width, 420 + 48);
    expect(k('flow-item-copy').hitTestable(), findsOneWidget);
  });
}
