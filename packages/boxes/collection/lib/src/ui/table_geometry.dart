// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui';

import '../../collection_model.dart';

/// The narrowest and the widest a column can be dragged.
const double minCollectionColumnWidth = 40;
const double maxCollectionColumnWidth = 1000;

/// The width of the button that opens a record, but on touch.
const double collectionOpenWidth = 22;

/// The width of a column without one of its own.
double defaultColumnWidth(CollectionField field) => switch (field.type) {
  CollectionFieldType.longText => 200,
  CollectionFieldType.number || CollectionFieldType.date => 120,
  CollectionFieldType.checkbox => 90,
  _ => 150,
};

/// Where the columns of a table are, from the left edge of the first.
final class TableGeometry {
  TableGeometry(List<(CollectionField, ViewField)> fields, {(String, double)? resized}) {
    var left = 0.0;
    for (final (field, place) in fields) {
      _left.add(left);
      final width = resized?.$1 == field.id ? resized!.$2 : place.width ?? defaultColumnWidth(field);
      left += width.clamp(minCollectionColumnWidth, maxCollectionColumnWidth);
    }
    _left.add(left);
  }

  final List<double> _left = [];

  int get columns => _left.length - 1;

  /// The width of all columns.
  double get width => _left.last;

  double left(int column) => _left[column];
  double widthOf(int column) => _left[column + 1] - _left[column];

  /// The column at [x]; one past the last when [x] is past them all.
  int columnAt(double x) {
    var low = 0, high = columns;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (_left[middle + 1] <= x) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }
}

/// The heights and widths of a table that follow the text size and touch.
typedef TableSizes = ({
  /// Every row, and the headings.
  double row,

  /// The row numbers, with the button that opens the record.
  double heading,

  /// That button; 0 for none.
  double recordButton,

  /// The menu button of a heading, the open button of a cell, and "Add field".
  double button,
});

/// What part of a table a point is on.
sealed class TableHit {
  const TableHit();
}

final class CellHit extends TableHit {
  const CellHit(this.row, this.column, {this.isOpen = false});

  final int row;
  final int column;

  /// On the button that opens the active cell's address or page.
  final bool isOpen;
}

final class RowHeadingHit extends TableHit {
  const RowHeadingHit(this.row, {this.isOpen = false});

  final int row;

  /// On the button that opens the record.
  final bool isOpen;
}

final class ColumnHeadingHit extends TableHit {
  const ColumnHeadingHit(this.column, {this.isMenu = false});

  final int column;

  /// On its menu button.
  final bool isMenu;
}

/// The right border of a heading, which drags the width.
final class ColumnBorderHit extends TableHit {
  const ColumnBorderHit(this.column);

  final int column;
}

/// The corner, which selects everything.
final class CornerHit extends TableHit {
  const CornerHit();
}

/// The row after the last record, which adds one.
final class AddRecordHit extends TableHit {
  const AddRecordHit();
}

/// The button after the last heading.
final class AddFieldHit extends TableHit {
  const AddFieldHit();
}

/// Beside the records and fields.
final class NothingHit extends TableHit {
  const NothingHit();
}

/// The part of a table that an area of [size] shows. [canAdd] gives it a row
/// for a new record and a button for a new field.
final class TableWindow {
  TableWindow(this.geometry, this.size, this.rows, Offset scroll, this.sizes, {required this.canAdd})
    : scroll = Offset(
        scroll.dx.clamp(
          0,
          math.max(0, extentOf(geometry, rows, sizes, canAdd: canAdd).width - _view(size, sizes).width),
        ),
        scroll.dy.clamp(
          0,
          math.max(0, extentOf(geometry, rows, sizes, canAdd: canAdd).height - _view(size, sizes).height),
        ),
      );

  final TableGeometry geometry;
  final Size size;

  /// How many records there are to scroll through.
  final int rows;
  final TableSizes sizes;
  final bool canAdd;
  final Offset scroll;

  static Size _view(Size size, TableSizes sizes) =>
      Size(math.max(0, size.width - sizes.heading), math.max(0, size.height - sizes.row));

  static Size extentOf(TableGeometry geometry, int rows, TableSizes sizes, {required bool canAdd}) =>
      Size(geometry.width + (canAdd ? sizes.button + 8 : 0), (rows + (canAdd ? 1 : 0)) * sizes.row);

  /// The size of everything that scrolls.
  Size get extent => extentOf(geometry, rows, sizes, canAdd: canAdd);

  /// Where the cells are.
  Rect get cells =>
      Rect.fromLTRB(sizes.heading, sizes.row, math.max(sizes.heading, size.width), math.max(sizes.row, size.height));

  /// The width of the first column, which holds the record's name and stays
  /// while the others scroll under it; 0 when it would cover more than half of
  /// what shows.
  late final double pinned = geometry.columns > 1 && geometry.widthOf(0) <= cells.width / 2 ? geometry.widthOf(0) : 0;

  /// Whether [column] stays in place.
  bool isPinned(int column) => column == 0 && pinned > 0;

