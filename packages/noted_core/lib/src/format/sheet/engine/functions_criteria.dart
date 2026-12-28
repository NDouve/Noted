// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'address.dart';
import 'criteria.dart';
import 'evaluator.dart';
import 'functions.dart';
import 'limits.dart';
import 'value.dart';

const List<SheetFunction> criteriaFunctions = [
  SheetFunction('COUNTIF', 2, 2, _countIfs),
  SheetFunction('COUNTIFS', 2, FormulaLimits.arguments, _countIfs),
  SheetFunction('SUMIF', 2, 3, _sumIf),
  SheetFunction('SUMIFS', 3, FormulaLimits.arguments, _sumIfs),
  SheetFunction('AVERAGEIF', 2, 3, _averageIf),
];

/// What remembering a place costs.
const int _setWork = 10;

typedef _Condition = ({CellRange range, Criterion criterion});

/// Checks that the ranges at [indexes] have one shape, before a criterion is
/// evaluated.
void _requireOneShape(Arguments a, Iterable<int> indexes) {
  CellRange? first;
  for (final i in indexes) {
    final range = a.shape(i);
    if (range == null) continue;
    first ??= range;
    if (range.rows != first.rows || range.columns != first.columns) throw const FormulaFailure(FormulaError.value);
  }
}

_Condition _condition(Arguments a, int range, int criterion) {
  final cells = a.range(range);
  final value = a.scalar(criterion);
  return (range: cells, criterion: a.keep(() => Criterion(value, a.meter)));
}

/// What the matching places give, and how far the place under way has come.
final class _Matches {
  int count = 0;
  double sum = 0;

  /// The places where a condition fails.
  final Set<int> failed = {};

  /// How many conditions the place under way has met.
  int _met = 0;

  /// Whether every condition matches at a place in the ranges. [value] is the
  /// cell there of [visited]. It may pause; the same call then goes on.
  bool all(Arguments a, List<_Condition> conditions, int row, int column, CellRange visited, CellValue value) {
    while (_met < conditions.length) {
      final (:range, :criterion) = conditions[_met];
      final CellValue cell;
      if (range == visited) {
        cell = value;
      } else {
        if (!criterion.isPaused) a.meter.charge();
        cell = a.evaluator.read(range.sheet, range.top + row, range.left + column);
      }
      if (!criterion.matches(cell, a.meter)) {
        _met = 0;
        return false;
      }
      _met++;
      a.meter.pause();
    }
    _met = 0;
    return true;
  }
}

/// The range of a condition blank cells don't meet, so only its filled cells
/// can match; null if there is none.
CellRange? _narrowest(List<_Condition> conditions) =>
    conditions.where((condition) => !condition.criterion.matchesBlank).firstOrNull?.range;

/// Calls [visit] for the filled cells of [range] at whose place every
/// condition matches.
void _visitMatches(
  Arguments a,
  List<_Condition> conditions,
  CellRange range,
  _Matches matches,
  void Function(int row, int column) visit,
) => a.visit(range, (row, column, value) {
  final inRow = row - range.top;
  final inColumn = column - range.left;
  if (matches.all(a, conditions, inRow, inColumn, range, value)) visit(inRow, inColumn);
  return true;
});

CellValue _countIfs(Arguments a) {
  if (a.length.isOdd) return const ErrorValue(FormulaError.value);
  _requireOneShape(a, [for (var i = 0; i < a.length; i += 2) i]);
  final conditions = [for (var i = 0; i < a.length; i += 2) _condition(a, i, i + 1)];
  final matches = a.keep(_Matches.new);
  if (_narrowest(conditions) case final range?) {
    _visitMatches(a, conditions, range, matches, (row, column) => matches.count++);
    return NumberValue(matches.count.toDouble());
  }
  // Blank cells match everywhere: count the places that fail instead.
  for (final (:range, :criterion) in conditions) {
    a.visit(range, (row, column, value) {
      if (criterion.matches(value, a.meter)) return true;
      if (conditions.length == 1) {
        matches.count++;
      } else {
        a.meter.charge(_setWork);
        matches.failed.add((row - range.top) * maxColumns + column - range.left);
      }
      return true;
    });
  }
  final failed = matches.count + matches.failed.length;
  return NumberValue((conditions.first.range.cells - failed).toDouble());
}

_Matches _selected(Arguments a, CellRange values, List<_Condition> conditions) {
  final matches = a.keep(_Matches.new);
  _visitMatches(a, conditions, _narrowest(conditions) ?? values, matches, (row, column) {
    final value = a.evaluator.valueAt(values.sheet, values.top + row, values.left + column);
    if (value is ErrorValue) throw FormulaFailure(value.error);
    final number = numericOf(value);
    if (number == null) return;
    matches
      ..count += 1
      ..sum += number;
  });
  return matches;
}

_Matches _selectedIf(Arguments a) {
  final hasValues = a.length > 2;
  _requireOneShape(a, [0, if (hasValues) 2]);
  final condition = _condition(a, 0, 1);
  return _selected(a, hasValues ? a.range(2) : condition.range, [condition]);
}

CellValue _sumIf(Arguments a) => CellValue.number(_selectedIf(a).sum);

CellValue _sumIfs(Arguments a) {
  if (a.length.isEven) return const ErrorValue(FormulaError.value);
  _requireOneShape(a, [0, for (var i = 1; i < a.length; i += 2) i]);
  final values = a.range(0);
  return CellValue.number(_selected(a, values, [for (var i = 1; i < a.length; i += 2) _condition(a, i, i + 1)]).sum);
}

CellValue _averageIf(Arguments a) {
  final matches = _selectedIf(a);
  return matches.count == 0
      ? const ErrorValue(FormulaError.divisionByZero)
      : CellValue.number(matches.sum / matches.count);
}
