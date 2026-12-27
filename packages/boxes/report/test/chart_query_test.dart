// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';

import 'report_test_support.dart';

void main() {
  final fields = [field('g', text), field('s', text), field('v', number)];
  Measure measure(String id) => Measure(id: id, field: 'v', aggregation: Aggregation.sum);
  final one = [measure('m')], two = [measure('m'), measure('m2')];

  ChartQuery chart(
    ChartKind kind, {
    String? dimension = 'g',
    String? series,
    List<Measure>? measures,
    bool isStacked = false,
    List<ChartMark> marks = const [ChartMark.column, ChartMark.line],
    String? secondaryAxis,
    TopGroups? top,
  }) => ChartQuery(
    kind: kind,
    fields: fields,
    dimension: dimension,
    series: series,
    measures: measures ?? one,
    isStacked: isStacked,
    marks: marks,
    secondaryAxis: secondaryAxis,
    top: top,
  );

  void refused(ChartQuery chart, String sentence) =>
      expect(chart.toQuery, refuses(NoteCode.invalidQuery, sentence), reason: chart.kind.name);

  test('a kind says what it still needs', () {
    const grouped = [ChartKind.bar, ChartKind.column, ChartKind.line, ChartKind.area, ChartKind.pie, ChartKind.donut];
    for (final kind in grouped) {
      refused(chart(kind, dimension: null), 'Pick a field to group by.');
      refused(chart(kind, measures: []), 'Pick a value to show.');
    }
    refused(chart(ChartKind.kpi, measures: []), 'Pick a value to show.');
    refused(chart(ChartKind.combo), 'Pick 2 values to show.');
    refused(chart(ChartKind.combo, dimension: null, measures: two), 'Pick a field to group by.');
    refused(chart(ChartKind.matrix), 'Pick a field for the columns.');
    refused(chart(ChartKind.matrix, dimension: null, series: 's'), 'Pick a field to group by.');
    refused(chart(ChartKind.scatter), 'Pick a number field for each axis.');
    refused(chart(ChartKind.histogram), 'Pick the number field to count.');
  });

  test('a kind says when it has too many values', () {
    for (final kind in [ChartKind.pie, ChartKind.donut, ChartKind.kpi]) {
      refused(chart(kind, measures: two), 'This chart shows 1 value, not 2.');
    }
    refused(chart(ChartKind.bar, measures: two, isStacked: true), 'This chart shows 1 value, not 2.');
    refused(chart(ChartKind.combo, measures: [...two, measure('m3')]), 'This chart shows 2 values, not 3.');
    expect(chart(ChartKind.bar, measures: two).toQuery(), isA<GroupQuery>());
  });

  test('a combo\'s axis has zero where columns stand on it', () {
    List<(List<String>, bool)> axes(List<ChartMark> marks, [String? secondary]) => [
      for (final axis
          in (chart(ChartKind.combo, measures: two, marks: marks, secondaryAxis: secondary).toQuery() as GroupQuery)
              .valueAxes)
        (axis.measures, axis.fromZero),
    ];
    const column = ChartMark.column, line = ChartMark.line;
    expect(axes([column, line]).toString(), '[([m, m2], true)]');
    expect(axes([line, line]).toString(), '[([m, m2], false)]');
    expect(axes([column, line], 'm2').toString(), '[([m], true), ([m2], false)]');
    expect(axes([column, line], 'm').toString(), '[([m2], false), ([m], true)]');
    refused(chart(ChartKind.combo, measures: two, secondaryAxis: 'x'), 'The visual has no value “x”.');
    refused(
      chart(ChartKind.combo, measures: two, marks: [column]),
      'A combo chart needs a mark for each of its two values.',
    );
  });

  test('what a kind has no use for is ignored', () {
    final kpi = chart(ChartKind.kpi, series: 's', top: const TopGroups(1, 'm')).toQuery() as GroupQuery;
    expect((kpi.dimension, kpi.series, kpi.top, kpi.alwaysOneRow), (null, null, null, true));
    final pie = chart(ChartKind.pie, series: 's').toQuery() as GroupQuery;
    expect((pie.series, pie.isWhole), (null, true));
  });
}
