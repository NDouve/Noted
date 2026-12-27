// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show mapEquals;

import '../data/chart_query.dart';
import '../data/data_field.dart';
import '../data/data_value.dart';
import '../data/query.dart';
import '../data/query_result.dart';
import '../data/report_limits.dart';
import '../model/shown_value.dart' show groupText, groupTitle, yearText;
import 'chart_format.dart';
import 'chart_look.dart';
import 'date_ticks.dart';

/// Whether [kind] can be drawn yet.
bool canDraw(ChartKind kind) => switch (kind) {
  ChartKind.matrix || ChartKind.histogram || ChartKind.combo => false,
  _ => true,
};

const String noValue = 'No value';

/// Of a series whose line goes on through a category it has no row in.
const String noRows = 'No rows';

/// Of a category whose series are all cut.
const String notShown = 'Values aren\'t shown';

/// How a chart writes its names and values.
final class ChartWords {
  const ChartWords({this.names = const {}, this.units = const {}, this.format = chartValueText});

  /// By the id of a measure. One that isn't here is named after its field and
  /// aggregation.
  final Map<String, String> names;

  /// By the id of a measure. One that isn't here has its field's unit, unless
  /// it counts.
  final Map<String, String> units;

  /// Has to be the same function each time, or the chart is arranged again.
  final ValueFormat format;

  String nameOf(Measure measure, DataField? field) =>
      names[measure.id] ??
      switch (measure.aggregation) {
        _ when field == null => 'Rows',
        Aggregation.sum => 'Sum of ${field.name}',
        Aggregation.average => 'Average of ${field.name}',
        Aggregation.min => 'Lowest ${field.name}',
        Aggregation.max => 'Highest ${field.name}',
        Aggregation.median => 'Median of ${field.name}',
        Aggregation.count => 'Count of ${field.name}',
        Aggregation.distinctCount => 'Different ${field.name}',
      };

  String? unitOf(Measure measure, DataField? field) =>
      units[measure.id] ?? (measure.aggregation.needsNumbers ? field?.unit : null);

  /// The name of a group. A missing value and empty text are two groups.
  String groupOf(Object? value, [DateBucket? bucket]) => groupText(value, bucket);

  /// A value without its unit.
  String textOf(Object? value, DataField? field, {bool isYear = false}) =>
      isYear ? yearText(value) : format(value, field);

  /// A number with its unit.
  String valueOf(double? value, DataField? field, String? unit, {bool isYear = false}) =>
      value == null ? noValue : withUnit(textOf(value, field, isYear: isYear), unit);

  @override
  bool operator ==(Object other) =>
      other is ChartWords && other.format == format && mapEquals(other.names, names) && mapEquals(other.units, units);

  @override
  int get hashCode => Object.hash(format, names.length, units.length);
}

/// One entry of the legend: the values of a measure, in a series.
final class ChartSeries {
  const ChartSeries({required this.name, required this.style, this.field, this.unit, this.isYears = false});

  final String name;
  final SeriesStyle style;

  /// The field of the values, or null when they count something.
  final DataField? field;
  final String? unit;
  final bool isYears;
}

/// One value of a chart: a bar, a point or a slice.
final class ChartPoint {
  const ChartPoint(this.category, this.series, this.value, {this.x}) : isPlace = false;

  /// Keeps the place of a [category] whose series are all cut.
  const ChartPoint.place(this.category) : series = 0, value = null, x = null, isPlace = true;

  final int category;
  final int series;

  /// Null when the group has none; then nothing is drawn.
  final double? value;

  /// The first number of a point in a scatter chart.
  final double? x;

  /// Whether it is no value of the result, and of no series.
  final bool isPlace;
}

/// What the details say about one value.
final class ChartDetails {
  const ChartDetails(this.title, this.lines, [this.style]);

  final String title;
  final List<({String name, String value})> lines;
  final SeriesStyle? style;

  String get spoken => [
    if (title.isNotEmpty) title,
    for (final line in lines) line.name.isEmpty ? line.value : '${line.name}: ${line.value}',
  ].join(', ');
}

/// Where the keyboard goes from one value.
enum ChartStep { previousCategory, nextCategory, previousSeries, nextSeries, first, last }

