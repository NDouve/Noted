// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui';

import '../../sheet_model.dart';

/// The height of every row, and of the column headings.
const double sheetRowHeight = 24;

/// The width of a column without one of its own.
const double sheetColumnWidth = 100;

/// The narrowest a column can be dragged.
const double minSheetColumnWidth = 16;

/// Where the columns and rows of a sheet are, in page units. A row is found by
/// arithmetic, and a column by the set widths alone, so the size of the sheet
/// costs nothing.
final class SheetGeometry {
  SheetGeometry(this.sheet, {this.resized}) {
    final widths = {...sheet.widths, if (resized case (final column, final width)) column: width};
    var extra = 0.0;
    for (final column in widths.keys.toList()..sort()) {
      _set.add(column);
      _widths.add(widths[column]!);
      _before.add(extra);
      extra += widths[column]! - sheetColumnWidth;
    }
    _extra = extra;
  }

  final Worksheet sheet;

  /// A column being dragged, and its width now.
  final (int, double)? resized;

  final List<int> _set = [];
  final List<double> _widths = [];

  // What the set columns before each one add to the default widths.
  final List<double> _before = [];
  late final double _extra;

  /// The rows that don't scroll: the header row, if there is one.
  int get frozen => sheet.header ? 1 : 0;

  // The place in [_set] of the first set column at [column] or after it.
  int _firstSet(int column) {
    var low = 0, high = _set.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (_set[middle] < column) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  /// The left edge of [column], from the left edge of the first.
  double left(int column) {
    final at = _firstSet(column);
    return column * sheetColumnWidth + (at < _set.length ? _before[at] : _extra);
  }

  double width(int column) {
    final at = _firstSet(column);
    return at < _set.length && _set[at] == column ? _widths[at] : sheetColumnWidth;
  }

  /// The column at [x], from the left edge of the first.
  int columnAt(double x) {
    var low = 0, high = maxColumns - 1;
    while (low < high) {
      final middle = (low + high + 1) >> 1;
      if (left(middle) <= x) {
        low = middle;
      } else {
        high = middle - 1;
      }
    }
    return low;
  }

  /// The width of the row numbers, for rows up to [rows].
  static double headingWidth(int rows) => math.max(3, '$rows'.length) * 8 + 16;
}

/// What part of a grid a point is on.
sealed class GridHit {
  const GridHit();
}

final class CellHit extends GridHit {
  const CellHit(this.row, this.column);

  final int row;
  final int column;
}

final class RowHeadingHit extends GridHit {
  const RowHeadingHit(this.row);

  final int row;
}

final class ColumnHeadingHit extends GridHit {
  const ColumnHeadingHit(this.column);

  final int column;
}

/// The right border of a column heading, which drags the width.
final class ColumnBorderHit extends GridHit {
  const ColumnBorderHit(this.column);

  final int column;
}

/// The corner, which selects everything.
final class CornerHit extends GridHit {
  const CornerHit();
}

/// The part of a sheet a grid of [size] shows.
final class GridWindow {
  GridWindow(this.geometry, this.size, this.rows, this.columns, this.scroll)
    : heading = SheetGeometry.headingWidth(rows);

  final SheetGeometry geometry;
  final Size size;

  /// How many rows and columns there are to scroll through.
  final int rows;
  final int columns;
  final Offset scroll;

  /// The width of the row numbers.
  final double heading;

  /// The height of what stays at the top: the headings and the header row.
  double get pinned => (1 + geometry.frozen) * sheetRowHeight;

  /// The size of the cells' part.
  static Size viewportOf(SheetGeometry geometry, Size size, int rows) => Size(
    math.max(0, size.width - SheetGeometry.headingWidth(rows)),
    math.max(0, size.height - (1 + geometry.frozen) * sheetRowHeight),
  );

  Rect get cells => Rect.fromLTRB(heading, pinned, size.width, size.height);

  late final int firstColumn = geometry.columnAt(scroll.dx);
  late final int lastColumn = math.min(
    columns - 1,
    geometry.columnAt(math.max(0, scroll.dx + size.width - heading - 0.01)),
  );
  late final int firstRow = geometry.frozen + math.max(0, scroll.dy) ~/ sheetRowHeight;
  late final int lastRow = math.min(
    rows - 1,
    geometry.frozen + math.max(0, scroll.dy + size.height - pinned - 0.01) ~/ sheetRowHeight,
  );

  double x(int column) => heading + geometry.left(column) - scroll.dx;

  double y(int row) => sheetRowHeight * (1 + row) - (row < geometry.frozen ? 0 : scroll.dy);

  /// The rectangle of the cells from [top] and [left] to [bottom] and [right].
  Rect rectOf(int top, int left, int bottom, int right) =>
      Rect.fromLTRB(x(left), y(top), x(right) + geometry.width(right), y(bottom) + sheetRowHeight);

  /// Whether any of a cell can be seen.
  bool shows(int row, int column) =>
      (row < geometry.frozen || (row >= firstRow && row <= lastRow)) && column >= firstColumn && column <= lastColumn;

  /// What is at [point], a point past an edge taken to it.
  GridHit hit(Offset point, {bool borders = true}) {
    final column = math.min(columns - 1, geometry.columnAt(math.max(0, point.dx - heading + scroll.dx)));
    if (point.dy < sheetRowHeight) {
      if (point.dx < heading) return const CornerHit();
      if (borders) {
        const reach = 4;
        if (point.dx > x(column) + geometry.width(column) - reach) return ColumnBorderHit(column);
        if (column > 0 && point.dx < x(column) + reach && x(column) >= heading) return ColumnBorderHit(column - 1);
      }
      return ColumnHeadingHit(column);
    }
    final row = rowAt(point.dy);
    return point.dx < heading ? RowHeadingHit(row) : CellHit(row, column);
  }

  int rowAt(double y) =>
      y < pinned ? 0 : math.min(rows - 1, geometry.frozen + math.max(0, y - pinned + scroll.dy) ~/ sheetRowHeight);
}
