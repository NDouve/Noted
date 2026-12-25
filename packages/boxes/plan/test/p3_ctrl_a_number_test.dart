// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_overlay.dart';

import 'plan_rig.dart' show furnished;
import 'plan_ui_support.dart';

/// The Wall tool with a start point, and `35` typed for the length.
Future<PlanWorld> typing(WidgetTester t) async {
  final w = PlanWorld(t, furnished);
  await w.pump();
  await w.enter();
  await w.key(LogicalKeyboardKey.keyW);
  await w.click(w.place(const PlanPoint(3, 2)));
  await w.key(LogicalKeyboardKey.digit3);
  await w.key(LogicalKeyboardKey.digit5);
  return w;
}

Future<void> selectAll(WidgetTester t, PlanWorld w) async {
  await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await w.key(LogicalKeyboardKey.keyA);
  await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

void main() {
  testWidgets('Ctrl+A in a typed length keeps the wall that is being drawn', (t) async {
    final w = await typing(t);
    expect(w.plan.input.isTyping, isTrue);
    await selectAll(t, w);
    expect(w.plan.tool, PlanTool.wall);
    expect(w.plan.input.isAnchored, isTrue);
    expect(w.plan.selection.selected, isEmpty);
    expect(w.plan.input.typed!.length, '35');
  });

  testWidgets('what is typed after Ctrl+A replaces the number, once', (t) async {
    final w = await typing(t);
    await selectAll(t, w);
    await w.key(LogicalKeyboardKey.digit2);
    await w.key(LogicalKeyboardKey.period);
    expect(w.plan.input.typed!.length, '2.');
  });

  testWidgets('Backspace after Ctrl+A erases the whole number', (t) async {
    final w = await typing(t);
    await selectAll(t, w);
    await w.key(LogicalKeyboardKey.backspace);
    expect(w.plan.input.isTyping, isFalse);
    expect(w.plan.input.isAnchored, isTrue);
  });

  testWidgets('Ctrl+A marks the open field only, and Tab lets go of it', (t) async {
    final w = await typing(t);
    await w.key(LogicalKeyboardKey.tab);
    await w.key(LogicalKeyboardKey.digit9);
    await selectAll(t, w);
    await w.key(LogicalKeyboardKey.digit4);
    expect((w.plan.input.typed!.length, w.plan.input.typed!.angle), ('35', '4'));
    await selectAll(t, w);
    await w.key(LogicalKeyboardKey.tab);
    await w.key(LogicalKeyboardKey.digit1);
    expect((w.plan.input.typed!.length, w.plan.input.typed!.angle), ('351', '4'));
  });

  testWidgets('the marked number is painted as selected', (t) async {
    final w = await typing(t);
    final overlay = find.byWidgetPredicate((widget) => widget is CustomPaint && widget.painter is PlanOverlayPainter);
    final selected = Theme.of(t.element(overlay)).colorScheme.primaryContainer;
    expect(overlay, isNot(paints..rect(color: selected)));
    await selectAll(t, w);
    expect(overlay, paints..rect(color: selected));
  });

  testWidgets('a number typed anew is not marked', (t) async {
    final w = await typing(t);
    await selectAll(t, w);
    await w.key(LogicalKeyboardKey.escape);
    await w.key(LogicalKeyboardKey.digit1);
    await w.key(LogicalKeyboardKey.digit2);
    expect(w.plan.input.typed!.length, '12');
  });
}