/// What a chart with marks draws of a result that wasn't refused.
final class ChartData {
  ChartData._({
    required this.query,
    required this.words,
    required this.series,
    required this.categories,
    required this.points,
    required this.range,
    required this.valueTitle,
    this.xRange,
    this.isXYears = false,
    this.xTitle = '',
    this.cutLine,
    this.top,
    this.total,
  }) : seriesPoints = [for (final _ in series) <int>[]] {
    var categories = 0;
    for (final (i, point) in points.indexed) {
      while (categories <= point.category) {
        _starts.add(i);
        categories++;
      }
      if (!point.isPlace) seriesPoints[point.series].add(i);
    }
    _starts.add(points.length);
  }

  factory ChartData.of(
    ChartQuery query,
    QueryResult result, {
    ChartWords words = const ChartWords(),
    ReportLimits limits = const ReportLimits(),
  }) =>
      query.kind == ChartKind.scatter ? _scatter(query, result, words, limits) : _groups(query, result, words, limits);

  static ChartData _groups(ChartQuery query, QueryResult result, ChartWords words, ReportLimits limits) {
    final measures = query.measures, rows = result.rows;
    // The dimension, a series when there is one, and the measures.
    final firstMeasure = result.keys.length - measures.length, isSplit = firstMeasure > 1;
    final isLine = query.kind == ChartKind.line || query.kind == ChartKind.area;

    var categories = {for (final row in rows) row.first}.toList();
    final categoryCount = categories.length;
    if (isLine && _isScale(fieldOf(query, query.dimension))) categories.sort(compareValues);
    // Lines are thinned, so they show every value.
    if (!isLine && categoryCount > limits.drawnGroups) categories = categories.sublist(0, limits.drawnGroups);
    final categoryAt = {for (final (i, value) in categories.indexed) value: i};

    var parts = isSplit ? ({for (final row in rows) row[1]}.toList()..sort(compareValues)) : <Object?>[null];
    final seriesCount = parts.length * measures.length;
    final most = math.max(1, limits.drawnGroups ~/ measures.length);
    if (parts.length > most) parts = parts.sublist(0, most);
    final partAt = {for (final (i, value) in parts.indexed) value: i};

    final series = <ChartSeries>[];
    for (final part in parts) {
      for (final measure in measures) {
        final field = fieldOf(query, measure.field), name = words.nameOf(measure, field);
        final partName = isSplit ? words.groupOf(part) : null;
        series.add(
          ChartSeries(
            name: partName == null ? name : (measures.length == 1 ? partName : '$partName · $name'),
            style: SeriesStyle(series.length),
            field: measure.aggregation.needsNumbers ? field : null,
            unit: words.unitOf(measure, field),
            isYears: result.isYears(measure.field, measure.aggregation),
          ),
        );
      }
    }

    final points = <ChartPoint>[], empty = {for (var i = 0; i < categories.length; i++) i};
    for (final row in rows) {
      final category = categoryAt[row.first], part = partAt[isSplit ? row[1] : null];
      if (category == null || part == null) continue;
      empty.remove(category);
      for (var i = 0; i < measures.length; i++) {
        points.add(ChartPoint(category, part * measures.length + i, row[firstMeasure + i] as double?));
      }
    }
    points.addAll(empty.map(ChartPoint.place));
    points.sort((a, b) => a.category != b.category ? a.category - b.category : a.series - b.series);

    final units = {for (final one in series) one.unit ?? ''}..remove('');
    final onlyMeasure = measures.length == 1 ? measures.single : null;
    final top = switch (result.topCut) {
      final cut? when cut.kept < cut.of => cut.kept,
      _ => null,
    };
    final isRound = query.kind == ChartKind.pie || query.kind == ChartKind.donut;
    final cuts = [
      if (isRound && top != null) 'Shares of the top ${groupDigits('$top')}.',
      ?ReportLimits.cutLine(categories.length, categoryCount),
      if (ReportLimits.cutLine(series.length, seriesCount) case final line?)
        '${line.substring(0, line.length - 1)} series.',
    ];
    return ChartData._(
      query: query,
      words: words,
      series: series,
      categories: categories,
      points: points,
      range: result.axes.values.firstOrNull,
      valueTitle: onlyMeasure == null
          ? units.join(', ')
          : _titled(words.nameOf(onlyMeasure, fieldOf(query, onlyMeasure.field)), units.firstOrNull),
      cutLine: cuts.isEmpty ? null : cuts.join(' '),
      top: top,
      total: onlyMeasure == null ? null : result.totals[onlyMeasure.id],
    ).._look(rows, firstMeasure);
  }

