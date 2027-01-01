// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show newId;

import '../data/aggregate.dart' show Aggregation;
import '../data/chart_query.dart';
import '../data/data_field.dart';
import '../data/query.dart' show DateBucket;
import '../data/source_table.dart' show TableColumn;
import 'json_value.dart';
import 'report_source.dart';
import 'visual_data.dart';
import 'visual_query.dart';

/// The edits of a Visual. Each gives the next data, the same object when it
/// changes nothing; `ReportChange.of` makes it a commit and an undo step.
///
/// Data a newer version made isn't changed, nor is anything a command names
/// that isn't there.
abstract final class VisualCommands {
  /// Reads another [source], whose columns are [columns] of [types].
  ///
  /// A column that has the name of a field takes over its id and unit, so the
  /// chart stays when all the fields it shows are found again; otherwise it is a
  /// new default chart. A field also keeps the type text, and which kind of
  /// number it is.
  ///
  /// The source the Visual has already, picked again, never changes the chart. A
  /// field it names whose column is gone stays, so that the box says which one.
  ///
  /// A default chart never adds up the columns at [years], which read as years.
  static VisualData pickSource(
    VisualData data,
    ReportSource source,
    List<TableColumn> columns,
    List<FieldType> types, {
    Set<int> years = const {},
  }) {
    if (data.isNewer) return data;
    final before = {for (final (i, field) in data.fields.indexed) (field.name, field.nth, field.of): i};
    final oldFields = data.json['fields'] as List<Object?>? ?? const [];
    final fields = <Map<String, Object?>>[];
    for (final (i, column) in columns.indexed) {
      final at = before.remove((column.name, column.nth, column.of));
      if (at == null) {
        fields.add(
          Map.unmodifiable({
            'id': newId(),
            'name': column.name,
            if (column.nth > 0) 'nth': column.nth,
            if (column.of > 1) 'of': column.of,
            'type': types[i].name,
          }),
        );
      } else {
        final type = data.fields[at].type.foundAgain(types[i]);
        fields.add(changedJson(oldFields[at]! as Map<String, Object?>, {'type': type.name}));
      }
    }
    final keepsAll = data.chart.kind != null && _isReadAgain(data.source, source);
    if (keepsAll) {
      final named = _namedFields(data.chart);
      fields.addAll([
        for (final at in before.values)
          if (named.contains(data.fields[at].id)) oldFields[at]! as Map<String, Object?>,
      ]);
    }
    final next = _with(data, {'source': source.json, 'fields': List<Object?>.unmodifiable(fields)});
    if (keepsAll) return next;
    final ids = {for (final field in next.fields) field.id};
    final shown = usedFields(data);
    final keepsChart = shown.isNotEmpty && ids.containsAll(shown);
    if (!keepsChart) {
      // The fields are in the order of the columns.
      final yearFields = {for (final at in years) next.fields[at].id};
      return _with(next, {'chart': _defaultChart(next.fields, yearFields)});
    }
    return _withChart(next, _missingTakenOut(next, ids));
  }

  static VisualData setTitle(VisualData data, String title) =>
      data.isNewer || title == data.title ? data : _with(data, {'title': title.isEmpty ? null : title});

  /// Changes the kind. Everything the chart has stays for a change back; what
  /// the new kind needs and nobody picked yet is filled in.
  static VisualData setKind(VisualData data, ChartKind kind) {
    final chart = data.chart, fields = data.fields;
    if (kind == chart.kind) return data;
    final numbers = fields.where((field) => field.type.isNumeric).toList();
    final isEmptyTable = chart.columns.isEmpty && chart.dimension == null && chart.measures.isEmpty;
    return _withChart(data, {
      'kind': kind.name,
      ...switch (kind) {
        ChartKind.scatter => {
          if (chart.x == null) 'x': numbers.firstOrNull?.id,
          if (chart.y == null) 'y': numbers.where((field) => field.id != (chart.x ?? numbers.first.id)).firstOrNull?.id,
        },
        ChartKind.histogram => {if (chart.x == null) 'x': numbers.firstOrNull?.id},
        ChartKind.table => {
          if (isEmptyTable && fields.isNotEmpty)
            'columns': List<Object?>.unmodifiable([for (final field in fields) field.id]),
        },
        _ => {
          if (kind != ChartKind.kpi && chart.dimension == null) 'dimension': _defaultDimension(fields)?.id,
          if (chart.measures.isEmpty) 'measures': _defaultMeasures(numbers.firstOrNull),
        },
      },
    });
  }

  static VisualData setStacked(VisualData data, {required bool isStacked}) =>
      isStacked == data.chart.isStacked ? data : _withChart(data, {'mode': isStacked ? 'stacked' : null});

  /// Groups by the field [id]; null for no groups.
  static VisualData setDimension(VisualData data, String? id) => _setField(data, 'dimension', id);

  /// The part of the calendar dates are grouped by; null for each date.
  static VisualData setBucket(VisualData data, DateBucket? bucket) => _withChart(data, {'bucket': bucket?.name});

