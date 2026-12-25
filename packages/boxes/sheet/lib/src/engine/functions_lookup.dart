// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'address.dart';
import 'evaluator.dart';
import 'functions.dart';
import 'text.dart';
import 'value.dart';

const List<SheetFunction> lookupFunctions = [
  SheetFunction('XLOOKUP', 3, 6, _xLookup),
  SheetFunction('VLOOKUP', 3, 4, _vLookup),
  SheetFunction('HLOOKUP', 3, 4, _hLookup),
  SheetFunction('INDEX', 2, 3, _index),
  SheetFunction('MATCH', 2, 3, _match),
];

const CellValue _missing = ErrorValue(FormulaError.notAvailable);

/// The cells one row or one column holds, by position from 0.
final class _Axis {
  _Axis(this.range) : _isRow = range.rows == 1;

  /// `#VALUE!` for an argument with more than one row and column.
  static void require(CellRange? range) {
    if (range != null && range.rows > 1 && range.columns > 1) throw const FormulaFailure(FormulaError.value);
  }

  final CellRange range;
  final bool _isRow;

  int get length => _isRow ? range.columns : range.rows;

  /// Visits the cells that aren't blank, in order, until [visit] gives false.
  void visit(Arguments a, bool Function(int position, CellValue value) visit) =>
      a.visit(range, (row, column, value) => visit(_isRow ? column - range.left : row - range.top, value));

  /// The cell at [position] as a result: a blank is 0.
  CellValue resultAt(Arguments a, int position) =>
      orZero(a.valueAt(range.sheet, range.top + (_isRow ? 0 : position), range.left + (_isRow ? position : 0)));
}

/// What a search has found so far.
final class _Search {
  int? found;

  /// The position after the last filled cell.
  int next = 0;

  /// The cell before, or the nearest one.
  ComparisonKey? other;
  bool usable = true;
}

/// The first (or [last]) cell equal to [key], or null. Text matches without
/// case, and with [wildcards] by pattern; a blank key finds a blank cell only.
int? _exact(Arguments a, _Axis axis, CellValue key, {bool wildcards = false, bool last = false}) {
  if (key is BlankValue) return _blank(a, axis, last: last);
  final search = a.keep(_Search.new);
  if (wildcards && key is TextValue) {
    final pattern = a.keep(() => WildcardPattern(key.value, a.meter));
    axis.visit(a, (position, value) {
      if (value is! TextValue) return true;
      if (!pattern.matches(value.value, a.meter)) return true;
      search.found = position;
      return last;
    });
  } else {
    final wanted = a.keep(() => ComparisonKey(key, a.meter));
    axis.visit(a, (position, value) {
      if (!wanted.equals(value, a.meter)) return true;
      search.found = position;
      return last;
    });
  }
  return search.found;
}

/// The first (or [last]) blank cell, found from the gaps between the others.
int? _blank(Arguments a, _Axis axis, {required bool last}) {
  final search = a.keep(_Search.new);
  axis.visit(a, (position, value) {
    if (position > search.next) search.found = last ? position - 1 : search.next;
    search.next = position + 1;
    return last || search.found == null;
  });
  if (search.next < axis.length && (last || search.found == null)) return last ? axis.length - 1 : search.next;
  return search.found;
}

/// The last cell at or before [key] in ascending order, or at or after it in
/// descending order. Null for an unsorted axis or one with another type than
/// the key's. The first error in the axis is thrown, wherever it is.
int? _sorted(Arguments a, _Axis axis, CellValue key, {bool descending = false}) {
  final sign = descending ? -1 : 1;
  final search = a.keep(_Search.new);
  final wanted = a.keep(() => ComparisonKey(key, a.meter));
  axis.visit(a, (position, value) {
    if (value is ErrorValue) throw FormulaFailure(value.error);
    if (!search.usable) return true;
    final keyToValue = wanted.compareTo(value, a.meter);
    final before = search.other;
    if (keyToValue == null || (before != null && before.compareTo(value, a.meter)! * sign > 0)) {
      search.usable = false;
      return true;
    }
    search.other = ComparisonKey(value, a.meter);
    if (keyToValue * sign >= 0) search.found = position;
    return true;
  });
  return search.usable ? search.found : null;
}

