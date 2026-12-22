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

typedef _Condition = ({CellRange range, Criterion criterion});

/// The range and criterion pairs from argument [first] on. Their number and
/// shapes are checked before a criterion is evaluated.
List<_Condition> _conditions(Arguments a, int first, [CellRange? values]) {
  if ((a.length - first).isOdd) throw const FormulaFailure(FormulaError.value);
  final ranges = [for (var i = first; i < a.length; i += 2) a.range(i)];
  final shape = values ?? ranges.first;
  for (final range in ranges) {
    _requireShape(range, shape);
  }
  return [for (final (i, range) in ranges.indexed) (range: range, criterion: Criterion(a.scalar(first + 2 * i + 1)))];
}

void _requireShape(CellRange range, CellRange shape) {
  if (range.rows != shape.rows || range.columns != shape.columns) throw const FormulaFailure(FormulaError.value);
}

/// Whether every condition but [except] matches at a place in the ranges.
bool _allMatch(Arguments a, List<_Condition> conditions, int row, int column, [_Condition? except]) {
  for (final condition in conditions) {
    if (condition == except) continue;
    final (:range, :criterion) = condition;
    final cell = a.evaluator.valueAt(range.sheet, range.top + row, range.left + column);
    if (!criterion.matches(cell, a.meter)) return false;
  }
  return true;
}

/// Calls [visit] with the places in [range] that aren't blank, where every
/// condition matches.
void _visitMatches(
  Arguments a,
  List<_Condition> conditions,
  CellRange range,
  void Function(int row, int column) visit, [
  _Condition? driver,
]) {
  a.evaluator.visit(range, (row, column, value) {
    final matches =
        (driver == null || driver.criterion.matches(value, a.meter)) &&
        _allMatch(a, conditions, row - range.top, column - range.left, driver);
    if (matches) visit(row - range.top, column - range.left);
    return true;
  });
}

/// A condition blank cells don't meet, so only the filled cells of its range
/// can match; null if there is none.
_Condition? _driver(List<_Condition> conditions) =>
    conditions.where((condition) => !condition.criterion.matchesBlank).firstOrNull;

CellValue _countIfs(Arguments a) {
  final conditions = _conditions(a, 0);
  final driver = _driver(conditions);
  var count = 0;
  if (driver != null) {
    _visitMatches(a, conditions, driver.range, (row, column) => count++, driver);
  } else {
    // Blank cells match everywhere: count the places that fail instead.
    final failed = <int>{};
    for (final (:range, :criterion) in conditions) {
      a.evaluator.visit(range, (row, column, value) {
        if (!criterion.matches(value, a.meter)) failed.add((row - range.top) * maxColumns + column - range.left);
        return true;
      });
    }
    count = conditions.first.range.cells - failed.length;
  }
  return NumberValue(count.toDouble());
}

({int count, double sum}) _selected(Arguments a, CellRange values, List<_Condition> conditions) {
  var count = 0;
  var sum = 0.0;
  final driver = _driver(conditions);
  _visitMatches(a, conditions, driver?.range ?? values, (row, column) {
    final value = a.evaluator.valueAt(values.sheet, values.top + row, values.left + column);
    if (value is ErrorValue) throw FormulaFailure(value.error);
    final number = numericOf(value);
    if (number == null) return;
    count++;
    sum += number;
  }, driver);
  return (count: count, sum: sum);
}

({int count, double sum}) _selectedIf(Arguments a) {
  final range = a.range(0);
  final values = a.length > 2 ? a.range(2) : range;
  _requireShape(values, range);
  return _selected(a, values, [(range: range, criterion: Criterion(a.scalar(1)))]);
}

CellValue _sumIf(Arguments a) => CellValue.number(_selectedIf(a).sum);

CellValue _sumIfs(Arguments a) {
  final values = a.range(0);
  return CellValue.number(_selected(a, values, _conditions(a, 1, values)).sum);
}

CellValue _averageIf(Arguments a) {
  final (:count, :sum) = _selectedIf(a);
  return count == 0 ? const ErrorValue(FormulaError.divisionByZero) : CellValue.number(sum / count);
}
