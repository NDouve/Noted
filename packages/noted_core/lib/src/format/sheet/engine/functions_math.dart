// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'address.dart';
import 'decimal.dart';
import 'evaluator.dart';
import 'functions.dart';
import 'limits.dart';
import 'numbers.dart';
import 'value.dart';

const int _many = FormulaLimits.arguments;

const List<SheetFunction> mathFunctions = [
  SheetFunction('SUM', 1, _many, _sum),
  SheetFunction('AVERAGE', 1, _many, _average),
  SheetFunction('MIN', 1, _many, _min),
  SheetFunction('MAX', 1, _many, _max),
  SheetFunction('COUNT', 1, _many, _count),
  SheetFunction('COUNTA', 1, _many, _countA),
  SheetFunction('COUNTBLANK', 1, 1, _countBlank),
  SheetFunction('ROUND', 2, 2, _round),
  SheetFunction('ROUNDUP', 2, 2, _roundUp),
  SheetFunction('ROUNDDOWN', 2, 2, _roundDown),
  SheetFunction('ABS', 1, 1, _abs),
  SheetFunction('MOD', 2, 2, _mod),
  SheetFunction('INT', 1, 1, _int),
  SheetFunction('POWER', 2, 2, _power),
  SheetFunction('SQRT', 1, 1, _sqrt),
  SheetFunction('MEDIAN', 1, _many, _median),
  SheetFunction('STDEV.S', 1, _many, _standardDeviation),
  SheetFunction('VAR.S', 1, _many, _variance),
  SheetFunction('LARGE', 2, 2, _large),
  SheetFunction('SMALL', 2, 2, _small),
  SheetFunction('RANK.EQ', 2, 3, _rank),
];

typedef _Totals = ({int count, double sum, double least, double greatest});

/// The numbers of all arguments together. Referenced text and booleans don't
/// count; a value given directly is converted.
_Totals _totals(Arguments a, {bool skipErrors = false}) {
  var count = 0;
  var sum = 0.0;
  var least = double.infinity;
  var greatest = double.negativeInfinity;
  for (var i = 0; i < a.length; i++) {
    if (a.isReference(i)) {
      final summary = a.summary(a.range(i));
      if (!skipErrors && summary.firstError != null) throw FormulaFailure(summary.firstError!);
      count += summary.count;
      sum += summary.sum;
      least = math.min(least, summary.least);
      greatest = math.max(greatest, summary.greatest);
    } else {
      final number = a.number(i);
      count++;
      sum += number;
      least = math.min(least, number);
      greatest = math.max(greatest, number);
    }
  }
  return (count: count, sum: sum, least: least, greatest: greatest);
}

/// Calls [visit] for each number of the arguments, as [_totals] counts them.
/// It changes only what the call keeps.
void _eachNumber(Arguments a, void Function(double number) visit) {
  for (var i = 0; i < a.length; i++) {
    if (a.isReference(i)) {
      _eachInRange(a, a.range(i), visit);
    } else {
      final number = a.number(i);
      a.once(() => visit(number));
    }
  }
}

void _eachInRange(Arguments a, CellRange range, void Function(double number) visit) =>
    a.visit(range, (row, column, value) {
      if (value is ErrorValue) throw FormulaFailure(value.error);
      final number = numericOf(value);
      if (number != null) visit(number);
      return true;
    });

CellValue _whole(int value) => NumberValue(value.toDouble());

CellValue _sum(Arguments a) => CellValue.number(_totals(a).sum);

CellValue _average(Arguments a) {
  final totals = _totals(a);
  return totals.count == 0
      ? const ErrorValue(FormulaError.divisionByZero)
      : CellValue.number(totals.sum / totals.count);
}

CellValue _min(Arguments a) {
  final totals = _totals(a);
  return NumberValue(totals.count == 0 ? 0 : totals.least);
}

CellValue _max(Arguments a) {
  final totals = _totals(a);
  return NumberValue(totals.count == 0 ? 0 : totals.greatest);
}

CellValue _count(Arguments a) => _whole(_totals(a, skipErrors: true).count);

CellValue _countA(Arguments a) {
  var count = 0;
  for (var i = 0; i < a.length; i++) {
    if (a.isReference(i)) {
      count += a.summary(a.range(i)).filled;
      continue;
    }
    try {
      if (a.scalar(i) is! BlankValue) count++;
    } on FormulaFailure {
      count++;
    }
  }
  return _whole(count);
}

CellValue _countBlank(Arguments a) {
  final range = a.range(0);
  return _whole(range.cells - a.summary(range).visible);
}

