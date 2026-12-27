// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';
import 'package:noted_box_report/src/chart/chart_card.dart';
import 'package:noted_box_report/src/chart/chart_labels.dart';
import 'package:noted_box_report/src/chart/chart_table.dart';
import 'package:noted_box_report/src/chart/chart_view.dart';
import 'package:noted_canvas/noted_canvas.dart' show TrackpadClaims;

import 'chart_test_support.dart';

void main() {
  setUpAll(loadFonts);

  const everything = ['g', 's', 'v', 'w'];

  /// [count] rows as they are in the source.
  Future<Asked> rowsOf(WidgetTester t, int count) async => (await t.runAsync(
    () => ask(ChartKind.table, [
      for (var i = 0; i < count; i++) ['Name $i', 'Kind ${i % 3}', i * 1000, i / 4],
    ], columns: everything),
  ))!;

  Future<Asked> made(WidgetTester t, Future<Asked> Function() make) async => (await t.runAsync(make))!;

  ({int row, int column})? picked(WidgetTester t) => t.state<ChartTableState>(find.byType(ChartTable)).picked;

  testWidgets('a header and rows, numbers at the right in figures of one width', (t) async {
    final asked = await made(
      t,
      () => ask(
        ChartKind.table,
        [
          ['North', 'x', 1234.5, 1],
          ['South', 'x', 8, null],
        ],
        measures: const [sumOfV, sumOfW],
        unit: '€',
      ),
    );
    await t.pumpChart(asked, words: const ChartWords(names: {'n': 'Spent'}));
    for (final text in ['Region', 'Sum of Sales (€)', 'Spent (€)', 'North', '1,234.5', '8', '—']) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    expect(t.getRect(find.text('1,234.5')).right, closeTo(t.getRect(find.text('8')).right, 0.01));
    expect(t.getRect(find.text('Sum of Sales (€)')).right, closeTo(t.getRect(find.text('8')).right, 0.01));
    expect(t.getRect(find.text('North')).left, t.getRect(find.text('South')).left);
    expect(t.widget<Text>(find.text('8')).style!.fontFeatures, contains(const FontFeature.tabularFigures()));
  });

  test('a year that names a group has no commas, and a number of a row does', () async {
    final groups = await ask(ChartKind.table, [
      [2024, 'x', 1500],
    ], by: FieldType.number);
    final table = ChartTableData(groups.query, groups.result);
    expect([table.textAt(0, 0), table.textAt(0, 1)], ['2024', '1,500']);
    expect(table.spokenAt(0, 0), '2024');
    final rows = await ask(ChartKind.table, [
      ['a', 'x', 1500],
    ], columns: everything);
    expect(ChartTableData(rows.query, rows.result).textAt(0, 2), '1,500');
  });

  test('a group without a value has a name, and a missing number a dash', () async {
    final groups = await ask(ChartKind.table, [
      [null, null, null],
    ], series: true);
    final table = ChartTableData(groups.query, groups.result);
    expect([for (var i = 0; i < 3; i++) table.textAt(0, i)], ['(blank)', '(blank)', '—']);
    expect([for (var i = 0; i < 3; i++) table.spokenAt(0, i)], ['(blank)', '(blank)', 'No value']);
    final rows = await ask(ChartKind.table, [
      [null, 'x', 1],
    ], columns: everything);
    expect(ChartTableData(rows.query, rows.result).textAt(0, 0), '—');
  });

  testWidgets('groups over the limit are cut, and rows aren\'t', (t) async {
    final groups = await made(
      t,
      () => ask(ChartKind.table, [
        for (var i = 0; i < 1234; i++) ['c$i', 'x', i],
      ]),
    );
    await t.pumpChart(groups);
    expect(find.text('Showing 200 of 1,234.'), findsOneWidget);
    expect(ChartTableData(groups.query, groups.result).rowCount, 200);
    final rows = await rowsOf(t, 1234);
    await t.pumpChart(rows);
    expect(find.textContaining('Showing'), findsNothing);
    expect(ChartTableData(rows.query, rows.result).rowCount, 1234);
  });

  testWidgets('it scrolls both ways under its header, and builds only what shows', (t) async {
    final asked = await rowsOf(t, 50000);
    final layouts = ChartLabels.layouts, cells = ChartTable.builtCells;
    await t.pumpChart(asked, size: const Size(200, 200));
    expect(ChartLabels.layouts - layouts, lessThanOrEqualTo(2 * 4));
    expect(ChartTable.builtCells - cells, lessThan(120));
    final header = t.getTopLeft(find.text('Region'));
    expect(find.text('Name 0'), findsOneWidget);

    final wheel = TestPointer(1, PointerDeviceKind.mouse)..hover(t.getCenter(find.byType(ChartTable)));
    await t.sendEventToBinding(wheel.scroll(const Offset(0, 28 * 1000)));
    await t.pump();
    expect(find.text('Name 0'), findsNothing);
    expect(find.text('Name 1000'), findsOneWidget);
    expect(t.getTopLeft(find.text('Region')), header);

    await t.sendEventToBinding(wheel.scroll(const Offset(2000, 0)));
    await t.pump();
    expect(find.text('Region'), findsNothing);
    expect(find.text('Costs'), findsOneWidget);
    expect(find.text('250'), findsOneWidget);
    expect(t.getRect(find.text('Costs')).right, closeTo(t.getRect(find.byKey(chartKey)).right - 10, 0.5));
  });

  testWidgets('a finger drags it, and a touchpad that scrolls it doesn\'t pan the page', (t) async {
    await t.pumpChart(await rowsOf(t, 100), size: const Size(200, 200));
    await t.drag(find.byType(ChartTable), const Offset(0, -300));
    await t.pumpAndSettle();
    expect(find.text('Name 0'), findsNothing);
    final touchpad = TestPointer(9, PointerDeviceKind.trackpad);
    final at = t.getCenter(find.byType(ChartTable));
    await t.sendEventToBinding(touchpad.panZoomStart(at));
    expect(TrackpadClaims.isClaimed(9), isTrue);
    await t.sendEventToBinding(touchpad.panZoomEnd());
    TrackpadClaims.release(9);
  });

  testWidgets('the keyboard moves through the cells and brings them into view', (t) async {
    await t.pumpChart(await rowsOf(t, 1000), size: const Size(200, 200));
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    final box = t.getRect(find.byKey(chartKey));
    expect(picked(t), isNull);
    Future<void> press(LogicalKeyboardKey key, {bool control = false}) async {
      if (control) await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(key);
      if (control) await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
    }

    await press(LogicalKeyboardKey.arrowDown);
    expect(picked(t), (row: 0, column: 0));
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowRight);
    expect(picked(t), (row: 1, column: 1));
    await press(LogicalKeyboardKey.end);
    expect(picked(t), (row: 1, column: 3));
    expect(box.inflate(0.1).contains(t.getRect(find.text('0.25')).centerRight), isTrue);
    await press(LogicalKeyboardKey.end, control: true);
    expect(picked(t), (row: 999, column: 3));
    expect(box.inflate(0.1).contains(t.getRect(find.text('249.75')).bottomRight), isTrue);
    await press(LogicalKeyboardKey.pageUp);
    expect(picked(t)!.row, inInclusiveRange(990, 996));
    await press(LogicalKeyboardKey.home, control: true);
    expect(picked(t), (row: 0, column: 0));
    expect(box.contains(t.getCenter(find.text('Name 0'))), isTrue);
    await press(LogicalKeyboardKey.escape);
    expect(picked(t), isNull);
  });

  testWidgets('the focus and the picked cell have an outline in the accent', (t) async {
    await t.pumpChart(await rowsOf(t, 10));
    final accent = lightTheme.colorScheme.primary;
    int outlines() => t
        .widgetList<DecoratedBox>(find.descendant(of: find.byType(ChartTable), matching: find.byType(DecoratedBox)))
        .where((box) => (box.decoration as BoxDecoration).border == Border.all(color: accent, width: 2))
        .length;
    expect(outlines(), 0);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    expect(outlines(), 1);
    await t.sendKeyEvent(LogicalKeyboardKey.home);
    await t.pump();
    expect(outlines(), 2);
  });

  testWidgets('a text that is cut has a card in full, by pointer, tap and keyboard', (t) async {
    final name = 'A long name of a region ' * 6;
    final asked = await made(
      t,
      () => ask(ChartKind.table, [
        [name, 'x', 1],
        ['Short', 'x', 2],
      ]),
    );
    await t.pumpChart(asked, size: const Size(300, 160));
    final cell = find.text(name);
    Finder card() => find.descendant(of: find.byType(ChartCard), matching: find.text(name));
    expect(t.renderObject<RenderBox>(cell).size.width, lessThan(300));

    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getCenter(cell));
    await t.pump();
    expect(card(), findsOneWidget);
    await mouse.moveTo(t.getCenter(find.text('Short')));
    await t.pump();
    expect(find.byType(ChartCard), findsNothing);
    await mouse.moveTo(Offset.zero);
    await t.pump();

    await t.tapAt(t.getCenter(cell));
    await t.pump();
    expect(card(), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pump();
    expect(find.byType(ChartCard), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.pump();
    expect(card(), findsOneWidget);
    await t.tapAt(const Offset(2, 2));
    await t.pump();
    expect(find.byType(ChartCard), findsNothing);
    expect(picked(t), isNull);
  });

  testWidgets('the card of a cell goes when the cell is scrolled away', (t) async {
    final name = 'A long name of a region ' * 6;
    final asked = await made(
      t,
      () => ask(ChartKind.table, [
        for (var i = 0; i < 100; i++) ['$i $name', 'x', 1],
      ]),
    );
    await t.pumpChart(asked, size: const Size(300, 160));
    await t.tapAt(t.getCenter(find.text('0 $name')));
    await t.pump();
    expect(find.byType(ChartCard), findsOneWidget);
    final wheel = TestPointer(1, PointerDeviceKind.mouse)..hover(t.getCenter(find.byType(ChartTable)));
    await t.sendEventToBinding(wheel.scroll(const Offset(0, 500)));
    await t.pump();
    expect(find.byType(ChartCard), findsNothing);
  });

  testWidgets('a number is made smaller before it loses digits', (t) async {
    final asked = await made(
      t,
      () => ask(
        ChartKind.table,
        [
          for (var i = 0; i < 1000; i++) ['a', 'x', i == 555 ? 123456789012.25 : 1],
        ],
        columns: ['v'],
      ),
    );
    await t.pumpChart(asked, size: const Size(90, 100), offscreen: true);
    await t.pumpWidget(const SizedBox());
    await t.pumpChart(asked, size: const Size(50, 200));
    final wheel = TestPointer(1, PointerDeviceKind.mouse)..hover(t.getCenter(find.byType(ChartTable)));
    await t.sendEventToBinding(wheel.scroll(const Offset(0, 28.0 * 553)));
    await t.pump();
    final number = find.text('123,456,789,012.25');
    expect(t.renderObject<RenderBox>(number).size.width, greaterThan(80));
    expect(t.getRect(number).width, lessThanOrEqualTo(50));
  });

  testWidgets('a table, rows, column headers and cells for assistive technology', (t) async {
    final handle = t.ensureSemantics();
    final asked = await made(
      t,
      () => ask(ChartKind.table, [
        ['North', 'x', 12],
        ['', 'x', null],
      ], unit: '€'),
    );
    await t.pumpChart(asked);
    final table = find.semantics.byLabel('Table, 2 rows, 2 columns.').evaluate().single;
    expect(table.role, SemanticsRole.table);
    final rows = <List<(SemanticsRole, String)>>[];
    table.visitChildren((row) {
      expect(row.role, SemanticsRole.row);
      final cells = <(SemanticsRole, String)>[];
      row.visitChildren((cell) {
        cells.add((cell.role, cell.label));
        return true;
      });
      rows.add(cells);
      return true;
    });
    const header = SemanticsRole.columnHeader, cell = SemanticsRole.cell;
    expect(
      rows,
      unorderedEquals(<Object>[
        [(header, 'Region'), (header, 'Sum of Sales (€)')],
        [(cell, 'North'), (cell, '12 €')],
        [(cell, '(empty text)'), (cell, 'No value')],
      ]),
    );
    handle.dispose();
  });

  testWidgets('assistive technology can scroll it', (t) async {
    final handle = t.ensureSemantics();
    await t.pumpChart(await rowsOf(t, 100), size: const Size(200, 200));
    await t.pump();
    final table = find.semantics.byLabel('Table, 100 rows, 4 columns.');
    expect(table.evaluate().single.getSemanticsData().hasAction(SemanticsAction.scrollDown), isFalse);
    t.semantics.scrollUp(scrollable: table);
    await t.pump();
    expect(find.text('Name 0'), findsNothing);
    t.semantics.scrollDown(scrollable: table);
    await t.pump();
    expect(find.text('Name 0'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('a picture has the whole rows and columns that fit, and says how many', (t) async {
    final asked = await rowsOf(t, 300);
    for (final size in const [Size(260, 160), Size(120, 80), Size(700, 400), Size(60, 60)]) {
      await t.pumpWidget(const SizedBox());
      await t.pumpChart(asked, size: size, offscreen: true);
      expect(t.takeException(), isNull);
      final names = [
        for (var i = 0; i < 300; i++)
          if (find.text('Name $i').evaluate().isNotEmpty) i,
      ];
      expect(names, isNotEmpty);
      expect(find.textContaining('Showing ${names.length} of 300.'), findsOneWidget, reason: '$size');
      if (size.height < 100) continue;
      final line = t.getRect(find.textContaining('Showing'));
      expect(t.getRect(find.text('Name ${names.last}')).bottom, lessThan(line.top));
      final columns = ['Region', 'Kind', 'Sales', 'Costs'].where((title) => find.text(title).evaluate().isNotEmpty);
      expect(
        find.textContaining('of 4 columns.'),
        columns.length < 4 ? findsOneWidget : findsNothing,
        reason: '$size, ${columns.length} columns',
      );
    }
    // All of a small table is no cut.
    await t.pumpWidget(const SizedBox());
    await t.pumpChart(await rowsOf(t, 3), offscreen: true);
    expect(find.textContaining('Showing'), findsNothing);
  });

  testWidgets('another result starts without a picked cell', (t) async {
    await t.pumpChart(await rowsOf(t, 100));
    await t.tapAt(t.getCenter(find.text('Name 5')));
    await t.pump();
    expect(picked(t), (row: 5, column: 0));
    await t.pumpChart(await rowsOf(t, 2));
    expect(t.takeException(), isNull);
    expect(picked(t), isNull);
  });
}
