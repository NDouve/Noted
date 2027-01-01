// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'address.dart';
import 'limits.dart';
import 'source.dart';
import 'value.dart';

/// A visit to the populated cells of a rectangle that can stop when a slice is
/// spent and go on later.
///
/// Each cell is a unit of work, a formula two (its result is looked up), and so is each row it walks past without a
/// cell, up to the filled rows the sheet can have.
final class RangeWalk {
  /// [filledRows] is the most rows with a cell on the sheet, [rowCount] its
  /// [SheetSource.rowCount].
  RangeWalk(this.range, {required int rowCount, required int filledRows})
    : _end = math.min(range.bottom, rowCount - 1),
      _emptyRows = filledRows,
      _row = range.top,
      _column = range.left;

  /// How many rows one call to the source covers.
  static const int _block = 1024;

  final CellRange range;
  final int _end;

  /// How many more rows without a cell count as work.
  int _emptyRows;

  /// The next cell. Past the last column it is the next row's first.
  int _row;
  int _column;

  /// Whether the next cell is one whose visitor paused.
  bool _again = false;

  /// The rows with a cell in this block, and the last of them.
  int _seen = 0;
  int _lastSeen = -1;

  /// Goes on until the end, or until [visit] gives false; both give true. It
  /// gives false when the slice is spent. If [visit] throws, the next call
  /// starts with the same cell.
  bool advance(SheetSource source, WorkMeter meter, CellVisitor visit) {
    while (_row <= _end) {
      final blockTop = _row - (_row - range.top) % _block;
      final blockEnd = math.min(_end, blockTop + _block - 1);
      // The rest of a row, or whole rows.
      final bottom = _column > range.left ? _row : blockEnd;
      var more = true;
      var spent = false;
      if (_column <= range.right) {
        source.visitCells(
          range.sheet,
          top: _row,
          left: _column,
          bottom: bottom,
          right: range.right,
          visit: (row, column, content) {
            _row = row;
            _column = column;
            if (!_again) {
              _again = true;
              meter.charge(content is FormulaContent ? 2 : 1);
              if (row != _lastSeen) {
                _lastSeen = row;
                _seen++;
              }
            }
            more = visit(row, column, content);
            _again = false;
            _column = column + 1;
            spent = meter.sliceSpent;
            return more && !spent;
          },
        );
      }
      if (!more) {
        _leaveBlock(_row - blockTop + 1, meter);
        _row = _end + 1;
        return true;
      }
      if (spent) return false;
      _row = bottom + 1;
      _column = range.left;
      if (bottom == blockEnd) {
        _leaveBlock(blockEnd - blockTop + 1, meter);
        if (meter.sliceSpent && _row <= _end) return false;
      }
    }
    return true;
  }

  void _leaveBlock(int rows, WorkMeter meter) {
    final empty = math.min(rows - _seen, _emptyRows);
    _emptyRows -= empty;
    _seen = 0;
    meter.charge(1 + empty);
  }
}
