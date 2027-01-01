// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The grid's keys, pointer and touch.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_box_sheet/src/ui/sheet_painter.dart';
import 'package:noted_box_sheet/src/ui/sheet_tabs.dart' show sheetNameFieldKey;
import 'package:noted_canvas/noted_canvas.dart';

import 'model_test_support.dart';
import 'sheet_ui_support.dart';

SheetData numbers(int rows, int columns) => box([
  for (var row = 0; row < rows; row++)
    [for (var column = 0; column < columns; column++) row * 10 + column],
]);

void main() {
  Future<SheetWorld> open(WidgetTester t, SheetData data) async {
    final w = SheetWorld(t, data);
    await w.pump();
    await w.click('B2');
    return w;
  }

  testWidgets('a click selects and gives the box the keyboard; the bar and the tabs come', (t) async {
    final w = SheetWorld(t, numbers(3, 3));
    await w.pump();
    expect(find.byKey(sheetFormulaFieldKey), findsNothing);
    await w.click('B2');
    expect(w.selected, 'B2');
    expect(w.c.editingId, w.id);
    expect(find.byKey(sheetFormulaFieldKey), findsOneWidget);
    expect(find.byKey(const ValueKey('sheet-tab-0')), findsOneWidget);
  });

  testWidgets('arrows, Tab and Enter move; Shift goes back or extends', (t) async {
    final w = await open(t, numbers(3, 3));
    await w.key(LogicalKeyboardKey.arrowDown);
    await w.key(LogicalKeyboardKey.arrowRight);
    expect(w.selected, 'C3');
    await w.key(LogicalKeyboardKey.arrowUp);
    await w.key(LogicalKeyboardKey.arrowLeft);
    expect(w.selected, 'B2');
    await w.key(LogicalKeyboardKey.tab);
    await w.key(LogicalKeyboardKey.enter);
    expect(w.selected, 'C3');
    await w.key(LogicalKeyboardKey.tab, shift: true);
    await w.key(LogicalKeyboardKey.enter, shift: true);
    expect(w.selected, 'B2');
    await w.key(LogicalKeyboardKey.arrowRight, shift: true);
    await w.key(LogicalKeyboardKey.arrowDown, shift: true);
    expect(w.selected, 'B2:C3');
  });

  testWidgets('Ctrl and an arrow goes to the edge of the data; Home, End, Page Up and Down', (t) async {
    final w = await open(
      t,
      box([
        1,
        [1, 1, 2, 3, null, 5],
        [1, 1],
        5,
        [1, 1],
      ]),
    );
    await w.key(LogicalKeyboardKey.arrowRight, ctrl: true);
    expect(w.selected, 'D2');
    await w.key(LogicalKeyboardKey.arrowRight, ctrl: true);
    expect(w.selected, 'F2');
    await w.key(LogicalKeyboardKey.home);
    expect(w.selected, 'A2');
    await w.key(LogicalKeyboardKey.end);
    expect(w.selected, 'F2');
    await w.key(LogicalKeyboardKey.home, ctrl: true);
    expect(w.selected, 'A1');
    await w.key(LogicalKeyboardKey.end, ctrl: true);
    expect(w.selected, 'F9');
    await w.key(LogicalKeyboardKey.home);
    await w.key(LogicalKeyboardKey.arrowRight);
    await w.key(LogicalKeyboardKey.arrowUp, ctrl: true);
    expect(w.selected, 'B3');
    await w.key(LogicalKeyboardKey.pageDown);
    final row = w.state.selection.row;
    expect(row, greaterThan(8));
    expect(w.state.window.shows(row, 1), isTrue);
    await w.key(LogicalKeyboardKey.pageUp);
    expect(w.selected, 'B3');
  });

  testWidgets('Delete clears the selection as one step; Ctrl+A takes everything', (t) async {
    final w = await open(t, numbers(3, 3));
    await w.key(LogicalKeyboardKey.keyA, ctrl: true);
    await w.key(LogicalKeyboardKey.delete);
    expect(w.saved.filled, 0);
    await w.key(LogicalKeyboardKey.keyZ, ctrl: true);
    expect(w.saved.filled, 9);
    await w.key(LogicalKeyboardKey.keyY, ctrl: true);
    expect(w.saved.filled, 0);
    w.c.undo();
    await t.pump();
    expect(w.c.canUndo, isFalse, reason: 'one step');
  });

  testWidgets('the selection moves past the used rows and the sheet grows with it', (t) async {
    final w = await open(t, numbers(3, 3));
    final rows = w.state.window.rows;
    for (var i = 0; i < 8; i++) {
      await w.key(LogicalKeyboardKey.pageDown);
    }
    expect(w.state.selection.row, greaterThan(rows));
    expect(w.state.window.rows, w.state.selection.row + 2);
  });

  testWidgets('a drag, a Shift+click and the headings select', (t) async {
    final w = await open(t, numbers(9, 3));
    await w.drag(w.place('A2'), w.place('C4'));
    expect(w.selected, 'A2:C4');
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await w.click('B6');
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(w.selected, 'A2:B6');
    await w.clickAt(w.local(w.state.window.x(1) + 50, 10));
    expect(w.state.selection.range(0), const CellRange(0, 0, 1, maxRows - 1, 1));
    await w.clickAt(w.local(10, w.state.window.y(2) + 10));
    expect(w.state.selection.range(0), const CellRange(0, 2, 0, 2, maxColumns - 1));
    await w.clickAt(w.local(5, 5));
    expect(w.state.selection.range(0), const CellRange(0, 0, 0, maxRows - 1, maxColumns - 1));
  });

  testWidgets('dragging a heading\'s border sets the width, one step', (t) async {
    final w = await open(t, numbers(3, 3));
    final edge = w.local(w.state.window.x(1) + 99, 10);
    await w.drag(edge, edge + const Offset(40, 0));
    expect(w.saved.sheets.single.widths, {1: 140.0});
    w.c.undo();
    await t.pump();
    expect(w.saved.sheets.single.widths, isEmpty);
    expect(w.c.canUndo, isFalse);
  });

  testWidgets('a double click edits the cell of the first click, even on an idle box', (t) async {
    final w = SheetWorld(t, numbers(9, 3));
    await w.pump();
    final at = w.place('B5');
    await t.tapAt(at, kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 50));
    await t.tapAt(at, kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byKey(sheetCellEditorKey), findsOneWidget);
    expect(w.selected, 'B5');
    expect(w.draftText, '41');
  });

  testWidgets('the wheel scrolls the box, and the canvas at its end', (t) async {
    final w = await open(t, numbers(3, 3));
    final at = w.place('B2'), page = w.canvas.currentState!.view;
    final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(at);
    await t.sendEventToBinding(mouse.scroll(const Offset(0, 48)));
    await t.pump();
    expect(w.state.window.scroll.dy, 48);
    expect(w.canvas.currentState!.view, page);
    await t.sendEventToBinding(mouse.scroll(const Offset(0, -500)));
    await t.pump();
    expect(w.state.window.scroll.dy, 0);
    expect(w.canvas.currentState!.view, page);
    await t.sendEventToBinding(mouse.scroll(const Offset(0, -50)));
    await t.pump();
    expect(w.canvas.currentState!.view, isNot(page), reason: 'at the end it is the canvas\'s');
  });

  testWidgets('the scrollbars are beside the cells, not over them', (t) async {
    final w = SheetWorld(t, numbers(60, 9));
    await w.pump();
    final grid = t.getRect(w.grid);
    expect(t.getRect(find.byKey(const ValueKey('sheet-scrollbar-vertical'))).left, grid.right);
    final bar = t.getRect(find.byKey(const ValueKey('sheet-scrollbar-horizontal')));
    expect(bar.top, grid.bottom);
    // The headings go on to the corners at the ends of the bars.
    final look = GridLook.of(t.element(w.grid));
    final bands = [
      for (final e in find.descendant(of: find.byType(SheetBoxView), matching: find.byType(DecoratedBox)).evaluate())
        if ((e.widget as DecoratedBox).decoration case BoxDecoration(:final color) when color == look.band)
          t.getRect(find.byElementPredicate((other) => identical(other, e))),
    ];
    expect(bands, contains(Rect.fromLTWH(grid.right, grid.top, 10, 24)));
    expect(bands, contains(Rect.fromLTWH(grid.left, grid.bottom, w.state.window.heading, 10)));
    // The wheel scrolls the sheet there too, up to the box's resize handle.
    final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(Offset(grid.right - 20, bar.top + 2));
    await t.sendEventToBinding(mouse.scroll(const Offset(0, 48)));
    await t.pump();
    expect(w.state.window.scroll.dy, 48);
  });

  group('beside the scrollbars', () {
    final data = box([
      ['a', 'b', 'c'],
      [1, 2, 3],
    ], more: {'header': true});

    /// The colour on the screen at [at].
    Future<Color> colorAt(WidgetTester t, Offset at) async => (await t.runAsync(() async {
      final layer = t.binding.renderViews.single.debugLayer! as OffsetLayer;
      final image = await layer.toImage(Rect.fromLTWH(at.dx.floorToDouble(), at.dy.floorToDouble(), 1, 1));
      final bytes = (await image.toByteData())!;
      image.dispose();
      return Color.fromARGB(bytes.getUint8(3), bytes.getUint8(0), bytes.getUint8(1), bytes.getUint8(2));
    }))!;

    // F1 is in the header row, and past the cells' right edge by 10.
    testWidgets('a cell editor that goes past the cells is over the bands', (t) async {
      final w = SheetWorld(t, data);
      await w.pump();
      await w.click('F1');
      await w.key(LogicalKeyboardKey.f2);
      final grid = t.getRect(w.grid);
      expect(w.state.window.scroll.dx, 10, reason: 'it was brought in view');
      final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(grid.center);
      await t.sendEventToBinding(mouse.scroll(const Offset(-10, 0)));
      await t.pump();
      final field = t.getRect(find.byKey(sheetCellEditorKey));
      expect((field.right, field.top), (grid.right + 10, grid.top + 24));
      final accent = GridLook.of(t.element(w.grid)).accent;
      expect(await colorAt(t, Offset(grid.right + 4, field.top + 1)), accent);
    });

    testWidgets('a handle that goes past the cells is over the bands', (t) async {
      final w = SheetWorld(t, data);
      await w.pump();
      await t.tapAt(w.place('F1') - const Offset(20, 0));
      await t.pump(const Duration(milliseconds: 400));
      final grid = t.getRect(w.grid);
      final handle = t.getCenter(find.byKey(const ValueKey('sheet-handle-end')));
      expect(handle, grid.topRight + const Offset(0, 48));
      final accent = GridLook.of(t.element(w.grid)).accent;
      expect(await colorAt(t, handle + const Offset(2, -2)), accent);
    });

    testWidgets('a header row that comes or goes keeps the draft\'s field, text and caret', (t) async {
      final w = SheetWorld(t, data);
      await w.pump();
      await w.click('B2');
      await w.type('typed');
      final field = find.descendant(of: find.byKey(sheetCellEditorKey), matching: find.byType(EditableText));
      final state = t.state<EditableTextState>(field);
      state.widget.controller.selection = const TextSelection.collapsed(offset: 2);
      for (final header in [false, true]) {
        final change = SheetCommands(w.saved).setHeader(0, header: header) as SheetChanged;
        w.outside(change.data);
        await t.pump();
        await t.pump();
        expect(w.state.window.geometry.frozen, header ? 1 : 0);
        expect(t.state(field), same(state));
        expect(state.widget.focusNode.hasFocus, isTrue);
        final value = state.widget.controller.value;
        expect((value.text, value.selection), ('typed', const TextSelection.collapsed(offset: 2)));
      }
    });
  });

  testWidgets('touch: the tabs, Add sheet and the handles are 44 high and wide; a tap on a handle is the cell\'s', (
    t,
  ) async {
    final w = SheetWorld(t, numbers(9, 5));
    await w.pump(touch: true);
    await t.tapAt(w.place('B2'));
    await t.pump(const Duration(milliseconds: 400));
    for (final key in ['sheet-tab-0', 'sheet-add', 'sheet-handle-start', 'sheet-handle-end']) {
      final size = t.getSize(find.byKey(ValueKey(key)));
      expect((size.width >= 44, size.height >= 44), (true, true), reason: '$key is $size');
    }
    // Next to the handle's dot, and on the cell below it.
    final corner = t.getCenter(find.byKey(const ValueKey('sheet-handle-end')));
    await t.tapAt(corner + const Offset(12, 12));
    await t.pump(const Duration(milliseconds: 400));
    expect(w.selected, 'C3');
    // 20 away from the dot is still the handle for a drag.
    final handle = t.getCenter(find.byKey(const ValueKey('sheet-handle-end')));
    await t.timedDragFrom(
      handle + const Offset(20, 20),
      w.place('D5') - w.place('C3'),
      const Duration(milliseconds: 200),
    );
    await t.pump(const Duration(milliseconds: 400));
    expect(w.selected, 'C3:D5');
  });

  testWidgets('touch: a tap selects, another edits, a drag scrolls, a handle extends', (t) async {
    final w = SheetWorld(t, numbers(9, 3));
    await w.pump();
    await t.tapAt(w.place('B2'));
    await t.pump(const Duration(milliseconds: 400));
    expect(w.selected, 'B2');
    expect(find.byKey(sheetCellEditorKey), findsNothing);
    final handle = find.byKey(const ValueKey('sheet-handle-end'));
    await t.timedDragFrom(t.getCenter(handle), w.place('C4') - w.place('B2'), const Duration(milliseconds: 200));
    await t.pump(const Duration(milliseconds: 400));
    expect(w.selected, 'B2:C4');
    await t.timedDragFrom(w.place('B4'), const Offset(0, -80), const Duration(milliseconds: 200));
    await t.pumpAndSettle();
    expect(w.state.window.scroll.dy, greaterThan(20));
    expect(w.selected, 'B2:C4');
    await t.tapAt(w.place('B16'));
    await t.pump(const Duration(milliseconds: 400));
    await t.tapAt(w.place('B16'));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byKey(sheetCellEditorKey), findsOneWidget);
  });

  group('Focus view', () {
    Future<SheetWorld> onCanvas(WidgetTester t, SheetData data) async {
      final w = SheetWorld(t, data);
      await w.pump();
      w.c.select(w.id);
      w.canvas.currentState!.focusCanvas();
      await t.pump();
      return w;
    }

    String? focused() => FocusManager.instance.primaryFocus?.debugLabel;

    testWidgets('gives the grid the keyboard and the canvas gets it back', (t) async {
      final w = await onCanvas(t, numbers(3, 3));
      await w.key(LogicalKeyboardKey.f11);
      expect(w.c.focusViewId, w.id);
      expect(focused(), 'Sheet grid');
      await w.key(LogicalKeyboardKey.arrowDown);
      expect(w.selected, 'A2');
      await w.key(LogicalKeyboardKey.delete);
      expect(w.cell('A2'), '');
      await w.type('7');
      await w.key(LogicalKeyboardKey.enter);
      expect((w.cell('A2'), w.selected), ('7', 'A3'));
      await w.key(LogicalKeyboardKey.f11);
      expect(w.c.focusViewId, isNull);
      expect(focused(), 'PageCanvas');
      await w.key(LogicalKeyboardKey.delete);
      expect(w.c.page.node(w.id), isNull);
    });

    testWidgets('macOS: Cmd+Shift+Enter passes a cell or a name being typed', (t) async {
      Future<void> shortcut() async {
        await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      }

      Future<void> settle() async {
        await t.pump();
        await t.pump();
      }

      final w = await open(t, numbers(3, 3));
      await w.type('half');
      await shortcut();
      await settle();
      expect((w.c.focusViewId, w.selected, w.draftText, w.cell('B2')), (w.id, 'B2', 'half', '11'));
      await shortcut();
      await settle();
      expect((w.c.focusViewId, w.draftText), (null, 'half'));
      await w.key(LogicalKeyboardKey.escape);

      // Before the cell's field has the keyboard, and before a name's has.
      await t.sendKeyEvent(LogicalKeyboardKey.f2);
      await shortcut();
      await settle();
      expect((w.c.focusViewId, w.selected, w.draftText), (w.id, 'B2', '11'));
      await shortcut();
      await settle();
      await w.key(LogicalKeyboardKey.escape);
      w.commands[SheetTool.renameSheet.id]!.run();
      await shortcut();
      expect(w.c.focusViewId, w.id);
      await settle();
      expect(find.byKey(sheetNameFieldKey), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('an open cell editor keeps the keyboard, in and out', (t) async {
      final w = await open(t, numbers(3, 3));
      await w.type('half');
      await w.key(LogicalKeyboardKey.f11);
      expect((w.c.focusViewId, focused(), w.draftText), (w.id, 'Sheet cell', 'half'));
      await w.key(LogicalKeyboardKey.f11);
      expect((w.c.focusViewId, focused(), w.draftText), (null, 'Sheet cell', 'half'));
      await w.key(LogicalKeyboardKey.escape);
    });

    testWidgets('a cell editor opened there keeps it when Focus view ends', (t) async {
      final w = await onCanvas(t, numbers(3, 3));
      await w.key(LogicalKeyboardKey.f11);
      await w.type('half');
      await w.key(LogicalKeyboardKey.f11);
      expect((w.c.focusViewId, focused(), w.draftText), (null, 'Sheet cell', 'half'));
      await w.key(LogicalKeyboardKey.escape);
    });

    testWidgets('a grid that had the keyboard before keeps it after', (t) async {
      final w = await open(t, numbers(3, 3));
      await w.key(LogicalKeyboardKey.f11);
      await w.key(LogicalKeyboardKey.f11);
      expect((w.c.focusViewId, focused(), w.selected), (null, 'Sheet grid', 'B2'));
    });

    testWidgets('an empty box is still there after', (t) async {
      final w = await onCanvas(t, const SheetCodec().create());
      await w.key(LogicalKeyboardKey.f11);
      expect(focused(), 'Sheet grid');
      await w.key(LogicalKeyboardKey.f11);
      expect(w.c.focusViewId, isNull);
      expect(w.c.page.node(w.id), isNotNull);
    });

    testWidgets('a read-only page keeps the keyboard on the canvas', (t) async {
      final w = await onCanvas(t, numbers(3, 3));
      w.c.readOnly = true;
      await t.pump();
      await t.pump();
      await w.key(LogicalKeyboardKey.f11);
      expect((w.c.focusViewId, focused()), (w.id, 'PageCanvas'));
      await w.key(LogicalKeyboardKey.f11);
      expect((w.c.focusViewId, focused()), (null, 'PageCanvas'));
    });

    testWidgets('typing in the find bar goes on there', (t) async {
      final w = await onCanvas(t, numbers(3, 3));
      w.canvas.currentState!.openFind();
      await t.pump();
      await t.pump();
      final field = find.byKey(const ValueKey('find-field'));
      final focus = t.state<EditableTextState>(find.descendant(of: field, matching: find.byType(EditableText))).widget.focusNode;
      await t.enterText(field, 'ha');
      expect(focus.hasPrimaryFocus, isTrue);
      await w.key(LogicalKeyboardKey.f11);
      expect(w.c.focusViewId, w.id);
      expect(focus.hasPrimaryFocus, isTrue);
      await w.key(LogicalKeyboardKey.keyL, character: 'l');
      expect(w.state.draft, isNull);
      await t.pump(const Duration(seconds: 1));
    });

    testWidgets('a field that Focus view hides gives the grid the keyboard', (t) async {
      final w = SheetWorld(t, numbers(3, 3));
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light, touch: false),
          home: Scaffold(
            body: ListenableBuilder(
              listenable: w.c,
              builder: (_, _) => PageCanvas(key: w.canvas, controller: w.c, header: const TextField(key: outsideKey)),
            ),
          ),
        ),
      );
      w.c.select(w.id);
      await t.tap(find.byKey(outsideKey));
      await t.pump();
      await w.key(LogicalKeyboardKey.f11);
      expect((w.c.focusViewId, focused()), (w.id, 'Sheet grid'));
    });
  });
}
