// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';
import 'package:noted_box_report/report_model.dart';
import 'package:noted_box_report/src/chart/chart_table.dart';
import 'package:noted_box_report/src/chart/plot_layout.dart';
import 'package:noted_box_report/src/chart/value_scale.dart';
import 'package:noted_box_report/src/visual/source_picker.dart' show sheetOfferKey;

import 'chart_test_support.dart';
import 'model_test_support.dart';
import 'page_test_support.dart';
import 'report_test_support.dart';
import 'visual_ui_support.dart' show VisualWorld, placed, sheetAt;

const _number = FieldType.number, _text = FieldType.text;

const _low = Measure(id: 'low', field: 'v', aggregation: Aggregation.min);
const _high = Measure(id: 'high', field: 'v', aggregation: Aggregation.max);

/// Rows of the group `a` with a year each.
List<List<Object?>> _years(int from, int to) => [
  for (var year = from; year <= to; year++) ['a', 'x', year, year - from],
];

/// The kind, the field of the group and the measure of the default chart for
/// columns of [types], of which those named [years] read as years.
String _default(Map<String, FieldType> types, Set<String> years) {
  final names = [...types.keys];
  final data = VisualCommands.pickSource(
    VisualData.empty(),
    SheetRef(box: 's', sheet: 'id-Main', header: true),
    columnsNamed(names),
    [...types.values],
    years: {for (final name in years) names.indexOf(name)},
  );
  final measure = data.chart.measures.single;
  return '${data.chart.kind!.name} by ${data.field(data.chart.dimension)?.name}: ${measureName(data, measure)}';
}

/// The snapshot rows of a chart of [json] over [rows] of `year` and `amount`.
Future<List<String>> _kept(Map<String, Object?> json, List<List<Object?>> rows) async {
  final data = visualOf({
    'v': 1,
    'source': mainSheet,
    'fields': [
      {'id': 'f1', 'name': 'year', 'type': 'number'},
      {'id': 'f2', 'name': 'amount', 'type': 'number'},
    ],
    'chart': json,
  });
  final result = await answer(chartQuery(data).toQuery(), MemoryTable(['year', 'amount'], rows));
  return resultToKeep(data, result, 'Sheet').lines.skip(1).toList();
}

