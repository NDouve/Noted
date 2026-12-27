// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'aggregate.dart';
import 'data_field.dart';
import 'source_table.dart';
import 'data_value.dart';
import 'query.dart';
import 'query_result.dart';
import 'refusal.dart';
import 'report_limits.dart';
import 'run_token.dart';

/// Answers [query] from [source], in slices. What can't be answered comes back
/// as [QueryResult.refusal]. Null when the run was cancelled.
Future<QueryResult?> runQuery(
  Query query,
  QuerySource source, {
  RunToken? token,
  ReportLimits limits = const ReportLimits(),
}) async {
  final run = token ?? RunToken();
  if (run.isCancelled) return null;
  switch (source) {
    case UnavailableSource(:final refusal):
      return QueryResult.refused(refusal);
    case TableSource(:final table):
      try {
        return await _QueryRun(query, table, run, limits).answer();
      } on ReportRefusal catch (refusal) {
        return QueryResult.refused(refusal);
      }
  }
}

final class _QueryRun {
  _QueryRun(this.query, this.table, this.run, this.limits) : rowCount = table.rowCount;

  final Query query;
  final SourceTable table;
  final int rowCount;
  final RunToken run;
  final ReportLimits limits;

  final Map<(int, FieldType), _FieldValues> _values = {};
  final List<_RowFilter> _filters = [];
  final List<Filter> _ignored = [];
  final Set<NoteCode> _notes = {};
  int _matched = 0;

  Future<QueryResult?> answer() {
    limits.checkTable(rowCount, table.columns.length);
    for (final filter in query.filters) {
      final column = filter.isCompatible ? filter.field.columnIn(table) : null;
      if (column == null) {
        _ignored.add(filter);
        _notes.add(NoteCode.incompatibleSlicer);
      } else if (_RowFilter.of(filter, _valuesOf(filter.field, column)) case final rowFilter?) {
        _filters.add(rowFilter);
      }
    }
    return switch (query) {
      final GroupQuery query => _groups(query),
      final RowQuery query => _rows(query),
      final PointQuery query => _points(query),
      final BinQuery query => _bins(query),
    };
  }

  _FieldValues _valuesOf(DataField field, int column) =>
      _values[(column, field.type)] ??= _FieldValues(field, column, table, run);

  /// The values of the field with [id].
  _FieldValues _field(String id) {
    for (final field in query.fields) {
      if (field.id != id) continue;
      final column = field.columnIn(table);
      if (column == null) break;
      return _valuesOf(field, column);
    }
    final name = query.fields.where((field) => field.id == id).map((field) => field.name).firstOrNull ?? id;
    throw ReportRefusal(NoteCode.invalidField, 'The source has no column “$name”.');
  }

  _FieldValues _numbers(String id) {
    final values = _field(id);
    if (values.field.type.isNumeric) return values;
    throw ReportRefusal.query('“${values.field.name}” isn\'t a number field.');
  }

  /// Calls [use] with each row that passes the filters. False when the run was
  /// cancelled.
  Future<bool> _eachMatch(void Function(int row) use) async {
    for (var row = 0; row < rowCount; row++) {
      if (row > 0 && row % ReportLimits.rowsPerSlice == 0 && !await run.pause()) return false;
      var passes = true;
      for (final filter in _filters) {
        if (!filter.passes(row)) passes = false;
      }
      if (!passes) {
        for (final values in _values.values) {
          values.lookForYears(row);
        }
        continue;
      }
      _matched++;
      use(row);
    }
    if (_matched == 0) _notes.add(NoteCode.emptyResult);
    return true;
  }

  QueryResult _result(
    List<String> keys,
    List<List<Object?>> rows, {
    ResultAxes axes = const ResultAxes(),
    Map<String, double?> totals = const {},
    TopCut? topCut,
  }) => QueryResult(
    keys: keys,
    rows: rows,
    axes: axes,
    notes: [
      for (final note in NoteCode.values)
        if (_notes.contains(note)) note,
    ],
    matchedRows: _matched,
    totals: totals,
    topCut: topCut,
    invalidValues: [
      for (final values in _values.values)
        if (values.invalid > 0) (field: values.field, count: values.invalid),
    ],
    ignoredFilters: _ignored,
    years: {
      for (final field in query.fields)
        if (field.columnIn(table) case final column? when _values[(column, field.type)]?.years.isYears ?? false)
          field.id,
    },
  );

