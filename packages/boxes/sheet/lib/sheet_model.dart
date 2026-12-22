// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The Sheet box's formula engine, without Flutter.
library;

export 'src/engine/address.dart' show CellAddress, CellRange, columnLetters, maxColumns, maxRows;
export 'src/engine/calculation.dart' show CalculationResult, CalculationStatus, SheetCalculation, evaluateWindow;
export 'src/engine/formula.dart' show Formula, FormulaCall, FormulaReference;
export 'src/engine/functions.dart' show sheetFunctionNames;
export 'src/engine/limits.dart' show FormulaLimits;
export 'src/engine/rewrite.dart';
export 'src/engine/source.dart';
export 'src/engine/value.dart';
