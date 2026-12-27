// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show immutable;

/// The cells selected in a table, by the places of the shown records and
/// fields: from the active cell to the one the selection was last extended to.
@immutable
final class TableSelection {
  const TableSelection(this.row, this.column) : toRow = row, toColumn = column;

  const TableSelection.range(this.row, this.column, this.toRow, this.toColumn);

  static const TableSelection start = TableSelection(0, 0);

  /// The active cell.
  final int row;
  final int column;

  /// The cell across from it.
  final int toRow;
  final int toColumn;

  TableSelection to(int row, int column) => TableSelection.range(this.row, this.column, row, column);

  int get top => math.min(row, toRow);
  int get bottom => math.max(row, toRow);
  int get left => math.min(column, toColumn);
  int get right => math.max(column, toColumn);

  bool get isOne => row == toRow && column == toColumn;

  bool contains(int row, int column) => row >= top && row <= bottom && column >= left && column <= right;

  @override
  bool operator ==(Object other) =>
      other is TableSelection &&
      other.row == row &&
      other.column == column &&
      other.toRow == toRow &&
      other.toColumn == toColumn;

  @override
  int get hashCode => Object.hash(row, column, toRow, toColumn);

  @override
  String toString() => 'TableSelection($row, $column to $toRow, $toColumn)';
}

/// The place Ctrl and an arrow go to from [at], of [count] places: the end of
/// the run of filled cells, the next filled cell after blanks, or the edge.
int dataEdge(int at, int step, int count, bool Function(int at) filled) {
  final last = step > 0 ? count - 1 : 0;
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