  // Rows, points and bins.

  Future<QueryResult?> _rows(RowQuery query) async {
    if (query.columns.isEmpty) throw const ReportRefusal.query('A table needs at least one field.');
    final columns = [for (final id in query.columns) _field(id)];
    limits.checkTable(rowCount, columns.length);
    final sort = query.sort;
    final sortValues = sort == null ? null : _field(_required(sort.by, 'Pick the field to sort by.'));
    final rows = <List<Object?>>[], sortKeys = <Object?>[];
    final isDone = await _eachMatch((row) {
      rows.add([for (final column in columns) column.at(row)]);
      if (sortValues != null) sortKeys.add(sortValues.at(row));
    });
    if (!isDone) return null;
    if (sort == null) return _result(query.columns, rows);
    final order = await sortInSlices(
      [for (var i = 0; i < rows.length; i++) i],
      (a, b) => compareValues(sortKeys[a], sortKeys[b], descending: sort.descending),
      run,
    );
    return order == null ? null : _result(query.columns, [for (final index in order) rows[index]]);
  }

  Future<QueryResult?> _points(PointQuery query) async {
    final xs = _numbers(query.x), ys = _numbers(query.y);
    final series = query.series == null ? null : _field(query.series!);
    final rows = <List<Object?>>[];
    final xRange = _Range(), yRange = _Range();
    final isDone = await _eachMatch((row) {
      final x = xs.at(row) as double?, y = ys.at(row) as double?;
      if (x == null || y == null) {
        _notes.add(NoteCode.missingPoint);
        return;
      }
      rows.add([x, y, if (series != null) series.at(row)]);
      xRange.add(x);
      yRange.add(y);
    });
    if (!isDone) return null;
    if (rows.isEmpty) _notes.add(NoteCode.emptyResult);
    return _result(
      ['x', 'y', if (series != null) 'series'],
      rows,
      axes: ResultAxes(x: xRange.value, y: yRange.value),
    );
  }

  Future<QueryResult?> _bins(BinQuery query) async {
    final edges = [for (final edge in query.edges) unsignedZero(edge)];
    if (edges.length < 2) throw const ReportRefusal.query('A histogram needs at least two bin edges.');
    for (var i = 0; i < edges.length; i++) {
      if (!edges[i].isFinite || (i > 0 && edges[i] <= edges[i - 1])) {
        throw const ReportRefusal.query('Each bin edge must be a number above the one before it.');
      }
    }
    limits.checkGroups(edges.length - 1);
    final values = _numbers(query.field);
    final counts = List<int>.filled(edges.length - 1, 0);
    final isDone = await _eachMatch((row) {
      final value = values.at(row) as double?;
      if (value == null) return;
      if (value < edges.first || value > edges.last) {
        _notes.add(NoteCode.outsideBinDomain);
        return;
      }
      // The last edge at or below the value.
      var low = 0, high = counts.length - 1;
      while (low < high) {
        final middle = (low + high + 1) ~/ 2;
        edges[middle] <= value ? low = middle : high = middle - 1;
        run.work++;
      }
      counts[low]++;
    });
    if (!isDone) return null;
    return _result(
      ['lower', 'upper', 'count'],
      [
        for (var i = 0; i < counts.length; i++) [edges[i], edges[i + 1], counts[i].toDouble()],
      ],
      axes: ResultAxes(edges: edges, values: [(min: 0, max: counts.reduce(math.max).toDouble())]),
    );
  }

  // Groups.

