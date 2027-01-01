// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'evaluator.dart';
import 'functions_criteria.dart';
import 'functions_date.dart';
import 'functions_logic.dart';
import 'functions_lookup.dart';
import 'functions_math.dart';
import 'functions_text.dart';
import 'value.dart';

/// A function of the engine. A call with another number of arguments is
/// `#VALUE!` before any argument is evaluated.
final class SheetFunction {
  const SheetFunction(this.name, this.least, this.most, this.evaluate, {this.isVolatile = false});

  final String name;

  /// The fewest arguments.
  final int least;

  /// The most arguments.
  final int most;

  /// Gives the result; an error is a [FormulaFailure] or an [ErrorValue].
  final CellValue Function(Arguments arguments) evaluate;

  /// Whether it reads the clock, so every calculation evaluates it.
  final bool isVolatile;
}

/// The functions by name.
final Map<String, SheetFunction> sheetFunctions = {
  for (final function in [
    ...mathFunctions,
    ...criteriaFunctions,
    ...logicFunctions,
    ...lookupFunctions,
    ...textFunctions,
    ...dateFunctions,
  ])
    function.name: function,
};

/// The names of every function, in capitals.
Iterable<String> get sheetFunctionNames => sheetFunctions.keys;
