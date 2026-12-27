// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An action that waits for a draft to be written stops when the draft's text
// went to a "Recovered text" record: that record is active then, so the action
// would hit it, or a field that wasn't meant.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedMenuItem;

import 'collection_ui_support.dart';
import 'model_test_support.dart';

void main() {
  /// A box with a draft of 999 on r2's number, which another device then set
  /// to 5, and what the page has from there.
  Future<(CollectionWorld, CollectionData)> open(WidgetTester t, {bool touch = false}) async {
    final w = CollectionWorld(t, changed(on(small).addView('Other', CollectionViewKind.table)).data);
    await w.pump(touch: touch);
    await w.click('r2', 'number');
    await w.type('999');
    w.outsideEdit((c) => c.commitText('r2', 'number', '5'));
    await t.pump();
    expect(w.draft, isNotNull);
    return (w, w.saved);
  }

  /// Only the text was written, to a new record, and that one shows.
  void expectOnlyRecovered(CollectionWorld w, CollectionData before) {
    expect(w.order, hasLength(4));
    expect(w.saved.withRecords(w.saved.records.sublist(0, 3)), before);
    expect((w.cell(w.order.last, 'text'), w.cell(w.order.last, 'number')), ('Recovered text', '999'));
    expect(w.editor.activeRecord, w.order.last);
    expect((w.draft, w.notice), (null, collectionRecoveredNotice));
    expect(w.editor.isRecordOpen, isFalse);
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(NotedMenuItem<String>), findsNothing);
    expect(find.byKey(const ValueKey('context-menu')), findsNothing);
    w.c.undo();
    expect((w.saved, w.c.canUndo), (before, false), reason: 'the text is the only step');
  }

  // Off while a text is typed, and in this view.
  const off = {
    CollectionTool.clearSort,
    CollectionTool.moveViewLeft,
    CollectionTool.cut,
    CollectionTool.copyCells,
    CollectionTool.paste,
    CollectionTool.clearCells,
    CollectionTool.moveRecordUp,
    CollectionTool.moveRecordDown,
    CollectionTool.openLink,
    CollectionTool.group,
  };
  for (final tool in CollectionTool.values.toSet().difference(off)) {
    testWidgets('the command ${tool.label}', (t) async {
      final (w, before) = await open(t);
      expect(w.state.canRun(tool), isTrue);
      w.state.run(tool);
      await t.pumpAndSettle();
      expectOnlyRecovered(w, before);
    });
  }

  final global = <String, Future<void> Function(CollectionWorld w)>{
    'Enter': (w) => w.enter(),
    'Tab': (w) => w.key(LogicalKeyboardKey.tab),
    'an arrow': (w) => w.key(LogicalKeyboardKey.arrowUp),
    'a click on another cell': (w) => w.click('r1', 'text'),
    'a click on a checkbox': (w) => w.clickAt(w.check('r1', 'checkbox')),
    'a click on a record\'s number': (w) => w.clickAt(w.rowHeading('r1')),
    'a click on a heading': (w) => w.clickAt(w.heading('text')),
    'a click on a heading\'s menu': (w) => w.clickAt(w.border('text') - const Offset(11, 0)),
    'a drag of a heading\'s border': (w) => w.drag(w.border('text'), w.border('text') + const Offset(50, 0)),
    'a drag of a record': (w) => w.drag(w.rowHeading('r1'), w.rowHeading('r3') + const Offset(0, 12)),
    'a right click on another record': (w) => w.clickAt(w.place('r1', 'text'), buttons: kSecondaryButton),
    'the row that adds a record': (w) =>
        w.clickAt(w.t.getCenter(find.byKey(const ValueKey('collection-add-record')))),
    'the button that adds a field': (w) =>
        w.clickAt(w.t.getCenter(find.byKey(const ValueKey('collection-add-field')))),
    'another view\'s tab': (w) => w.clickAt(w.t.getCenter(find.text('Other'))),
  };
  for (final MapEntry(key: what, value: act) in global.entries) {
    testWidgets(what, (t) async {
      final (w, before) = await open(t);
      await act(w);
      await t.pumpAndSettle();
      expect(w.editor.view!.id, 'v');
      expectOnlyRecovered(w, before);
    });
  }

  testWidgets('a right click opens the menu again once nothing waits', (t) async {
    final (w, _) = await open(t);
    await w.click('r1', 'text');
    await w.clickAt(w.place('r1', 'text'), buttons: kSecondaryButton);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('context-menu')), findsOneWidget);
    expect(w.active, 'r1.text');
  });

  testWidgets('a double click on another view\'s tab renames neither', (t) async {
    final (w, before) = await open(t);
    final at = t.getCenter(find.text('Other'));
    await t.tapAt(at, kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 60));
    await t.tapAt(at, kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expectOnlyRecovered(w, before);
  });

  testWidgets('a touch tap on a checkbox', (t) async {
    final (w, before) = await open(t, touch: true);
    await t.tapAt(w.check('r1', 'checkbox'));
    await t.pumpAndSettle();
    expectOnlyRecovered(w, before);
  });

  testWidgets('a screen reader\'s tap on another cell', (t) async {
    final handle = t.ensureSemantics();
    final (w, before) = await open(t);
    t.semantics.performAction(find.semantics.byLabel('The text, record 1, Jigsaw'), SemanticsAction.tap);
    await t.pumpAndSettle();
    expectOnlyRecovered(w, before);
    handle.dispose();
  });

  testWidgets('the calendar and a picked choice only write', (t) async {
    final w = CollectionWorld(t, small);
    await w.pump();
    await w.click('r2', 'choice');
    await w.key(LogicalKeyboardKey.f2);
    w.outsideEdit((c) => c.commitText('r2', 'choice', 'Lamp'));
    await t.pump();
    final before = w.saved;
    await w.key(LogicalKeyboardKey.arrowDown);
    await w.enter();
    expect(w.saved.withRecords(w.saved.records.sublist(0, 3)), before);
    expect((w.cell(w.order.last, 'choice'), w.editor.activeRecord), ('Saw', w.order.last));
    await w.key(LogicalKeyboardKey.arrowUp);
    expect(w.editor.activeRecord, 'r3', reason: 'the records have the keyboard');
  });
}
