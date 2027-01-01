// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'evaluator.dart';
import 'functions.dart';
import 'limits.dart';
import 'value.dart';

const int _many = FormulaLimits.arguments;

const List<SheetFunction> logicFunctions = [
  SheetFunction('IF', 2, 3, _if),
  SheetFunction('IFS', 2, _many, _ifs),
  SheetFunction('AND', 1, _many, _and),
  SheetFunction('OR', 1, _many, _or),
  SheetFunction('NOT', 1, 1, _not),
  SheetFunction('IFERROR', 2, 2, _ifError),
  SheetFunction('IFNA', 2, 2, _ifNa),
  SheetFunction('CHOOSE', 2, _many, _choose),
];

CellValue _if(Arguments a) {
  if (a.logical(0)) return a.chosen(1);
  return a.length > 2 ? a.chosen(2) : const BooleanValue(false);
}

CellValue _ifs(Arguments a) {
  if (a.length.isOdd) return const ErrorValue(FormulaError.value);
  for (var i = 0; i < a.length; i += 2) {
    if (a.logical(i)) return a.chosen(i + 1);
  }
  return const ErrorValue(FormulaError.notAvailable);
}

CellValue _and(Arguments a) {
  final counts = _logicals(a);
  return BooleanValue(counts.no == 0);
}

CellValue _or(Arguments a) {
  final counts = _logicals(a);
  return BooleanValue(counts.yes > 0);
}

/// How many true and false values the arguments have.
final class _Logicals {
  int yes = 0;
  int no = 0;

  void add({required bool value}) => value ? yes++ : no++;
}

/// All arguments are evaluated, so an error is never passed over.
_Logicals _logicals(Arguments a) {
  final counts = a.keep(_Logicals.new);
  for (var i = 0; i < a.length; i++) {
    if (a.isReference(i)) {
      a.visit(a.range(i), (row, column, value) {
        if (value is! TextValue) counts.add(value: a.evaluator.toLogical(value));
        return true;
      });
    } else {
      final value = a.logical(i);
      a.once(() => counts.add(value: value));
    }
  }
  if (counts.yes + counts.no == 0) throw const FormulaFailure(FormulaError.value);
  return counts;
}

CellValue _not(Arguments a) => BooleanValue(!a.logical(0));

CellValue _ifError(Arguments a) {
  try {
    return a.chosen(0);
  } on FormulaFailure catch (failure) {
    if (failure.error == FormulaError.cycle) rethrow;
    return a.chosen(1);
  }
}

CellValue _ifNa(Arguments a) {
  try {
    return a.chosen(0);
  } on FormulaFailure catch (failure) {
    if (failure.error != FormulaError.notAvailable) rethrow;
    return a.chosen(1);
  }
}

CellValue _choose(Arguments a) {
  final index = a.integer(0);
  return index < 1 || index >= a.length ? const ErrorValue(FormulaError.value) : a.chosen(index);
}
