// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';

/// A table held in memory that counts what is read from it.
final class MemoryTable implements SourceTable {
  MemoryTable(List<String> names, this.rows, {this.isUntyped = false, this.onRead}) : columns = columnsNamed(names);

  /// The records of a test vector: a missing key is null.
  MemoryTable.ofRecords(List<String> names, List<Object?> records)
    : this(names, [
        for (final record in records.cast<Map<String, Object?>>())
          [
            for (final name in names)
              switch (record[name]) {
                final int number => number.toDouble(),
                final value => value,
              },
          ],
      ]);

  @override
  final List<TableColumn> columns;
  final List<List<Object?>> rows;
  @override
  final bool isUntyped;
  final void Function(int row)? onRead;
  int reads = 0;

  @override
  int get rowCount => rows.length;

  @override
  Object? valueAt(int row, int column) {
    reads++;
    onRead?.call(row);
    return rows[row][column];
  }
}

/// A table of [rowCount] rows whose cells are made when they are read.
final class MadeTable implements SourceTable {
  MadeTable(List<String> names, this.rowCount, this.make, {this.onRead}) : columns = columnsNamed(names);

  final Object? Function(int row, int column) make;
  final void Function(int row)? onRead;
  int reads = 0;

  @override
  final List<TableColumn> columns;
  @override
  final int rowCount;
  @override
  bool get isUntyped => false;

  @override
  Object? valueAt(int row, int column) {
    reads++;
    onRead?.call(row);
    return make(row, column);
  }
}

DataField field(String id, FieldType type, {String? name, int nth = 0, int of = 1}) =>
    DataField(id: id, name: name ?? id, type: type, nth: nth, of: of);

const FieldType text = FieldType.text, number = FieldType.number, integer = FieldType.integer;
const FieldType boolean = FieldType.boolean, date = FieldType.date, datetime = FieldType.datetime;

Uint8List bytesOf(String text) => utf8.encode(text);

Future<DelimitedTable> csv(String text, {String? delimiter, bool hasHeader = true, ReportLimits? limits}) async =>
    (await DelimitedTable.parse(
      bytesOf(text),
      delimiter: delimiter,
      hasHeader: hasHeader,
      limits: limits ?? const ReportLimits(),
    ))!;

Future<JsonTable> json(String text, {ReportLimits? limits}) async =>
    (await JsonTable.parse(bytesOf(text), limits: limits ?? const ReportLimits()))!;

List<String> namesOf(SourceTable table) => [for (final column in table.columns) column.name];

List<List<Object?>> cellsOf(SourceTable table) => [
  for (var row = 0; row < table.rowCount; row++)
    [for (var column = 0; column < table.columns.length; column++) table.valueAt(row, column)],
];

/// Matches a [ReportRefusal] by its code and its whole sentence.
Matcher refuses(NoteCode code, Object sentence) =>
    throwsA(isA<ReportRefusal>().having((r) => r.code, 'code', code).having((r) => r.sentence, 'sentence', sentence));

Future<QueryResult> answer(Query query, SourceTable table, {RunToken? token, ReportLimits? limits}) async =>
    (await runQuery(query, TableSource(table), token: token, limits: limits ?? const ReportLimits()))!;

/// The result as the vectors write it.
Map<String, Object?> resultJson(QueryResult result) {
  Object? plain(Object? value) => value is DataDate || value is DataTime ? '$value' : value;
  Object? range(AxisRange? range) => range == null ? null : [range.min, range.max];
  final axes = result.axes;
  final isEmpty = result.refusal != null;
  return {
    'aggregated rows': [
      for (final row in result.rows) {for (final (i, key) in result.keys.indexed) key: plain(row[i])},
    ],
    'axis': {
      if (axes.dimension case final dimension?) 'dimension': [for (final value in dimension) plain(value)],
      'x': ?axes.edges,
      if (!isEmpty && result.keys.first == 'x') ...{'x': range(axes.x), 'y': range(axes.y)},
      for (final (i, value) in axes.values.indexed) i == 0 ? 'value' : 'value2': range(value),
    },
    'notes': [for (final note in result.notes) note.code],
  };
}

/// Whether two decoded results are equal, numbers within 1e-9 (SPEC 3).
bool isSame(Object? a, Object? b) => switch ((a, b)) {
  (final num x, final num y) => (x - y).abs() <= 1e-9 * [1, x.abs(), y.abs()].reduce((p, q) => p > q ? p : q),
  (final List<Object?> x, final List<Object?> y) =>
    x.length == y.length && Iterable<int>.generate(x.length).every((i) => isSame(x[i], y[i])),
  (final Map<String, Object?> x, final Map<String, Object?> y) =>
    x.length == y.length && x.keys.every((key) => y.containsKey(key) && isSame(x[key], y[key])),
  _ => a == b,
};