  /// The scrolled columns that can be seen: the first and the last.
  late final int firstColumn = math.max(geometry.columnAt(scroll.dx + pinned), pinned > 0 ? 1 : 0);
  late final int lastColumn = math.min(geometry.columns - 1, geometry.columnAt(scroll.dx + cells.width - 0.01));
  late final int firstRow = scroll.dy ~/ sizes.row;
  late final int lastRow = math.min(rows - 1, math.max(0, scroll.dy + cells.height - 0.01) ~/ sizes.row);

  double x(int column) => sizes.heading + geometry.left(column) - (isPinned(column) ? 0 : scroll.dx);

  /// The column at [dx] in the table; one past the last when it is past them all.
  int columnUnder(double dx) => dx >= sizes.heading && dx < sizes.heading + pinned
      ? 0
      : geometry.columnAt(dx - sizes.heading + scroll.dx);

  double y(int row) => sizes.row * (1 + row) - scroll.dy;

  /// The rectangle of the cells from [top] and [left] to [bottom] and [right].
  Rect rectOf(int top, int left, int bottom, int right) {
    var end = x(right) + geometry.widthOf(right);
    // Scrolled under the pinned column, it still ends beside that one.
    if (isPinned(left)) end = math.max(end, sizes.heading + pinned);
    return Rect.fromLTRB(x(left), y(top), end, y(bottom) + sizes.row);
  }

  Rect cellRect(int row, int column) => rectOf(row, column, row, column);

  /// Whether a heading has room for its menu button, beside its name.
  bool hasMenu(int column) => canAdd && geometry.widthOf(column) >= 2 * sizes.button + 24;

  /// Whether any of a cell can be seen.
  bool shows(int row, int column) => row >= firstRow && row <= lastRow && showsColumn(column);

  /// Whether any of a column can be seen.
  bool showsColumn(int column) => isPinned(column) || column >= firstColumn && column <= lastColumn;

  /// The columns that can be seen, the pinned one first.
  Iterable<int> get shownColumns sync* {
    if (pinned > 0) yield 0;
    for (var column = firstColumn; column <= lastColumn; column++) {
      yield column;
    }
  }

  /// What is at [point]. [open] is the cell that shows a button to open it.
  TableHit hit(Offset point, {bool borders = true, (int, int)? open}) {
    final column = columnUnder(point.dx);
    final inColumns = point.dx >= sizes.heading && column < geometry.columns;
    if (point.dy < sizes.row) {
      if (point.dx < sizes.heading) return const CornerHit();
      const reach = 4;
      if (borders && geometry.columns > 0) {
        if (inColumns && point.dx > x(column) + geometry.widthOf(column) - reach) return ColumnBorderHit(column);
        if (column > 0 && point.dx < x(column) + reach && x(column) >= sizes.heading + pinned) {
          return ColumnBorderHit(column - 1);
        }
      }
      if (inColumns) {
        final width = geometry.widthOf(column);
        return ColumnHeadingHit(column, isMenu: hasMenu(column) && point.dx > x(column) + width - sizes.button);
      }
      return canAdd && point.dx < x(geometry.columns) + sizes.button ? const AddFieldHit() : const NothingHit();
    }
    final row = ((point.dy - sizes.row + scroll.dy) / sizes.row).floor();
    if (row >= rows) return canAdd && row == rows ? const AddRecordHit() : const NothingHit();
    if (point.dx < sizes.heading) return RowHeadingHit(row, isOpen: point.dx >= sizes.heading - sizes.recordButton);
    if (!inColumns) return const NothingHit();
    return CellHit(
      row,
      column,
      isOpen: open == (row, column) && point.dx > x(column) + geometry.widthOf(column) - sizes.button,
    );
  }

  /// The cell nearest to [point], and one past an edge that [point] is over,
  /// so that a drag there goes on. Null without cells.
  (int, int)? dragged(Offset point) {
    if (rows == 0 || geometry.columns == 0) return null;
    final area = cells;
    var row = ((point.dy.clamp(area.top, math.max(area.top, area.bottom - 1)) - sizes.row + scroll.dy) / sizes.row)
        .floor();
    var column = columnUnder(point.dx.clamp(area.left, math.max(area.left, area.right - 1)));
    if (point.dy > area.bottom) row++;
    if (point.dy < area.top) row = firstRow - 1;
    if (point.dx > area.right) column++;
    if (point.dx < area.left) column = firstColumn - 1;
    return (row.clamp(0, rows - 1), column.clamp(0, geometry.columns - 1));
  }

  /// The place between rows that a row dragged to [y] goes to: before the
  /// record there, or [rows] for the end.
  int dropAt(double y) => ((y - sizes.row + scroll.dy) / sizes.row).round().clamp(0, rows);

  /// The scroll that shows a cell, moved as little as can be.
  Offset showing(int row, int column) {
    var Offset(:dx, :dy) = scroll;
    if (column < geometry.columns && !isPinned(column)) {
      final left = geometry.left(column), width = geometry.widthOf(column);
      dx = math.min(left - pinned, math.max(dx, left + width - cells.width));
    }
    final top = row * sizes.row;
    dy = math.min(top, math.max(dy, top + sizes.row - cells.height));
    return Offset(dx, dy);
  }
}
