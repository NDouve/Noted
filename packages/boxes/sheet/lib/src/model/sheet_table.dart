// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import '../engine/address.dart';
import '../engine/calculation.dart';
import '../engine/formula.dart';
import '../engine/limits.dart';
import '../engine/value.dart';
import 'cell_text.dart';
import 'sheet_data.dart';
import 'sheet_snapshot.dart' show keepResults, resultsOf;

/// The cells of one sheet, or of a range of it, as evaluated values.
///
/// Making one calculates nothing, so a caller can refuse by [cellCount] first.
/// Then [calculate] gives the formulas their results.
final class SheetTable {
  SheetTable._(this.data, this._area, this.hasHeader)
    : _shown = ShownValues(data, resultsOf(data)),
      _status = resultsOf(data) == null ? CalculationStatus.running : CalculationStatus.done;

  /// The sheet of [data] with the id [sheet]; null when there is none.
  ///
  /// The table is the used area, from A1, or [range], whose own sheet number is
  /// ignored. The rows of [range] below the last filled one aren't in it. With
  /// [header] the first row names the columns and isn't a row of the table.
  static SheetTable? of(SheetData data, String sheet, {CellRange? range, bool header = false}) {
    final at = data.indexOf(sheet);
    if (at < 0) return null;
    final used = data.sheets[at];
    final area = range == null
        ? CellRange(at, 0, 0, used.usedRows - 1, used.usedColumns - 1)
        : CellRange(at, range.top, range.left, math.min(range.bottom, used.usedRows - 1), range.right);
    return SheetTable._(data, area, header);
  }

  final SheetData data;
  final CellRange _area;

  /// Whether the first row names the columns.
  final bool hasHeader;

  ShownValues _shown;
  CalculationStatus _status;

  int get _top => _area.top + (hasHeader ? 1 : 0);

  int get rowCount => math.max(0, _area.bottom - _top + 1);
  int get columnCount => _area.columns;
  int get cellCount => rowCount * columnCount;

  /// How [calculate] ended, or `done` when the results were kept with [data];
  /// `running` before that. While it isn't `done`, no formula has a value.
  CalculationStatus get status => _status;

  /// The header cell's text as shown, empty for a blank one; without a header
  /// the column's letter in the sheet. A header that is a formula reads `…`
  /// until it is calculated.
  String columnName(int column) {
    RangeError.checkValidIndex(column, this, 'column', columnCount);
    final at = _area.left + column;
    return !hasHeader
        ? columnLetters(at)
        : _area.top > _area.bottom
        ? ''
        : _shown.textAt(_area.sheet, _area.top, at);
  }

  /// The value of a cell: a [BlankValue] only for a blank one. A formula
  /// without a result ([isPending]) and a cell only a newer version can read
  /// are `#N/A`, and a formula that reads itself is `#CYCLE!`.
  CellValue valueAt(int row, int column) =>
      _valueAt(row, column) ??
      (isPending(row, column) ? const ErrorValue(FormulaError.notAvailable) : const BlankValue());

  /// Whether the cell is a formula without a result: not calculated yet,
  /// cancelled or over the work limit.
  bool isPending(int row, int column) =>
      _valueAt(row, column) == null && data.sheets[_area.sheet].cellAt(_top + row, _area.left + column)?.content != null;

  CellValue? _valueAt(int row, int column) {
    RangeError.checkValidIndex(row, this, 'row', rowCount);
    RangeError.checkValidIndex(column, this, 'column', columnCount);
    return _shown.valueAt(_area.sheet, _top + row, _area.left + column);
  }

  /// Calculates what the formulas need, in slices of [slice] work units with
  /// other work running in between, and gives how it ended. [isCancelled] is
  /// asked before every slice.
  ///
  /// Results kept with [data] are taken as they are. New ones are kept there,
  /// as the box itself does, but not when a formula reads the clock: nothing
  /// would calculate those again while the box isn't on the screen.
  Future<CalculationStatus> calculate({
    DateTime Function() clock = DateTime.now,
    bool Function()? isCancelled,
    FormulaLimits limits = const FormulaLimits(),
    int slice = 20000,
  }) async {
    if (_status == CalculationStatus.done) return _status;
    if (!_any((_) => true, only: _area)) return _status = CalculationStatus.done;
    final calculation = SheetCalculation(data, clock: clock, limits: limits);
    while (true) {
      if (isCancelled?.call() ?? false) {
        calculation.cancel();
        return _status = calculation.status;
      }
      // The box may have finished its own meanwhile.
      if (resultsOf(data) case final kept?) return _finish(kept);
      if (calculation.step(slice) != CalculationStatus.running) break;
      await Future<void>.delayed(Duration.zero);
    }
    final results = calculation.result;
    if (results == null) return _status = calculation.status;
    if (!_any((formula) => Formula.of(formula).isVolatile)) keepResults(data, results);
    return _finish(results);
  }

  CalculationStatus _finish(CalculationResult results) {
    _shown = ShownValues(data, results);
    return _status = CalculationStatus.done;
  }

  /// Whether [test] holds for a formula in [only], or anywhere in the box.
  bool _any(bool Function(FormulaContent formula) test, {CellRange? only}) {
    var found = false;
    for (var sheet = only?.sheet ?? 0; sheet <= (only?.sheet ?? data.sheetCount - 1) && !found; sheet++) {
      data.visitCells(
        sheet,
        top: only?.top ?? 0,
        left: only?.left ?? 0,
        bottom: only?.bottom ?? maxRows - 1,
        right: only?.right ?? maxColumns - 1,
        visit: (_, _, content) => !(found = content is FormulaContent && test(content)),
      );
    }
    return found;
  }
}
