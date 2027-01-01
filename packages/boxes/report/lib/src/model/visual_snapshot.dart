// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../data/chart_query.dart';
import '../data/query_result.dart';
import 'json_value.dart';
import 'report_box.dart';
import 'shown_value.dart';
import 'visual_data.dart';
import 'visual_query.dart' show bucketOf;

/// The most rows of a snapshot, its columns, and the characters of one cell.
const int visualSnapshotRows = 20;
const int visualSnapshotColumns = 20;
const int snapshotCellLength = 100;

/// The most UTF-8 bytes of a snapshot.
const int reportSnapshotBytes = 8 * 1024;

const String _source = 'Source: ';

/// The last line of a snapshot written without a result, until a device shows the
/// Visual.
const String _pending = 'Values not worked out yet';

/// The text snapshot of a Visual (0035): its title, its kind and its source's
/// name; then, behind a blank line, the header and the first rows of [kept] as
/// shown, tab between cells, and which values they leave out. A cell stays on its
/// line and in its column. Of data that was never worked out it says so, in a
/// line behind the source's name.
///
/// The name of a Sheet can be a cell's text, so it comes with a result only.
String visualSnapshot(VisualData data, KeptResult? kept) {
  final name = oneLine(kept?.sourceName ?? data.file?.name ?? '', snapshotCellLength);
  final text = StringBuffer();
  if (data.title.trim().isNotEmpty) text.writeln(oneLine(data.title, snapshotCellLength));
  text.write(kindName(data.chart.kind));
  if (name.isNotEmpty) text.write('\n$_source$name');
  if (data.source != null && !isWorkedOut(data)) text.write('\n$_pending');
  final lines = kept?.lines ?? const <String>[];
  final note = kept?.note == null ? '' : '\n${kept!.note}';
  var bytes = utf8Bytes('$text$note') + 2;
  for (final (i, line) in lines.indexed) {
    bytes += utf8Bytes(line) + 1;
    if (bytes > reportSnapshotBytes - _more.length - 1) {
      if (i > 0) text.write('\n$_more');
      break;
    }
    text.write(i == 0 ? '\n\n$line' : '\n$line');
  }
  return '$text$note';
}

const String _more = '... more rows';

/// Whether a stored snapshot has rows of a source.
bool snapshotHasRows(String snapshot) => snapshot.contains('\n\n');

/// Whether a stored snapshot names its source. The kind is always the line
/// before it, so a title can't be taken for it.
bool snapshotNamesSource(String snapshot) {
  final head = _headOf(snapshot);
  if (snapshotIsPending(snapshot)) head.removeLast();
  return head.length > 1 && head.last.startsWith(_source);
}

/// Whether a stored snapshot says that its values aren't worked out. That line is
/// behind the kind, so a title can't be taken for it, and before the rows.
bool snapshotIsPending(String snapshot) {
  final head = _headOf(snapshot);
  return head.length > 1 && head.last == _pending;
}

List<String> _headOf(String snapshot) => snapshot.split('\n\n').first.split('\n');

/// What a snapshot of [data] shows of its [result].
KeptResult resultToKeep(VisualData data, QueryResult result, String sourceName) {
  String line(Iterable<String> cells) {
    final all = cells.take(visualSnapshotColumns + 1).toList();
    return [
      for (final cell in all.take(visualSnapshotColumns)) oneLine(cell, snapshotCellLength),
      if (all.length > visualSnapshotColumns) '…',
    ].join('\t');
  }

  final bucket = bucketOf(data);
  final chart = data.chart;
  bool isYears(String key) => switch (key) {
    'x' || 'lower' || 'upper' => result.isYears(chart.x),
    'y' => result.isYears(chart.y),
    'count' => false,
    _ => switch (chart.measures.where((measure) => measure.id == key).firstOrNull) {
      null => result.isYears(key),
      final measure => result.isYears(measure.field, measure.aggregation),
    },
  };
  final years = {...result.keys.where(isYears)};
  String cell(int column, Object? value) => switch (result.keys[column]) {
    'dimension' => groupText(value, bucket),
    'series' => groupText(value),
    final key => years.contains(key) ? yearText(value) : shownValue(value),
  };
  final unusable = [
    for (final (:field, :count) in result.invalidValues) unusableText(oneLine(field.name, snapshotCellLength), count),
  ];
  return KeptResult(
    sourceName: sourceName,
    lines: List.unmodifiable([
      line(resultColumns(data, result).map((column) => column.header)),
      for (final row in result.rows.take(visualSnapshotRows))
        line([for (final (i, value) in row.take(visualSnapshotColumns + 1).indexed) cell(i, value)]),
      if (result.rows.length > visualSnapshotRows) _more,
    ]),
    note: unusable.isEmpty ? null : unusable.take(visualSnapshotColumns).join(', '),
  );
}

/// The name of a kind of chart; null is a Visual without one.
String kindName(ChartKind? kind) => switch (kind) {
  null => 'Visual',
  ChartKind.bar => 'Bar chart',
  ChartKind.column => 'Column chart',
  ChartKind.line => 'Line chart',
  ChartKind.area => 'Area chart',
  ChartKind.scatter => 'Scatter chart',
  ChartKind.pie => 'Pie chart',
  ChartKind.donut => 'Donut chart',
  ChartKind.kpi => 'Number',
  ChartKind.table => 'Table',
  ChartKind.matrix => 'Matrix',
  ChartKind.histogram => 'Histogram',
  ChartKind.combo => 'Combo chart',
};