  Future<QueryResult?> _groups(GroupQuery query) async {
    _checkMeasures(query);
    final dimension = query.dimension == null ? null : _field(query.dimension!);
    final series = query.series == null ? null : _field(query.series!);
    final bucket = query.bucket;
    if (dimension != null && bucket != null && !dimension.field.type.isTemporal) {
      throw ReportRefusal.query('“${dimension.field.name}” isn\'t a date field, so it has no ${bucket.name}s.');
    }
    final measures = query.measures;
    final inputs = [for (final measure in measures) measure.field == null ? null : _measured(measure)];
    final sort = query.sort, top = query.top;
    final sortBy = sort?.by == null ? null : _indexOf(measures, sort!.by!);
    final rankBy = top == null ? null : _indexOf(measures, top.measure);
    // The measures needed over all series of a dimension.
    final overall = {?rankBy, if (query.keepsDimensions) ?sortBy};

    final dimensions = <_Dimension>[], dimensionAt = <Object?, int>{};
    final seriesValues = <Object?>[], seriesAt = <Object?, int>{};
    final groups = <_Group>[], groupAt = <int, _Group>{};
    final totals = _startAll(measures);

    _Group groupOf(Object? dimensionValue, Object? seriesValue) {
      final place = dimensionAt[dimensionValue] ??= () {
        dimensions.add(
          _Dimension(dimensionValue, {for (final index in overall) index: measures[index].aggregation.start()}),
        );
        return dimensions.length - 1;
      }();
      final seriesPlace = seriesAt[seriesValue] ??= () {
        seriesValues.add(seriesValue);
        return seriesValues.length - 1;
      }();
      // Neither place reaches the number of rows, so the key stays exact.
      return groupAt[place * (rowCount + 1) + seriesPlace] ??= () {
        limits.checkGroups(groups.length + 1);
        final group = _Group(dimensions[place], seriesValue, _startAll(measures));
        groups.add(group);
        return group;
      }();
    }

    final isDone = await _eachMatch((row) {
      final value = dimension?.at(row);
      final group = groupOf(bucket == null ? value : _bucketed(bucket, value), series?.at(row));
      for (var i = 0; i < measures.length; i++) {
        final input = inputs[i];
        final measured = input == null ? true : input.at(row);
        if (measured == null) continue;
        run.work++;
        group.running[i].add(measured);
        totals[i].add(measured);
        group.dimension.running[i]?.add(measured);
      }
    });
    if (!isDone) return null;
    if (groups.isEmpty && query.alwaysOneRow) groupOf(null, null);

    for (final group in groups) {
      group.values = _finish(group.running, measures);
      if (group.values.contains(null)) _notes.add(NoteCode.missingAggregate);
    }
    for (final dimension in dimensions) {
      for (final MapEntry(key: index, value: running) in dimension.running.entries) {
        dimension.values[index] = _finite(running, measures[index]);
      }
    }
    final totalValues = _finish(totals, measures);
    if (query.isWhole) _checkWhole(groups);

    final (kept, cut) = top == null ? (groups, null) : await _best(top.count, rankBy!, dimensions, groups);
    if (kept == null) return null;

    int compare(int a, int b) {
      final left = kept[a], right = kept[b];
      var order = 0;
      if (sortBy != null) {
        final (x, y) = query.keepsDimensions
            ? (left.dimension.values[sortBy], right.dimension.values[sortBy])
            : (left.values[sortBy], right.values[sortBy]);
        order = compareValues(x, y, descending: sort!.descending);
      } else if (sort != null) {
        order = compareValues(left.dimension.value, right.dimension.value, descending: sort.descending);
      }
      if (order == 0) order = compareValues(left.dimension.value, right.dimension.value);
      return order != 0 ? order : compareValues(left.series, right.series);
    }

    final order = await sortInSlices([for (var i = 0; i < kept.length; i++) i], compare, run);
    if (order == null) return null;
    final shown = [for (final index in order) kept[index]];
    return _result(
      [if (dimension != null) 'dimension', if (series != null) 'series', for (final measure in measures) measure.id],
      [
        for (final group in shown)
          [if (dimension != null) group.dimension.value, if (series != null) group.series, ...group.values],
      ],
      axes: query.valueAxes.isEmpty
          ? const ResultAxes()
          : ResultAxes(
              dimension: [
                ...{for (final group in shown) group.dimension.value},
              ],
              values: [for (final axis in query.valueAxes) _rangeOf(axis, shown, measures)],
            ),
      totals: {for (var i = 0; i < measures.length; i++) measures[i].id: totalValues[i]},
      topCut: cut,
    );
  }

