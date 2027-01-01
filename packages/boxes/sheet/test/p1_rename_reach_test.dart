// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A sheet's rename that is out of sight, or left by other means than its field:
// it never keeps the keys from the cells.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_box_sheet/src/ui/sheet_tabs.dart';

import 'model_test_support.dart';
import 'sheet_ui_support.dart';

String name(int i) => 'A long name for sheet number $i';

SheetData sheets([Iterable<int>? of]) => boxOf([
  for (final i in of ?? List.generate(20, (i) => i))
    sheetJson([
      ['old'],
    ], name: name(i)),
]);

Future<SheetWorld> world(WidgetTester t, {Size size = const Size(640, 360)}) async {
  final w = SheetWorld(t, sheets(), size: size);
  await w.pump();
  await w.click('A1');
  return w;
}

Finder get tabs => find.ancestor(of: find.byKey(const ValueKey('sheet-add')), matching: find.byType(Row)).first;

ScrollPosition tabScroll(WidgetTester t) {
  final list = find.descendant(of: tabs, matching: find.byType(Scrollable)).first;
  return t.state<ScrollableState>(list).position;
}

Future<void> scrollToEnd(WidgetTester t) async {
  tabScroll(t).jumpTo(tabScroll(t).maxScrollExtent);
  await t.pumpAndSettle();
}

Future<void> rename(SheetWorld w) async {
  w.commands[SheetTool.renameSheet.id]!.run();
  await w.t.pumpAndSettle();
}

/// The name's field is in view and has the keyboard.
void expectNaming(SheetWorld w) {
  final t = w.t, field = find.byKey(sheetNameFieldKey);
  expect(field, findsOneWidget);
  expect(t.widget<TextField>(field).focusNode!.hasPrimaryFocus, isTrue);
  final view = t.getRect(find.descendant(of: tabs, matching: find.byType(Scrollable)).first);
  final at = t.getRect(field);
  expect(view.inflate(0.5).contains(at.topLeft) && view.inflate(0.5).contains(at.bottomRight), isTrue, reason: '$at in $view');
}

/// Types `100` and Enter into the cells.
Future<void> enter100(SheetWorld w) async {
  for (final c in '100'.split('')) {
    await w.t.sendKeyEvent(LogicalKeyboardKey.keyA, character: c);
  }
  await w.t.pump();
  await w.t.testTextInput.receiveAction(TextInputAction.done);
  await w.key(LogicalKeyboardKey.enter);
  await w.t.pumpAndSettle();
}

void main() {
  testWidgets('rename with the shown tab scrolled out of view, then work in a cell', (t) async {
    final w = await world(t);
    await scrollToEnd(t);
    await rename(w);
    expectNaming(w);
    await w.click('A1');
    expect(find.byKey(sheetNameFieldKey), findsNothing);
    await enter100(w);
    expect(w.saved.sheets.first.name, name(0));
    expect(w.cell('A1'), '100');
  });

  testWidgets('a narrow box with long names shows the field', (t) async {
    final w = await world(t, size: const Size(220, 300));
    await scrollToEnd(t);
    await rename(w);
    expectNaming(w);
  });

  testWidgets('from the context menu', (t) async {
    final w = await world(t);
    await scrollToEnd(t);
    await w.clickAt(w.place('A1'), buttons: kSecondaryMouseButton);
    await t.pumpAndSettle();
    await t.ensureVisible(find.text(SheetTool.renameSheet.label));
    await t.pumpAndSettle();
    await t.tap(find.text(SheetTool.renameSheet.label));
    await t.pumpAndSettle();
    expectNaming(w);
  });

  testWidgets('by a double click on a tab, and another tab ends it', (t) async {
    final w = await world(t);
    final tab = find.byKey(const ValueKey('sheet-tab-1'));
    await t.tap(tab, kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 60));
    await t.tap(tab, kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expectNaming(w);
    await t.enterText(find.byKey(sheetNameFieldKey), 'Tools');
    await t.tap(find.byKey(const ValueKey('sheet-tab-0')), kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(find.byKey(sheetNameFieldKey), findsNothing);
    expect(w.saved.sheets[1].name, 'Tools');
  });

  testWidgets('in Focus view', (t) async {
    final w = await world(t);
    expect(w.c.enterFocusView(w.id), isTrue);
    await t.pumpAndSettle();
    await scrollToEnd(t);
    await rename(w);
    expectNaming(w);
    await w.click('A1');
    expect(find.byKey(sheetNameFieldKey), findsNothing);
  });

  testWidgets('a press in the grid before the field has the keyboard ends it', (t) async {
    final w = await world(t);
    w.commands[SheetTool.renameSheet.id]!.run();
    await t.tapAt(w.place('B2'), kind: PointerDeviceKind.mouse);
    await enter100(w);
    expect(w.saved.sheets.first.name, name(0));
    expect(w.cell('B2'), '100');
  });

  testWidgets('leaving the box ends it and writes the name', (t) async {
    final w = await world(t);
    await rename(w);
    await t.enterText(find.byKey(sheetNameFieldKey), 'Tools');
    await t.tap(find.byKey(outsideKey), kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(find.byKey(sheetNameFieldKey), findsNothing);
    expect(w.saved.sheets.first.name, 'Tools');
  });

  testWidgets('a field that never gets the keyboard: the rename ends after a few frames', (t) async {
    final w = await world(t);
    w.commands[SheetTool.renameSheet.id]!.run();
    // Runs once the field is built, before it asks for the keyboard.
    t.binding.addPostFrameCallback((_) {
      t.widget<TextField>(find.byKey(sheetNameFieldKey)).focusNode!.canRequestFocus = false;
    });
    await t.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'x');
    for (var i = 0; i < 8; i++) {
      await t.pump();
    }
    expect(find.byKey(sheetNameFieldKey), findsNothing);
    expect(w.saved.sheets.first.name, 'x');
    await enter100(w);
    expect(w.cell('A1'), '100');
  });

  testWidgets('the renamed sheet deleted by sync', (t) async {
    final w = await world(t);
    await scrollToEnd(t);
    await rename(w);
    w.outside(sheets(List.generate(19, (i) => i + 1)));
    await t.pumpAndSettle();
    expect(find.byKey(sheetNameFieldKey), findsNothing);
    await w.click('A1');
    await enter100(w);
    expect(w.saved.sheets.first.name, name(1));
    expect(w.cell('A1'), '100');
  });

  testWidgets('the renamed sheet deleted by sync before the field has the keyboard', (t) async {
    final w = await world(t);
    w.commands[SheetTool.renameSheet.id]!.run();
    w.outside(sheets(List.generate(19, (i) => i + 1)));
    await t.pumpAndSettle();
    expect(find.byKey(sheetNameFieldKey), findsNothing);
    await enter100(w);
    expect(w.saved.sheets.first.name, name(1));
  });

  testWidgets('another sheet deleted by sync leaves the rename open and in view', (t) async {
    final w = await world(t);
    await t.tap(find.byKey(const ValueKey('sheet-tab-2')), kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle(const Duration(milliseconds: 400));
    await rename(w);
    await t.enterText(find.byKey(sheetNameFieldKey), 'Tools');
    w.outside(sheets([1, 2, 3]));
    await t.pumpAndSettle();
    expectNaming(w);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(w.saved.sheets[1].name, 'Tools');
  });
}