  static VisualData setSeries(VisualData data, String? id) => _setField(data, 'series', id);

  static VisualData setX(VisualData data, String? id) => _setField(data, 'x', id);

  static VisualData setY(VisualData data, String? id) => _setField(data, 'y', id);

  /// Shows the fields [ids] row by row in a table; none for groups. A sort that
  /// rows, or groups, can't have goes, but for what isn't known of it.
  static VisualData setColumns(VisualData data, List<String> ids) {
    if (ids.any((id) => data.field(id) == null)) return data;
    final chart = data.chart, by = chart.sort?.by;
    final keepsSort = ids.isEmpty
        ? by == null || chart.measures.any((measure) => measure.id == by)
        : data.field(by) != null;
    final sort = changedJson(mapAt(_chart(data), 'sort') ?? const {}, const {'by': null, 'direction': null});
    return _withChart(data, {
      'columns': ids.isEmpty ? null : List<Object?>.unmodifiable(ids),
      if (!keepsSort) 'sort': sort.isEmpty ? null : sort,
    });
  }

  /// Adds a value: the rows counted, or [field] summed up.
  static VisualData addMeasure(VisualData data, {String? field, Aggregation aggregation = Aggregation.count}) =>
      field != null && data.field(field) == null
      ? data
      : _withMeasures(data, [..._measures(data), _measure(field, aggregation)]);

  static VisualData setMeasureField(VisualData data, String measure, String? field) =>
      field != null && data.field(field) == null ? data : _changeMeasure(data, measure, {'field': field});

  static VisualData setAggregation(VisualData data, String measure, Aggregation aggregation) =>
      _changeMeasure(data, measure, {'aggregation': aggregation.name});

  /// An empty [name] is the one the value gets by itself.
  static VisualData setMeasureName(VisualData data, String measure, String name) =>
      _changeMeasure(data, measure, {'name': name.isEmpty ? null : name});

  /// Takes a value out, and the sort and top list by it.
  static VisualData removeMeasure(VisualData data, String measure) {
    if (!data.chart.measures.any((other) => other.id == measure)) return data;
    return _withChart(data, {
      'measures': List<Object?>.unmodifiable(_measures(data).where((other) => other['id'] != measure)),
      if (data.chart.sort?.by == measure) 'sort': null,
      if (data.chart.top?.measure == measure) 'top': null,
    });
  }

  /// Sorts by the measure or field [by], or by the dimension when it is null.
  static VisualData setSort(VisualData data, {String? by, required bool descending}) => _withChart(data, {
    'sort': changedJson(_chart(data)['sort'] as Map<String, Object?>? ?? const {}, {
      'by': by,
      'direction': descending ? 'descending' : 'ascending',
    }),
  });

  static VisualData clearSort(VisualData data) => _withChart(data, const {'sort': null});

  /// Keeps the [n] highest groups by [measure]; null for all.
  static VisualData setTop(VisualData data, int? n, [String? measure]) {
    if (n == null) return _withChart(data, const {'top': null});
    final by = measure ?? data.chart.top?.measure ?? data.chart.measures.firstOrNull?.id;
    if (n < 1 || !data.chart.measures.any((other) => other.id == by)) return data;
    return _withChart(data, {
      'top': changedJson(_chart(data)['top'] as Map<String, Object?>? ?? const {}, {'n': n, 'measure': by}),
    });
  }

  /// The edges of a histogram's bins, going up; none for bins that follow the
  /// values.
  static VisualData setBins(VisualData data, List<double> edges) {
    for (var i = 0; i < edges.length; i++) {
      if (!edges[i].isFinite || (i > 0 && edges[i] <= edges[i - 1])) return data;
    }
    return _withChart(data, {'bins': edges.isEmpty ? null : List<Object?>.unmodifiable(edges.map(jsonNumber))});
  }

  /// How the two values of a combo chart are drawn.
  static VisualData setMarks(VisualData data, ChartMark first, ChartMark second) => _withChart(data, {
    'marks': List<Object?>.unmodifiable([first.name, second.name]),
  });

  static VisualData setUnit(VisualData data, String field, String unit) =>
      _changeField(data, field, {'unit': unit.isEmpty ? null : unit});

  static VisualData setFieldType(VisualData data, String field, FieldType type) =>
      _changeField(data, field, {'type': type.name});

  // Parts.

  static VisualData _with(VisualData data, Map<String, Object?> changes) =>
      VisualData.ofJson(changedJson(data.json, changes));

  static Map<String, Object?> _chart(VisualData data) => data.json['chart'] as Map<String, Object?>? ?? const {};

  static VisualData _withChart(VisualData data, Map<String, Object?> changes) {
    if (data.isNewer) return data;
    final old = _chart(data), next = changedJson(old, changes);
    return jsonEquals(old, next) ? data : _with(data, {'chart': next});
  }

  static VisualData _setField(VisualData data, String key, String? id) =>
      id != null && data.field(id) == null ? data : _withChart(data, {key: id});

