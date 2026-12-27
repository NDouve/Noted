// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A number the editor shows with more than 15 digits stays a number when it is
// edited; as many digits typed anew, or without a point or an exponent, are text.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';

import 'model_test_support.dart';
import 'sheet_ui_support.dart';

const String long = '33.333333333333336';

/// A1 holds [value], A2 a text, B1 the sum of A1 and 1.
SheetData dataWith(double value) => box([
  [
    value,
    {'f': '=SUM(A1,1)'},
  ],
  ['text'],
]);

void main() {
  final bar = find.byKey(sheetFormulaFieldKey);
  CellContent? content(SheetWorld w, String name) => w.saved.cell(at(w.saved, name))?.content;

  Future<SheetWorld> open(WidgetTester t, [double value = 100 / 3]) async {
    final w = SheetWorld(t, dataWith(value));
    await w.pump();
    await w.click('A1');
    return w;
  }

  testWidgets('F2 and a changed digit: a number, which SUM counts', (t) async {
    final w = await open(t);
    await w.key(LogicalKeyboardKey.f2);
    expect(w.draftText, long);
    await t.enterText(find.byKey(sheetCellEditorKey), '4${long.substring(1)}');
    await w.key(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(content(w, 'A1'), const NumberValue(43.333333333333336));
    expect(w.shown('B1'), '44.3333333333333');
  });

  testWidgets('the same in the formula bar', (t) async {
    final w = await open(t);
    await t.tap(bar, kind: PointerDeviceKind.mouse);
    await t.pump();
    await t.enterText(bar, '4${long.substring(1)}');
    await w.key(LogicalKeyboardKey.enter);
    expect(content(w, 'A1'), const NumberValue(43.333333333333336));
  });

  testWidgets('the same when the box is taken away with the editor open', (t) async {
    final w = await open(t);
    await w.key(LogicalKeyboardKey.f2);
    await t.enterText(find.byKey(sheetCellEditorKey), '4${long.substring(1)}');
    await t.pumpWidget(const SizedBox());
    await t.pump();
    expect(content(w, 'A1'), const NumberValue(43.333333333333336));
  });

  testWidgets('opened and left, it keeps every digit and nothing is written', (t) async {
    final w = await open(t);
    final before = w.json;
    await w.key(LogicalKeyboardKey.f2);
    await w.key(LogicalKeyboardKey.enter);
    await w.click('A1');
    await t.tap(bar, kind: PointerDeviceKind.mouse);
    await t.pump();
    await w.click('A2');
    expect((w.json, w.c.canUndo), (before, false));
  });

  testWidgets('a long number typed over it, over a text or in an empty cell is text', (t) async {
    final w = await open(t);
    const account = '1234567890123456';
    for (final cell in ['A1', 'A2', 'A3']) {
      await w.click(cell);
      await w.type(account);
      // F2 only gives the arrows to the caret: the text is as new as before.
      await w.key(LogicalKeyboardKey.f2);
      await w.key(LogicalKeyboardKey.enter);
      expect(content(w, cell), const TextValue(account), reason: cell);
    }
  });

  testWidgets('a whole number of 17 digits entered over it with F2 or in the bar is text, digit for digit', (t) async {
    const account = '12345678901234567';
    final w = await open(t);
    await w.key(LogicalKeyboardKey.f2);
    await t.enterText(find.byKey(sheetCellEditorKey), account);
    await w.key(LogicalKeyboardKey.enter);
    final byF2 = content(w, 'A1');
    w.c.undo();
    await t.pump();
    expect(content(w, 'A1'), const NumberValue(100 / 3));
    await w.click('A1');
    await t.tap(bar, kind: PointerDeviceKind.mouse);
    await t.pump();
    await t.enterText(bar, account);
    await w.key(LogicalKeyboardKey.enter);
    expect((byF2, content(w, 'A1')), (const TextValue(account), const TextValue(account)));
  });

  testWidgets('a long number in the bar over a short number is text', (t) async {
    final w = await open(t, 12);
    await t.tap(bar, kind: PointerDeviceKind.mouse);
    await t.pump();
    await t.enterText(bar, '1234567890123456');
    await w.key(LogicalKeyboardKey.enter);
    expect(content(w, 'A1'), const TextValue('1234567890123456'));
  });

  test('what an edit of a long number gives', () {
    for (final (value, text, wanted) in <(double, String, CellContent)>[
      (1 / 3, '10.3333333333333333', const NumberValue(10.3333333333333333)),
      (1 / 3, '-0.3333333333333333', const NumberValue(-1 / 3)),
      (1234567890123456, '2234567890123456', const TextValue('2234567890123456')),
      (100 / 3, '12,345,678,901,234,567', const TextValue('12,345,678,901,234,567')),
      (1.2345678901234567e-7, '1.2345678901234567e-8', const NumberValue(1.2345678901234567e-8)),
      (100 / 3, '33.3', const NumberValue(33.3)),
      (100 / 3, "'$long", const TextValue(long)),
      (100 / 3, '0$long', const TextValue('0$long')),
      (100 / 3, '$long kg', const TextValue('$long kg')),
    ]) {
      final data = dataWith(value);
      final draft = SheetDraft.begin(data, at(data, 'A1'));
      final after = changed(draft.commitDraft(SheetCommands(data), text)).data;
      expect(after.cell(at(after, 'A1'))!.content, wanted, reason: '$value -> $text');
    }
  });
}
