// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import '../engine/address.dart';
import 'sheet_cell.dart';
import 'sheet_style.dart';

/// A cell's place in its sheet as one number, in row, column order. It is
/// built without bit shifts, which the web cuts to 32 bits.
int placeOf(int row, int column) => row * maxColumns + column;

int rowOf(int place) => place ~/ maxColumns;

int columnOf(int place) => place % maxColumns;

/// The stored cells of one row, by column. It never changes and is never
/// empty.
final class SheetRow {
  SheetRow._(this._columns, this.cells);

  /// A row of [cells] at [columns], which ascend. Null when there are none.
  static SheetRow? of(List<int> columns, List<SheetCell> cells) =>
      columns.isEmpty ? null : SheetRow._(Uint16List.fromList(columns), List.unmodifiable(cells));

  final Uint16List _columns;
  final List<SheetCell> cells;

  int get length => cells.length;

  int columnAt(int i) => _columns[i];

  int get lastColumn => _columns.last;

  /// The place in [cells] of the first cell at [column] or after it.
  int firstAt(int column) {
    // A row without gaps before the column has it at its own number.
    if (column < _columns.length && _columns[column] == column) return column;
    var low = 0, high = _columns.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (_columns[middle] < column) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  SheetCell? operator [](int column) {
    final i = firstAt(column);
    return i < length && _columns[i] == column ? cells[i] : null;
  }

  /// This row with [changes] by column, which ascend; a null takes the cell
  /// away. Null when nothing is left.
  static SheetRow? change(SheetRow? row, List<(int, SheetCell?)> changes) {
    final columns = <int>[];
    final cells = <SheetCell>[];
    var at = 0;
    void copyTo(int column) {
      while (row != null && at < row.length && row._columns[at] < column) {
        columns.add(row._columns[at]);
        cells.add(row.cells[at++]);
      }
    }

    for (final (column, cell) in changes) {
      copyTo(column);
      if (row != null && at < row.length && row._columns[at] == column) at++;
      if (cell == null) continue;
      columns.add(column);
      cells.add(cell);
    }
    copyTo(maxColumns);
    return of(columns, cells);
  }

  /// The part from column [left] to [right], its cells [by] columns to the
  /// right. Null when it has none.
  SheetRow? part(int left, int right, [int by = 0]) {
    final from = firstAt(left), to = firstAt(right + 1);
    if (from == 0 && to == length && by == 0) return this;
    return of([for (var i = from; i < to; i++) _columns[i] + by], cells.sublist(from, to));
  }

  /// How many cells are filled.
  late final int filled = cells.fold(0, (count, cell) => cell.isFilled ? count + 1 : count);

  /// The last filled column, or -1.
  late final int lastFilled = () {
    final i = cells.lastIndexWhere((cell) => cell.isFilled);
    return i < 0 ? -1 : _columns[i];
  }();

  /// The UTF-8 bytes of the stored row, without the digits of style indexes.
  late final int bytes = () {
    var bytes = length + 1; // The brackets and the commas.
    var next = 0;
    for (var i = 0; i < length; i++) {
      final gap = _columns[i] - next;
      if (gap == 1) bytes += 5; // null,
      if (gap > 1) bytes += 9 + '$gap'.length; // {"gap":2},
      bytes += cells[i].bytes;
      next = _columns[i] + 1;
    }
    return bytes;
  }();

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! SheetRow || other.length != length) return false;
    for (var i = 0; i < length; i++) {
      if (other._columns[i] != _columns[i] || other.cells[i] != cells[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(length, cells.first, _columns.first);
}

/// 256 rows, copied when one of them changes.
final class RowChunk {
  RowChunk._(this.rows) {
    built++;
  }

  static const int size = 256;

  /// How many chunks were ever made, for the tests that count copies.
  static int built = 0;

  /// [size] rows; null for one without a cell.
  final List<SheetRow?> rows;

  /// The last row with a stored cell; a chunk always has one.
  late final int lastStored = rows.lastIndexWhere((row) => row != null);

  /// The last row with a filled cell, or -1.
  late final int lastFilled = rows.lastIndexWhere((row) => row != null && row.filled > 0);

  late final int filled = _sum((row) => row.filled);

  /// For [SheetData.digest].
  late final int digest = Object.hashAll([
    for (final (i, row) in rows.indexed)
      if (row != null) Object.hash(i, Object.hashAll(row._columns), Object.hashAll(row.cells)),
  ]);

  /// The last filled column, or -1.
  late final int lastFilledColumn = rows.fold(-1, (last, row) => math.max(last, row?.lastFilled ?? -1));

  late final int lastStoredColumn = rows.fold(-1, (last, row) => math.max(last, row?.lastColumn ?? -1));

  /// At least the UTF-8 bytes of the stored rows, without the digits of style
  /// indexes.
  late final int bytes = () {
    var bytes = 0, blank = false;
    for (final row in rows) {
      if (row != null) {
        bytes += row.bytes + 1;
      } else if (!blank) {
        bytes += 4; // 255,
      }
      blank = row == null;
    }
    return bytes;
  }();

  /// How many cells have a style, and how many a style index without one.
  late final int styled = _count((cell) => cell.style != null);
  late final int unknownStyled = _count((cell) => cell.unknownStyle != null);

  late final Set<SheetStyle> styles = {
    for (final row in rows)
      if (row != null)
        for (final cell in row.cells) ?cell.style,
  };

  int _sum(int Function(SheetRow row) count) => rows.fold(0, (sum, row) => row == null ? sum : sum + count(row));

  int _count(bool Function(SheetCell cell) test) =>
      _sum((row) => row.cells.fold(0, (count, cell) => test(cell) ? count + 1 : count));
}

/// Collects rows from top to bottom into chunks, taking over whole ones.
final class ChunkBuilder {
  final List<RowChunk?> _chunks = [];
  List<SheetRow?>? _open;
  int _openAt = -1;

  /// Adds a row below the ones before it.
  void add(int row, SheetRow cells) {
    final at = row ~/ RowChunk.size;
    if (at != _openAt) {
      _close();
      _openAt = at;
      _open = List.filled(RowChunk.size, null);
    }
    _open![row % RowChunk.size] = cells;
  }

  /// Takes over the first [count] of [chunks]. Only before any row.
  void takeOver(List<RowChunk?> chunks, int count) => _chunks.addAll(chunks.take(count));

  void _close() {
    if (_open case final open?) {
      while (_chunks.length < _openAt) {
        _chunks.add(null);
      }
      _chunks.add(RowChunk._(List.unmodifiable(open)));
      _open = null;
    }
  }

  List<RowChunk?> finish() {
    _close();
    return _trimmed(_chunks);
  }

  static List<RowChunk?> _trimmed(List<RowChunk?> chunks) {
    while (chunks.isNotEmpty && chunks.last == null) {
      chunks.removeLast();
    }
    return List.unmodifiable(chunks);
  }

  /// [chunks] with [cells] by place; a null takes a cell away. Only the chunks
  /// with a change are copied.
  static List<RowChunk?> change(List<RowChunk?> chunks, Map<int, SheetCell?> cells) {
    final places = cells.keys.toList()..sort();
    final result = [...chunks];
    var i = 0;
    while (i < places.length) {
      final at = rowOf(places[i]) ~/ RowChunk.size;
      while (result.length <= at) {
        result.add(null);
      }
      final rows = result[at]?.rows.toList() ?? List<SheetRow?>.filled(RowChunk.size, null);
      while (i < places.length && rowOf(places[i]) ~/ RowChunk.size == at) {
        final row = rowOf(places[i]);
        final changes = <(int, SheetCell?)>[];
        for (; i < places.length && rowOf(places[i]) == row; i++) {
          changes.add((columnOf(places[i]), cells[places[i]]));
        }
        rows[row % RowChunk.size] = SheetRow.change(rows[row % RowChunk.size], changes);
      }
      result[at] = rows.every((row) => row == null) ? null : RowChunk._(List.unmodifiable(rows));
    }
    return _trimmed(result);
  }
}
