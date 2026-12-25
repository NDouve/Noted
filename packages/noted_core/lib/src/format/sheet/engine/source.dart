// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'value.dart';

/// Called for a populated cell; false ends the visit.
typedef CellVisitor = bool Function(int row, int column, CellContent content);

/// The sheets a calculation reads. The box's own cells serve it, so nothing is
/// copied. It must not change while a calculation runs on it.
abstract interface class SheetSource {
  int get sheetCount;

  /// The sheet's name, unique without case.
  String sheetName(int sheet);

  /// One past the last row with a populated cell.
  int rowCount(int sheet);

  /// The cell's content, or null for a blank cell.
  CellContent? cellAt(int sheet, int row, int column);

  /// Visits the populated cells of a rectangle, its edges included, row by row
  /// and from left to right in a row. It doesn't visit blank cells.
  void visitCells(
    int sheet, {
    required int top,
    required int left,
    required int bottom,
    required int right,
    required CellVisitor visit,
  });
}
