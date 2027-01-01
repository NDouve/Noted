// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The formula bar opened without a pointer: by a screen reader or by the focus.

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'model_test_support.dart';
import 'sheet_ui_support.dart';

void main() {
  final bar = find.byKey(sheetFormulaFieldKey);

  Future<SheetWorld> open(WidgetTester t) async {
    final w = SheetWorld(t, box([['a'], ['b']]));
    await w.pump();
    await w.click('A1');
    return w;
  }

  Future<void> focusBar(WidgetTester t) async {
    t.widget<EditableText>(find.descendant(of: bar, matching: find.byType(EditableText))).focusNode.requestFocus();
    await t.pump();
    await t.pump();
  }

  testWidgets('text typed after a screen reader\'s tap is kept', (t) async {
    final handle = t.ensureSemantics();
    final w = await open(t);
    final node = t.getSemantics(bar);
    node.owner!.performAction(node.id, SemanticsAction.tap);
    await t.pump();
    await t.pump();
    await t.enterText(bar, 'typed');
    await w.key(LogicalKeyboardKey.enter);
    expect((w.cell('A1'), w.selected), ('typed', 'A2'));
    handle.dispose();
  });

  testWidgets('text a screen reader sets is kept', (t) async {
    final handle = t.ensureSemantics();
    final w = await open(t);
    // The bar takes a text once it has the focus.
    t.getSemantics(bar).owner!.performAction(t.getSemantics(bar).id, SemanticsAction.focus);
    await t.pump();
    await t.pump();
    t.getSemantics(bar).owner!.performAction(t.getSemantics(bar).id, SemanticsAction.setText, 'typed');
    await t.pump();
    w.c.commitOpenEditors();
    expect(w.cell('A1'), 'typed');
    handle.dispose();
  });

  testWidgets('the focus alone begins a draft, which the host can write', (t) async {
    final w = await open(t);
    await focusBar(t);
    expect(w.state.draft, isNotNull);
    await t.enterText(bar, 'typed');
    expect(w.c.hasOpenEditorCommits, isTrue);
    w.c.commitOpenEditors();
    expect(w.cell('A1'), 'typed');
  });

  testWidgets('text typed on after the host wrote the draft is kept too', (t) async {
    final w = await open(t);
    await t.tap(bar, kind: PointerDeviceKind.mouse);
    await t.pump();
    await t.enterText(bar, 'one');
    w.c.commitOpenEditors();
    await t.pump();
    await t.enterText(bar, 'one two');
    await w.key(LogicalKeyboardKey.enter);
    expect(w.cell('A1'), 'one two');
  });

  testWidgets('a line break after the host wrote the draft is kept too', (t) async {
    final w = await open(t);
    await t.tap(bar, kind: PointerDeviceKind.mouse);
    await t.pump();
    await t.enterText(bar, 'one');
    w.c.commitOpenEditors();
    await t.pump();
    await w.key(LogicalKeyboardKey.enter, alt: true);
    await w.key(LogicalKeyboardKey.enter);
    expect(w.cell('A1'), 'one\n');
  });

  testWidgets('Escape brings the cell\'s text back', (t) async {
    final w = await open(t);
    await focusBar(t);
    await t.enterText(bar, 'typed');
    await w.key(LogicalKeyboardKey.escape);
    expect((w.cell('A1'), w.state.draft, w.c.canUndo), ('a', null, false));
    expect(t.widget<EditableText>(find.descendant(of: bar, matching: find.byType(EditableText))).controller.text, 'a');
  });

  testWidgets('a focus that types nothing writes nothing', (t) async {
    final w = await open(t);
    await focusBar(t);
    await w.key(LogicalKeyboardKey.enter);
    expect((w.cell('A1'), w.selected, w.c.canUndo), ('a', 'A2', false));
  });

  testWidgets('a page that turns read-only takes the text first, and begins no other draft', (t) async {
    final w = await open(t);
    await focusBar(t);
    await t.enterText(bar, 'typed');
    w.c.readOnly = true;
    await t.pump();
    await t.pump();
    expect((w.cell('A1'), w.state.draft, w.c.hasOpenEditorCommits), ('typed', null, false));
    expect(bar, findsNothing);
  });
}