  static ChartData _scatter(ChartQuery query, QueryResult result, ChartWords words, ReportLimits limits) {
    final rows = result.rows, isSplit = result.keys.length > 2;
    final x = fieldOf(query, query.x), y = fieldOf(query, query.y);
    var parts = isSplit ? ({for (final row in rows) row[2]}.toList()..sort(compareValues)) : <Object?>[null];
    final partCount = parts.length;
    if (partCount > limits.drawnGroups) parts = parts.sublist(0, limits.drawnGroups);
    final partAt = {for (final (i, value) in parts.indexed) value: i};
    final usable = partCount == parts.length
        ? rows
        : [
            for (final row in rows)
              if (partAt.containsKey(row[2])) row,
          ];
    // Every so many rows, so the same rows always give the same points.
    final count = math.min(usable.length, limits.drawnPoints);
    final drawn = [for (var i = 0; i < count; i++) usable[i * usable.length ~/ count]];
    final order = [for (var i = 0; i < count; i++) i]
      ..sort((a, b) {
        final byX = (drawn[a][0]! as double).compareTo(drawn[b][0]! as double);
        final byY = byX != 0 ? byX : (drawn[a][1]! as double).compareTo(drawn[b][1]! as double);
        return byY != 0 ? byY : a - b;
      });
    return ChartData._(
      query: query,
      words: words,
      series: [
        for (final (i, part) in parts.indexed)
          ChartSeries(
            name: isSplit ? words.groupOf(part) : (y?.name ?? ''),
            style: SeriesStyle(i),
            field: y,
            unit: y?.unit,
            isYears: result.isYears(query.y),
          ),
      ],
      categories: const [],
      points: [
        for (final (i, index) in order.indexed)
          ChartPoint(
            i,
            partAt[isSplit ? drawn[index][2] : null]!,
            drawn[index][1]! as double,
            x: drawn[index][0]! as double,
          ),
      ],
      range: result.axes.y,
      xRange: result.axes.x,
      isXYears: result.isYears(query.x),
      valueTitle: _titled(y?.name ?? '', y?.unit),
      xTitle: _titled(x?.name ?? '', x?.unit),
      cutLine: ReportLimits.cutLine(count, rows.length),
    ).._look(rows, 1);
  }

  final ChartQuery query;
  final ChartWords words;
  final List<ChartSeries> series;

  /// The values of the dimension, in the order they are drawn. A scatter chart
  /// has none: there each point is a category.
  final List<Object?> categories;

  /// By category, and in one by series. Each category has at least one.
  final List<ChartPoint> points;

  /// The indexes of the points of each series.
  final List<List<int>> seriesPoints;

  /// The range of the values, and of the first numbers of a scatter chart,
  /// also of what isn't drawn. Null without a value.
  final AxisRange? range;
  final AxisRange? xRange;

  /// Whether the first numbers of a scatter chart are years, and whether all
  /// values are.
  final bool isXYears;
  late final bool isYears = series.isNotEmpty && series.every((one) => one.isYears);

  /// Whether an axis is over the whole numbers of a field, which has nothing
  /// between them: the dimension on a scale, or the numbers of a scatter chart.
  late final bool isPlaceWhole = categories.every((value) => value is! double || _isWhole(value));
  late final bool isXWhole = points.every((point) => _isWhole(point.x));
  late final bool isValueWhole = isYears || (kind == ChartKind.scatter && points.every((it) => _isWhole(it.value)));

  static bool _isWhole(double? value) => value == null || value == value.truncateToDouble();

  /// What the values are, with the unit: `Sum of Sales (€)`.
  final String valueTitle;
  final String xTitle;

  /// Says how many of how many are drawn, and of what the shares are, when it
  /// isn't all.
  final String? cutLine;

  /// How many groups a top list kept; null when it left none out.
  final int? top;

  /// The only measure over all rows, also of groups that a top list left out.
  final double? total;

  /// The first point of each category, and the number of points.
  final List<int> _starts = [];

  ChartKind get kind => query.kind;
  bool get isRound => kind == ChartKind.pie || kind == ChartKind.donut;
  bool get isStacked => query.isStacked && (kind == ChartKind.bar || kind == ChartKind.column);
  int get categoryCount => _starts.length - 1;

  /// The indexes of the points in [category].
  (int, int) pointsIn(int category) => (_starts[category], _starts[category + 1]);

  DataField? get dimension => fieldOf(query, query.dimension);

  /// Whether categories are at their value on a scale, and not side by side.
  bool get isOnScale => isLine && _isScale(dimension);
  bool get isLine => kind == ChartKind.line || kind == ChartKind.area;

