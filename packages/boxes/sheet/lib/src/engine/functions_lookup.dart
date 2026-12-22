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

  /// An axis from an argument; `#VALUE!` for more than one row and column.
  factory _Axis.of(CellRange range) =>
      range.rows == 1 || range.columns == 1 ? _Axis(range) : throw const FormulaFailure(FormulaError.value);

  final CellRange range;
  final bool _isRow;

  int get length => _isRow ? range.columns : range.rows;

  /// Visits the cells that aren't blank, in order, until [visit] gives false.
  void visit(Arguments a, bool Function(int position, CellValue value) visit) =>
      a.evaluator.visit(range, (row, column, value) => visit(_isRow ? column - range.left : row - range.top, value));

  /// The cell at [position] as a result: a blank is 0.
  CellValue resultAt(Arguments a, int position) => orZero(
    a.evaluator.valueAt(range.sheet, range.top + (_isRow ? 0 : position), range.left + (_isRow ? position : 0)),
  );
}

/// The first (or [last]) cell equal to [key], or null. Text matches without
/// case, and with [wildcards] by pattern; a blank key finds a blank cell only.
int? _exact(Arguments a, _Axis axis, CellValue key, {bool wildcards = false, bool last = false}) {
  if (key is BlankValue) return _blank(a, axis, last: last);
  WildcardPattern? pattern;
  if (wildcards && key is TextValue) {
    final parsed = WildcardPattern(key.value);
    // An escape alone needs the pattern too.
    if (parsed.hasWildcards || key.value.contains('~')) pattern = parsed;
  }
  int? found;
  axis.visit(a, (position, value) {
    final matches = pattern == null
        ? compareSameKind(key, value, a.meter) == 0
        : value is TextValue && pattern.matches(value.value, a.meter);
    if (matches) found = position;
    return last || !matches;
  });
  return found;
}

/// The first (or [last]) blank cell, found from the gaps between the others.
int? _blank(Arguments a, _Axis axis, {required bool last}) {
  int? found;
  var next = 0;
  axis.visit(a, (position, value) {
    if (position > next) found = last ? position - 1 : next;
    next = position + 1;
    return last || found == null;
  });
  if (next < axis.length && (last || found == null)) found = last ? axis.length - 1 : next;
  return found;
}

/// The last cell at or before [key] in ascending order, or at or after it in
/// descending order. Null for an unsorted axis or one with another type than
/// the key's; an error in the axis is thrown.
int? _sorted(Arguments a, _Axis axis, CellValue key, {bool descending = false}) {
  final sign = descending ? -1 : 1;
  int? found;
  CellValue? before;
  var usable = true;
  axis.visit(a, (position, value) {
    if (value is ErrorValue) throw FormulaFailure(value.error);
    final toKey = compareSameKind(value, key, a.meter);
    final previous = before;
    usable = toKey != null && (previous == null || compareSameKind(previous, value, a.meter)! * sign <= 0);
    if (!usable) return false;
    before = value;
    if (toKey! * sign <= 0) found = position;
    return true;
  });
  return usable ? found : null;
}

/// The cell equal to [key], or else the nearest one under it ([direction] -1)
/// or over it (1), in any order. An error in the axis is thrown.
int? _nearest(Arguments a, _Axis axis, CellValue key, int direction, {required bool last}) {
  if (key is BlankValue) return _blank(a, axis, last: last);
  int? found;
  CellValue? best;
  axis.visit(a, (position, value) {
    if (value is ErrorValue) throw FormulaFailure(value.error);
    final toKey = compareSameKind(value, key, a.meter);
    if (toKey == null || toKey * direction < 0) return true;
    final toBest = best == null ? -1 : compareSameKind(value, best!, a.meter)! * direction;
    if (toBest < 0 || (last && toBest == 0)) {
      best = value;
      found = position;
    }
    return true;
  });
  return found;
}

CellValue _xLookup(Arguments a) {
  final axis = _Axis.of(a.range(1));
  final results = _Axis.of(a.range(2));
  if (axis.length != results.length) return const ErrorValue(FormulaError.value);
  final key = a.scalar(0);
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

CellValue _vLookup(Arguments a) {
  final table = a.range(1);
  return _tableLookup(
    a,
    CellRange(table.sheet, table.top, table.left, table.bottom, table.left),
    table.columns,
    (index) => CellRange(table.sheet, table.top, table.left + index, table.bottom, table.left + index),
  );
}

CellValue _hLookup(Arguments a) {
  final table = a.range(1);
  return _tableLookup(
    a,
    CellRange(table.sheet, table.top, table.left, table.top, table.right),
    table.rows,
    (index) => CellRange(table.sheet, table.top + index, table.left, table.top + index, table.right),
  );
}

/// Finds the key in [keys] and gives the cell at the same place in the
/// [lineAt] the index names, of [lines].
CellValue _tableLookup(Arguments a, CellRange keys, int lines, CellRange Function(int index) lineAt) {
  final key = a.scalar(0);
  final index = a.integer(2);
  final approximate = a.length < 4 || a.logical(3);
  if (index < 1) return const ErrorValue(FormulaError.value);
  if (index > lines) return const ErrorValue(FormulaError.reference);
  // The keys and the results run the same way, so one cell each is a column.
  final axis = _Axis(keys);
  final position = approximate ? _sorted(a, axis, key) : _exact(a, axis, key, wildcards: true);
  return position == null ? _missing : _Axis(lineAt(index - 1)).resultAt(a, position);
}

CellValue _index(Arguments a) {
  final range = a.range(0);
  final row = a.integer(1);
  final column = a.length > 2 ? a.integer(2) : 1;
  if (row < 1 || column < 1) return const ErrorValue(FormulaError.value);
  if (row > range.rows || column > range.columns) return const ErrorValue(FormulaError.reference);
  return orZero(a.evaluator.valueAt(range.sheet, range.top + row - 1, range.left + column - 1));
}

CellValue _match(Arguments a) {
  final axis = _Axis.of(a.range(1));
  final key = a.scalar(0);
  final type = a.length > 2 ? a.integer(2) : 1;
  final position = switch (type) {
    0 => _exact(a, axis, key, wildcards: true),
    1 => _sorted(a, axis, key),
    -1 => _sorted(a, axis, key, descending: true),
    _ => throw const FormulaFailure(FormulaError.value),
  };
  return position == null ? _missing : NumberValue(position + 1);
}
