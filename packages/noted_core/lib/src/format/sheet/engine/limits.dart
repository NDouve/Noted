// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

/// Every limit of the formula engine.
///
/// Over a formula limit (the constants) a formula is `#ERROR!`, and a text
/// that is too long is `#VALUE!`. Over a calculation limit (the fields) the
/// calculation ends as `overLimit` and publishes nothing.
final class FormulaLimits {
  const FormulaLimits({this.populatedCells = 120000, this.formulas = 50000, this.work = 50000000});

  /// The most characters (UTF-16 code units) in a formula, its `=` included.
  static const int formulaLength = 8192;

  /// How deep parentheses and function calls may nest.
  static const int nesting = 64;

  /// The most arguments of one function call.
  static const int arguments = 255;

  /// The most characters (UTF-16 code units) in a text result.
  static const int textLength = 32767;

  /// The work one text-snapshot window may take (see [work]). It covers two
  /// passes over a column at the [populatedCells] cap.
  static const int windowWork = 500000;

  /// The most cells with a value or a formula in one calculation.
  final int populatedCells;

  /// The most formula cells in one calculation.
  final int formulas;

  /// The most work units in one calculation. A cell visit, a dependency edge
  /// and a comparison are one unit each; text work counts its length.
  final int work;
}

/// Thrown inside the engine when a calculation passes its work limit.
final class WorkLimitExceeded implements Exception {
  const WorkLimitExceeded();
}

/// Thrown inside a formula when its slice is spent. The evaluator keeps what
/// is finished, so evaluating the formula again goes on from there.
final class EvaluationPaused implements Exception {
  const EvaluationPaused();
}

/// The work units that several calculations share (see [FormulaLimits.work]),
/// such as those of one call to the MCP server.
///
/// A formula may take a quarter of the whole. Each one given up halves what
/// the next may take, down to a small share, so the first heavy ones can't
/// waste more than half and light formulas after them still get results.
final class WorkBudget {
  WorkBudget(this.limit);

  /// The part of the whole one formula may take, and the least it comes to.
  static const int formulaPart = 4;
  static const int leastPart = 1024;

  final int limit;

  /// An allowance as large again for what wasn't asked for, such as a repeated
  /// header: its work takes nothing from the rest.
  late final WorkBudget extra = WorkBudget(limit);

  /// The units used so far. The last formula may pass [limit] by the work on
  /// one cell or one text.
  int used = 0;

  /// How many formulas were given up for their own work.
  int givenUp = 0;

  int get left => used < limit ? limit - used : 0;

  /// The most units the next formula may take.
  int get share {
    var part = formulaPart;
    for (var i = 0; i < givenUp && part < leastPart; i++) {
      part *= 2;
    }
    return math.min(left, limit ~/ part);
  }
}

/// Counts the work of one calculation.
final class WorkMeter {
  WorkMeter(this.limit);

  /// The most [work]; [CellEvaluator] moves it for each formula.
  int limit;
  int work = 0;

  /// The [work] at which the running slice ends; null when nothing slices.
  int? sliceEnd;

  bool get sliceSpent => sliceEnd != null && work >= sliceEnd!;

  void charge([int units = 1]) {
    work += units;
    if (work > limit) throw const WorkLimitExceeded();
  }

  /// Ends the slice here if it is spent.
  void pause() {
    if (sliceSpent) throw const EvaluationPaused();
  }
}