  /// Whether the last category has no place on the scale, so that no line goes
  /// there.
  late final bool isLastApart = isOnScale && categoryCount > 0 && placeOf(categoryCount - 1) == null;

  /// The first and the last category that the line of each series goes to.
  late final List<(int, int)> _reaches = [
    for (final indexes in seriesPoints)
      () {
        final at = [for (final i in indexes) points[i].category];
        if (isLastApart && at.lastOrNull == categoryCount - 1) at.removeLast();
        return at.isEmpty ? (0, -1) : (at.first, at.last);
      }(),
  ];

  /// Whether the line of [series] goes through a category it has no row in.
  bool hasSkips(int series) {
    final (first, last) = _reaches[series];
    final count = seriesPoints[series].length;
    final isApart = isLastApart && count > 0 && points[seriesPoints[series].last].category == categoryCount - 1;
    return isLine && last - first + 1 > (isApart ? count - 1 : count);
  }

  /// The names of the series whose lines go through [category] without a row.
  List<String> _skipping(int category) {
    if (!isLine) return const [];
    final (first, end) = pointsIn(category);
    final there = {
      for (var i = first; i < end; i++)
        if (!points[i].isPlace) points[i].series,
    };
    return [
      for (final (i, (first, last)) in _reaches.indexed)
        if (first < category && category < last && !there.contains(i)) series[i].name,
    ];
  }

  /// Where [category] is on a scale: its number, or its days since 1970.
  double? placeOf(int category) => switch (categories[category]) {
    final double number => number,
    final value => daysOf(value),
  };

  String categoryText(int category) => words.groupOf(categories[category], query.bucket);

  SeriesStyle styleOf(ChartPoint point) => isRound ? SeriesStyle(point.category) : series[point.series].style;

  /// Whether a legend says more than the title of the axis.
  bool get needsLegend => isRound ? categories.length > 1 : series.length > 1;

  // The whole of a pie.

  /// The sum of all slices, also of the ones that aren't drawn.
  double get whole => _whole;
  double _whole = 0;

  double shareOf(ChartPoint point) => _whole > 0 ? (point.value ?? 0) / _whole : 0;

  /// The sum of the parts, where adding them says something.
  String? get wholeText => _adds ? words.valueOf(_whole, series.single.field, series.single.unit) : null;

  /// What [wholeText] is.
  String get wholeName => top == null ? 'Total' : 'Top ${groupDigits('$top')}';

  /// What a top list is taken of, for under [wholeText].
  String? get ofText =>
      _adds && top != null ? 'of ${words.valueOf(total, series.single.field, series.single.unit)}' : null;

  bool get _adds => const {Aggregation.sum, Aggregation.count}.contains(query.measures.single.aggregation);

  // Words.

  ChartDetails detailsOf(int index) {
    final point = points[index], one = series[point.series];
    final value = words.valueOf(point.value, one.field, one.unit, isYear: one.isYears);
    if (kind == ChartKind.scatter) {
      final x = fieldOf(query, query.x);
      return ChartDetails(series.length > 1 ? one.name : '', [
        (name: x?.name ?? '', value: words.valueOf(point.x, x, x?.unit, isYear: isXYears)),
        (name: one.field?.name ?? '', value: value),
      ], one.style);
    }
    final skipping = _skipping(point.category);
    return ChartDetails(categoryText(point.category), [
      point.isPlace ? (name: '', value: notShown) : (name: one.name, value: value),
      if (isRound && point.value != null)
        (name: top == null ? 'Share' : 'Share of the top ${groupDigits('$top')}', value: shareText(shareOf(point))),
      for (final name in skipping.take(_mostSkipping)) (name: name, value: noRows),
      if (skipping.length > _mostSkipping)
        (name: '${groupDigits('${skipping.length - _mostSkipping}')} more', value: noRows),
    ], point.isPlace ? null : styleOf(point));
  }

  /// A card names this many series without a row.
  static const int _mostSkipping = 5;

  /// All values of [category], for assistive technology.
  String spokenRow(int category) {
    final (first, end) = pointsIn(category);
    if (kind == ChartKind.scatter || isRound) return shortened(detailsOf(first).spoken);
    return shortened(
      [
        categoryText(category),
        for (var i = first; i < end; i++)
          if (points[i] case ChartPoint(:final value, :final isPlace, series: final at))
            isPlace
                ? notShown
                : '${series[at].name}: '
                      '${words.valueOf(value, series[at].field, series[at].unit, isYear: series[at].isYears)}',
        for (final name in _skipping(category)) '$name: $noRows',
      ].join(', '),
    );
  }