  void _checkMeasures(GroupQuery query) {
    final measures = query.measures;
    limits.checkMeasures(measures.length);
    if ({for (final measure in measures) measure.id}.length < measures.length) {
      throw const ReportRefusal.query('Two values have the same id.');
    }
    if (query.dimension == null && measures.isEmpty) throw const ReportRefusal.query('Pick a field or a value first.');
    if (query.dimension == null && (query.series != null || query.top != null)) {
      throw const ReportRefusal.query('A series or a top list needs a field to group by.');
    }
    if (query.top != null && query.top!.count < 1) {
      throw const ReportRefusal.query('A top list needs at least one place.');
    }
  }

  _FieldValues _measured(Measure measure) {
    if (measure.aggregation.needsNumbers) return _numbers(measure.field!);
    return _field(measure.field!);
  }

  /// The groups of the [count] dimensions that rank highest by the measure at
  /// [rankBy]. No groups when the run was cancelled.
  Future<(List<_Group>?, TopCut?)> _best(
    int count,
    int rankBy,
    List<_Dimension> dimensions,
    List<_Group> groups,
  ) async {
    final ranked = [
      for (final dimension in dimensions)
        if (dimension.values[rankBy] != null) dimension,
    ];
    var kept = ranked.length;
    double? cutoff;
    if (ranked.isNotEmpty) {
      final order = await sortInSlices(
        [for (var i = 0; i < ranked.length; i++) i],
        (a, b) => compareValues(ranked[a].values[rankBy], ranked[b].values[rankBy], descending: true),
        run,
      );
      if (order == null) return (null, null);
      cutoff = ranked[order[math.min(count, order.length) - 1]].values[rankBy];
      kept = ranked.where((dimension) => dimension.values[rankBy]! >= cutoff!).length;
      if (kept > count) _notes.add(NoteCode.topNTies);
    }
    bool isKept(_Group group) =>
        cutoff != null && (group.dimension.values[rankBy] ?? double.negativeInfinity) >= cutoff;
    return (groups.where(isKept).toList(), (kept: kept, of: dimensions.length, cutoff: cutoff));
  }

  void _checkWhole(List<_Group> groups) {
    final values = [for (final group in groups) group.values.first ?? 0];
    if (values.any((value) => value < 0)) {
      _notes.add(NoteCode.negativePie);
    } else if (values.every((value) => value == 0)) {
      _notes.add(NoteCode.zeroPieTotal);
    }
  }

  AxisRange? _rangeOf(ValueAxis axis, List<_Group> groups, List<Measure> measures) {
    final indexes = [for (final id in axis.measures) _indexOf(measures, id)];
    final range = _Range();
    if (axis.isStacked) {
      final stacks = <_Dimension, (CompensatedSum, CompensatedSum)>{};
      for (final group in groups) {
        for (final index in indexes) {
          final value = group.values[index];
          if (value == null) continue;
          final (above, below) = stacks[group.dimension] ??= (CompensatedSum(), CompensatedSum());
          (value < 0 ? below : above).add(value);
        }
      }
      for (final (above, below) in stacks.values) {
        range.add(above.value);
        range.add(below.value);
      }
    } else {
      for (final group in groups) {
        for (final index in indexes) {
          if (group.values[index] case final value?) range.add(value);
        }
      }
    }
    final value = range.value;
    if (value == null) return null;
    if (!value.min.isFinite || !value.max.isFinite) throw _tooBig('A stack');
    return axis.fromZero ? (min: math.min(0, value.min), max: math.max(0, value.max)) : value;
  }
}

ReportRefusal _tooBig(String what) =>
    ReportRefusal(NoteCode.notFinite, '$what is too large a number to calculate with.');

String _required(String? id, String sentence) => id ?? (throw ReportRefusal.query(sentence));

int _indexOf(List<Measure> measures, String id) {
  final index = measures.indexWhere((measure) => measure.id == id);
  return index < 0 ? throw ReportRefusal.query('The visual has no value “$id”.') : index;
}

List<Accumulator> _startAll(List<Measure> measures) => [for (final measure in measures) measure.aggregation.start()];

List<double?> _finish(List<Accumulator> running, List<Measure> measures) => [
  for (var i = 0; i < running.length; i++) _finite(running[i], measures[i]),
];

double? _finite(Accumulator running, Measure measure) {
  final value = running.result;
  if (value == null) return null;
  if (!value.isFinite) throw _tooBig('A ${measure.aggregation.name}');
  return unsignedZero(value);
}

