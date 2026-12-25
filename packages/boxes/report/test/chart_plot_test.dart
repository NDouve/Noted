// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What a chart takes from a result, and where it draws it.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';
import 'package:noted_box_report/src/chart/axis_plot.dart';
import 'package:noted_box_report/src/chart/chart_data.dart';
import 'package:noted_box_report/src/chart/chart_labels.dart';
import 'package:noted_box_report/src/chart/chart_look.dart';
import 'package:noted_box_report/src/chart/plot_layout.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedColors, contrastRatio;

import 'chart_test_support.dart';

/// The marks of [plot], without the ones that have no value.
List<Rect> _marks(PlotLayout plot) => [
  for (final (i, point) in plot.data.points.indexed)
    if (point.value != null) plot.anchorOf(i),
];

void main() {
  setUpAll(loadFonts);

  test('three kinds can\'t be drawn yet', () {
    expect(ChartKind.values.where((kind) => !canDraw(kind)), [ChartKind.matrix, ChartKind.histogram, ChartKind.combo]);
  });

  group('what is taken from a result', () {
    test('series are in the order of their values, and each measure is one', () async {
      final data = dataOf(
        await ask(
          ChartKind.column,
          [
            ['a', 'z', 1, 2],
            ['a', 'b', 3, 4],
          ],
          series: true,
          measures: const [sumOfV, sumOfW],
          unit: '€',
          unitOfW: 'kg',
        ),
        words: const ChartWords(names: {'m': 'Sold'}),
      );
      expect(data.series.map((one) => one.name), ['b · Sold', 'b · Sum of Costs', 'z · Sold', 'z · Sum of Costs']);
      expect([for (final point in data.points) (point.series, point.value)], [(0, 3), (1, 4), (2, 1), (3, 2)]);
      expect(data.valueTitle, '€, kg');
      // Not in the order the rows have them.
      final later = await ask(ChartKind.column, [
        ['a', 'z', 1],
        ['b', 'b', 3],
      ], series: true);
      expect(dataOf(later).series.map((one) => one.name), ['b', 'z']);
    });

    test('a count has no unit, unless it is given one', () async {
      const count = Measure(id: 'c', field: 'v', aggregation: Aggregation.count);
      const rows = Measure(id: 'r', field: null, aggregation: Aggregation.count);
      final asked = await ask(
        ChartKind.column,
        [
          ['a', 'x', 1],
        ],
        measures: const [count, rows, sumOfV],
        unit: '€',
      );
      expect(dataOf(asked).series.map((one) => (one.name, one.unit)), [
        ('Count of Sales', null),
        ('Rows', null),
        ('Sum of Sales', '€'),
      ]);
      final data = dataOf(asked, words: const ChartWords(units: {'c': 'sold'}));
      expect(data.series.first.unit, 'sold');
    });

    test('a missing value and empty text are two groups with their own names', () async {
      final data = dataOf(
        await ask(ChartKind.column, [
          [null, 'x', 1],
          ['', 'x', 2],
        ]),
      );
      expect([data.categoryText(0), data.categoryText(1)], ['(empty text)', '(no value)']);
    });

    test('columns, slices and points over the limit are cut and counted, and lines aren\'t', () async {
      final rows = [
        for (var i = 0; i < 1234; i++) ['c${'$i'.padLeft(4, '0')}', 'x', i + 1, i],
      ];
      for (final kind in [ChartKind.column, ChartKind.bar, ChartKind.pie, ChartKind.donut]) {
        final data = dataOf(await ask(kind, rows));
        expect((data.categoryCount, data.points.length), (200, 200));
        expect(data.categoryText(199), 'c0199');
        expect(data.cutLine, 'Showing 200 of 1,234.', reason: kind.name);
      }
      for (final kind in [ChartKind.line, ChartKind.area]) {
        final data = dataOf(await ask(kind, rows));
        expect((data.categoryCount, data.cutLine), (1234, null), reason: kind.name);
      }
      // The highest value isn't drawn, and still counts for the axis and the words.
      final data = dataOf(await ask(ChartKind.column, rows));
      expect(data.range!.max, 1234);
      expect(data.summary, contains('1,234 values'));
      expect(data.summary, contains('Highest: c1233, 1,234.'));
    });

    test('series over the limit are cut and counted', () async {
      final data = dataOf(
        await ask(ChartKind.line, [
          for (var i = 0; i < 300; i++) ['a', 's${'$i'.padLeft(3, '0')}', i],
        ], series: true),
      );
      expect((data.series.length, data.cutLine), (200, 'Showing 200 of 300 series.'));
    });

    group('a category whose series are all cut keeps its place:', () {
      const limits = ReportLimits(drawnGroups: 2);
      // The series a and b are drawn, and c isn't.
      List<List<Object?>> rows(List<Object> names) => [
        [names[0], 'a', 1],
        [names[1], 'c', 50],
        [names[2], 'b', 3],
        [names[3], 'c', 70],
      ];
      for (final (name, kind, by, names) in <(String, ChartKind, FieldType, List<Object>)>[
        ('line', ChartKind.line, FieldType.text, ['Ann', 'Bob', 'Cid', 'Dee']),
        (
          'dated line',
          ChartKind.line,
          FieldType.date,
          [
            for (final day in [0, 10, 40, 60]) DataDate(day),
          ],
        ),
        ('area', ChartKind.area, FieldType.text, ['Ann', 'Bob', 'Cid', 'Dee']),
        ('column', ChartKind.column, FieldType.text, ['Ann', 'Bob', 'Cid', 'Dee']),
        ('bar', ChartKind.bar, FieldType.text, ['Ann', 'Bob', 'Cid', 'Dee']),
      ]) {
        test(name, () async {
          final asked = await ask(kind, rows(names), by: by, series: true);
          final plot = plotOf<AxisPlot>(asked, limits: limits), data = plot.data;
          final isBar = kind == ChartKind.bar, isLine = kind == ChartKind.line || kind == ChartKind.area;
          final drawn = isLine ? 4 : 2;
          expect((data.categoryCount, data.points.length), (drawn, drawn));
          expect(data.cutLine, '${isLine ? '' : 'Showing 2 of 4. '}Showing 2 of 3 series.');
          for (var i = 0; i < drawn; i++) {
            final area = plot.areaOf(i), title = data.categoryText(i);
            expect(plot.hit(area.center), i);
            expect(area.inflate(1).contains(plot.anchorOf(i).center), isTrue);
            expect(data.detailsOf(i).title, title);
            expect(data.spokenRow(i), startsWith(title));
            if (i == 0) continue;
            final before = plot.areaOf(i - 1);
            expect(isBar ? area.top - before.top : area.left - before.left, greaterThan(20));
            expect(data.step(i - 1, ChartStep.nextCategory), i);
            expect(data.step(i, ChartStep.previousCategory), i - 1);
          }
          for (final i in isLine ? [1, 3] : [1]) {
            expect(data.detailsOf(i).lines, [(name: '', value: 'Values aren\'t shown')]);
            expect(data.detailsOf(i).style, isNull);
            expect(data.spokenRow(i), '${data.categoryText(i)}, Values aren\'t shown');
            expect(data.step(i, ChartStep.nextSeries), i);
          }
        });
      }

      test('between bars, stacked or not', () async {
        for (final kind in [ChartKind.column, ChartKind.bar]) {
          for (final stacked in [false, true]) {
            final asked = await ask(
              kind,
              [
                ['Ann', 'a', 1],
                ['Bob', 'd', 50],
                ['Cid', 'b', 3],
                ['Dee', 'c', 70],
              ],
              series: true,
              stacked: stacked,
            );
            final plot = plotOf<AxisPlot>(asked, limits: const ReportLimits(drawnGroups: 3)), data = plot.data;
            expect(data.cutLine, 'Showing 3 of 4. Showing 3 of 4 series.');
            expect([for (var i = 0; i < 3; i++) plot.hit(plot.areaOf(i).center)], [0, 1, 2]);
            expect(
              [for (var i = 0; i < 3; i++) data.spokenRow(i)],
              ['Ann, a: 1', 'Bob, Values aren\'t shown', 'Cid, b: 3'],
            );
          }
        }
      });
    });

    test('eight measures leave room for 25 series, and no category is lost', () async {
      final data = dataOf(
        await ask(
          ChartKind.column,
          [
            for (var i = 0; i < 30; i++) ['c${'$i'.padLeft(2, '0')}', 's${'$i'.padLeft(2, '0')}', i],
          ],
          series: true,
          measures: [for (var i = 0; i < 8; i++) Measure(id: 'm$i', field: 'v', aggregation: Aggregation.sum)],
        ),
      );
      expect((data.categoryCount, data.points.length), (30, 25 * 8 + 5));
      expect(data.cutLine, 'Showing 200 of 240 series.');
      expect(data.spokenRow(29), 'c29, Values aren\'t shown');
    });

    test('a series whose line goes on without a row is named with it, and not beyond its ends', () async {
      final asked = await ask(ChartKind.line, [
        ['1', 'a', 1],
        ['2', 'b', 1],
        ['3', 'a', null],
        ['3', 'b', 2],
        ['4', 'c', 2],
        ['5', 'a', 2],
      ], series: true);
      final data = dataOf(asked);
      expect(data.detailsOf(1).lines, [(name: 'b', value: '1'), (name: 'a', value: 'No rows')]);
      expect(data.spokenRow(1), '2, b: 1, a: No rows');
      expect(data.spokenRow(2), '3, a: No value, b: 2');
      expect(data.spokenRow(3), '4, c: 2, a: No rows');
      expect(data.spokenRow(4), '5, a: 2');
      // Bars have no line that goes on.
      expect(
        dataOf(
          await ask(ChartKind.column, [
            ['1', 'a', 1],
            ['2', 'b', 1],
            ['3', 'a', 1],
          ], series: true),
        ).spokenRow(1),
        '2, b: 1',
      );
      // Nor does a line go to a date that is missing.
      final dated = dataOf(
        await ask(
          ChartKind.line,
          [
            [const DataDate(0), 'a', 1],
            [const DataDate(1), 'b', 1],
            [null, 'a', 1],
          ],
          by: FieldType.date,
          series: true,
        ),
      );
      expect(dated.spokenRow(1), '1970-01-02, b: 1');
      expect([dated.hasSkips(0), dated.hasSkips(1)], [false, false]);
    });

    test('a card names five series without a row, and counts the rest', () async {
      final data = dataOf(
        await ask(ChartKind.line, [
          for (final day in ['1', '3'])
            for (var i = 0; i < 9; i++) [day, 's$i', 1],
          ['2', 's0', 1],
        ], series: true),
      );
      final lines = data.detailsOf(data.pointsIn(1).$1).lines;
      expect(lines.map((line) => line.name), ['s0', 's1', 's2', 's3', 's4', 's5', '3 more']);
      expect(data.spokenRow(1), endsWith('s8: No rows'));
    });

    test('the points of a large scatter chart are the same each time, from all of it', () async {
      final asked = await ask(ChartKind.scatter, [
        for (var i = 0; i < 12000; i++) ['a', 'x', i, i % 7],
      ]);
      final data = dataOf(asked), again = dataOf(asked);
      expect((data.points.length, data.cutLine), (5000, 'Showing 5,000 of 12,000.'));
      expect(data.points.map((point) => point.x), again.points.map((point) => point.x));
      expect(data.points.first.x, 0);
      expect(data.points.last.x, greaterThan(11990));
      expect({for (final point in data.points) point.x}, hasLength(5000));
    });

    test('dates and numbers of a line go up, whatever the sort, and columns keep it', () async {
      final rows = [
        for (final (month, value) in [(3, 9), (1, 5), (2, 7)]) [DataDate.of(2024, month, 1), 'x', value],
        [null, 'x', 1],
      ];
      const sort = QuerySort(by: 'm', descending: true);
      final line = dataOf(await ask(ChartKind.line, rows, by: FieldType.date, sort: sort));
      expect(line.categories.map((value) => '$value'), ['2024-01-01', '2024-02-01', '2024-03-01', 'null']);
      final column = dataOf(await ask(ChartKind.column, rows, by: FieldType.date, sort: sort));
      expect(column.categories.map((value) => '$value'), ['2024-03-01', '2024-02-01', '2024-01-01', 'null']);
    });

    test('the summary has the kind, the number of values and the highest and lowest', () async {
      final data = dataOf(
        await ask(
          ChartKind.column,
          [
            ['North', 'Shop', 12],
            ['South', 'Shop', -4],
            ['South', 'Web', null],
          ],
          series: true,
          unit: '€',
        ),
      );
      expect(
        data.summary,
        'Column chart, Sum of Sales (€) by Region. 2 values, 1 without one. '
        'Highest: North, Shop, 12 €. Lowest: South, Shop, -4 €.',
      );
    });

    test('the details have the category, the series and the value with its unit', () async {
      final asked = await ask(
        ChartKind.column,
        [
          [DataDate.of(2024, 4, 9), 'Shop', 1234.5],
          [DataDate.of(2024, 7, 9), 'Shop', null],
        ],
        by: FieldType.date,
        bucket: DateBucket.quarter,
        series: true,
        unit: '€',
      );
      final data = dataOf(asked);
      expect(data.detailsOf(0).title, 'Q2 2024');
      expect(data.detailsOf(0).lines, [(name: 'Shop', value: '1,234.5 €')]);
      // A value that is missing is never 0.
      expect(data.detailsOf(1).lines, [(name: 'Shop', value: 'No value')]);
      final other = dataOf(asked, words: ChartWords(format: (value, field) => '<${field?.id}>'));
      expect(other.detailsOf(0).lines.single.value, '<v> €');
    });

    test('a slice also has its share, and a point both numbers', () async {
      final rows = [
        ['a', 'x', 1, 5],
        ['b', 'x', 3, 6],
      ];
      expect(dataOf(await ask(ChartKind.pie, rows)).detailsOf(1).lines.last, (name: 'Share', value: '75%'));
      final point = dataOf(await ask(ChartKind.scatter, rows, unit: 'm', unitOfW: 'kg')).detailsOf(1);
      expect(point.lines, [(name: 'Sales', value: '3 m'), (name: 'Costs', value: '6 kg')]);
    });
  });

  group('columns and bars', () {
    test('stand on zero, below it when negative, and side by side', () async {
      final plot = plotOf<AxisPlot>(
        await ask(
          ChartKind.column,
          [
            ['a', 'x', 10, -5],
            ['b', 'x', 5, 10],
          ],
          measures: const [sumOfV, sumOfW],
        ),
      );
      final marks = _marks(plot), zero = plot.baseline;
      expect(marks.map((mark) => mark.bottom == zero), [true, false, true, true]);
      expect(marks[1].top, zero);
      expect(marks[0].height, closeTo(2 * marks[2].height, 0.01));
      expect(marks[1].height, closeTo(marks[2].height, 0.01));
      for (var i = 1; i < marks.length; i++) {
        expect(marks[i].left, greaterThanOrEqualTo(marks[i - 1].right));
      }
      expect(plot.scale.at(0), greaterThan(0));
    });

    test('bars go to the right, the first one on top', () async {
      final plot = plotOf<AxisPlot>(
        await ask(ChartKind.bar, [
          ['a', 'x', 10],
          ['b', 'x', -5],
        ]),
      );
      final marks = _marks(plot);
      expect((marks[0].left, marks[1].right), (plot.baseline, plot.baseline));
      expect(marks[0].width, closeTo(2 * marks[1].width, 0.01));
      expect(marks[1].top, greaterThan(marks[0].bottom));
    });

    test('stacks add up positive and negative values apart', () async {
      final asked = await ask(
        ChartKind.column,
        [
          ['a', 'p', 10],
          ['a', 'q', -4],
          ['a', 'r', 6],
          ['a', 's', -2],
          ['a', 't', null],
        ],
        series: true,
        stacked: true,
      );
      final plot = plotOf<AxisPlot>(asked), marks = _marks(plot), one = marks[2].height / 6;
      expect(marks, hasLength(4));
      expect(marks[0].bottom, closeTo(plot.baseline, 0.01));
      expect(marks[2].bottom, closeTo(marks[0].top, 0.01));
      expect(marks[1].top, closeTo(plot.baseline, 0.01));
      expect(marks[3].top, closeTo(marks[1].bottom, 0.01));
      expect(marks[0].height, closeTo(10 * one, 0.01));
      expect({for (final mark in marks) mark.left}, hasLength(1));
    });

    test('zero and a tiny value show, and a missing one doesn\'t', () async {
      final asked = await ask(ChartKind.column, [
        ['a', 'x', 1000000],
        ['b', 'x', 0],
        ['c', 'x', 0.001],
        ['d', 'x', null],
      ]);
      final plot = plotOf<AxisPlot>(asked);
      expect(_marks(plot).map((mark) => mark.height >= 1.5), everyElement(isTrue));
      expect(_marks(plot), hasLength(3));
      final painted = _PaintedPaths();
      plot.paint(painted);
      expect(painted.paths, 3);
    });
  });

  group('lines and areas', () {
    test('have a gap where a value is missing, and a marker for a point on its own', () async {
      final plot = plotOf<AxisPlot>(
        await ask(ChartKind.line, [
          for (final (i, value) in [1, 2, null, 5, null, 3, 4].indexed) ['$i', 'x', value],
        ]),
      );
      expect(plot.runs.single.map((run) => run.length), [2, 1, 2]);
    });

    test('go on over a date that another series has, and not over its own missing value', () async {
      final plot = plotOf<AxisPlot>(
        await ask(ChartKind.line, [
          ['1', 'a', 1],
          ['2', 'b', 1],
          ['3', 'a', 2],
          ['3', 'b', null],
          ['4', 'b', 2],
        ], series: true),
      );
      expect(plot.runs.map((runs) => runs.length), [1, 2]);
    });

    test('in a dense line, one that goes on without a row has a marker at each row', () async {
      final plot = plotOf<AxisPlot>(
        await ask(
          ChartKind.line,
          [
            for (var i = 0; i < 100; i++) ...[
              if (i != 50) [i, 'a', i],
              [i, 'b', i],
            ],
          ],
          by: FieldType.number,
          series: true,
        ),
      );
      final places = [for (var i = 0; i < 100; i++) plot.areaOf(i).center.dx];
      final marked = plot.markers.first.map((spot) => spot.dx).toList();
      expect(marked, hasLength(99));
      expect(marked.any((x) => (x - places[50]).abs() < 1), isFalse);
      expect(plot.markers.last.length, lessThan(12));
    });

    test('are apart between the largest numbers there are', () async {
      for (final kind in [ChartKind.line, ChartKind.area]) {
        final plot = plotOf<AxisPlot>(
          await ask(kind, [
            for (final x in [-1.7e308, 0, 1.7e308]) [x, 'x', 1],
          ], by: FieldType.number),
        );
        final x = [for (var i = 0; i < 3; i++) plot.anchorOf(i).center.dx];
        expect(x[1] - x[0], closeTo(x[2] - x[1], 1e-6));
        expect(x[1] - x[0], greaterThan(100));
        final zero = labelOf(plot, '0')!;
        expect(zero.rect.center.dx, closeTo(x[1], 1));
      }
    });

    test('are at their date, and a missing date is apart at the end', () async {
      final plot = plotOf<AxisPlot>(
        await ask(ChartKind.line, [
          [const DataDate(0), 'x', 1],
          [const DataDate(10), 'x', 1],
          [const DataDate(40), 'x', 1],
          [null, 'x', 1],
        ], by: FieldType.date),
      );
      final x = [for (var i = 0; i < 4; i++) plot.anchorOf(i).center.dx];
      expect((x[2] - x[1]) / (x[1] - x[0]), closeTo(3, 1e-6));
      expect(x[3], greaterThan(x[2] + 10));
      expect(plot.runs.single.map((run) => run.length), [3, 1]);
    });

    test('a line needs no zero, and an area has it', () async {
      final rows = [
        ['a', 'x', 1000],
        ['b', 'x', 1010],
      ];
      expect(plotOf<AxisPlot>(await ask(ChartKind.line, rows)).scale.at(0), lessThan(0));
      final area = plotOf<AxisPlot>(await ask(ChartKind.area, rows));
      expect(area.scale.at(0), 0);
      expect(area.baseline, area.plot.bottom);
    });

    test('are thinned in each column of pixels, with the first, last and extreme values', () {
      final random = math.Random(3);
      final points = [
        for (var i = 0; i < 20000; i++)
          Offset(i / 50, i == 777 ? -900 : (i == 15555 ? 900 : random.nextDouble() * 100)),
      ];
      final thin = thinLine(points);
      expect(thin.length, lessThanOrEqualTo(4 * 400));
      expect((thin.first, thin.last), (points.first, points.last));
      expect(thin, containsAll([points[777], points[15555]]));
      for (var i = 1; i < thin.length; i++) {
        expect(thin[i].dx, greaterThan(thin[i - 1].dx));
      }
      expect(thinLine(points.sublist(0, 1)), points.sublist(0, 1));
      expect(thinLine(const []), isEmpty);
    });

    test('a long line is drawn with few points and keeps its gaps', () async {
      final plot = plotOf<AxisPlot>(
        await ask(ChartKind.line, [
          for (var i = 0; i < 5000; i++) [DataDate(i), 'x', i == 2500 ? null : i % 97],
        ], by: FieldType.date),
      );
      expect(plot.runs.single, hasLength(2));
      expect(plot.runs.single.fold(0, (sum, run) => sum + run.length), lessThan(4 * 500));
    });
  });

  group('pies and donuts', () {
    test('slices go round from the top by their share, and zero has no arc', () async {
      final asked = await ask(ChartKind.pie, [
        ['a', 'x', 1],
        ['b', 'x', 0],
        ['c', 'x', 3],
        ['d', 'x', null],
      ]);
      final plot = plotOf<RoundPlot>(asked);
      expect(plot.data.points, hasLength(4));
      expect(plot.drawnSlices, 2);
      final painted = _PaintedPaths();
      plot.paint(painted);
      expect(painted.paths, 2);
      final middle = plot.center;
      expect(plot.hit(middle + const Offset(20, -20)), 0);
      expect(plot.hit(middle + const Offset(20, 20)), 2);
      expect(plot.hit(middle + const Offset(-20, -20)), 2);
      expect(plot.hit(Offset.zero), isNull);
      expect(labelOf(plot, '25%'), isNotNull);
      expect(labelOf(plot, '0%'), isNull);
    });

    test('one slice is a whole ring, with the sum in the middle', () async {
      final asked = await ask(ChartKind.donut, [
        ['a', 'x', 1234],
      ], unit: '€');
      final plot = plotOf<RoundPlot>(asked);
      expect(plot.ringOf(0).contains(plot.center), isFalse);
      expect(plot.hit(plot.center), isNull);
      for (final direction in [0.1, 1.6, 3.1, 4.6]) {
        expect(plot.hit(plot.center + Offset.fromDirection(direction, 90)), 0);
        expect(plot.ringOf(0).contains(plot.center + Offset.fromDirection(direction, 90)), isTrue);
      }
      expect(labelOf(plot, '1,234 €'), isNotNull);
    });

    test('averages have no sum', () async {
      const average = Measure(id: 'm', field: 'v', aggregation: Aggregation.average);
      final plot = plotOf<RoundPlot>(
        await ask(
          ChartKind.donut,
          [
            ['a', 'x', 5],
            ['b', 'x', 5],
          ],
          measures: const [average],
        ),
      );
      expect(labelOf(plot, 'Total'), isNull);
    });

    group('of a top list', () {
      Future<Asked> askTop(ChartKind kind, {int top = 2}) => ask(kind, [
        ['a', 'x', 50],
        ['b', 'x', 30],
        ['c', 'x', 20],
      ], top: top);

      test('say what the middle is the sum of', () async {
        final plot = plotOf<RoundPlot>(await askTop(ChartKind.donut));
        final [name, sum, rest] = [
          for (final text in ['Top 2', '80', 'of 100']) labelOf(plot, text)!.rect,
        ];
        expect((name.bottom <= sum.top, sum.bottom <= rest.top), (true, true));
        expect(labelOf(plot, 'Total'), isNull);
        // A smaller hole has the name, and no hole has the number alone.
        for (var side = 60.0; side < 300; side += 4) {
          final small = plotOf<RoundPlot>(await askTop(ChartKind.donut), size: Size.square(side));
          if (labelOf(small, '80') != null) expect(labelOf(small, 'Top 2'), isNotNull, reason: '$side');
        }
      });

      test('say of what each share is', () async {
        for (final kind in [ChartKind.pie, ChartKind.donut]) {
          final data = dataOf(await askTop(kind));
          expect(data.detailsOf(0).lines.last, (name: 'Share of the top 2', value: '63%'));
          expect(data.spokenRow(1), endsWith('Share of the top 2: 38%'));
          expect(data.cutLine, 'Shares of the top 2.');
        }
      });

      test('that leaves nothing out are of the total', () async {
        final asked = await askTop(ChartKind.donut, top: 3);
        expect(labelOf(plotOf(asked), 'Total'), isNotNull);
        expect(dataOf(asked).detailsOf(0).lines.last.name, 'Share');
        expect(dataOf(asked).cutLine, isNull);
        expect(dataOf(await askTop(ChartKind.column)).cutLine, isNull);
      });
    });
  });

  group('a year or a code as a name has no commas', () {
    const years = [
      [2023, 'x', 1500],
      [2024, 'x', 2500],
      [10115, 'x', 3500],
    ];

    test('under columns, in details and in words', () async {
      final asked = await ask(ChartKind.column, years, by: FieldType.number);
      final data = dataOf(asked);
      expect(data.detailsOf(1).title, '2024');
      expect(data.detailsOf(1).lines.single.value, '2,500');
      expect(data.summary, contains('Highest: 10115, 3,500.'));
      expect(labelOf(plotOf(asked), '10115'), isNotNull);
      expect(labelOf(plotOf(asked), '2024'), isNotNull);
    });

    test('on the scale of a line and under a scatter chart', () async {
      final line = plotOf(
        await ask(ChartKind.line, [
          for (var year = 2020; year < 2026; year++) [year, 'x', 1],
        ], by: FieldType.number),
      );
      expect(labelOf(line, '2022'), isNotNull);
      final points = await ask(ChartKind.scatter, [
        for (var year = 2020; year < 2026; year++) ['a', 'x', year, 1],
      ]);
      expect(labelOf(plotOf(points), '2022'), isNotNull);
      expect(dataOf(points).detailsOf(4).lines.first.value, '2024');
    });
  });

  group('axes', () {
    test('say what the values are, with the unit', () async {
      final asked = await ask(ChartKind.column, [
        ['a', 'x', 5],
      ], unit: 'kg');
      expect(labelOf(plotOf(asked), 'Sum of Sales (kg)'), isNotNull);
      final points = await ask(
        ChartKind.scatter,
        [
          ['a', 'x', 5, 7],
          ['a', 'x', 6, 9],
        ],
        unit: 'm',
        unitOfW: 'kg',
      );
      expect(labelOf(plotOf(points), 'Sales (m)'), isNotNull);
      expect(labelOf(plotOf(points), 'Costs (kg)'), isNotNull);
    });

    test('names are level when they fit, then short, turned, or some of them', () async {
      Future<AxisPlot> columns(int count, String name, [Size size = const Size(480, 300)]) async => plotOf<AxisPlot>(
        await ask(ChartKind.column, [
          for (var i = 0; i < count; i++) ['$name$i', 'x', 1],
        ]),
        size: size,
      );
      List<PlacedLabel> named(AxisPlot plot) => plot.labels.where((label) => label.at.dy > plot.plot.bottom).toList();

      final level = named(await columns(4, 'Name '));
      expect(level.map((label) => (label.painter.plainText, label.isTurned)), [
        for (var i = 0; i < 4; i++) ('Name $i', false),
      ]);
      final short = named(
        plotOf<AxisPlot>(
          await ask(ChartKind.column, [
            for (final name in ['First', 'Second', 'Third', 'Fourth']) ['$name of the names that are too long', 'x', 1],
          ]),
          size: const Size(480, 300),
        ),
      );
      expect(short.map((label) => (label.painter.didExceedMaxLines, label.isTurned)), everyElement((true, false)));
      expect(short, hasLength(4));
      final turned = named(await columns(12, 'Category name '));
      expect(turned, hasLength(12));
      expect(turned.map((label) => label.isTurned), everyElement(isTrue));
      final some = named(await columns(150, 'Category '));
      expect(some.length, inInclusiveRange(8, 30));
    });

    /// What the axis shows of each of [names], which are in the order of text.
    Future<(List<String>, ChartData)> shown(
      List<String> names, {
      ChartKind kind = ChartKind.column,
      Size size = const Size(480, 300),
    }) async {
      final asked = await ask(kind, [
        for (final (i, name) in names.indexed) [name, 'x', i + 1],
      ]);
      final plot = plotOf<AxisPlot>(asked, size: size);
      final labels = [
        for (final label in plot.labels)
          if (kind == ChartKind.bar ? label.rect.right < plot.plot.left : label.at.dy > plot.plot.bottom)
            // What is seen: a text that is cut shows its start only.
            label.painter.didExceedMaxLines
                ? label.painter.plainText.substring(
                    0,
                    label.painter.getPositionForOffset(Offset(label.painter.width, 4)).offset - 1,
                  )
                : label.painter.plainText,
      ];
      return (labels, dataOf(asked));
    }

    test('names that would be cut to the same text show where they differ', () async {
      const start = 'Extremely long name of a region in the ';
      for (final (kind, size) in [
        (ChartKind.column, const Size(480, 300)),
        (ChartKind.bar, const Size(300, 300)),
        // Turned.
        (ChartKind.column, const Size(240, 400)),
      ]) {
        const ends = ['east', 'north', 'south', 'west'];
        final names = [for (final end in ends) '$start$end'];
        final (labels, data) = await shown(names, kind: kind, size: size);
        expect(labels.toSet(), hasLength(4), reason: '$kind $size: $labels');
        for (final (i, end) in ends.indexed) {
          expect(labels[i], allOf(startsWith('…'), endsWith(end)));
          expect(data.detailsOf(i).title, names[i]);
          expect(data.spokenRow(i), contains(names[i]));
        }
      }
    });

    test('names of two groups stay apart, a name alone keeps its start', () async {
      final (labels, _) = await shown(
        [
          'Another name that is too long',
          for (final group in ['east', 'west'])
            for (final n in [1, 2]) 'Extremely long name of the region $group, which has a long part $n',
        ],
        kind: ChartKind.bar,
        size: const Size(300, 300),
      );
      expect(labels.first, startsWith('Another'));
      expect([for (final label in labels.skip(1)) label.substring(0, 5)], ['…east', '…east', '…west', '…west']);
      final (short, _) = await shown(['North', 'South']);
      expect(short, ['North', 'South']);
    });

    test('names of other letters are dropped by whole characters', () async {
      final (labels, _) = await shown([
        for (final end in ['a', 'b', 'c']) '${'👩‍👩‍👧' * 30}$end',
      ]);
      for (final label in labels) {
        expect(label.replaceAll('…', ''), matches(RegExp('^(👩‍👩‍👧)*[abc]\$', unicode: true)));
      }
      expect(labels.toSet(), hasLength(3));
    });

    test('dates have the year below the first one and where it changes', () async {
      final plot = plotOf<AxisPlot>(
        await ask(
          ChartKind.column,
          [
            for (var i = 0; i < 4; i++) [DataDate.of(2023 + (i + 10) ~/ 12, (i + 10) % 12 + 1, 1), 'x', 5],
          ],
          by: FieldType.date,
          bucket: DateBucket.month,
        ),
      );
      final texts = [
        for (final label in plot.labels)
          if (label.at.dy > plot.plot.bottom) label.painter.plainText,
      ];
      expect(texts, ['Nov', '2023', 'Dec', 'Jan', '2024', 'Feb']);
    });

    test('a small chart gives up its title, then its labels, never its marks', () async {
      final asked = await ask(ChartKind.column, [
        for (var i = 0; i < 5; i++) ['Name $i', 'x', i + 1],
      ]);
      final small = plotOf<AxisPlot>(asked, size: const Size(140, 100));
      expect(labelOf(small, 'Sum of Sales'), isNull);
      expect(labelOf(small, '0'), isNotNull);
      final tiny = plotOf<AxisPlot>(asked, size: const Size(60, 36));
      expect(tiny.labels, isEmpty);
      expect(_marks(tiny), hasLength(5));
      expect(tiny.plot.width, greaterThan(50));
    });

    test('only the texts that show are laid out', () async {
      final many = [
        for (var i = 0; i < 5000; i++) ['Category $i', 'x', i],
      ];
      for (final kind in [ChartKind.column, ChartKind.bar, ChartKind.line]) {
        final asked = await ask(kind, many);
        final before = ChartLabels.layouts, plot = plotOf(asked);
        expect(ChartLabels.layouts - before, lessThanOrEqualTo(plot.labels.length + 4), reason: kind.name);
        expect(plot.labels.length, lessThan(60));
      }
    });

    test('a text that is still shown isn\'t laid out again', () async {
      final data = dataOf(
        await ask(ChartKind.column, [
          for (var i = 0; i < 5; i++) ['Name $i', 'x', i + 1],
        ]),
      );
      final labels = ChartLabels(), look = ChartLook.from(lightTheme);
      addTearDown(labels.dispose);
      void arrange(Size size) {
        labels.begin();
        PlotLayout.of(data, size, look, labels);
        labels.end();
      }

      arrange(const Size(480, 300));
      final before = ChartLabels.layouts;
      arrange(const Size(481, 300));
      expect(ChartLabels.layouts, before);
    });
  });

  group('pointing', () {
    test('at a column needs only its place, also for a value that is missing', () async {
      final plot = plotOf<AxisPlot>(
        await ask(
          ChartKind.column,
          [
            ['a', 'x', 10, 1],
            ['b', 'x', null, 1],
          ],
          measures: const [sumOfV, sumOfW],
        ),
      );
      final area = plot.plot;
      Offset at(double part) => Offset(area.left + part * area.width, area.top + 2);
      expect([at(0.2), at(0.3), at(0.7), at(0.8)].map(plot.hit), [0, 1, 2, 3]);
      expect(plot.hit(Offset(area.center.dx, area.bottom + 30)), isNull);
    });

    test('at a stack finds the part', () async {
      final plot = plotOf<AxisPlot>(
        await ask(
          ChartKind.bar,
          [
            ['a', 'p', 10],
            ['a', 'q', 10],
            ['a', 'r', -10],
          ],
          series: true,
          stacked: true,
        ),
      );
      for (var i = 0; i < 3; i++) {
        expect(plot.hit(plot.anchorOf(i).center), i);
      }
    });

    test('at lines and points finds the nearest', () async {
      final asked = await ask(
        ChartKind.line,
        [
          for (var i = 0; i < 12; i++) ...[
            [DataDate(i * i), 'low', 1],
            [DataDate(i * i), 'high', 9],
          ],
        ],
        by: FieldType.date,
        series: true,
      );
      final plot = plotOf<AxisPlot>(asked);
      for (final i in [0, 1, 10, 11, 22, 23]) {
        expect(plot.hit(plot.anchorOf(i).center + const Offset(0.2, 3)), i);
      }
      final scatter = plotOf<AxisPlot>(
        await ask(ChartKind.scatter, [
          for (var i = 0; i < 5; i++) ['a', 'x', i, i],
        ]),
      );
      expect(scatter.hit(scatter.anchorOf(3).center + const Offset(5, 5)), 3);
      expect(scatter.hit(scatter.plot.topLeft + const Offset(4, 4)), isNull);
    });
  });

  group('colors', () {
    test('of series are tokens in the agreed order, and come again with another sign', () {
      for (final theme in [lightTheme, darkTheme]) {
        final look = ChartLook.from(theme);
        final signs = {
          for (var i = 0; i < 25; i++)
            (look.colorOf(SeriesStyle(i)), SeriesStyle(i).marker, SeriesStyle(i).pattern, SeriesStyle(i).dashes.join()),
        };
        expect(signs, hasLength(25));
        for (var i = 0; i < 20; i++) {
          expect(look.colorOf(SeriesStyle(i)), look.colorOf(SeriesStyle(i + 5)));
          expect(SeriesStyle(i).marker, isNot(SeriesStyle(i + 5).marker));
          expect(SeriesStyle(i).pattern, isNot(SeriesStyle(i + 5).pattern));
        }
        // Lines next to each other are told apart by more than color.
        expect({for (var i = 0; i < 5; i++) SeriesStyle(i).marker}, hasLength(5));
      }
    });

    test('have 3:1 on the surface as marks and lines, and 4.5:1 as text', () {
      for (final theme in [lightTheme, darkTheme]) {
        final look = ChartLook.from(theme);
        for (var i = 0; i < 5; i++) {
          expect(contrastRatio(look.series[i], look.surface), greaterThanOrEqualTo(3), reason: '$i');
        }
        expect(contrastRatio(look.accent, look.surface), greaterThanOrEqualTo(3));
        expect(contrastRatio(look.muted, look.surface), greaterThanOrEqualTo(4.5));
        expect(contrastRatio(look.text, look.surface), greaterThanOrEqualTo(4.5));
        expect(look.small.color, look.muted);
      }
    });

    test('are blue, orange, green, purple and teal', () {
      for (final (theme, colors) in [(lightTheme, NotedColors.light), (darkTheme, NotedColors.dark)]) {
        final look = ChartLook.from(theme);
        expect(
          [for (var i = 0; i < 5; i++) look.series[i]],
          [colors.binderBlue, colors.binderOrange, colors.binderGreen, colors.binderPurple, colors.binderTeal],
        );
      }
    });
  });

  test('the keyboard goes by category, by series, and through all of a single series', () async {
    final data = dataOf(
      await ask(ChartKind.column, [
        ['a', 'p', 1],
        ['a', 'q', 1],
        ['b', 'q', 1],
        ['c', 'p', 1],
        ['c', 'q', 1],
      ], series: true),
    );
    int? go(int? from, List<ChartStep> steps) => steps.fold(from, data.step);
    expect(go(null, [ChartStep.nextCategory]), 0);
    expect(go(1, [ChartStep.nextCategory]), 2);
    expect(go(1, [ChartStep.nextCategory, ChartStep.nextCategory]), 4);
    expect(go(1, [ChartStep.nextCategory, ChartStep.nextCategory, ChartStep.nextCategory]), 4);
    expect(go(0, [ChartStep.nextSeries, ChartStep.nextSeries]), 1);
    expect(go(4, [ChartStep.previousSeries, ChartStep.previousCategory]), 2);
    expect(go(2, [ChartStep.last]), 4);
    expect(go(2, [ChartStep.first]), 0);
    final single = dataOf(
      await ask(ChartKind.pie, [
        for (final name in ['a', 'b', 'c']) [name, 'x', 1],
      ]),
    );
    expect(single.step(0, ChartStep.nextSeries), 1);
    expect(single.step(1, ChartStep.previousCategory), 0);
  });
}

/// Counts the filled paths.
class _PaintedPaths extends Fake implements Canvas {
  int paths = 0;

  @override
  void drawPath(Path path, Paint paint) {
    if (paint.style == PaintingStyle.fill) paths++;
  }

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) {}

  @override
  void drawParagraph(Object paragraph, Offset offset) {}
}
