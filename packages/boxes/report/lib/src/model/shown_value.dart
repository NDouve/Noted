// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../data/aggregate.dart' show Aggregation;
import '../data/data_value.dart';
import '../data/query.dart' show DateBucket;
import '../data/query_result.dart';
import 'visual_data.dart';
import 'visual_query.dart';

/// What stands for no value.
const String noValueText = '—';

/// The name of the group of the rows without a value.
const String blankText = '(blank)';

/// What stands for an empty text, which is a value.
const String emptyText = '(empty text)';

/// A value as a chart, its snapshot and its semantics show it, the same on every
/// device: numbers with grouping and rounded as [shownNumber] says, dates ISO.
String shownValue(Object? value) => switch (value) {
  null || DataFault() => noValueText,
  '' => emptyText,
  final num number => shownNumber(number.toDouble()),
  _ => '$value',
};

/// The name of a group of rows, the same wherever one is named: `Mar 2024` or
/// `Q1 2024` for the [bucket] that begins on a date, another date ISO, also that
/// of a week. A number has no commas, since it can be a year or a code.
String groupText(Object? value, [DateBucket? bucket]) => switch (value) {
  null => blankText,
  final DataDate date => switch (bucket) {
    DateBucket.month => '${monthNames[date.parts.month - 1]} ${date.parts.year}',
    DateBucket.quarter => 'Q${(date.parts.month + 2) ~/ 3} ${date.parts.year}',
    DateBucket.day || DateBucket.week || null => '$date',
  },
  num() => shownValue(value).replaceAll(',', ''),
  _ => shownValue(value),
};

/// A year as it is written, without commas; null has a dash.
String yearText(Object? value) => value == null ? noValueText : groupText(value);

/// What the groups themselves are called, the same wherever they are named: the
/// field, with the [bucket] when its name doesn't say it. `Date (month)`.
String groupTitle(String field, DateBucket? bucket) =>
    bucket == null || RegExp('\\b${bucket.name}(s|ly)?\\b', caseSensitive: false).hasMatch(field)
    ? field
    : '$field (${bucket.name})';

const List<String> monthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// `1,234.5`: at most two decimals from 100 up, four from 1 up, and six digits
/// below. Numbers of 16 digits and more, and very small ones, have an exponent.
String shownNumber(double value) {
  if (value == 0) return '0';
  final size = value.abs();
  if (size >= 1e15 || size < 1e-6) {
    final [digits, exponent] = value.toStringAsExponential(4).split('e');
    return '${_trimmed(digits)}e${exponent.replaceFirst('+', '')}';
  }
  final decimals = size >= 100 ? 2 : (size >= 1 ? 4 : 5 - int.parse(size.toStringAsExponential().split('e').last));
  final text = _trimmed(value.toStringAsFixed(decimals)), point = text.indexOf('.');
  final whole = (point < 0 ? text : text.substring(0, point)).replaceAllMapped(_thousands, (_) => ',');
  return point < 0 ? whole : '$whole${text.substring(point)}';
}

final RegExp _thousands = RegExp(r'(?<=\d)(?=(\d{3})+$)');

/// Without the zeros behind the last decimal.
String _trimmed(String number) => number.contains('.') ? number.replaceFirst(RegExp(r'\.?0+$'), '') : number;

/// `2 values in “Amount” can't be used`: they aren't of the field's type.
String unusableText(String field, int count) =>
    '${shownNumber(count.toDouble())} ${count == 1 ? 'value' : 'values'} in “$field” can\'t be used';

/// What a column of a result holds.
final class ResultColumn {
  const ResultColumn(this.key, this.label, [this.unit]);

  /// The key in [QueryResult.keys].
  final String key;
  final String label;
  final String? unit;

  /// `Sum of Weight (kg)`. The values themselves have no unit.
  String get header => unit == null ? label : '$label ($unit)';
}

/// The columns of a [result] of [data], in order.
List<ResultColumn> resultColumns(VisualData data, QueryResult result) {
  final chart = data.chart;
  ResultColumn ofField(String key, String? id, {String more = '', DateBucket? bucket}) {
    final field = data.field(id);
    return ResultColumn(key, '${groupTitle(field?.name ?? '', bucket)}$more', field?.unit);
  }

  return [
    for (final key in result.keys)
      switch (key) {
        'dimension' => ofField(key, chart.dimension, bucket: bucketOf(data)),
        'series' => ofField(key, chart.series),
        'x' => ofField(key, chart.x),
        'y' => ofField(key, chart.y),
        'lower' => ofField(key, chart.x, more: ' from'),
        'upper' => ofField(key, chart.x, more: ' to'),
        'count' => ResultColumn(key, 'Rows'),
        _ => switch (chart.measures.where((measure) => measure.id == key).firstOrNull) {
          null => ofField(key, key),
          final measure => ResultColumn(key, measureName(data, measure), unitOf(data, measure)),
        },
      },
  ];
}

/// The name of a value: the user's, or `Sum of Amount`.
String measureName(VisualData data, VisualMeasure measure) {
  if (measure.name case final name? when name.isNotEmpty) return name;
  if (measure.field == null) return 'Rows';
  final field = data.field(measure.field)?.name ?? '';
  return switch (measure.aggregation) {
    Aggregation.sum => 'Sum of $field',
    Aggregation.average => 'Average of $field',
    Aggregation.min => 'Lowest $field',
    Aggregation.max => 'Highest $field',
    Aggregation.median => 'Median of $field',
    Aggregation.count => 'Count of $field',
    Aggregation.distinctCount => 'Different $field',
  };
}
