// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../data/chart_query.dart';
import '../data/query.dart';
import '../data/refusal.dart';
import 'visual_data.dart';

/// The measures that the kind of [chart] shows: a kind for fewer takes the
/// first ones and leaves the rest alone.
List<VisualMeasure> usedMeasures(VisualChart chart) => switch (chart.kind) {
  ChartKind.kpi || ChartKind.pie || ChartKind.donut => chart.measures.take(1).toList(),
  ChartKind.bar || ChartKind.column when chart.isStacked => chart.measures.take(1).toList(),
  ChartKind.combo => chart.measures.take(2).toList(),
  ChartKind.scatter || ChartKind.histogram || null => const [],
  ChartKind.table when chart.columns.isNotEmpty => const [],
  _ => chart.measures,
};

/// The sort of [data] when what it shows can be sorted so: rows by a field,
/// groups by a value they have or by themselves. Another one is left over from
/// before a switch or a merge, and isn't asked for.
({String? by, bool descending})? usedSort(VisualData data) {
  final chart = data.chart, sort = chart.sort, by = sort?.by;
  final fits = chart.kind == ChartKind.table && chart.columns.isNotEmpty
      ? data.field(by) != null
      : by == null || usedMeasures(chart).any((measure) => measure.id == by);
  return fits ? sort : null;
}

/// The ids of the fields that the chart of [data] reads, in the order they are
/// asked for.
List<String> usedFields(VisualData data) {
  final chart = data.chart;
  final measured = [for (final measure in usedMeasures(chart)) ?measure.field];
  return switch (chart.kind) {
    null => const [],
    ChartKind.scatter => [?chart.x, ?chart.y, ?chart.series],
    ChartKind.histogram => [?chart.x],
    ChartKind.kpi => measured,
    ChartKind.pie || ChartKind.donut => [?chart.dimension, ...measured],
    ChartKind.table when chart.columns.isNotEmpty => [...chart.columns, ?usedSort(data)?.by],
    _ => [?chart.dimension, if (chart.dimension != null) ?chart.series, ...measured],
  };
}

/// The unit of the values of [measure]: its field's, unless it counts.
String? unitOf(VisualData data, VisualMeasure measure) =>
    measure.aggregation.needsNumbers ? data.field(measure.field)?.unit : null;

/// The part of the calendar the groups of [data] are; null when they aren't
/// dates.
DateBucket? bucketOf(VisualData data) =>
    data.field(data.chart.dimension)?.type.isTemporal ?? false ? data.chart.bucket : null;

/// The question the chart of [data] asks. What its kind has no use for, or what
/// doesn't fit a field any more, is left out and stays in the data.
///
/// The second value of a combo chart gets an axis of its own when the two have
/// different units. [bins] are the edges for a histogram that stores none.
///
/// Throws a [ReportRefusal] when no kind is picked.
ChartQuery chartQuery(VisualData data, {List<Filter> filters = const [], List<double> bins = const []}) {
  final chart = data.chart, kind = chart.kind;
  if (kind == null) throw const ReportRefusal.query('Pick a chart first.');
  final measures = usedMeasures(chart), sort = usedSort(data), top = chart.top;
  bool isUsed(String id) => measures.any((measure) => measure.id == id);
  final isGrouped = chart.dimension != null;
  return ChartQuery(
    kind: kind,
    fields: data.fields,
    filters: filters,
    dimension: chart.dimension,
    bucket: bucketOf(data),
    series: isGrouped || kind == ChartKind.scatter ? chart.series : null,
    measures: [
      for (final measure in measures) Measure(id: measure.id, field: measure.field, aggregation: measure.aggregation),
    ],
    sort: sort == null ? null : QuerySort(by: sort.by, descending: sort.descending),
    top: top != null && isGrouped && isUsed(top.measure) ? TopGroups(top.n, top.measure) : null,
    columns: chart.columns,
    x: chart.x,
    y: chart.y,
    bins: chart.bins.isEmpty ? bins : chart.bins,
    isStacked: chart.isStacked,
    marks: chart.marks.length == 2 ? chart.marks : const [ChartMark.column, ChartMark.line],
    secondaryAxis:
        kind == ChartKind.combo && measures.length == 2 && unitOf(data, measures[0]) != unitOf(data, measures[1])
        ? measures[1].id
        : null,
  );
}