DataDate? _bucketed(DateBucket bucket, Object? value) {
  final date = value is DataTime ? value.date : value as DataDate?;
  if (date == null || bucket == DateBucket.day) return date;
  // 1970-01-01 was a Thursday.
  if (bucket == DateBucket.week) return DataDate(date.day - (date.day + 3) % 7);
  final (:year, :month, :day) = date.parts;
  final first = bucket == DateBucket.month ? month : month - (month - 1) % 3;
  return month == first ? DataDate(date.day - day + 1) : DataDate.of(year, first, 1);
}

/// The values of one field, read as its type and counted when they don't fit.
final class _FieldValues {
  _FieldValues(this.field, this._column, this._table, this._run);

  final DataField field;
  final int _column;
  final SourceTable _table;
  final RunToken _run;

  /// The rows whose value doesn't fit.
  int invalid = 0;

  int _row = -1;
  Object? _value;

  /// The value in [row]. A row is read once, however often it is asked for in
  /// a run, which goes through the rows in order.
  Object? at(int row) {
    if (row == _row) return _value;
    _run.work++;
    _row = row;
    final value = convertValue(field.type, _table.valueAt(row, _column));
    if (value is! DataFault) {
      if (!years.isRefuted) years.add(value);
      return _value = value;
    }
    invalid++;
    return _value = null;
  }

  final YearCheck years = YearCheck();

  /// Looks at a [row] that a filter leaves out, so that a year is one whatever is
  /// picked. Over at the first number that isn't.
  void lookForYears(int row) {
    if (row == _row || years.isRefuted || !field.type.isNumeric) return;
    _run.work++;
    years.add(convertValue(field.type, _table.valueAt(row, _column)));
  }
}

/// A filter whose pick is checked and converted.
final class _RowFilter {
  _RowFilter._(this._values, this._accepts);

  final _FieldValues _values;
  final bool Function(Object? value) _accepts;

  bool passes(int row) => _accepts(_values.at(row));

  /// Null when [filter] lets every row pass.
  static _RowFilter? of(Filter filter, _FieldValues values) {
    final field = filter.field;
    switch (filter.pick) {
      case PickAll():
        return null;
      case PickNone():
        return _RowFilter._(values, (_) => false);
      case PickValues(values: final picked):
        final accepted = {for (final value in picked) _picked(field, field.type, value)};
        return accepted.isEmpty ? null : _RowFilter._(values, accepted.contains);
      case PickRange(min: final low, max: final high):
        if (!field.type.isNumeric && !field.type.isTemporal) {
          throw ReportRefusal.query('“${field.name}” is neither a number nor a date field, so it has no range.');
        }
        final type = field.type.isNumeric ? FieldType.number : FieldType.date;
        final min = _picked(field, type, low), max = _picked(field, type, high);
        if (min != null && max != null && compareValues(min, max) > 0) {
          throw ReportRefusal.query('The range of “${field.name}” ends before it starts.');
        }
        return _RowFilter._(values, (value) {
          if (value == null) return false;
          final place = value is DataTime ? value.date : value;
          return (min == null || compareValues(place, min) >= 0) && (max == null || compareValues(place, max) <= 0);
        });
    }
  }

  static Object? _picked(DataField field, FieldType type, Object? value) {
    final converted = convertValue(type, value is int ? value.toDouble() : value);
    if (converted is! DataFault) return converted;
    throw ReportRefusal.query('A picked value doesn\'t fit the field “${field.name}”.');
  }
}

final class _Dimension {
  _Dimension(this.value, this.running);

  final Object? value;

  /// The measures over all its rows that are needed, by their index.
  final Map<int, Accumulator> running;
  final Map<int, double?> values = {};
}

final class _Group {
  _Group(this.dimension, this.series, this.running);

  final _Dimension dimension;
  final Object? series;
  final List<Accumulator> running;
  late final List<double?> values;
}

final class _Range {
  double? _min, _max;

  void add(double value) {
    _min = _min == null ? value : math.min(_min!, value);
    _max = _max == null ? value : math.max(_max!, value);
  }

  AxisRange? get value => _min == null ? null : (min: _min!, max: _max!);
}
