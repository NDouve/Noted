// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'data_field.dart';
import 'query.dart';
import 'refusal.dart';

enum ChartKind { bar, column, line, area, scatter, pie, donut, kpi, table, matrix, histogram, combo }

/// How a measure of a combo chart is drawn.
enum ChartMark { column, line }

/// The data side of a chart: what its kind needs, and the query that gives it.
/// What a kind has no use for is ignored, so that it survives a change of kind.
final class ChartQuery {
  const ChartQuery({
    required this.kind,
    required this.fields,
    this.filters = const [],
    this.dimension,
    this.bucket,
    this.series,
    this.measures = const [],
    this.sort,
    this.top,
    this.columns = const [],
    this.x,
    this.y,
    this.bins = const [],
    this.isStacked = false,
    this.marks = const [ChartMark.column, ChartMark.line],
    this.secondaryAxis,
  });

  final ChartKind kind;
  final List<DataField> fields;
  final List<Filter> filters;
  final String? dimension;
  final DateBucket? bucket;
  final String? series;
  final List<Measure> measures;

  /// By a measure, or by a field in a table of [columns].
  final QuerySort? sort;
  final TopGroups? top;

  /// The fields of a table that shows rows, not groups.
  final List<String> columns;

  /// The numbers of a scatter chart. A histogram counts [x].
  final String? x;
  final String? y;

  /// The edges of a histogram's bins.
  final List<double> bins;

  /// Whether bars or columns are stacked.
  final bool isStacked;

  /// The marks of a combo chart's two measures.
  final List<ChartMark> marks;

  /// The measure of a combo chart that has its own axis.
  final String? secondaryAxis;

  /// Throws a [ReportRefusal] that says what the chart still needs.
  Query toQuery() {
    switch (kind) {
      case ChartKind.scatter:
        return PointQuery(
          fields: fields,
          filters: filters,
          x: _picked(x, 'Pick a number field for each axis.'),
          y: _picked(y, 'Pick a second number field, for “Up”.'),
          series: series,
        );
      case ChartKind.histogram:
        return BinQuery(
          fields: fields,
          filters: filters,
          field: _picked(x, 'Pick the number field to count.'),
          edges: bins,
        );
      case ChartKind.table when columns.isNotEmpty:
        return RowQuery(fields: fields, filters: filters, columns: columns, sort: sort);
      case ChartKind.kpi:
        _needMeasures(1, 1);
        return GroupQuery(fields: fields, filters: filters, measures: measures, alwaysOneRow: true);
      case ChartKind.table:
        return _grouped(keepsDimensions: false);
      case ChartKind.matrix:
        _needMeasures(1);
        _picked(series, 'Pick a field for the columns.');
        return _grouped(needsDimension: true);
      case ChartKind.pie || ChartKind.donut:
        _needMeasures(1, 1);
        return _grouped(needsDimension: true, hasSeries: false, isWhole: true);
      case ChartKind.bar || ChartKind.column:
        _needMeasures(1, isStacked ? 1 : null);
        return _grouped(needsDimension: true, valueAxes: [ValueAxis(_ids, fromZero: true, isStacked: isStacked)]);
      case ChartKind.line || ChartKind.area:
        _needMeasures(1);
        return _grouped(needsDimension: true, valueAxes: [ValueAxis(_ids, fromZero: kind == ChartKind.area)]);
      case ChartKind.combo:
        _needMeasures(2, 2);
        return _grouped(needsDimension: true, valueAxes: _comboAxes());
    }
  }

  List<String> get _ids => [for (final measure in measures) measure.id];

  GroupQuery _grouped({
    bool needsDimension = false,
    bool hasSeries = true,
    bool isWhole = false,
    bool keepsDimensions = true,
    List<ValueAxis> valueAxes = const [],
  }) {
    if (needsDimension) _picked(dimension, 'Pick a field to group by.');
    return GroupQuery(
      fields: fields,
      filters: filters,
      dimension: dimension,
      bucket: bucket,
      series: hasSeries ? series : null,
      measures: measures,
      sort: sort,
      top: top,
      keepsDimensions: keepsDimensions,
      isWhole: isWhole,
      valueAxes: valueAxes,
    );
  }

  /// One axis for both measures, or the second for [secondaryAxis]. An axis
  /// that columns stand on has zero.
  List<ValueAxis> _comboAxes() {
    if (marks.length != 2) throw const ReportRefusal.query('A combo chart needs a mark for each of its two values.');
    if (secondaryAxis != null && !_ids.contains(secondaryAxis)) {
      throw ReportRefusal.query('The visual has no value “$secondaryAxis”.');
    }
    ValueAxis axis(Iterable<int> indexes) => ValueAxis([
      for (final index in indexes) measures[index].id,
    ], fromZero: indexes.any((index) => marks[index] == ChartMark.column));
    final second = _ids.indexOf(secondaryAxis ?? '');
    return second < 0
        ? [
            axis(const [0, 1]),
          ]
        : [
            axis([1 - second]),
            axis([second]),
          ];
  }

  void _needMeasures(int least, [int? most]) {
    if (measures.length < least) {
      throw ReportRefusal.query(least == 1 ? 'Pick a value to show.' : 'Pick $least values to show.');
    }
    if (most != null && measures.length > most) {
      throw ReportRefusal.query('This chart shows $most ${most == 1 ? 'value' : 'values'}, not ${measures.length}.');
    }
  }

  static String _picked(String? id, String sentence) => id ?? (throw ReportRefusal.query(sentence));
}
