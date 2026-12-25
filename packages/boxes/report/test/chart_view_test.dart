// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The chart as a widget: what it says, its details, its keyboard, its
// semantics and what it costs.

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';
import 'package:noted_box_report/src/chart/axis_plot.dart';
import 'package:noted_box_report/src/chart/chart_card.dart';
import 'package:noted_box_report/src/chart/chart_labels.dart';
import 'package:noted_box_report/src/chart/chart_legend.dart';
import 'package:noted_box_report/src/chart/chart_plot.dart';
import 'package:noted_box_report/src/chart/chart_view.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedColors;

import 'chart_test_support.dart';

void main() {
  setUpAll(loadFonts);

  Future<Asked> made(WidgetTester t, Future<Asked> Function() make) async => (await t.runAsync(make))!;

  ChartPlotState stateOf(WidgetTester t) => t.state(find.byType(ChartPlot));

  /// The lines of the card, or null when there is none.
  List<String>? card(WidgetTester t) => find.byType(ChartCard).evaluate().isEmpty
      ? null
      : [
          for (final text in t.widgetList<Text>(
            find.descendant(of: find.byType(ChartCard), matching: find.byType(Text)),
          ))
            text.data!,
        ];

  /// The middle of the mark of [point] on the screen.
  Offset markAt(WidgetTester t, int point) =>
      t.getTopLeft(find.byType(ChartPlot)) + stateOf(t).plot.anchorOf(point).center;

  Future<TestGesture> mouse(WidgetTester t, Offset at) async {
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(at);
    await t.pump();
    return mouse;
  }

  Future<Asked> twoSeries() => ask(
    ChartKind.column,
    [
      ['North', 'Shops', 12, 1],
      ['North', 'Web', 7, 1],
      ['South', 'Shops', null, 1],
      ['South', 'Web', 0, 1],
    ],
    series: true,
    unit: '€',
  );

  group('says why nothing is drawn:', () {
    for (final (name, make, sentence) in <(String, Future<Asked> Function(), String)>[
      (
        'a refusal',
        () async => (
          query: (await twoSeries()).query,
          result: QueryResult.refused(const ReportRefusal.query('Pick a value to show.')),
        ),
        'Pick a value to show.',
      ),
      (
        'a kind that isn\'t there yet',
        () => ask(ChartKind.matrix, [
          ['a', 'x', 1],
        ], series: true),
        'Noted can\'t draw this kind of chart yet.',
      ),
      (
        'a pie below zero',
        () => ask(ChartKind.pie, [
          ['a', 'x', -1],
        ]),
        'A pie can\'t show values below zero.',
      ),
      (
        'a pie of zeros',
        () => ask(ChartKind.donut, [
          ['a', 'x', 0],
        ]),
        'No value is above zero, so there are no slices.',
      ),
      (
        'a pie without values',
        () => ask(ChartKind.pie, [
          ['a', 'x', null],
        ]),
        'No group has a value, so there are no slices.',
      ),
      ('no rows', () => ask(ChartKind.column, []), 'Nothing to show.'),
    ]) {
      testWidgets(name, (t) async {
        final asked = await made(t, make);
        for (final size in const [Size(480, 300), Size(60, 20)]) {
          await t.pumpChart(asked, size: size);
          expect(t.takeException(), isNull);
          expect(find.text(sentence), findsOneWidget);
          expect(find.byType(ChartPlot), findsNothing);
          expect(find.bySemanticsLabel(sentence), findsOneWidget);
        }
      });
    }
  });

  group('one number', () {
    testWidgets('fits its box in full with its unit, over its name', (t) async {
      final asked = await made(
        t,
        () => ask(ChartKind.kpi, [
          ['a', 'x', 123456789012.25],
        ], unit: '€'),
      );
      for (final size in const [Size(120, 80), Size(300, 200), Size(1200, 800)]) {
        await t.pumpChart(
          asked,
          size: size,
          words: const ChartWords(names: {'m': 'Sold'}),
        );
        final number = find.text('123,456,789,012.25 €', findRichText: true);
        final rect = t.getRect(number), box = t.getRect(find.byKey(chartKey));
        expect(box.contains(rect.topLeft) && box.contains(rect.bottomRight - const Offset(0.01, 0.01)), isTrue);
        final text = t.renderObject<RenderBox>(number);
        expect(text.size.width, greaterThanOrEqualTo(text.getMaxIntrinsicWidth(double.infinity)));
        expect(find.text('Sold'), findsOneWidget);
      }
      expect(find.bySemanticsLabel('Sold: 123,456,789,012.25 €'), findsOneWidget);
    });

    testWidgets('that is missing isn\'t 0, and zero is', (t) async {
      final none = await made(
        t,
        () => ask(ChartKind.kpi, [
          ['a', 'x', null],
        ], unit: '€'),
      );
      await t.pumpChart(none);
      expect(find.text('No value', findRichText: true), findsOneWidget);
      expect(find.bySemanticsLabel('Sum of Sales: No value'), findsOneWidget);
      final zero = await made(
        t,
        () => ask(ChartKind.kpi, [
          ['a', 'x', 0],
        ]),
      );
      await t.pumpChart(zero);
      expect(find.text('0', findRichText: true), findsOneWidget);
    });
  });

  group('the details', () {
    testWidgets('are the same by pointer, tap and keyboard', (t) async {
      await t.pumpChart(await made(t, twoSeries));
      expect(card(t), isNull);

      final pointer = await mouse(t, markAt(t, 1));
      const web = ['North', 'Web', '7 €'];
      expect(card(t), web);
      await pointer.moveTo(Offset.zero);
      await t.pump();
      expect(card(t), isNull);

      await t.tapAt(markAt(t, 1));
      await t.pump();
      expect(card(t), web);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      expect(card(t), isNull);

      await t.sendKeyEvent(LogicalKeyboardKey.home);
      await t.pump();
      expect(card(t), ['North', 'Shops', '12 €']);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump();
      expect(card(t), web);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      expect(card(t), ['South', 'Web', '0 €']);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pump();
      expect(card(t), ['South', 'Shops', 'No value']);
      await t.sendKeyEvent(LogicalKeyboardKey.end);
      await t.pump();
      expect(card(t), ['South', 'Web', '0 €']);
    });

    testWidgets('go up and down through bars', (t) async {
      final asked = await made(
        t,
        () => ask(
          ChartKind.bar,
          [
            ['a', 'x', 1, 5],
            ['b', 'x', 2, 6],
          ],
          measures: const [sumOfV, sumOfW],
        ),
      );
      await t.pumpChart(asked);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      for (final (key, details) in [
        (LogicalKeyboardKey.arrowDown, ['a', 'Sum of Sales', '1']),
        (LogicalKeyboardKey.arrowDown, ['b', 'Sum of Sales', '2']),
        (LogicalKeyboardKey.arrowRight, ['b', 'Sum of Costs', '6']),
        (LogicalKeyboardKey.arrowUp, ['a', 'Sum of Costs', '5']),
        (LogicalKeyboardKey.arrowLeft, ['a', 'Sum of Sales', '1']),
      ]) {
        await t.sendKeyEvent(key);
        await t.pump();
        expect(card(t), details);
      }
    });

    testWidgets('of a category whose series are all cut say so', (t) async {
      final handle = t.ensureSemantics();
      final asked = await made(
        t,
        () => ask(ChartKind.line, [
          ['Ann', 'a', 1],
          ['Bob', 'c', 50],
          ['Cid', 'b', 3],
          ['Dee', 'c', 70],
        ], series: true),
      );
      await t.pumpChart(asked, limits: const ReportLimits(drawnGroups: 2));
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.sendKeyEvent(LogicalKeyboardKey.end);
      await t.pump();
      expect(card(t), ['Dee', 'Values aren\'t shown']);
      final pointer = await mouse(t, markAt(t, 1));
      expect(card(t), ['Bob', 'Values aren\'t shown']);
      await pointer.moveTo(markAt(t, 2));
      await t.pump();
      expect(card(t), ['Cid', 'b', '3']);
      expect(find.semantics.byLabel('Dee, Values aren\'t shown'), findsOne);
      handle.dispose();
    });

    testWidgets('go away with a tap beside the chart and with the focus', (t) async {
      await t.pumpChart(await made(t, twoSeries));
      await t.tapAt(markAt(t, 0));
      await t.pump();
      expect(card(t), isNotNull);
      await t.tapAt(const Offset(2, 2));
      await t.pump();
      expect(card(t), isNull);
      await t.sendKeyEvent(LogicalKeyboardKey.home);
      await t.pump();
      expect(card(t), isNotNull);
      FocusManager.instance.primaryFocus!.unfocus();
      await t.pump();
      await t.pump();
      expect(card(t), isNull);
    });

    testWidgets('of a result before are gone with a new one', (t) async {
      final asked = await made(t, twoSeries);
      await t.pumpChart(asked);
      await t.tapAt(markAt(t, 3));
      await t.pump();
      expect(card(t), isNotNull);
      final next = await made(
        t,
        () => ask(ChartKind.column, [
          ['a', 'x', 1],
        ]),
      );
      await t.pumpChart(next);
      expect(t.takeException(), isNull);
      expect(card(t), isNull);
      await t.sendKeyEvent(LogicalKeyboardKey.home);
      await t.pump();
      expect(card(t), ['a', 'Sum of Sales', '1']);
    });

    testWidgets('have a long name in full, and stay in the window', (t) async {
      final name = 'A name with many words ' * 8;
      final asked = await made(
        t,
        () => ask(ChartKind.column, [
          [name, 'x', 1],
          ['x' * 5000, 'x', 2],
        ]),
      );
      await t.pumpChart(asked, size: const Size(200, 120), textScale: 2, around: 10);
      for (final key in [LogicalKeyboardKey.tab, LogicalKeyboardKey.home, LogicalKeyboardKey.end]) {
        await t.sendKeyEvent(key);
        await t.pump();
        expect(t.takeException(), isNull);
        if (card(t) == null) continue;
        final rect = t.getRect(find.byType(ChartCard));
        expect((Offset.zero & t.view.physicalSize).inflate(0.1).contains(rect.bottomRight), isTrue);
        expect(rect.left >= 0 && rect.top >= 0, isTrue);
      }
      await t.sendKeyEvent(LogicalKeyboardKey.home);
      await t.pump();
      expect(card(t)!.first, name);
      final text = t.renderObject<RenderBox>(
        find.descendant(of: find.byType(ChartCard), matching: find.byType(RichText)).first,
      );
      expect(text.size.height, greaterThan(60));
    });

    testWidgets('leave keys alone that aren\'t for them', (t) async {
      await t.pumpChart(await made(t, twoSeries));
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      expect(await t.sendKeyEvent(LogicalKeyboardKey.escape), isFalse);
      expect(await t.sendKeyEvent(LogicalKeyboardKey.keyA), isFalse);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      expect(card(t), isNull);
    });
  });

  testWidgets('the focus has an outline in the accent, and a picked mark a ring', (t) async {
    await t.pumpChart(await made(t, twoSeries));
    final accent = lightTheme.colorScheme.primary;
    final marks = find.byWidgetPredicate((widget) => widget is CustomPaint && widget.foregroundPainter != null);
    final outline = paints..rrect(color: accent, style: PaintingStyle.stroke, strokeWidth: 2);
    expect(marks, isNot(outline));
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    expect(marks, outline);
    await t.sendKeyEvent(LogicalKeyboardKey.home);
    await t.pump();
    // After the bars.
    bool isRing(Symbol method, List<dynamic> arguments) {
      if (method != #drawPath) return false;
      final paint = arguments[1] as Paint;
      return paint.color.toARGB32() == accent.toARGB32() && paint.style == PaintingStyle.stroke;
    }

    expect(
      marks,
      paints
        ..something(isRing)
        ..rrect(color: accent),
    );
  });

  group('the legend', () {
    testWidgets('is beside or below by the room, and goes before the labels of the axes', (t) async {
      final asked = await made(t, twoSeries);
      Rect plot() => t.getTopLeft(find.byType(ChartPlot)) & stateOf(t).plot.size;
      await t.pumpChart(asked, size: const Size(600, 260));
      expect(t.getRect(find.byType(ChartLegend)).left, greaterThan(plot().right));
      await t.pumpChart(asked, size: const Size(300, 300));
      expect(t.getRect(find.byType(ChartLegend)).top, greaterThan(plot().bottom));
      await t.pumpChart(asked, size: const Size(160, 68));
      expect(find.byType(ChartLegend), findsNothing);
      expect(stateOf(t).plot.labels, isNotEmpty);
    });

    testWidgets('that has no room leaves the names to the details, with their colour', (t) async {
      await t.pumpChart(await made(t, twoSeries), size: const Size(160, 68));
      expect(find.byType(ChartLegend), findsNothing);
      await mouse(t, markAt(t, 1));
      expect(card(t), ['North', 'Web', '7 €']);
      expect(find.descendant(of: find.byType(ChartCard), matching: find.byType(SeriesSwatch)), findsOneWidget);
    });

    testWidgets('is one line where the room is low, and the titles go before it', (t) async {
      final asked = await made(t, twoSeries);
      final names = find.descendant(of: find.byType(ChartLegend), matching: find.byType(Text));
      for (final (size, scale) in const [(Size(160, 110), 1.0), (Size(300, 140), 1.0), (Size(370, 210), 2.0)]) {
        await t.pumpChart(asked, size: size, textScale: scale);
        final plot = stateOf(t).plot as AxisPlot;
        expect(names, findsNWidgets(2), reason: '$size');
        expect(t.getTopLeft(names.first).dy, t.getTopLeft(names.last).dy, reason: '$size');
        expect(plot.plot.height, greaterThanOrEqualTo(math.min(100, size.height / 3)), reason: '$size');
        expect(plot.labels.map((label) => label.painter.plainText), isNot(contains(startsWith('Sum of'))));
        expect(t.takeException(), isNull);
      }
    });

    testWidgets('of one line scrolls sideways, also by mouse, and a picture counts what it leaves out', (t) async {
      final asked = await made(
        t,
        () => ask(ChartKind.line, [
          for (var i = 0; i < 180; i++) ['a', 'Series ${'$i'.padLeft(3, '0')}', i],
        ], series: true),
      );
      const size = Size(320, 130);
      await t.pumpChart(asked, size: size);
      expect(t.getSize(find.byType(ChartLegend)).height, lessThan(24));
      expect(find.byType(SeriesSwatch).evaluate().length, lessThan(20));
      for (var i = 0; i < 40 && find.text('Series 179').evaluate().isEmpty; i++) {
        await t.drag(find.byType(ChartLegend), const Offset(-1000, 0), kind: PointerDeviceKind.mouse);
        await t.pump();
      }
      expect(find.text('Series 179'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await t.pumpChart(asked, size: size, offscreen: true);
      final shown = find.byType(SeriesSwatch).evaluate().length;
      expect(shown, greaterThan(0));
      final rest = find.text('+${180 - shown} more');
      expect(rest, findsOneWidget);
      expect(t.getRect(rest).right, lessThanOrEqualTo(t.getRect(find.byType(ChartLegend)).right));
    });

    testWidgets('is only there for more than one series', (t) async {
      final asked = await made(
        t,
        () => ask(ChartKind.column, [
          ['a', 'x', 1],
          ['b', 'x', 1],
        ]),
      );
      await t.pumpChart(asked);
      expect(find.byType(ChartLegend), findsNothing);
    });

    testWidgets('scrolls when it is long, and builds what shows', (t) async {
      final asked = await made(
        t,
        () => ask(ChartKind.line, [
          for (var i = 0; i < 180; i++) ['a', 'Series ${'$i'.padLeft(3, '0')}', i],
        ], series: true),
      );
      await t.pumpChart(asked, size: const Size(320, 320));
      expect(find.byType(SeriesSwatch).evaluate().length, lessThan(60));
      expect(find.text('Series 179'), findsNothing);
      await t.drag(find.byType(ChartLegend), const Offset(0, -20000));
      await t.pumpAndSettle();
      expect(find.text('Series 179'), findsOneWidget);
      // A picture says what it leaves out.
      await t.pumpWidget(const SizedBox());
      await t.pumpChart(asked, size: const Size(320, 320), offscreen: true);
      final shown = find.byType(SeriesSwatch).evaluate().length;
      expect(find.text('+${180 - shown} more'), findsOneWidget);
    });

    testWidgets('of a pie has every slice, also zero and missing ones', (t) async {
      final asked = await made(
        t,
        () => ask(ChartKind.pie, [
          ['a', 'x', 3],
          ['b', 'x', 0],
          ['c', 'x', null],
          ['d', 'x', 1],
        ]),
      );
      final handle = t.ensureSemantics();
      await t.pumpChart(asked);
      final legend = [
        for (final text in t.widgetList<Text>(
          find.descendant(of: find.byType(ChartLegend), matching: find.byType(Text)),
        ))
          text.data,
      ];
      expect(legend, ['a', '75%', 'b', '0%', 'c', '—', 'd', '25%']);
      expect(find.semantics.byLabel('b, Sum of Sales: 0, Share: 0%'), findsOne);
      expect(find.semantics.byLabel('c, Sum of Sales: No value'), findsOne);
      handle.dispose();
    });
  });

  group('assistive technology', () {
    testWidgets('gets one summary, the rows, and what the keyboard picks', (t) async {
      final handle = t.ensureSemantics();
      await t.pumpChart(await made(t, twoSeries));
      final summary = find.semantics.byLabel(
        'Column chart, Sum of Sales (€) by Region. 3 values, 1 without one. '
        'Highest: North, Shops, 12 €. Lowest: South, Web, 0 €.',
      );
      expect(summary, findsOne);
      expect(find.semantics.byLabel('North, Shops: 12 €, Web: 7 €'), findsOne);
      expect(find.semantics.byLabel('South, Shops: No value, Web: 0 €'), findsOne);
      final before = summary.evaluate().single.getSemanticsData();
      expect(before.value, '');
      expect(before.hasAction(SemanticsAction.focus), isTrue);

      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.sendKeyEvent(LogicalKeyboardKey.home);
      await t.pump();
      final after = summary.evaluate().single.getSemanticsData();
      expect(after.value, 'North, Shops: 12 €');
      expect(after.flagsCollection.isLiveRegion, isTrue);
      handle.dispose();
    });

    testWidgets('gets the first 200 rows of a long line, and how many more there are', (t) async {
      final handle = t.ensureSemantics();
      final asked = await made(
        t,
        () => ask(ChartKind.line, [
          for (var i = 0; i < 1500; i++) [DataDate(i), 'x', i],
        ], by: FieldType.date),
      );
      await t.pumpChart(asked);
      expect(find.semantics.byLabel('1,300 more. The arrow keys go through all.'), findsOne);
      expect(find.semantics.byLabel(RegExp(r'^19\d\d-\d\d-\d\d, ')), findsExactly(200));
      handle.dispose();
    });
  });

  testWidgets('a cut chart says how much it shows, in full in the smallest box', (t) async {
    final asked = await made(
      t,
      () => ask(ChartKind.column, [
        for (var i = 0; i < 1234; i++) ['c$i', 'x', i],
      ]),
    );
    for (final textScale in [1.0, 2.0]) {
      await t.pumpChart(asked, size: const Size(120, 80), textScale: textScale);
      final line = t.getRect(find.text('Showing 200 of 1,234.')), box = t.getRect(find.byKey(chartKey)).inflate(0.1);
      expect(box.contains(line.topLeft) && box.contains(line.bottomRight), isTrue);
    }
  });

  testWidgets('a picture has no pointer, focus or card', (t) async {
    for (final kind in [ChartKind.column, ChartKind.table]) {
      final asked = await made(
        t,
        () => ask(kind, [
          ['a', 'x', 1],
        ]),
      );
      await t.pumpChart(asked, offscreen: true);
      final view = find.byKey(chartKey);
      for (final type in [Focus, MouseRegion, GestureDetector, Scrollable, OverlayPortal]) {
        expect(
          find.descendant(of: view, matching: find.byType(type)),
          findsNothing,
          reason: '${kind.name}, $type',
        );
      }
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      expect(FocusManager.instance.primaryFocus!.debugLabel, isNot(anyOf('Chart', 'Table')));
    }
  });

  testWidgets('it isn\'t laid out or painted again without a change', (t) async {
    final asked = await made(t, twoSeries);
    await t.pumpChart(asked);
    final paints = PlotPainter.paints, layouts = ChartLabels.layouts, plot = stateOf(t).plot;
    // Another build with the same result, words that are equal, and the details.
    await t.pumpChart(asked);
    final pointer = await mouse(t, markAt(t, 0));
    await pointer.moveTo(markAt(t, 1));
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.sendKeyEvent(LogicalKeyboardKey.home);
    await t.pump();
    expect(card(t), isNotNull);
    expect(stateOf(t).plot, same(plot));
    expect((PlotPainter.paints, ChartLabels.layouts), (paints, layouts));
    // Nothing moves on its own.
    expect(t.binding.hasScheduledFrame, isFalse);
    await t.pumpChart(asked, brightness: Brightness.dark);
    await t.pumpAndSettle();
    expect(PlotPainter.paints, greaterThan(paints));
  });

  testWidgets('without the extensions of Noted it takes the colors of the brightness', (t) async {
    final asked = await made(t, twoSeries);
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        home: Material(
          child: ChartView(query: asked.query, result: asked.result),
        ),
      ),
    );
    expect(stateOf(t).plot.look.series[0], NotedColors.dark.binderBlue);
  });
}
