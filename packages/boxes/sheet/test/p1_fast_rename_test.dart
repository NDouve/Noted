// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/src/ui/sheet_tabs.dart';
import 'package:noted_box_sheet/src/ui/sheet_tools.dart';

import 'model_test_support.dart';
import 'sheet_ui_support.dart';

/// Keys that arrive before the name's field has the keyboard: none of the sends
/// here pumps, so the grid still has it.
extension on WidgetTester {
  Future<void> send(LogicalKeyboardKey key, [String? character]) => sendKeyEvent(key, character: character);

  Future<void> typeFast(String text) async {
    for (final character in text.split('')) {
      await send(LogicalKeyboardKey.keyA, character);
    }
  }
}

/// A cell with `old`, selected, and the shown sheet's name opened to be changed.
Future<SheetWorld> renaming(WidgetTester t) async {
  final w = SheetWorld(
    t,
    box([
      ['old'],
    ]),
  );
  await w.pump();
  await w.click('A1');
  w.commands[SheetTool.renameSheet.id]!.run();
  return w;
}

Future<void> settle(WidgetTester t) async {
  await t.pump();
  await t.pump();
}

TextEditingController nameOf(WidgetTester t) => t.widget<TextField>(find.byKey(sheetNameFieldKey)).controller!;

void main() {
  testWidgets(
    'a name typed before the next frame goes to the name',
    variant: const TargetPlatformVariant({TargetPlatform.windows, TargetPlatform.android}),
    (t) async {
      final w = await renaming(t);
      await t.typeFast('Tools');
      await settle(t);
      expect(find.byKey(sheetCellEditorKey), findsNothing);
      expect(nameOf(t).text, 'Tools');
      expect(nameOf(t).selection, const TextSelection.collapsed(offset: 5));
      await t.testTextInput.receiveAction(TextInputAction.done);
      await settle(t);
      expect(w.saved.sheets.first.name, 'Tools');
      expect(w.cell('A1'), 'old');
    },
  );

  for (final key in [LogicalKeyboardKey.backspace, LogicalKeyboardKey.delete]) {
    testWidgets('${key.keyLabel} at once empties the name, not the cell', (t) async {
      final w = await renaming(t);
      await t.send(key);
      await settle(t);
      expect(w.cell('A1'), 'old');
      expect(nameOf(t).text, '');
    });
  }

  testWidgets('a paste at once goes in the name, on one line, before Enter', (t) async {
    final w = await renaming(t);
    w.clipboard = 'To\nols';
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.send(LogicalKeyboardKey.keyV);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.send(LogicalKeyboardKey.enter);
    await settle(t);
    expect((w.saved.sheets.first.name, w.cell('A1')), ('Tools', 'old'));
  });

  testWidgets('a name typed and entered at once is written', (t) async {
    final w = await renaming(t);
    await t.typeFast('Toolz');
    await t.send(LogicalKeyboardKey.backspace);
    await t.typeFast('s');
    await t.send(LogicalKeyboardKey.enter);
    await settle(t);
    expect(w.saved.sheets.first.name, 'Tools');
    expect(find.byKey(sheetNameFieldKey), findsNothing);
    expect(w.cell('A1'), 'old');
    expect(w.selected, 'A1');
  });

  testWidgets('Escape at once keeps the name and the cell', (t) async {
    final w = await renaming(t);
    final old = w.saved.sheets.first.name;
    await t.typeFast('x');
    await t.send(LogicalKeyboardKey.escape);
    await settle(t);
    expect(find.byKey(sheetNameFieldKey), findsNothing);
    expect(w.saved.sheets.first.name, old);
    expect(w.cell('A1'), 'old');
    await w.key(LogicalKeyboardKey.arrowDown);
    expect(w.selected, 'A2');
  });

  testWidgets('a paste that answers after the name was closed and opened again does nothing', (t) async {
    final w = await renaming(t);
    w.clipboard = 'Late';
    final answer = w.clipboardReadWait = Completer<void>();
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.send(LogicalKeyboardKey.keyV);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t);
    w.c.commitOpenEditors();
    await settle(t);
    w.commands[SheetTool.renameSheet.id]!.run();
    await settle(t);
    final name = nameOf(t).text;
    answer.complete();
    await settle(t);
    expect(nameOf(t).text, name);
  });
}
