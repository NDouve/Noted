// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_box_sheet/sheet_model.dart';

import '../data/data_value.dart';
import '../data/report_limits.dart';
import '../data/run_token.dart';
import '../data/source_table.dart';
import 'visual_state.dart' show formulaPending;

/// A [SheetTable] that has been calculated, as a table to query.
final class SheetSourceTable implements SourceTable {
  SheetSourceTable._(this._table, this._sheet, CellRange? range, this._rows)
    : _top = (range?.top ?? 0) + (_table.hasHeader ? 1 : 0),
      _left = range?.left ?? 0,
      columns = List.unmodifiable(
        columnsNamed([for (var column = 0; column < _table.columnCount; column++) _table.columnName(column)]),
      );

  /// [table] without its blank rows, which are no rows in a CSV either. [range]
  /// is the one it was made with. Null when [token] is cancelled.
  static Future<SheetSourceTable?> read(SheetTable table, Worksheet sheet, CellRange? range, RunToken token) async {
    final rows = <int>[];
    var cells = 0;
    for (var row = 0; row < table.rowCount; row++) {
      for (var column = 0; column < table.columnCount; column++) {
        if (++cells % ReportLimits.rowsPerSlice == 0 && !await token.pause()) return null;
        if (!_isBlank(table.valueAt(row, column))) {
          rows.add(row);
          break;
        }
      }
    }
    return SheetSourceTable._(table, sheet, range, rows);
  }

  final SheetTable _table;
  final Worksheet _sheet;
  final int _top;
  final int _left;

  /// The rows of [_table] that aren't blank.
  final List<int> _rows;

  @override
  final List<TableColumn> columns;

  @override
  int get rowCount => _rows.length;

  // An error is a value, and so is a formula without a result.
  static bool _isBlank(CellValue value) => switch (value) {
    BlankValue() => true,
    TextValue(:final value) => value.isEmpty,
    _ => false,
  };

  @override
  bool get isUntyped => false;

  /// An error cell and a formula without a result are a [DataFault] with their
  /// code. A number the sheet shows as a date is that date. A date with a time
  /// has no zone in a sheet; it is taken as UTC, so it stays on its day.
  @override
  Object? valueAt(int row, int column) => _valueAt(_rows[row], column);

  Object? _valueAt(int row, int column) => switch (_table.valueAt(row, column)) {
    BlankValue() => null,
    TextValue(:final value) => value,
    BooleanValue(:final value) => value,
    NumberValue(:final value) => _isDate(row, column) ? _date(DateValue.fromSerial(value)) : value,
    final DateValue date => _date(date),
    ErrorValue(:final error) => _table.isPending(row, column) ? formulaPending : DataFault(error.code),
  };

  bool _isDate(int row, int column) => switch (_sheet.cellAt(_top + row, _left + column)?.style?.format?.kind) {
    SheetFormatKind.date || SheetFormatKind.datetime => true,
    _ => false,
  };

  static Object _date(DateValue? value) {
    if (value == null) return DataFault(FormulaError.number.code);
    final date = DataDate(value.day - _epoch), second = value.second;
    return second == null ? date : DataTime(date, second * 1000000);
  }

  /// The [DateValue.day] of 1970-01-01.
  static final int _epoch = DateValue.of(1970, 1, 1)!.day;
}

/// Whether a formula of [data] reads the clock.
bool readsClock(SheetData data) {
  var found = false;
  for (var sheet = 0; sheet < data.sheets.length && !found; sheet++) {
    data.visitCells(
      sheet,
      top: 0,
      left: 0,
      bottom: maxRows - 1,
      right: maxColumns - 1,
      visit: (_, _, content) => !(found = content is FormulaContent && Formula.of(content).isVolatile),
    );
  }
  return found;
}
