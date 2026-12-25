// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show flowCsvUnguard, newId;

import 'collection_caps.dart';
import 'collection_data.dart';
import 'collection_limits.dart';
import 'collection_names.dart';
import 'json_value.dart';
import 'value_reader.dart';

/// What a [CollectionBuilder] made.
sealed class CollectionBuild {
  const CollectionBuild();
}

final class CollectionBuilt extends CollectionBuild {
  const CollectionBuilt(this.data, {this.notes = const []});

  final CollectionData data;

  /// What the rows had that the box doesn't have as it was, as sentences for
  /// the import's notice.
  final List<String> notes;
}

/// The rows are over a cap, so there is no box; [message] follows the file's
/// name.
final class CollectionBuildRefused extends CollectionBuild {
  const CollectionBuildRefused(this.reason, this.message);

  final CollectionRefusalReason reason;
  final String message;
}

/// Makes a collection from the rows of a file or of the clipboard: the first
/// one has the names of the fields, the others are records.
///
/// Call [addRow] for each. As soon as it gives false the rows are over a cap:
/// stop reading, and [finish] says which. Columns at the end with neither a name
/// nor a value are left out and don't count. Rows without any text are left out,
/// and a name that is too long is cut; [CollectionBuilt.notes] says both.
final class CollectionBuilder {
  CollectionBuilder({this.limits = const CollectionLimits(), this.clock = DateTime.now});

  final CollectionLimits limits;

  /// The time the records are made.
  final DateTime Function() clock;

  final List<_Column> _columns = [];
  final List<List<String>> _rows = [];
  bool _hasNames = false;

  /// The headings too long for a name, as far as the notes show them.
  final List<String> _cutNames = [];

  /// The most characters of a cut heading in the notes.
  static const int _shownName = 200;
  int _blankRows = 0;

  /// No more than the bytes of the encoded records.
  int _bytes = 0;

  /// The most characters of a text that may become a shorter value.
  static const int _shortText = 64;

  /// At least the bytes of a record without values, and of a value's key.
  static const int _recordBytes = 60;
  static const int _keyBytes = 10;

  CollectionBuildRefused? _refused;

  bool _refuse(CollectionRefusalReason reason, String has) {
    _refused ??= CollectionBuildRefused(reason, 'has $has. ${collectionRefusalMessage(reason, limits)}');
    return false;
  }

  /// Adds a row, its fields as the file has them.
  bool addRow(List<String> fields) {
    if (_refused != null) return false;
    if (!_hasNames) {
      // Columns after the last name are only made for a value in one.
      var named = fields.length;
      while (named > 0 && oneLine(flowCsvUnguard(fields[named - 1])).isEmpty) {
        named--;
      }
      if (named > limits.fields) return _tooManyFields();
      _hasNames = true;
      for (final field in fields.take(named)) {
        final name = flowCsvUnguard(field);
        final whole = oneLine(name);
        if (whole.length > CollectionLimits.nameLength) {
          _cutNames.add(whole.length > _shownName ? '${cutText(whole, _shownName)}…' : whole);
        }
        _addColumn(name);
      }
      return true;
    }
    var width = fields.length;
    while (width > 0 && fields[width - 1].isEmpty) {
      width--;
    }
    if (width == 0) {
      _blankRows++;
      return true;
    }
    if (_rows.length == limits.records) {
      return _refuse(CollectionRefusalReason.tooManyRecords, 'more than ${groupedCount(limits.records)} records');
    }
    if (width > limits.fields) return _tooManyFields();
    while (_columns.length < width) {
      _addColumn('');
    }
    _bytes += _recordBytes;
    final row = <String>[];
    for (var i = 0; i < width; i++) {
      final text = flowCsvUnguard(fields[i]);
      row.add(text);
      if (text.isEmpty) continue;
      if (text.length > limits.textLength) {
        return _refuse(
          CollectionRefusalReason.textTooLong,
          'a longer text in record ${groupedCount(_rows.length + 1)}, "${_columns[i].name}"',
        );
      }
      _columns[i].see(text, isGuarded: text != fields[i]);
      _bytes += _keyBytes + (text.length > _shortText ? jsonTextBytes(text) : 1);
    }
    _rows.add(row);
    return _bytes <= limits.encodedBytes || _refuse(CollectionRefusalReason.tooLarge, 'too much data');
  }

  bool _tooManyFields() => _refuse(CollectionRefusalReason.tooManyFields, 'more than ${limits.fields} columns');

  void _addColumn(String name) => _columns.add(
    _Column(freeName(cleanName(name, 'Column ${_columns.length + 1}'), [for (final column in _columns) column.name])),
  );

  /// The collection, with a table view; it has no fields when the rows had
  /// neither a name nor a value.
  CollectionBuild finish() {
    if (_refused case final refused?) return refused;
    if (_columns.isEmpty) return CollectionBuilt(CollectionData());
    final ids = ShortIds(CollectionData());
    final fields = [for (final column in _columns) CollectionField.of(column.type, id: ids.next(), name: column.name)];
    final readers = [for (final field in fields) ValueReader(field)];
    final made = '${clock().toUtc().toIso8601String().substring(0, 19)}Z';
    final data = CollectionData(
      fields: List.unmodifiable(fields),
      records: List.unmodifiable([
        for (final row in _rows)
          CollectionRecord(
            id: newId(),
            made: made,
            values: Map.unmodifiable({
              for (final (i, text) in row.indexed)
                if (text.isNotEmpty) fields[i].id: readers[i].readOrKeep(text).json,
            }),
          ),
      ]),
      views: List.unmodifiable([CollectionView.of(CollectionViewKind.table, id: ids.next(), name: 'Table')]),
    );
    final reason = firstCapOver(data, limits);
    if (reason == null) return CollectionBuilt(data, notes: List.unmodifiable(_notes));
    _refuse(reason, 'too much data');
    return _refused!;
  }

  List<String> get _notes => [
    if (_cutNames.isNotEmpty)
      '${_cutNames.length == 1 ? '1 column name was' : '${groupedCount(_cutNames.length)} column names were'} '
          'cut to ${CollectionLimits.nameLength} characters: ${_cutNames.map((name) => '"$name"').join(', ')}.',
    if (_blankRows > 0)
      _blankRows == 1 ? '1 blank row was left out.' : '${groupedCount(_blankRows)} blank rows were left out.',
  ];
}

/// A column, and the types that every text in it so far reads as.
final class _Column {
  _Column(this.name);

  final String name;
  bool _isFilled = false;
  bool _hasBreaks = false;
  final List<CollectionFieldType> _types = [..._readers.keys];

  static final Map<CollectionFieldType, bool Function(String text)> _readers = {
    CollectionFieldType.number: (text) => readImportedNumber(text) != null,
    CollectionFieldType.date: (text) => readDate(text) != null,
    CollectionFieldType.checkbox: (text) => readCheckbox(text) != null,
    CollectionFieldType.url: (text) => webAddress(text) != null,
  };

  /// A guarded text was text where it came from.
  void see(String text, {required bool isGuarded}) {
    _isFilled = true;
    _hasBreaks |= hasLineBreak(text);
    if (isGuarded) _types.clear();
    if (_types.isNotEmpty) _types.removeWhere((type) => !_readers[type]!(text));
  }

  CollectionFieldType get type => !_isFilled || _types.isEmpty
      ? (_hasBreaks ? CollectionFieldType.longText : CollectionFieldType.text)
      : _types.first;
}
