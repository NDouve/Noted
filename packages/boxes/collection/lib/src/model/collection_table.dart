// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'collection_cell.dart';
import 'collection_data.dart';
import 'view_query.dart';

/// A column of a [CollectionTable].
final class CollectionColumn {
  const CollectionColumn(this.field);

  final CollectionField field;

  String get id => field.id;
  String get name => field.name;

  /// Null for a type this version doesn't know.
  CollectionFieldType? get type => field.type;
  String? get unit => field.unit;
}

/// One value of a [CollectionTable].
extension type const CollectionTableCell(CollectionCell cell) {
  /// A [String], a [num], a [bool], an ISO date, or a list of names; a page is
  /// its title. A kept text is its text, and marked [isKept]. Null for a
  /// blank and for a value this version doesn't read.
  Object? get value => switch (cell) {
    BlankCell() || UnreadableCell() => null,
    NumberCell(:final value) => value,
    CheckboxCell(:final isOn) => isOn,
    ChoicesCell(:final choices, :final isSingle) =>
      isSingle ? choices.single.name : [for (final choice in choices) choice.name],
    _ => cell.text,
  };

  bool get isKept => cell is KeptCell;
  bool get isUnreadable => cell is UnreadableCell;
}

/// A collection as a plain table. A row is read when it is asked for.
final class CollectionTable {
  const CollectionTable._(this.columns, this._records);

  final List<CollectionColumn> columns;
  final List<CollectionRecord> _records;

  int get length => _records.length;

  /// The id of the record in row [row].
  String idAt(int row) => _records[row].id;

  List<CollectionTableCell> rowAt(int row) => [
    for (final column in columns) CollectionTableCell(cellOf(column.field, _records[row])),
  ];
}

/// Reads [data] as a table: with [viewId] what that view shows, in its order;
/// without it every record and every field in saved order. Null when the view
/// is gone. [today] is for a filter about days; without it, now.
CollectionTable? readTable(CollectionData data, {String? viewId, DateTime? today}) {
  if (viewId == null) {
    return CollectionTable._([for (final field in data.fields) CollectionColumn(field)], data.records);
  }
  final view = data.view(viewId);
  if (view == null) return null;
  return CollectionTable._(
    [for (final (field, _) in data.fieldsIn(view)) CollectionColumn(field)],
    [for (final id in recordsIn(data, view, today: today ?? DateTime.now()).records) data.record(id)!],
  );
}