void main() {
  group('a number field reads as years', () {
    Future<Set<int>?> years(List<Object?> values, [FieldType type = _number]) => yearColumns(
      MemoryTable(
        ['a'],
        [
          for (final value in values) [value],
        ],
      ),
      [type],
    );

    test('when each value is whole and from 1800 to 2199, and there is one', () async {
      expect(await years([1800.0, 2199.0, null]), {0});
      expect(await years([2024.0, 1799.0]), isEmpty);
      expect(await years([2200.0, 2024.0]), isEmpty);
      expect(await years([2024.0, 2024.5]), isEmpty);
      expect(await years([null, null]), isEmpty);
      expect(await years([]), isEmpty);
      expect(await years(['2024'], _text), isEmpty);
    });

    test('whatever a filter leaves', () async {
      Future<Set<String>> found(double other) async {
        const kind = DataField(id: 'k', name: 'k', type: _text), value = DataField(id: 'v', name: 'v', type: _number);
        final result = await answer(
          const RowQuery(
            fields: [value],
            columns: ['v'],
            filters: [
              Filter(kind, PickValues(['in'])),
            ],
          ),
          MemoryTable(
            ['k', 'v'],
            [
              ['in', 2000.0],
              ['out', other],
            ],
          ),
        );
        return result.years;
      }

      expect(await found(1999), {'v'});
      expect(await found(3), isEmpty, reason: 'an amount of 2,000 is no year');
    });
  });

  group('years have no commas', () {
    test('in the rows of a table, where another number has', () async {
      final asked = await ask(
        ChartKind.table,
        [
          ['a', 'x', 2023, 1500],
          ['b', 'x', 2024, 2],
        ],
        columns: const ['v', 'w'],
      );
      final table = ChartTableData(asked.query, asked.result);
      expect([table.textAt(0, 0), table.spokenAt(1, 0), table.textAt(0, 1)], ['2023', '2024', '1,500']);
    });

    test('as the highest and the lowest, and sums and averages do', () async {
      const average = Measure(id: 'mid', field: 'v', aggregation: Aggregation.average);
      final measures = [_low, _high, sumOfV, average];
      final asked = await ask(ChartKind.table, _years(2020, 2022), measures: measures);
      final table = ChartTableData(asked.query, asked.result);
      expect([for (var i = 1; i < 5; i++) table.textAt(0, i)], ['2020', '2022', '6,063', '2,021']);
    });

    testWidgets('as one number', (t) async {
      final asked = await t.runAsync(() => ask(ChartKind.kpi, _years(2020, 2022), measures: const [_high]));
      await t.pumpChart(asked!);
      expect(find.text('2022'), findsOneWidget);
      final sum = await t.runAsync(() => ask(ChartKind.kpi, _years(2020, 2022)));
      await t.pumpChart(sum!);
      expect(find.text('6,063'), findsOneWidget);
    });

    test('in the details, the words and on the axis of columns', () async {
      final asked = await ask(ChartKind.column, _years(2020, 2022), measures: const [_high]);
      final data = dataOf(asked);
      expect(data.detailsOf(0).lines.single.value, '2022');
      expect(data.spokenRow(0), 'a, Highest Sales: 2022');
      expect(data.summary, contains('1 value. a, 2022.'));
      expect(labelOf(plotOf(asked), '2000'), isNotNull);
    });

    test('at both sides of a scatter chart, where another number has', () async {
      final years = dataOf(await ask(ChartKind.scatter, _years(2020, 2025)));
      expect([for (final line in years.detailsOf(4).lines) line.value], ['2024', '4']);
      final amounts = await ask(ChartKind.scatter, [
        ['a', 'x', 1500, 2020],
        ['a', 'x', 5500, 2022],
      ]);
      expect([for (final line in dataOf(amounts).detailsOf(1).lines) line.value], ['5,500', '2022']);
      expect(labelOf(plotOf(amounts), '2021'), isNotNull);
      expect(labelOf(plotOf(amounts), '4,000'), isNotNull);
    });

    test('in the snapshot', () async {
      const rows = [
        [2023.0, 1500.0],
        [2024.0, 2500.0],
      ];
      expect(await _kept({'kind': 'scatter', 'x': 'f1', 'y': 'f2'}, rows), ['2023\t1,500', '2024\t2,500']);
      expect(await _kept({'kind': 'scatter', 'x': 'f2', 'y': 'f1'}, rows), ['1,500\t2023', '2,500\t2024']);
      final columns = {
        'kind': 'table',
        'columns': ['f1', 'f2'],
      };
      expect(await _kept(columns, rows), ['2023\t1,500', '2024\t2,500']);
      List<Object?> measured(String aggregation) => [
        {'id': 'm', 'field': 'f1', 'aggregation': aggregation},
      ];
      expect(await _kept({'kind': 'kpi', 'measures': measured('max')}, rows), ['2024']);
      expect(await _kept({'kind': 'kpi', 'measures': measured('sum')}, rows), ['4,047']);
    });
  });

  group('the default chart', () {
    test('never adds up years', () {
      expect(
        _default({'year': _number, 'country': _text, 'amount': _number}, {'year'}),
        'column by country: Sum of amount',
      );
      expect(_default({'year': _number, 'country': _text}, {'year'}), 'column by country: Rows');
    });

    test('groups by them when there is no date or text', () {
      expect(_default({'year': _number, 'amount': _number}, {'year'}), 'column by year: Sum of amount');
      expect(_default({'amount': _number, 'year': _number}, {'year'}), 'column by year: Sum of amount');
      expect(_default({'year': _number}, {'year'}), 'column by year: Rows');
      expect(_default({'amount': _number}, {}), 'kpi by null: Sum of amount');
    });

    testWidgets('of a Sheet that is picked and starts with years', (t) async {
      final w = VisualWorld(t, [
        placed(visual('v', {'v': 1})),
        sheetAt(const [
          ['year', 'amount'],
          [2023, 5],
          [2024, 6],
        ]),
      ]);
      await w.pump();
      await w.press(find.byKey(sheetOfferKey('s', 'id-Main')));
      expect(w.snapshot, contains('year\tSum of amount\n2023\t5\n2024\t6'));
    });
  });

  group('ticks over whole numbers', () {
    test('are whole', () {
      List<double> ticks(double low, double high, int intervals) =>
          ValueScale.nice((min: low, max: high), intervals: intervals, tight: true, isWhole: true).ticks;
      expect(ticks(2023, 2025, 8), [2023, 2024, 2025]);
      expect(ticks(2020, 2030, 4), [2020, 2025, 2030]);
      expect(ticks(0, 100, 4), [0, 25, 50, 75, 100]);
    });

    test('under a line, under a scatter chart and beside it', () async {
      const rows = [
        [2023, 'x', 2023, 1],
        [2024, 'x', 2024, 2],
        [2025, 'x', 2025, 3],
      ];
      Iterable<String> numbersOf(PlotLayout plot) =>
          plot.labels.map((label) => label.painter.plainText).where((text) => double.tryParse(text) != null);
      for (final kind in [ChartKind.line, ChartKind.scatter]) {
        final numbers = numbersOf(plotOf(await ask(kind, rows, by: _number)));
        if (kind == ChartKind.line) expect(numbers, containsAll(['2023', '2024', '2025']));
        if (kind == ChartKind.scatter) expect(numbers, everyElement(isNot(contains('.'))));
      }
      final halves = await ask(ChartKind.line, const [
        [2.5, 'x', 1],
        [4, 'x', 2],
      ], by: _number);
      expect(numbersOf(plotOf(halves)), contains('3.00'), reason: 'a fraction needs them');
    });
  });
}
