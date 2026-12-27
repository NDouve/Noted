// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The grid as a view: calculation, limits, read-only, semantics, and what a
// frame, a keystroke and a commit cost at the cap.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_box_sheet/src/model/sheet_rows.dart';
import 'package:noted_box_sheet/src/ui/sheet_calculator.dart';
import 'package:noted_box_sheet/src/ui/sheet_painter.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'model_test_support.dart';
import 'sheet_ui_support.dart';

/// 50,000 rows of a number and half as many formulas of their own row.
SheetData full() => box([
  for (var row = 0; row < 50000; row++)
    [
      row,
      if (row.isEven) {'f': '=A${row + 1}*2'} else 1,
    ],
]);

/// Formulas over the work limit.
SheetData heavy() => box([
  for (var row = 0; row < 12000; row++)
    [
      1,
      {'f': '=SUM(A1:A12000)+SUMIF(A1:A12000,1)'},
    ],
]);

void main() {
  group('calculation', () {
    testWidgets('of a large box runs in slices; the cells show … until it is done', (t) async {
      final w = SheetWorld(t, full());
      await w.pump();
      expect(w.state.calculator!.isRunning, isTrue);
      expect(w.shown('B1'), '…');
      expect(w.shown('A2'), '1');
      // The text of a copy would have the … too.
      await t.tapAt(w.place('B1'), kind: PointerDeviceKind.mouse);
      await t.pump();
      await t.pump();
      expect(w.state.calculator!.isRunning, isTrue);
      final before = w.json;
      for (final tool in [SheetTool.copyCells, SheetTool.cut]) {
        w.commands[tool.id]!.run();
        await t.pump();
        expect((w.clipboard, w.json == before), (null, true));
        expect(find.text("These cells can't be copied: their formulas have no results."), findsOneWidget);
      }
      await t.pump(const Duration(seconds: 1));
      for (var i = 0; i < 100 && w.state.calculator!.isRunning; i++) {
        await t.pump(const Duration(milliseconds: 10));
      }
      expect(w.shown('B3'), '4');
    });

    test('a newer load cancels the one that runs, and only what changed is evaluated', () async {
      final data = full();
      var told = 0;
      final calculator = SheetCalculator(clock: DateTime.now, onChanged: () => told++);
      addTearDown(calculator.dispose);
      calculator.load(data);
      final edited = changed(SheetCommands(data).commitText(at(data, 'A1'), '7')).data;
      calculator.load(edited);
      expect(calculator.cancelled, 1);
      expect(calculator.results, isNull);
      while (calculator.isRunning) {
        await Future<void>.delayed(Duration.zero);
      }
      expect((told, calculator.evaluated), (1, 25000));
      final again = changed(SheetCommands(edited).commitText(at(data, 'A1'), '8')).data;
      calculator.load(again);
      while (calculator.isRunning) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(calculator.evaluated, 1);
      expect(calculator.results!.valueAt(0, 0, 1), const NumberValue(16));
    });

    testWidgets('over the limit: … stays and the strip says so', (t) async {
      final w = SheetWorld(t, heavy());
      await w.pump();
      for (var i = 0; i < 3000 && w.state.calculator!.isRunning; i++) {
        await t.pump(const Duration(milliseconds: 1));
      }
      expect(w.shown('B1'), '…');
      expect(find.text(sheetOverLimitNotice), findsOneWidget);
      await w.click('B1');
      await w.run(SheetTool.copyCells.id);
      expect(w.clipboard, isNull);
      expect(w.state.notice, contains("can't be copied"));
      await w.click('A1');
      await w.run(SheetTool.copyCells.id);
      expect(w.clipboard, isNotNull, reason: 'no formula is in it');
    });

    testWidgets('Recalculate reads the time again; undo recalculates', (t) async {
      var now = DateTime(2024, 2, 29);
      final w = SheetWorld(
        t,
        box([
          [
            {'f': '=TODAY()'},
            1,
            {'f': '=B1+1'},
          ],
        ]),
        clock: () => now,
      );
      await w.pump();
      await w.click('B1');
      expect(w.shown('A1'), '2024-02-29');
      now = DateTime(2024, 3, 1);
      await w.run(SheetTool.recalculate.id);
      expect(w.shown('A1'), '2024-03-01');
      await w.type('5');
      await w.key(LogicalKeyboardKey.enter);
      expect(w.shown('C1'), '6');
      w.c.undo();
      await t.pump();
      await t.pump();
      expect(w.shown('C1'), '2');
    });
  });

  testWidgets('at the cap: what a frame, a scroll, a keystroke and a commit cost', (t) async {
    final w = SheetWorld(t, full());
    await w.pump();
    for (var i = 0; i < 400 && w.state.calculator!.isRunning; i++) {
      await t.pump(const Duration(milliseconds: 10));
    }
    await w.click('A3');
    final window = w.state.window;
    final visible = (window.lastRow - window.firstRow + 1) * 2;
    expect(SheetGridPainter.painted, lessThanOrEqualTo(visible));
    expect(SheetGridPainter.painted, greaterThan(20));

    // One row further: at most its two cells and its number are new.
    final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(w.place('A3'));
    await t.sendEventToBinding(mouse.scroll(const Offset(0, 24000)));
    await t.pump();
    var layouts = CellTexts.layouts;
    await t.sendEventToBinding(mouse.scroll(const Offset(0, 24)));
    await t.pump();
    expect(CellTexts.layouts - layouts, inInclusiveRange(1, 3));
    layouts = CellTexts.layouts;
    await t.sendEventToBinding(mouse.scroll(const Offset(0, -24)));
    await t.pump();
    expect(CellTexts.layouts - layouts, 0, reason: 'kept');

    // Far away and all the way through: the cache keeps its bound.
    for (var i = 0; i < 100; i++) {
      await t.sendEventToBinding(mouse.scroll(const Offset(0, 800)));
      await t.pump();
    }
    expect(w.state.texts.length, lessThanOrEqualTo(CellTexts.limit));
    await w.key(LogicalKeyboardKey.home, ctrl: true);

    await w.type('1');
    final before = (w.codec.encodes, w.codec.decodes, w.state.calculator!.started, RowChunk.built);
    for (final text in ['12', '123', '1234']) {
      await t.enterText(find.byKey(sheetCellEditorKey), text);
      await t.pump();
    }
    expect((w.codec.encodes, w.codec.decodes, w.state.calculator!.started, RowChunk.built), before);

    final (encodes, decodes, built) = (w.codec.encodes, w.codec.decodes, RowChunk.built);
    w.c.commitOpenEditors();
    final copied = RowChunk.built - built;
    await t.pump();
    await t.pump();
    expect(w.codec.encodes - encodes, 1);
    expect(w.codec.decodes - decodes, lessThanOrEqualTo(2));
    expect(copied, 1);
    for (var i = 0; i < 400 && w.state.calculator!.isRunning; i++) {
      await t.pump(const Duration(milliseconds: 10));
    }
    expect(w.state.calculator!.evaluated, 1);
    expect(w.shown('B1'), '2468');
  });

  testWidgets('a number too wide shows #, a text is cut, a line break is a space', (t) async {
    final w = SheetWorld(
      t,
      box(
        [
          [123456789012, 'one\ntwo', 5],
        ],
        more: {
          'cols': {'0': 40},
        },
      ),
    );
    await w.pump();
    expect(w.state.window.geometry.width(0), 40);
    expect(w.state.texts.length, greaterThan(0));
    expect(w.state.texts.holds('one two'), isTrue);
    expect(w.state.texts.holds('123456789012'), isTrue);
    expect(w.state.texts.holds('#'), isTrue);
  });

  testWidgets('offscreen, for a picture: the first frame has the results, of the sheet that shows', (t) async {
    final data = full();
    final module = SheetModule(clock: () => DateTime(2024));
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => module.hostBuild(
            context,
            BoxBinding(
              boxId: 'b',
              data: data,
              bounds: const Rect.fromLTWH(0, 0, 640, 360),
              readOnly: true,
              autoHeight: false,
              autofocus: false,
              commit: (_) {},
              requestBounds: (_) {},
              offscreen: true,
            ),
          ),
        ),
      ),
    );
    final state = t.state<SheetBoxViewState>(find.byType(SheetBoxView));
    expect(state.calculator, isNull, reason: 'nothing runs on after the picture');
    expect(state.texts.holds('16'), isTrue);
    expect(state.texts.holds('…'), isFalse);
    expect(module.active.target, isNull);
  });

  testWidgets('read-only: no selection, no field, but it scrolls and shows its sheets', (t) async {
    final w = SheetWorld(
      t,
      boxOf([
        sheetJson([
          for (var row = 0; row < 40; row++) [row],
        ]),
        sheetJson([
          ['second'],
        ], name: 'Other'),
      ]),
    );
    w.c.readOnly = true;
    await w.pump();
    await w.click('A2');
    await w.key(LogicalKeyboardKey.keyA, character: 'a');
    expect(find.byType(TextField), findsOneWidget, reason: 'only the one beside the canvas');
    final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(w.place('A2'));
    await t.sendEventToBinding(mouse.scroll(const Offset(0, 48)));
    await t.pump();
    expect(w.state.window.scroll.dy, 48);
    await t.tap(find.byKey(const ValueKey('sheet-tab-1')), kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 400));
    expect(w.state.sheet, 1);
    expect(find.byKey(const ValueKey('sheet-add')), findsNothing);
  });

  testWidgets('semantics: a node for each visible cell; a tap by assistive technology selects', (t) async {
    final handle = t.ensureSemantics();
    final w = SheetWorld(
      t,
      box([
        ['x', 12.5],
        [null, true],
      ]),
    );
    await w.pump();
    expect(find.semantics.byLabel('B1, 12.5'), findsOne);
    expect(find.semantics.byLabel('A2, blank'), findsOne);
    expect(find.semantics.byLabel('A60, blank'), findsNothing);
    t.semantics.tap(find.semantics.byLabel('B2, TRUE'));
    await t.pump();
    await t.pump();
    expect(w.selected, 'B2');
    expect(find.semantics.byLabel('B2, TRUE').evaluate().single, isSemantics(isSelected: true));
    await w.key(LogicalKeyboardKey.arrowUp);
    expect(t.takeAnnouncements().map((a) => a.message), contains('B1, 12.5, selected'));
    handle.dispose();
  });
}
