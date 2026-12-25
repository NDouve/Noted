// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../data/data_field.dart';
import '../data/data_value.dart';
import '../data/query.dart';
import 'json_value.dart';
import 'report_box.dart';
import 'report_source.dart';
import 'shown_value.dart';
import 'visual_data.dart' show enumNamed;
import 'visual_snapshot.dart' show reportSnapshotBytes, snapshotCellLength;

/// A Slicer box's data. The form is in `SlicerCodec`.
final class SlicerData extends ReportData {
  const SlicerData._(super.json, this.source, this.field, this.pick, this.isNewer);

  /// A Slicer as it is inserted.
  factory SlicerData.empty() => SlicerData.read(const {'v': 1});

  /// Reads [source]. Throws a [FormatException] for data this version can't
  /// read at all.
  factory SlicerData.read(Object? source) => SlicerData.ofJson(readReportJson(source));

  /// The data in [json], which is frozen already.
  factory SlicerData.ofJson(Map<String, Object?> json) {
    final read = readSource(mapAt(json, 'source'), ownsFile: false);
    var isNewer = read.isNewer;
    DataField? field;
    if (mapAt(json, 'field') case final stored?) {
      final name = textAt(stored, 'name') ?? badData('A field needs its name.');
      final type = enumNamed(FieldType.values, textAt(stored, 'type') ?? badData('A field needs its type.'));
      if (type == null) isNewer = true;
      field = DataField(
        id: 'field',
        name: name,
        nth: countAt(stored, 'nth') ?? 0,
        of: countAt(stored, 'of', least: 1) ?? 1,
        type: type ?? FieldType.text,
      );
    }
    final pick = _readPick(mapAt(json, 'pick') ?? const {});
    return SlicerData._(json, read.source, field, pick ?? const PickAll(), isNewer || pick == null);
  }

  /// Null for a mode this version doesn't know.
  static FilterPick? _readPick(Map<String, Object?> json) => switch (textAt(json, 'mode')) {
    null || 'all' => const PickAll(),
    'none' => const PickNone(),
    'values' => PickValues([
      for (final value in switch (json['values']) {
        final List<Object?> values => values,
        _ => badData('The pick needs its values.'),
      })
        _scalar(value),
    ]),
    'range' => PickRange(_scalar(json['min']), _scalar(json['max'])),
    _ => null,
  };

  static Object? _scalar(Object? json) => switch (json) {
    null || String() || bool() => json,
    final num number => number.toDouble(),
    _ => badData('Not a value.'),
  };

  @override
  final bool isNewer;

  /// Null when none is picked, or when [isNewer].
  final ReportSource? source;
  final DataField? field;

  /// The values as stored: a date is its ISO text.
  final FilterPick pick;

  /// Whether the pick leaves rows out, wherever its field is.
  bool get isFiltering => switch (pick) {
    PickAll() => false,
    PickNone() => true,
    PickValues(:final values) => values.isNotEmpty,
    PickRange(:final min, :final max) => min != null || max != null,
  };

  /// Whether the pick holds values of the source.
  bool get holdsValues => pick is PickValues || pick is PickRange;

  /// What the Slicer asks of a query; null when it has no field, or a pick that
  /// doesn't fit it.
  Filter? get filter {
    final field = this.field;
    if (isNewer || field == null) return null;
    return pickFits(field.type, pick) ? Filter(field, pick) : null;
  }

  /// What a Visual calls the Slicer.
  String get name => title.trim().isNotEmpty ? title : field?.name ?? 'Chart filter';

  @override
  SlicerData fresh() => SlicerData._(json, source, field, pick, isNewer);

  @override
  bool asksTheSame(ReportData other) => other is SlicerData && this == other;
}

/// Whether the values of [pick] are values of [type], and its range goes up.
bool pickFits(FieldType type, FilterPick pick) {
  switch (pick) {
    case PickAll() || PickNone():
      return true;
    case PickValues(:final values):
      return values.every((value) => convertValue(type, value) is! DataFault);
    case PickRange(min: final low, max: final high):
      if (!type.isNumeric && !type.isTemporal) return false;
      final bound = type.isNumeric ? FieldType.number : FieldType.date;
      final min = convertValue(bound, low), max = convertValue(bound, high);
      if (min is DataFault || max is DataFault) return false;
      return min == null || max == null || compareValues(min, max) <= 0;
  }
}

/// The text snapshot of a Slicer (0035): its title, and its field with the pick.
String slicerSnapshot(SlicerData data) {
  final text = StringBuffer();
  if (data.title.trim().isNotEmpty) text.writeln(oneLine(data.title, snapshotCellLength));
  // Search finds it by "filter" and by "slicer".
  text.write('Chart filter (slicer)');
  final field = data.field;
  if (field == null) return '$text';
  text.write('\n${oneLine(field.name, snapshotCellLength)}: ');
  switch (data.pick) {
    case PickAll():
      text.write('all');
    case PickNone():
      text.write('none');
    case PickRange(min: null, max: null) || PickValues(values: Iterable(isEmpty: true)):
      text.write('all');
    case PickRange(:final min, max: null):
      text.write('from ${_shown(min)}');
    case PickRange(min: null, :final max):
      text.write('to ${_shown(max)}');
    case PickRange(:final min, :final max):
      text.write('${_shown(min)} to ${_shown(max)}');
    case PickValues(:final values):
      var bytes = utf8Bytes('$text');
      for (final (i, value) in values.indexed) {
        final next = '${i == 0 ? '' : ', '}${_shown(value)}';
        bytes += utf8Bytes(next);
        if (bytes > reportSnapshotBytes - 8) {
          text.write(', …');
          break;
        }
        text.write(next);
      }
  }
  return '$text';
}

String _shown(Object? value) => oneLine(shownValue(value), snapshotCellLength);