  /// What the chart is, how many values it has, and the highest and lowest.
  String get summary => _summary;
  String _summary = '';

  /// Goes through all [rows], also the ones that aren't drawn.
  void _look(List<List<Object?>> rows, int firstMeasure) {
    List<Object?>? highest, lowest;
    var highestAt = 0, lowestAt = 0, count = 0, missing = 0;
    for (final row in rows) {
      for (var i = firstMeasure; i < firstMeasure + (kind == ChartKind.scatter ? 1 : query.measures.length); i++) {
        final value = row[i] as double?;
        if (value == null) {
          missing++;
          continue;
        }
        count++;
        if (isRound) _whole += value;
        if (highest == null || value > (highest[highestAt]! as double)) (highest, highestAt) = (row, i);
        if (lowest == null || value < (lowest[lowestAt]! as double)) (lowest, lowestAt) = (row, i);
      }
    }
    String named(List<Object?> row, int at) {
      // The measures come in the same order in each series.
      final one = series[kind == ChartKind.scatter ? 0 : at - firstMeasure];
      final value = words.valueOf(row[at] as double?, one.field, one.unit, isYear: one.isYears);
      if (kind == ChartKind.scatter) return value;
      final measure = query.measures[at - firstMeasure], field = fieldOf(query, measure.field);
      return [
        words.groupOf(row.first, query.bucket),
        if (firstMeasure > 1) words.groupOf(row[1]),
        if (query.measures.length > 1) words.nameOf(measure, field),
        value,
      ].join(', ');
    }

    final name = switch (kind) {
      ChartKind.bar => isStacked ? 'Stacked bar chart' : 'Bar chart',
      ChartKind.column => isStacked ? 'Stacked column chart' : 'Column chart',
      ChartKind.line => 'Line chart',
      ChartKind.area => 'Area chart',
      ChartKind.pie => 'Pie chart',
      ChartKind.donut => 'Donut chart',
      _ => 'Scatter chart',
    };
    final what = kind == ChartKind.scatter
        ? '$valueTitle by $xTitle'
        : '${query.measures.length == 1 ? valueTitle : [for (final measure in query.measures) words.nameOf(measure, fieldOf(query, measure.field))].join(', ')} by ${groupTitle(dimension?.name ?? '', query.bucket)}';
    _summary = shortened(
      [
        '$name, $what',
        '${groupDigits('$count')} ${count == 1 ? 'value' : 'values'}${missing > 0 ? ', ${groupDigits('$missing')} without one' : ''}',
        if (highest != null && count > 1) 'Highest: ${named(highest, highestAt)}',
        if (lowest != null && count > 1) 'Lowest: ${named(lowest, lowestAt)}',
        if (count == 1) named(highest!, highestAt),
      ].map((sentence) => '$sentence.').join(' '),
    );
  }

  // The keyboard.

  /// The point that [step] leads to from the point [from]. The arrows go
  /// through all values when each category has one.
  int step(int? from, ChartStep step) {
    if (step == ChartStep.last) return points.length - 1;
    if (from == null || step == ChartStep.first) return 0;
    final point = points[from];
    final isForward = step == ChartStep.nextCategory || step == ChartStep.nextSeries;
    if (series.length == 1 || categories.isEmpty || categoryCount == 1) {
      return (from + (isForward ? 1 : -1)).clamp(0, points.length - 1);
    }
    if (step == ChartStep.previousSeries || step == ChartStep.nextSeries) {
      final (first, end) = pointsIn(point.category);
      return (from + (isForward ? 1 : -1)).clamp(first, end - 1);
    }
    final next = point.category + (isForward ? 1 : -1);
    if (next < 0 || next >= categoryCount) return from;
    final (first, end) = pointsIn(next);
    var best = first;
    for (var i = first; i < end; i++) {
      if ((points[i].series - point.series).abs() < (points[best].series - point.series).abs()) best = i;
    }
    return best;
  }

  static DataField? fieldOf(ChartQuery query, String? id) => query.fields.where((field) => field.id == id).firstOrNull;

  static bool _isScale(DataField? field) => field != null && (field.type.isTemporal || field.type.isNumeric);

  static String _titled(String name, String? unit) => unit == null || unit.isEmpty ? name : '$name ($unit)';
}