CellValue _round(Arguments a) => _rounded(a, Rounding.half);
CellValue _roundUp(Arguments a) => _rounded(a, Rounding.up);
CellValue _roundDown(Arguments a) => _rounded(a, Rounding.down);

CellValue _rounded(Arguments a, Rounding rounding) {
  final number = a.number(0);
  final places = a.integer(1);
  if (places.abs() > 308) return const ErrorValue(FormulaError.number);
  return CellValue.number(roundTo(number, places, rounding));
}

CellValue _abs(Arguments a) => NumberValue(a.number(0).abs());

CellValue _mod(Arguments a) {
  final number = a.number(0);
  final divisor = a.number(1);
  if (divisor == 0) return const ErrorValue(FormulaError.divisionByZero);
  final quotient = number / divisor;
  if (!quotient.isFinite) return const ErrorValue(FormulaError.number);
  if (number.abs() < _modExactFrom && quotient.abs() < _modExactFrom) {
    return CellValue.number(number - divisor * quotient.floorToDouble());
  }
  final rest = number.remainder(divisor);
  return CellValue.number(rest != 0 && rest.isNegative != divisor.isNegative ? rest + divisor : rest);
}

/// From here on the quotient and the product are rounded too much, and `MOD`
/// takes the exact remainder. That one would give 0.1 for `MOD(1,0.1)`, since
/// 0.1 is stored as a little more.
const double _modExactFrom = 1e15;

CellValue _int(Arguments a) => NumberValue(a.number(0).floorToDouble());

CellValue _power(Arguments a) => Evaluator.power(a.number(0), a.number(1));

CellValue _sqrt(Arguments a) {
  final number = a.number(0);
  return number < 0 ? const ErrorValue(FormulaError.number) : NumberValue(math.sqrt(number));
}

CellValue _median(Arguments a) {
  final numbers = a.keep(NumberList.new);
  _eachNumber(a, (number) => numbers.add(number, a.meter));
  if (numbers.length == 0) return const ErrorValue(FormulaError.number);
  a.once(() => numbers.sort(a.meter));
  final middle = numbers.length ~/ 2;
  // Halved first, so two large numbers don't overflow.
  return NumberValue(numbers.length.isOdd ? numbers[middle] : numbers[middle - 1] / 2 + numbers[middle] / 2);
}

CellValue _standardDeviation(Arguments a) {
  final variance = _varianceOf(a);
  return variance == null ? const ErrorValue(FormulaError.divisionByZero) : CellValue.number(math.sqrt(variance));
}

CellValue _variance(Arguments a) {
  final variance = _varianceOf(a);
  return variance == null ? const ErrorValue(FormulaError.divisionByZero) : CellValue.number(variance);
}

/// A sample variance, from a running mean.
final class _Variance {
  int _count = 0;
  double _mean = 0;
  double _squares = 0;

  void add(double number) {
    _count++;
    final before = number - _mean;
    _mean += before / _count;
    _squares += before * (number - _mean);
  }

  /// Null under two numbers.
  double? get value => _count < 2 ? null : _squares / (_count - 1);
}

double? _varianceOf(Arguments a) {
  final variance = a.keep(_Variance.new);
  _eachNumber(a, variance.add);
  return variance.value;
}

CellValue _large(Arguments a) => _ranked(a, fromEnd: true);
CellValue _small(Arguments a) => _ranked(a, fromEnd: false);

CellValue _ranked(Arguments a, {required bool fromEnd}) {
  final numbers = a.keep(NumberList.new);
  _eachInRange(a, a.range(0), (number) => numbers.add(number, a.meter));
  final position = a.integer(1);
  if (position < 1 || position > numbers.length) return const ErrorValue(FormulaError.number);
  a.once(() => numbers.sort(a.meter));
  return NumberValue(numbers[fromEnd ? numbers.length - position : position - 1]);
}

/// How the numbers of a range lie around one.
final class _Standing {
  bool found = false;
  int less = 0;
  int greater = 0;
}

CellValue _rank(Arguments a) {
  a.shape(1);
  final number = a.number(0);
  final standing = a.keep(_Standing.new);
  _eachInRange(a, a.range(1), (other) {
    if (other == number) standing.found = true;
    if (other < number) standing.less++;
    if (other > number) standing.greater++;
  });
  final ascending = a.length > 2 && a.number(2) != 0;
  return standing.found
      ? _whole((ascending ? standing.less : standing.greater) + 1)
      : const ErrorValue(FormulaError.notAvailable);
}
