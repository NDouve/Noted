// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show immutable;

import '../../sheet_model.dart';

/// The cells selected on a sheet: from the active cell to the one the
/// selection was last extended to. Whole rows and columns reach the sheet's
/// edges.
@immutable
final class SheetSelection {
  const SheetSelection(this.row, this.column) : toRow = row, toColumn = column, wholeRows = false, wholeColumns = false;

  const SheetSelection._(this.row, this.column, this.toRow, this.toColumn, this.wholeRows, this.wholeColumns);

  const SheetSelection.rows(this.row, this.toRow) : column = 0, toColumn = 0, wholeRows = true, wholeColumns = false;

  const SheetSelection.columns(this.column, this.toColumn) : row = 0, toRow = 0, wholeRows = false, wholeColumns = true;

  static const SheetSelection all = SheetSelection._(0, 0, 0, 0, true, true);

  /// The active cell.
  final int row;
  final int column;

  /// The cell across from it.
  final int toRow;
  final int toColumn;

  final bool wholeRows;
  final bool wholeColumns;

  SheetSelection to(int row, int column) => SheetSelection._(this.row, this.column, row, column, false, false);

  int get top => wholeColumns ? 0 : math.min(row, toRow);
  int get bottom => wholeColumns ? maxRows - 1 : math.max(row, toRow);
  int get left => wholeRows ? 0 : math.min(column, toColumn);
  int get right => wholeRows ? maxColumns - 1 : math.max(column, toColumn);

  bool get isOne => !wholeRows && !wholeColumns && row == toRow && column == toColumn;

  bool contains(int row, int column) => row >= top && row <= bottom && column >= left && column <= right;

  CellRange range(int sheet) => CellRange(sheet, top, left, bottom, right);

  @override
  bool operator ==(Object other) =>
      other is SheetSelection &&
      other.row == row &&
      other.column == column &&
      other.toRow == toRow &&
      other.toColumn == toColumn &&
      other.wholeRows == wholeRows &&
      other.wholeColumns == wholeColumns;

  @override
  int get hashCode => Object.hash(row, column, toRow, toColumn, wholeRows, wholeColumns);
}

/// The place Ctrl and an arrow go to from [at]: the end of the run of filled
/// cells, the next filled cell after blanks, or the edge of what is used.
int dataEdge(int at, int step, int used, bool Function(int at) filled) {
  final last = step > 0 ? used - 1 : 0;
  if (step > 0 ? at >= last : at <= 0) return at;
  var next = at + step;
  if (filled(at) && filled(next)) {
    while (next != last && filled(next + step)) {
      next += step;
    }
    return next;
  }
  while (next != last && !filled(next)) {
    next += step;
  }
  return next;
}