  static VisualData _changeField(VisualData data, String id, Map<String, Object?> changes) {
    if (data.isNewer || data.field(id) == null) return data;
    final next = [
      for (final field in (data.json['fields']! as List<Object?>).cast<Map<String, Object?>>())
        field['id'] == id ? changedJson(field, changes) : field,
    ];
    return jsonEquals(next, data.json['fields']) ? data : _with(data, {'fields': List<Object?>.unmodifiable(next)});
  }

  static List<Map<String, Object?>> _measures(VisualData data) =>
      (_chart(data)['measures'] as List<Object?>? ?? const []).cast();

  static VisualData _withMeasures(VisualData data, List<Map<String, Object?>> measures) =>
      _withChart(data, {'measures': List<Object?>.unmodifiable(measures)});

  static VisualData _changeMeasure(VisualData data, String id, Map<String, Object?> changes) =>
      data.chart.measures.any((measure) => measure.id == id)
      ? _withMeasures(data, [
          for (final measure in _measures(data)) measure['id'] == id ? changedJson(measure, changes) : measure,
        ])
      : data;

  static Map<String, Object?> _measure(String? field, Aggregation aggregation) =>
      Map.unmodifiable({'id': newId(), 'field': ?field, 'aggregation': aggregation.name});

  /// Whether [after] is [before] read in the same way. A delimiter that isn't
  /// stored was found by the reader.
  static bool _isReadAgain(ReportSource? before, ReportSource after) =>
      sameSource(before, after) &&
      switch ((before, after)) {
        (final FileRef a, final FileRef b) =>
          a.isCsv == b.isCsv &&
              (!a.isCsv ||
                  a.header == b.header && (a.delimiter == null || b.delimiter == null || a.delimiter == b.delimiter)),
        _ => true,
      };

  static Set<String?> _namedFields(VisualChart chart) => {
    chart.dimension,
    chart.series,
    chart.x,
    chart.y,
    ...chart.columns,
    chart.sort?.by,
    for (final measure in chart.measures) measure.field,
  };

  /// What of the chart named a field that isn't in [ids] goes.
  static Map<String, Object?> _missingTakenOut(VisualData data, Set<String> ids) {
    final chart = data.chart;
    bool isGone(String? id) => id != null && !ids.contains(id);
    final kept = [
      for (final measure in _measures(data))
        if (!isGone(measure['field'] as String?)) measure,
    ];
    final measureIds = {for (final measure in kept) measure['id']};
    bool isNobody(String? id) => id != null && !ids.contains(id) && !measureIds.contains(id);
    final columns = chart.columns.where(ids.contains).toList();
    return {
      if (isGone(chart.dimension)) 'dimension': null,
      if (isGone(chart.series)) 'series': null,
      if (isGone(chart.x)) 'x': null,
      if (isGone(chart.y)) 'y': null,
      if (kept.length < chart.measures.length) 'measures': List<Object?>.unmodifiable(kept),
      if (columns.length < chart.columns.length)
        'columns': columns.isEmpty ? null : List<Object?>.unmodifiable(columns),
      if (isNobody(chart.sort?.by)) 'sort': null,
      if (isNobody(chart.top?.measure)) 'top': null,
    };
  }

  /// The first date or text field by the sum of the first number field: a line
  /// for dates, columns otherwise. Only numbers: the sum of the first one. No
  /// numbers: the rows by the first field. Null without fields.
  ///
  /// The fields with the ids [years] aren't numbers here: one is a group when
  /// there is no date or text.
  static Map<String, Object?>? _defaultChart(List<DataField> fields, Set<String> years) {
    if (fields.isEmpty) return null;
    bool isNumber(DataField field) => field.type.isNumeric && !years.contains(field.id);
    final number = fields.where(isNumber).firstOrNull;
    final dimension = number == null && years.isEmpty ? fields.first : _defaultDimension(fields, years);
    final kind = dimension == null || isNumber(dimension)
        ? ChartKind.kpi
        : dimension.type.isTemporal && number != null
        ? ChartKind.line
        : ChartKind.column;
    return Map.unmodifiable({
      'kind': kind.name,
      if (kind != ChartKind.kpi) 'dimension': dimension!.id,
      // Two instants are hardly ever the same.
      if (kind != ChartKind.kpi && dimension!.type == FieldType.datetime) 'bucket': DateBucket.day.name,
      'measures': _defaultMeasures(number),
    });
  }

  /// The first date or text field, or the first one of [years], or the first of
  /// another type.
  static DataField? _defaultDimension(List<DataField> fields, [Set<String> years = const {}]) =>
      fields.where((field) => field.type.isTemporal || field.type == FieldType.text).firstOrNull ??
      fields.where((field) => years.contains(field.id)).firstOrNull ??
      fields.where((field) => !field.type.isNumeric).firstOrNull ??
      fields.firstOrNull;

  static List<Object?> _defaultMeasures(DataField? number) =>
      List.unmodifiable([number == null ? _measure(null, Aggregation.count) : _measure(number.id, Aggregation.sum)]);
}