/// The cell equal to [key], or else the nearest one under it ([direction] -1)
/// or over it (1), in any order. An error in the axis is thrown.
int? _nearest(Arguments a, _Axis axis, CellValue key, int direction, {required bool last}) {
  if (key is BlankValue) return _blank(a, axis, last: last);
  final search = a.keep(_Search.new);
  final wanted = a.keep(() => ComparisonKey(key, a.meter));
  axis.visit(a, (position, value) {
    if (value is ErrorValue) throw FormulaFailure(value.error);
    final keyToValue = wanted.compareTo(value, a.meter);
    if (keyToValue == null || keyToValue * direction > 0) return true;
    final bestToValue = search.other == null ? 1 : search.other!.compareTo(value, a.meter)! * direction;
    if (bestToValue > 0 || (last && bestToValue == 0)) {
      search
        ..other = ComparisonKey(value, a.meter)
        ..found = position;
    }
    return true;
  });
  return search.found;
}

CellValue _xLookup(Arguments a) {
  final keys = a.shape(1);
  final values = a.shape(2);
  _Axis.require(keys);
  _Axis.require(values);
  if (keys != null && values != null && keys.cells != values.cells) return const ErrorValue(FormulaError.value);
  final key = a.scalar(0);
  final axis = _Axis(a.range(1));
  final results = _Axis(a.range(2));
  final mode = a.has(4) ? a.integer(4) : 0;
  final direction = a.has(5) ? a.integer(5) : 1;
  if (mode < -1 || mode > 2 || direction.abs() != 1) return const ErrorValue(FormulaError.value);
  final last = direction < 0;
  final position = mode.abs() == 1
      ? _nearest(a, axis, key, mode, last: last)
      : _exact(a, axis, key, wildcards: mode == 2, last: last);
  if (position != null) return results.resultAt(a, position);
  return a.has(3) ? a.chosen(3) : _missing;
}

CellValue _vLookup(Arguments a) => _tableLookup(
  a,
  (table) => table.columns,
  (table, index) => CellRange(table.sheet, table.top, table.left + index, table.bottom, table.left + index),
);

CellValue _hLookup(Arguments a) => _tableLookup(
  a,
  (table) => table.rows,
  (table, index) => CellRange(table.sheet, table.top + index, table.left, table.top + index, table.right),
);

/// Finds the key in the table's first line and gives the cell at the same
/// place in the line the index names.
CellValue _tableLookup(
  Arguments a,
  int Function(CellRange table) lines,
  CellRange Function(CellRange table, int index) lineAt,
) {
  a.shape(1);
  final key = a.scalar(0);
  final table = a.range(1);
  final index = a.integer(2);
  final approximate = a.length < 4 || a.logical(3);
  if (index < 1) return const ErrorValue(FormulaError.value);
  if (index > lines(table)) return const ErrorValue(FormulaError.reference);
  final axis = _Axis(lineAt(table, 0));
  final position = approximate ? _sorted(a, axis, key) : _exact(a, axis, key, wildcards: true);
  return position == null ? _missing : _Axis(lineAt(table, index - 1)).resultAt(a, position);
}

CellValue _index(Arguments a) {
  final range = a.range(0);
  final row = a.integer(1);
  final column = a.length > 2 ? a.integer(2) : 1;
  if (row < 1 || column < 1) return const ErrorValue(FormulaError.value);
  if (row > range.rows || column > range.columns) return const ErrorValue(FormulaError.reference);
  return orZero(a.valueAt(range.sheet, range.top + row - 1, range.left + column - 1));
}

CellValue _match(Arguments a) {
  _Axis.require(a.shape(1));
  final key = a.scalar(0);
  final axis = _Axis(a.range(1));
  final type = a.length > 2 ? a.integer(2) : 1;
  final position = switch (type) {
    0 => _exact(a, axis, key, wildcards: true),
    1 => _sorted(a, axis, key),
    -1 => _sorted(a, axis, key, descending: true),
    _ => throw const FormulaFailure(FormulaError.value),
  };
  return position == null ? _missing : NumberValue(position + 1);
}
