// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// A table of values, wherever it came from. It is a snapshot: its columns,
/// its rows and their values never change. A changed source is another table.
abstract interface class SourceTable {
  List<TableColumn> get columns;

  int get rowCount;

  /// Whether the source has no types, so that every value is text (CSV). Text
  /// that reads as a number is then taken for one when types are inferred.
  bool get isUntyped;

  /// The value of a cell: null, a [String], a [double], a [bool], a
  /// `DataDate`, a `DataTime` or a `DataFault`.
  Object? valueAt(int row, int column);
}

/// A table whose text can have points that separate thousands.
abstract interface class PointsMayGroup {
  /// Whether `1.234` can stand for 1234 here.
  bool get pointsMayGroup;
}

/// What a column is found by.
final class TableColumn {
  const TableColumn(this.name, [this.nth = 0]);

  /// The header, the JSON key or, in a table without a header row, the
  /// column's letter. Empty for a column whose header is blank.
  final String name;

  /// The column's place among the columns of the same name, from 0.
  final int nth;

  @override
  bool operator ==(Object other) => other is TableColumn && other.name == name && other.nth == nth;

  @override
  int get hashCode => Object.hash(name, nth);

  @override
  String toString() => nth == 0 ? name : '$name (${nth + 1})';
}

/// The columns named [names], equal names numbered from left to right.
List<TableColumn> columnsNamed(Iterable<String> names) {
  final seen = <String, int>{};
  return [for (final name in names) TableColumn(name, seen[name] = (seen[name] ?? -1) + 1)];
}

/// The letter of the column at [index]: A, B … Z, AA.
String columnLetter(int index) {
  var rest = index + 1, letters = '';
  while (rest > 0) {
    letters = String.fromCharCode(0x41 + (rest - 1) % 26) + letters;
    rest = (rest - 1) ~/ 26;
  }
  return letters;
}
