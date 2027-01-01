// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The commands, the clipboard, the tabs, and where the commands are shown.

import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'model_test_support.dart';
import 'sheet_ui_support.dart';

final SheetData table = box([
  ['name', 'n', 'twice'],
  [
    'b',
    2,
    {'f': '=B2*2'},
  ],
  [
    'a',
    1,
    {'f': '=B3*2'},
  ],
  [
    'c',
    3,
    {'f': '=B4*2'},
  ],
]);

void main() {
  Future<SheetWorld> open(WidgetTester t, {SheetData? data, String cell = 'B2'}) async {
    final w = SheetWorld(t, data ?? table);
    await w.pump();
    await w.click(cell);
    return w;
  }

  /// Runs [tool], checks that it is one undo step, and leaves it done.
  Future<void> oneStep(SheetWorld w, SheetTool tool, void Function() check) async {
    final before = w.json;
    await w.run(tool.id);
    check();
    w.c.undo();
    await w.t.pump();
    expect(w.json, before);
    expect(w.c.canUndo, isFalse, reason: 'one step');
    w.c.redo();
    await w.t.pump();
    check();
  }

  testWidgets('bold, alignment, formats and decimals', (t) async {
    final w = await open(t);
    await oneStep(w, SheetTool.bold, () => expect(cellOf(w.saved, 'B2')!.style!.bold, isTrue));
    expect(w.commands[SheetTool.bold.id]!.checked, isTrue);
    await w.key(LogicalKeyboardKey.keyB, ctrl: true);
    expect(cellOf(w.saved, 'B2')!.style, isNull);
    await w.run(SheetTool.alignCenter.id);
    expect(cellOf(w.saved, 'B2')!.style!.alignment, SheetAlignment.center);
    await w.run(SheetTool.alignCenter.id);
    expect(cellOf(w.saved, 'B2')!.style, isNull);
    await w.run(SheetTool.formatEuro.id);
    expect(w.shown('B2'), '€2.00');
    expect(w.commands[SheetTool.formatEuro.id]!.checked, isTrue);
    expect(w.commands[SheetTool.formatDollar.id]!.checked, isFalse);
    await w.run(SheetTool.moreDecimals.id);
    expect(w.shown('B2'), '€2.000');
    await w.run(SheetTool.formatGeneral.id);
    expect(w.enabled(SheetTool.fewerDecimals.id), isFalse);
    await w.run(SheetTool.moreDecimals.id);
    expect(w.shown('B2'), '2.0');
  });

  testWidgets('header row, rows and columns', (t) async {
    final w = await open(t);
    await oneStep(w, SheetTool.headerRow, () => expect(w.saved.sheets.single.header, isTrue));
    await w.click('B3');
    await w.key(LogicalKeyboardKey.arrowDown, shift: true);
    await w.run(SheetTool.insertRows.id);
    expect((w.cell('B3'), w.cell('B5'), w.cell('C5')), ('', '1', '=B5*2'));
    await w.run(SheetTool.deleteRows.id);
    expect(w.cell('C3'), '=B3*2');
    await w.run(SheetTool.insertColumns.id);
    expect((w.cell('B3'), w.cell('D3')), ('', '=C3*2'));
    await w.run(SheetTool.deleteColumns.id);
    expect(w.cell('C3'), '=B3*2');
  });

  testWidgets('fill down and right, with the cells before a single row or column', (t) async {
    final w = await open(t, cell: 'C2');
    await w.key(LogicalKeyboardKey.arrowDown, shift: true);
    await w.key(LogicalKeyboardKey.arrowDown, shift: true);
    await w.key(LogicalKeyboardKey.arrowDown, shift: true);
    await oneStep(w, SheetTool.fillDown, () => expect((w.cell('C5'), w.shown('C5')), ('=B5*2', '0')));
    await w.click('D2');
    await w.key(LogicalKeyboardKey.keyR, ctrl: true);
    expect((w.cell('D2'), w.shown('D2')), ('=C2*2', '8'));
    await w.click('A5');
    await w.key(LogicalKeyboardKey.keyD, ctrl: true);
    expect(w.cell('A5'), 'c');
    await w.click('A1');
    expect((w.enabled(SheetTool.fillDown.id), w.enabled(SheetTool.fillRight.id)), (false, false));
  });

  testWidgets('sort: everything under the header by the active column, or the selection', (t) async {
    final w = await open(t);
    await w.run(SheetTool.headerRow.id);
    w.c.commitOpenEditors();
    await w.run(SheetTool.sortDescending.id);
    expect(
      [
        for (final row in [1, 2, 3, 4]) w.cell('A$row'),
      ],
      ['name', 'c', 'b', 'a'],
    );
    expect(w.cell('C2'), '=B2*2');
    await w.click('A3');
    await w.key(LogicalKeyboardKey.arrowDown, shift: true);
    await w.run(SheetTool.sortAscending.id);
    expect(
      [
        for (final row in [1, 2, 3, 4]) w.cell('A$row'),
      ],
      ['name', 'c', 'a', 'b'],
    );
    expect(w.cell('B3'), '2', reason: 'only the selected cells move');
    w.c.undo();
    await t.pump();
    expect(w.cell('A3'), 'b');
  });

  testWidgets('sheets: add, rename in the tab, move, delete, and each keeps its place', (t) async {
    final w = await open(t);
    await w.run(SheetTool.addSheet.id);
    expect((w.saved.sheets.length, w.state.sheet), (2, 1));
    await w.run(SheetTool.renameSheet.id);
    await t.pump();
    await t.enterText(find.byKey(const ValueKey('sheet-name-field')), 'Costs');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(w.saved.sheets[1].name, 'Costs');
    await w.run(SheetTool.renameSheet.id);
    await t.pump();
    await t.enterText(find.byKey(const ValueKey('sheet-name-field')), 'main');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(find.text('Another sheet has that name.'), findsOneWidget);
    await w.run(SheetTool.moveSheetLeft.id);
    expect((w.saved.sheets.first.name, w.state.sheet), ('Costs', 0));
    expect(w.enabled(SheetTool.moveSheetLeft.id), isFalse);
    await t.tap(find.byKey(const ValueKey('sheet-tab-1')), kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 400));
    expect((w.state.sheet, w.selected), (1, 'B2'));
    await w.run(SheetTool.deleteSheet.id);
    expect(w.saved.sheets.single.name, 'Costs');
    expect(w.enabled(SheetTool.deleteSheet.id), isFalse);
    w.c.undo();
    await t.pump();
    expect(w.saved.sheets.length, 2);
  });

  group('the CSV is of the sheet that shows,', () {
    final three = boxOf([
      for (final name in ['A', 'B', 'C'])
        sheetJson([
          ['in $name'],
        ], name: name),
    ]);

    Future<String> csvOf(WidgetTester t, SheetWorld w) async {
      final file = await t.runAsync(() => w.module.export(w.saved, ExportFormat.csv, const ExportContext(size: Size(640, 360))));
      return utf8.decode(file!.bytes);
    }

    Future<void> expectCsv(WidgetTester t, SheetWorld w, String name) async {
      expect(w.saved.sheets[w.state.sheet].name, name);
      expect(await csvOf(t, w), contains('in $name'));
    }

    Future<SheetWorld> showing(WidgetTester t, String name) async {
      final w = SheetWorld(t, three);
      await w.pump();
      await w.click('A1');
      await t.tap(find.byKey(ValueKey('sheet-tab-${'ABC'.indexOf(name)}')), kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 400));
      await expectCsv(t, w, name);
      return w;
    }

    SheetData edit(SheetData data, SheetOutcome Function(SheetCommands c) change) =>
        changed(change(SheetCommands(data))).data;

    testWidgets('after it was deleted, and after that is undone', (t) async {
      final w = await showing(t, 'C');
      await w.run(SheetTool.deleteSheet.id);
      await expectCsv(t, w, 'B');
      w.c.undo();
      await t.pump();
      await t.pump();
      await expectCsv(t, w, 'B');
    });

    testWidgets('after undo took it', (t) async {
      final w = await showing(t, 'B');
      await w.run(SheetTool.addSheet.id);
      expect(w.state.sheet, 2, reason: 'the new one');
      w.c.undo();
      await t.pump();
      await t.pump();
      expect(w.saved.sheets, hasLength(3));
      await expectCsv(t, w, 'C');
    });

    testWidgets('after sync took it', (t) async {
      final w = await showing(t, 'C');
      w.outside(edit(three, (c) => c.deleteSheet(2)));
      await t.pump();
      await t.pump();
      await expectCsv(t, w, 'B');
    });

    testWidgets('after it was renamed', (t) async {
      final w = await showing(t, 'C');
      w.outside(edit(three, (c) => c.renameSheet(2, 'Costs')));
      await t.pump();
      expect(w.module.shownSheet(w.saved), 2);
    });

    testWidgets('when it is the first one, never picked, and gets another place', (t) async {
      final w = SheetWorld(t, three);
      await w.pump();
      w.outside(edit(three, (c) => c.moveSheet(0, 2)));
      await t.pump();
      await t.pump();
      await expectCsv(t, w, 'A');
    });

    testWidgets('after it was deleted or sync took it, with no view left', (t) async {
      for (final sync in [false, true]) {
        final w = await showing(t, 'C');
        if (sync) {
          w.outside(edit(three, (c) => c.deleteSheet(2)));
          await t.pump();
          await t.pump();
        } else {
          await w.run(SheetTool.deleteSheet.id);
        }
        await t.pumpWidget(const SizedBox());
        expect(await csvOf(t, w), contains('in B'));
      }
    });

    group('with two imports of one file,', () {
      Future<void> pick(WidgetTester t, SheetWorld w, String id, String name, {int? at}) async {
        w.id = id;
        final view = find.byWidgetPredicate((widget) => widget is SheetBoxView && widget.box.boxId == id);
        final tab = find.byKey(ValueKey('sheet-tab-${at ?? 'ABC'.indexOf(name)}'));
        await t.tap(find.descendant(of: view, matching: tab), kind: PointerDeviceKind.mouse);
        await t.pump(const Duration(milliseconds: 400));
        expect(w.saved.sheets[w.state.sheet].name, name);
      }

      /// A page with both, C shown in the second and then A in the first.
      Future<(SheetWorld, String, String)> both(WidgetTester t) async {
        final w = SheetWorld(t, three, size: const Size(400, 260));
        const codec = SheetCodec();
        final second = commitBox(createBox(codec, const Bounds(480, 20, 400, 260)), codec, three), first = w.id;
        w.c.insertBox(second);
        await w.pump();
        await pick(t, w, second.id, 'C');
        await pick(t, w, first, 'A');
        return (w, first, second.id);
      }

      Future<void> syncTakesC(WidgetTester t, SheetWorld w, String id) async {
        w.id = id;
        w.outside(edit(three, (c) => c.deleteSheet(2)));
        await t.pump();
        await t.pump();
        await expectCsv(t, w, 'B');
      }

      testWidgets('after sync took the one the other box shows', (t) async {
        final (w, first, second) = await both(t);
        await syncTakesC(t, w, second);
        w.id = first;
        await expectCsv(t, w, 'A');
      });

      testWidgets('after that, with no view left', (t) async {
        final (w, first, second) = await both(t);
        await syncTakesC(t, w, second);
        await t.pumpWidget(const SizedBox());
        expect(await csvOf(t, w), contains('in B'));
        w.id = first;
        expect(await csvOf(t, w), contains('in A'));
      });

      testWidgets('after a cell was edited in one of them', (t) async {
        final (w, first, second) = await both(t);
        await w.click('B2');
        await w.type('=1+1');
        await w.key(LogicalKeyboardKey.enter);
        await t.pump(const Duration(seconds: 1));
        expect(w.cell('B2'), '=1+1');
        await pick(t, w, second, 'B');
        w.id = first;
        await expectCsv(t, w, 'A');
        await t.pumpWidget(const SizedBox());
        expect(await csvOf(t, w), contains('in A'));
      });

      testWidgets('when one was never picked', (t) async {
        final w = SheetWorld(t, three, size: const Size(400, 260));
        const codec = SheetCodec();
        final second = commitBox(createBox(codec, const Bounds(480, 20, 400, 260)), codec, three), first = w.id;
        w.c.insertBox(second);
        await w.pump();
        w.id = second.id;
        w.outside(edit(three, (c) => c.renameSheet(2, 'Costs')));
        await t.pump();
        await pick(t, w, second.id, 'B');
        w.id = first;
        await expectCsv(t, w, 'A');
      });

      testWidgets('known limit: with equal data it is the sheet picked last in either, and right once its tab is '
          'clicked in the box', (t) async {
        final (w, first, second) = await both(t);
        w.id = second;
        expect(w.saved.sheets[w.state.sheet].name, 'C');
        expect(await csvOf(t, w), contains('in A'), reason: 'the box can\'t be told from the first');
        await pick(t, w, second, 'C');
        await expectCsv(t, w, 'C');
        await pick(t, w, first, 'A');
        await expectCsv(t, w, 'A');
      });

      testWidgets('known limit: a click on the tab that shows already is enough, also in the active box', (t) async {
        final (w, first, second) = await both(t);
        // Both lose A. The box that isn't active shows another sheet last.
        for (final id in [second, first]) {
          w.id = id;
          w.outside(edit(three, (c) => c.deleteSheet(0)));
          await t.pump();
          await t.pump();
          if (id == second) await pick(t, w, second, 'C', at: 1);
        }
        w.id = second;
        final grid = t.widget<Focus>(find.ancestor(of: w.grid, matching: find.byType(Focus)).first).focusNode!;
        expect(grid.hasFocus, isTrue, reason: 'it is still the active one');
        expect(w.saved.sheets[w.state.sheet].name, 'C');
        expect(await csvOf(t, w), contains('in B'), reason: 'the box can\'t be told from the first');
        await pick(t, w, second, 'C', at: 1);
        await expectCsv(t, w, 'C');
      });
    });
  });

  testWidgets('copy and paste inside brings formulas and styles', (t) async {
    final w = await open(t, cell: 'C2');
    await w.run(SheetTool.bold.id);
    await w.key(LogicalKeyboardKey.keyC, ctrl: true);
    expect(w.clipboard, '4\r\n');
    await w.click('C5');
    await w.key(LogicalKeyboardKey.keyV, ctrl: true);
    expect((w.cell('C5'), cellOf(w.saved, 'C5')!.style!.bold), ('=B5*2', true));
    await w.click('B2');
    await w.key(LogicalKeyboardKey.keyX, ctrl: true);
    expect((w.cell('B2'), w.shown('C2')), ('', '0'));
    await w.key(LogicalKeyboardKey.arrowDown);
    await w.key(LogicalKeyboardKey.keyV, ctrl: true);
    expect(w.cell('B3'), '2');
  });

  testWidgets('a paste of Noted\'s own copy for the same text from elsewhere: one Undo brings all back', (t) async {
    final w = await open(t, cell: 'C2');
    await w.run(SheetTool.bold.id);
    await w.click('B4');
    await w.run(SheetTool.alignRight.id);
    await w.click('C2');
    await w.key(LogicalKeyboardKey.keyC, ctrl: true);
    w.clipboard = '4\n'; // what another program shows as 4
    await w.click('B4');
    final before = w.json;
    await w.key(LogicalKeyboardKey.keyV, ctrl: true);
    expect((w.cell('B4'), cellOf(w.saved, 'B4')!.style!.bold), ('=A4*2', true));
    w.c.undo();
    await t.pump();
    expect(w.json, before);
    expect((w.cell('B4'), cellOf(w.saved, 'B4')!.style!.alignment), ('3', SheetAlignment.right));
  });

  testWidgets('a paste from outside is typed input, and never a formula', (t) async {
    final w = await open(t, cell: 'A6');
    w.clipboard = '5%\t=1+1\n2024-02-29\t"two\nlines"';
    await w.key(LogicalKeyboardKey.keyV, ctrl: true);
    expect(contentAt(w.saved, 'A6'), const NumberValue(0.05).toString());
    expect(cellOf(w.saved, 'B6')!.content, const TextValue('=1+1'));
    expect(w.shown('A7'), '2024-02-29');
    expect(w.cell('B7'), 'two\nlines');
    w.c.undo();
    await t.pump();
    expect(w.saved.sheets.single.usedRows, 4);
  });

  testWidgets('a paste over a cap is refused whole', (t) async {
    final w = await open(t);
    w.clipboard = '1\t${'x' * 32768}';
    final before = w.json;
    await w.key(LogicalKeyboardKey.keyV, ctrl: true);
    expect(w.json, before);
    expect(find.text('A cell holds 32,767 characters.'), findsOneWidget);
  });

  group('the commands', () {
    testWidgets('are off without an active box, and leave the clipboard to a draft\'s field', (t) async {
      final w = SheetWorld(t, table);
      await w.pump();
      expect([
        for (final tool in SheetTool.values)
          if (w.enabled(tool.id)) tool,
      ], isEmpty);
      expect(w.enabled(SheetCommandIds.insert), isTrue);
      await w.click('B2');
      expect(w.enabled(SheetTool.copyCells.id), isTrue);
      await w.type('x');
      expect((w.enabled(SheetTool.copyCells.id), w.enabled(SheetTool.bold.id)), (false, true));
      await w.run(SheetTool.bold.id);
      expect((w.cell('B2'), cellOf(w.saved, 'B2')!.style!.bold), ('x', true));
      w.c.readOnly = true;
      await t.pump();
      await t.pump();
      expect([
        for (final tool in SheetTool.values)
          if (w.enabled(tool.id)) tool,
      ], isEmpty);
      expect(w.enabled(SheetCommandIds.insert), isFalse);
    });

    testWidgets('whole columns can\'t insert rows, whole rows no columns', (t) async {
      final w = await open(t);
      await w.clickAt(w.local(w.state.window.x(1) + 50, 10));
      expect((w.enabled(SheetTool.insertRows.id), w.enabled(SheetTool.insertColumns.id)), (false, true));
      await w.run(SheetTool.bold.id);
      expect(w.saved.sheets.single.storedRows, 4, reason: 'only its used rows get the style');
    });

    testWidgets('are in the one toolbar while a box is active, in the tab that comes then', (t) async {
      final w = SheetWorld(t, table);
      await w.pump(window: const Size(2400, 900), toolbar: tabbedToolbarLayout);
      final tab = find.byKey(CommandToolbar.tabKey('sheet'));
      expect(tab, findsNothing);
      await w.click('B2');
      expect(tab, findsOneWidget);
      final bold = find.byKey(ValueKey(SheetTool.bold.id));
      expect(bold, findsOneWidget);
      await t.tap(bold, kind: PointerDeviceKind.mouse);
      await t.pump();
      await t.pump();
      expect(cellOf(w.saved, 'B2')!.style!.bold, isTrue);
      expect(w.c.editingId, w.id, reason: 'the box keeps the keyboard');
    });

    testWidgets('are in the box\'s context menu, for the cell under the pointer', (t) async {
      final w = await open(t, cell: 'A1');
      await w.clickAt(w.place('B3'), buttons: kSecondaryMouseButton);
      expect(w.selected, 'B3');
      // The toolbar has one too; the menu is over it.
      final row = find.text('Delete rows').last;
      expect(find.text('Delete rows'), findsNWidgets(2));
      await t.ensureVisible(row);
      await t.pump();
      await t.tap(row, kind: PointerDeviceKind.mouse);
      await t.pump();
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(w.cell('A3'), 'c');
    });

    testWidgets('aren\'t in the menu of a box that isn\'t the active one', (t) async {
      final w = SheetWorld(t, table, size: const Size(400, 300));
      final a = w.id;
      final other = commitBox(
        createBox(const SheetCodec(), const Bounds(500, 20, 400, 300)),
        const SheetCodec(),
        boxOf([
          sheetJson([
            for (final name in ['name', 'b', 'a']) [name, 1],
          ]),
          sheetJson([
            ['x'],
          ], name: 'Second'),
        ]),
      );
      w.c.insertBox(other);
      await w.pump();
      await w.click('A1');
      final before = w.json;
      const tools = [
        SheetTool.cut,
        SheetTool.paste,
        SheetTool.deleteRows,
        SheetTool.sortAscending,
        SheetTool.deleteSheet,
      ];
      // The toolbar shows some of them as text too.
      List<int> shown() => [for (final tool in tools) find.text(tool.label).evaluate().length];
      final inToolbar = shown();

      // The strip over the other box, which doesn't make it active.
      w.id = other.id;
      final corner = t.getTopLeft(w.grid);
      await w.clickAt(corner + const Offset(200, -6), buttons: kSecondaryMouseButton);
      expect(find.text('Bring to front'), findsOneWidget, reason: 'the menu is open');
      expect(shown(), inToolbar);
      await w.key(LogicalKeyboardKey.escape);
      await t.pump(const Duration(milliseconds: 400));

      // On its cells, the menu acts on it.
      await w.clickAt(w.place('A2'), buttons: kSecondaryMouseButton);
      expect(shown(), [for (final count in inToolbar) count + 1]);
      final row = find.text('Delete rows').last;
      await t.ensureVisible(row);
      await t.pump();
      await t.tap(row, kind: PointerDeviceKind.mouse);
      await t.pump();
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(w.cell('A2'), 'a');
      w.id = a;
      expect(w.json, before);
    });

    testWidgets('insert puts an empty box in the view and gives it the keyboard', (t) async {
      final w = SheetWorld(t, table);
      await w.pump();
      await w.run(SheetCommandIds.insert);
      await t.pump();
      expect(w.c.page.nodes, hasLength(2));
      final box = w.c.page.nodes.last;
      expect((box.bounds!.width, box.bounds!.height), (640, 360));
      expect(w.c.editingId, box.id);
      await t.tap(find.byKey(outsideKey), kind: PointerDeviceKind.mouse);
      await t.pump();
      await t.pump();
      expect(w.c.page.nodes, hasLength(1), reason: 'an empty box is not kept');
    });
  });
}
