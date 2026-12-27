// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../data/data_field.dart';
import '../data/data_value.dart';
import '../data/query.dart';
import '../data/source_table.dart' show TableColumn;
import 'json_value.dart';
import 'report_source.dart';
import 'slicer_data.dart';

/// The edits of a Slicer. Each gives the next data, the same object when it
/// changes nothing; `ReportChange.of` makes it a commit and an undo step.
///
/// Data a newer version made isn't changed.
abstract final class SlicerCommands {
  /// Reads another source, whose [columns] are of [types]. The field stays when
  /// its column is there, and then the pick when its box can show it for that
  /// column; otherwise they go. Of a file it keeps the hash only.
  static SlicerData pickSource(
    SlicerData data,
    ReportSource source, [
    List<TableColumn> columns = const [],
    List<FieldType> types = const [],
  ]) {
    final field = data.field, pick = data.pick;
    final at = field == null
        ? -1
        : columns.indexWhere((column) => column.name == field.name && column.nth == field.nth && column.of == field.of);
    final type = at < 0 ? null : field!.type.foundAgain(types[at]);
    // A field of numbers or dates has a range, no list of values.
    final keepsPick =
        type != null && pickFits(type, pick) && !(pick is PickValues && (type.isNumeric || type.isTemporal));
    return _with(data, {
      'source': source is FileRef ? FileHashRef(source.hash).json : source.json,
      'field': type == null
          ? null
          : changedJson(data.json['field'] as Map<String, Object?>? ?? const {}, {'type': type.name}),
      if (!keepsPick) 'pick': null,
    });
  }

  /// Picks from another column; the pick goes.
  static SlicerData pickField(SlicerData data, TableColumn column, FieldType type) => _with(data, {
    'field': changedJson(data.json['field'] as Map<String, Object?>? ?? const {}, {
      'name': column.name,
      'nth': column.nth > 0 ? column.nth : null,
      'of': column.of > 1 ? column.of : null,
      'type': type.name,
    }),
    'pick': null,
  });

  static SlicerData setTitle(SlicerData data, String title) => _with(data, {'title': title.isEmpty ? null : title});

  /// Lets every row pass, and forgets the values of the pick.
  static SlicerData pickAll(SlicerData data) => data.pick is PickAll ? data : _pick(data, 'all');

  /// Lets no row pass.
  static SlicerData pickNone(SlicerData data) => _pick(data, 'none');

  /// Lets the rows with one of [values] pass, where null is a missing value.
  /// Without values every row passes.
  static SlicerData pickValues(SlicerData data, Iterable<Object?> values) {
    final distinct = values.toSet();
    if (distinct.isEmpty) return pickAll(data);
    if (!_fits(data, PickValues(distinct))) return data;
    return _pick(data, 'values', values: List<Object?>.unmodifiable(distinct.map(_json)));
  }

  /// Lets the rows from [min] to [max] pass; a null bound is open. Changes
  /// nothing for a range that [pickFits] refuses, such as one that goes down.
  static SlicerData pickRange(SlicerData data, Object? min, Object? max) {
    if (min == null && max == null) return pickAll(data);
    if (!_fits(data, PickRange(min, max))) return data;
    return _pick(data, 'range', min: _json(min), max: _json(max));
  }

  static bool _fits(SlicerData data, FilterPick pick) => switch (data.field) {
    null => false,
    final field => pickFits(field.type, pick),
  };

  static SlicerData _pick(SlicerData data, String mode, {List<Object?>? values, Object? min, Object? max}) =>
      _with(data, {
        'pick': changedJson(data.json['pick'] as Map<String, Object?>? ?? const {}, {
          'mode': mode,
          'values': values,
          'min': min,
          'max': max,
        }),
      });

  static Object? _json(Object? value) => switch (value) {
    final double number => jsonNumber(number),
    DataDate() || DataTime() => '$value',
    _ => value,
  };

  static SlicerData _with(SlicerData data, Map<String, Object?> changes) {
    if (data.isNewer) return data;
    final next = changedJson(data.json, changes);
    return jsonEquals(next, data.json) ? data : SlicerData.ofJson(next);
  }
}
