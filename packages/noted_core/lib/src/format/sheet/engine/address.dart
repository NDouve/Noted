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
      CellAddress(sheetOfKey(key), rowOfKey(key), key ~/ maxRows % maxColumns);

  final int sheet;
  final int row;
  final int column;

  /// The address as one number: see [cellKey].
  int get key => cellKey(sheet, row, column);

  @override
  bool operator ==(Object other) =>
      other is CellAddress && other.sheet == sheet && other.row == row && other.column == column;

  @override
  int get hashCode => key.hashCode;

  @override
  String toString() => '$sheet!${columnLetters(column)}${row + 1}';
}

/// The address of a cell as one number, for hash tables. The order of two keys
/// says nothing about their cells.
///
/// A hash table places a number by its low bits and takes the next free place,
/// so neighbouring cells need low bits that are far apart. The high part is the
/// sheet and the column; the low part is the row, mixed with both. The mix can
/// be undone, so no two cells share a key. It is built without bit shifts,
/// which the web cuts to 32 bits, and stays below 2^53.
int cellKey(int sheet, int row, int column) {
  final mixed = (row * _rowMix + column * _columnMix + sheet * _sheetMix) % maxRows;
  // The product's high bits, which depend on the whole row, go lowest.
  return (sheet * maxColumns + column) * maxRows + mixed % _half * _half + mixed ~/ _half;
}

/// The sheet of a [cellKey].
int sheetOfKey(int key) => key ~/ maxRows ~/ maxColumns;

/// The row of a [cellKey].
int rowOfKey(int key) {
  final low = key % maxRows, place = key ~/ maxRows;
  final mixed = low % _half * _half + low ~/ _half;
  return (mixed - place % maxColumns * _columnMix - place ~/ maxColumns * _sheetMix) % maxRows * _rowUnmix % maxRows;
}

/// The square root of [maxRows].
const int _half = 1024;

/// Odd numbers that spread rows, columns and sheets, chosen by the probes that
/// address_test counts.
const int _rowMix = 980501;
const int _columnMix = 648055;
const int _sheetMix = 402653;

/// `_rowMix * _rowUnmix % maxRows` is 1.
const int _rowUnmix = 928061;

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
