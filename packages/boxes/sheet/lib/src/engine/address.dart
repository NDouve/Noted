// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The rows of a sheet: 1 to 1,048,576.
const int maxRows = 1048576;

/// The columns of a sheet: A to XFD.
const int maxColumns = 16384;

/// A cell. All three parts count from 0; [sheet] is the sheet's position in
/// its box.
final class CellAddress {
  const CellAddress(this.sheet, this.row, this.column);

  /// The address of a [key].
  factory CellAddress.ofKey(int key) =>
      CellAddress(key ~/ maxColumns ~/ maxRows, key ~/ maxColumns % maxRows, key % maxColumns);

  final int sheet;
  final int row;
  final int column;

  /// The address as one number, in sheet, row, column order. It is built
  /// without bit shifts, which the web cuts to 32 bits.
  int get key => cellKey(sheet, row, column);

  @override
  bool operator ==(Object other) =>
      other is CellAddress && other.sheet == sheet && other.row == row && other.column == column;

  @override
  int get hashCode => key.hashCode;

  @override
  String toString() => '$sheet!${columnLetters(column)}${row + 1}';
}

int cellKey(int sheet, int row, int column) => (sheet * maxRows + row) * maxColumns + column;

/// A rectangle of cells, its edges included.
final class CellRange {
  const CellRange(this.sheet, this.top, this.left, this.bottom, this.right);

  final int sheet;
  final int top;
  final int left;
  final int bottom;
  final int right;

  int get rows => bottom - top + 1;
  int get columns => right - left + 1;
  int get cells => rows * columns;

  @override
  bool operator ==(Object other) =>
      other is CellRange &&
      other.sheet == sheet &&
      other.top == top &&
      other.left == left &&
      other.bottom == bottom &&
      other.right == right;

  @override
  int get hashCode => Object.hash(sheet, top, left, bottom, right);
}

/// `A` for 0, `XFD` for 16383.
String columnLetters(int column) {
  var letters = '';
  for (var n = column + 1; n > 0; n = (n - 1) ~/ 26) {
    letters = String.fromCharCode(0x41 + (n - 1) % 26) + letters;
  }
  return letters;
}
