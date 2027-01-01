// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The canvas discards an empty box that loses the focus. A plan is inserted on
// purpose, so it stays, drawn or not.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_core/noted_core.dart';

import 'plan_rig.dart' show furnished;
import 'plan_test_support.dart';
import 'plan_ui_support.dart';

void main() {
  testWidgets('a plan whose items are all deleted stays when the focus leaves it, and one undo brings them back', (
    t,
  ) async {
    final w = PlanWorld(t, furnished);
    await w.pump();
    await w.enter();
    w.plan.selectAll();
    await w.key(LogicalKeyboardKey.delete);
    expect(encoded(w.saved), encoded(PlanData.empty()));
    // Out of the box: past its controls to the field beside the canvas.
    var tabs = 0;
    final outside = find.descendant(of: find.byKey(outsideKey), matching: find.byType(EditableText));
    while (!t.widget<EditableText>(outside).focusNode.hasFocus && tabs++ < 20) {
      await w.key(LogicalKeyboardKey.tab);
      expect((w.record != null, w.c.focusViewId), (true, w.id), reason: 'after Tab $tabs');
    }
    expect(t.widget<EditableText>(outside).focusNode.hasFocus, isTrue);
    expect(w.c.editingId, isNull);
    w.c.undo();
    await w.settle();
    expect((encoded(w.saved), w.c.focusViewId), (encoded(furnished), w.id));
  });

  testWidgets('a new plan with nothing drawn survives Focus view, a click elsewhere, and a save', (t) async {
    final w = PlanWorld(t, PlanData.empty());
    await w.pump();
    await w.enter();
    w.c.leaveFocusView();
    await w.settle();
    expect(w.record, isNotNull, reason: 'after Focus view');
    await w.click(const Offset(900, 650));
    expect(w.record, isNotNull, reason: 'after a click elsewhere');
    final again = readPage(writePage(w.c.page)).node(w.id)! as BoxRecord;
    expect(encoded(w.module.codec.decode(again.data!.decode(), 1)), encoded(PlanData.empty()));
  });

  testWidgets('undo after inserting a plan removes it', (t) async {
    final w = PlanWorld(t, furnished);
    await w.pump();
    final added = createBox(w.module.codec, const Bounds(40, 420, 320, 200));
    w.c.insertBox(added, autofocus: true);
    await w.settle();
    expect(w.c.enterFocusView(added.id), isTrue);
    await w.settle();
    w.c.leaveFocusView();
    await w.settle();
    expect(w.c.page.node(added.id), isNotNull);
    w.c.undo();
    await w.settle();
    expect(w.c.page.node(added.id), isNull);
    expect(w.record, isNotNull);
  });
}
