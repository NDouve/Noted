// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The Sheet box's formula engine and saved data (`noted.sheet`), for its
/// module and for the MCP server. Pure Dart: no file access, no editing.
///
/// `noted_core.dart` and `noted_core_read.dart` don't export it: it has a
/// `foldText` and a `FoldedText` of its own.
library;

export 'src/format/sheet/engine/address.dart';
export 'src/format/sheet/engine/calculation.dart';
export 'src/format/sheet/engine/decimal.dart';
export 'src/format/sheet/engine/formula.dart';
export 'src/format/sheet/engine/functions.dart' show sheetFunctionNames, sheetFunctions;
export 'src/format/sheet/engine/limits.dart' show FormulaLimits, WorkBudget;
export 'src/format/sheet/engine/rewrite.dart';
export 'src/format/sheet/engine/source.dart';
export 'src/format/sheet/engine/text.dart';
export 'src/format/sheet/engine/value.dart';
export 'src/format/sheet/model/cell_text.dart';
export 'src/format/sheet/model/json_value.dart';
export 'src/format/sheet/model/sheet_cell.dart';
export 'src/format/sheet/model/sheet_data.dart';
export 'src/format/sheet/model/sheet_decode.dart';
export 'src/format/sheet/model/sheet_limits.dart';
export 'src/format/sheet/model/sheet_names.dart';
export 'src/format/sheet/model/sheet_rows.dart';
export 'src/format/sheet/model/sheet_snapshot.dart';
export 'src/format/sheet/model/sheet_style.dart';
export 'src/format/sheet/model/sheet_text.dart';
