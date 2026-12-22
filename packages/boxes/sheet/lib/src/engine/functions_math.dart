// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'decimal.dart';
import 'evaluator.dart';
import 'functions.dart';
import 'limits.dart';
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

/// Work per number for the functions that sort: about the comparisons a sort
/// makes for each at the populated-cells cap, and a bound on what they hold.
const int _sortWork = 16;

typedef _Totals = ({int count, double sum, double least, double greatest});

/// The numbers of all arguments together. Referenced text and booleans don't
/// count; a value given directly is converted.
_Totals _totals(Arguments a, {bool skipErrors = false}) {
  var count = 0;
  var sum = 0.0;
  var least = double.infinity;
  var greatest = double.negativeInfinity;
  for (var i = 0; i < a.length; i++) {
    if (a.reference(i) case final range?) {
      final summary = a.evaluator.summary(range);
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
void _eachNumber(Arguments a, void Function(double number) visit) {
  for (var i = 0; i < a.length; i++) {
    if (a.reference(i) case final range?) {
      a.evaluator.visit(range, (row, column, value) {
        if (value is ErrorValue) throw FormulaFailure(value.error);
        final number = numericOf(value);
        if (number != null) visit(number);
        return true;
      });
    } else {
      visit(a.number(i));
    }
  }
}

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
    if (a.reference(i) case final range?) {
      count += a.evaluator.summary(range).filled;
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
  return _whole(range.cells - a.evaluator.summary(range).visible);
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
  return CellValue.number(number - divisor * quotient.floorToDouble());
}

CellValue _int(Arguments a) => NumberValue(a.number(0).floorToDouble());

CellValue _power(Arguments a) => Evaluator.power(a.number(0), a.number(1));

CellValue _sqrt(Arguments a) {
  final number = a.number(0);
  return number < 0 ? const ErrorValue(FormulaError.number) : NumberValue(math.sqrt(number));
}

CellValue _median(Arguments a) {
  final numbers = <double>[];
  _eachNumber(a, (number) {
    a.meter.charge(_sortWork);
    numbers.add(number);
  });
  if (numbers.isEmpty) return const ErrorValue(FormulaError.number);
  numbers.sort();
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

/// The sample variance, from a running mean; null under two numbers.
double? _varianceOf(Arguments a) {
  var count = 0;
  var mean = 0.0;
  var squares = 0.0;
  _eachNumber(a, (number) {
    count++;
    final before = number - mean;
    mean += before / count;
    squares += before * (number - mean);
  });
  return count < 2 ? null : squares / (count - 1);
}

CellValue _large(Arguments a) => _ranked(a, fromEnd: true);
CellValue _small(Arguments a) => _ranked(a, fromEnd: false);

CellValue _ranked(Arguments a, {required bool fromEnd}) {
  final numbers = <double>[];
  a.evaluator.visit(a.range(0), (row, column, value) {
    if (value is ErrorValue) throw FormulaFailure(value.error);
    if (numericOf(value) case final number?) {
      a.meter.charge(_sortWork);
      numbers.add(number);
    }
    return true;
  });
  final position = a.integer(1);
  if (position < 1 || position > numbers.length) return const ErrorValue(FormulaError.number);
  numbers.sort();
  return NumberValue(numbers[fromEnd ? numbers.length - position : position - 1]);
}

CellValue _rank(Arguments a) {
  final range = a.range(1);
  final number = a.number(0);
  var found = false;
  var less = 0;
  var greater = 0;
  a.evaluator.visit(range, (row, column, value) {
    if (value is ErrorValue) throw FormulaFailure(value.error);
    final other = numericOf(value);
    if (other == null) return true;
    if (other == number) found = true;
    if (other < number) less++;
    if (other > number) greater++;
    return true;
  });
  final ascending = a.length > 2 && a.number(2) != 0;
  return found ? _whole((ascending ? less : greater) + 1) : const ErrorValue(FormulaError.notAvailable);
}
