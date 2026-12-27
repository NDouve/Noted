// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../data/aggregate.dart' show Aggregation;
import '../data/chart_query.dart';
import '../data/data_field.dart';
import '../data/query.dart' show DateBucket;
import 'json_value.dart';
import 'report_box.dart';
import 'report_source.dart';

/// A value of a chart: a field summed up, or the rows counted.
final class VisualMeasure {
  const VisualMeasure({required this.id, required this.aggregation, this.field, this.name});

  final String id;

  /// Null to count rows.
  final String? field;
  final Aggregation aggregation;

  /// What the user calls it; null for the name it gets by itself.
  final String? name;
}

/// How a Visual draws its rows. It holds what every kind uses, so that a change
/// of kind loses nothing.
final class VisualChart {
  const VisualChart._({
    required this.kind,
    required this.isStacked,
    required this.dimension,
    required this.bucket,
    required this.series,
    required this.measures,
    required this.x,
    required this.y,
    required this.columns,
    required this.sort,
    required this.top,
    required this.bins,
    required this.marks,
  });

  /// Null before a source is picked.
  final ChartKind? kind;
  final bool isStacked;

  // Fields, by id.
  final String? dimension;
  final DateBucket? bucket;
  final String? series;
  final List<VisualMeasure> measures;
  final String? x;
  final String? y;

  /// The fields of a table that shows rows; empty when it shows groups.
  final List<String> columns;

  /// By a measure or, in a table of [columns], a field; by the dimension when
  /// `by` is null.
  final ({String? by, bool descending})? sort;
  final ({int n, String measure})? top;

  /// The edges of a histogram's bins; empty when they follow the values.
  final List<double> bins;
  final List<ChartMark> marks;
}

/// A Visual box's data. The form is in `VisualCodec`.
final class VisualData extends ReportData {
  VisualData._(super.json, this.source, this.fields, this.chart, this.isNewer);

  /// A Visual as it is inserted.
  factory VisualData.empty() => VisualData.read(const {'v': 1});

  /// Reads [source]. Throws a [FormatException] for data this version can't
  /// read at all.
  factory VisualData.read(Object? source) => VisualData.ofJson(readReportJson(source));

  /// The data in [json], which is frozen already.
  factory VisualData.ofJson(Map<String, Object?> json) {
    final read = readSource(mapAt(json, 'source'), ownsFile: true);
    final reader = _Reader()..isNewer = read.isNewer;
    final fields = reader.fields(listAt<Map<String, Object?>>(json, 'fields') ?? const []);
    final chart = reader.chart(mapAt(json, 'chart') ?? const {});
    return VisualData._(json, read.source, fields, chart, reader.isNewer);
  }

  @override
  final bool isNewer;

  /// Null when none is picked, or when [isNewer].
  final ReportSource? source;
  final List<DataField> fields;
  final VisualChart chart;

  DataField? field(String? id) => id == null ? null : fields.where((field) => field.id == id).firstOrNull;

  /// The file the box owns, wherever it is kept.
  FileRef? get file => switch (source) {
    final FileRef file => file,
    _ => null,
  };

  @override
  VisualData fresh() => VisualData._(json, source, fields, chart, isNewer);

  /// Whether source, fields and chart are the same; the title doesn't matter,
  /// nor where the file is kept.
  @override
  bool asksTheSame(ReportData other) =>
      other is VisualData &&
      isNewer == other.isNewer &&
      _sameTable(json['source'], other.json['source']) &&
      jsonEquals(json['fields'], other.json['fields']) &&
      jsonEquals(json['chart'], other.json['chart']);

  static bool _sameTable(Object? a, Object? b) => jsonEquals(_withoutPlace(a), _withoutPlace(b));

  static Object? _withoutPlace(Object? source) => switch (source) {
    {'file': final Map<String, Object?> file} => changedJson(source as Map<String, Object?>, {
      'file': changedJson(file, const {'file': null, 'data': null}),
    }),
    _ => source,
  };

  /// This Visual with its file kept another way: as [name] in the page's folder,
  /// or as [data], its bytes in base64. The result stays.
  VisualData withFile({String? name, String? data}) {
    final source = json['source']! as Map<String, Object?>;
    final file = changedJson(source['file']! as Map<String, Object?>, {'file': name, 'data': data});
    final next = VisualData.ofJson(
      changedJson(json, {
        'source': changedJson(source, {'file': file}),
      }),
    );
    carryResult(this, next);
    return next;
  }
}

/// The value named [name] in [values]; null for one this version doesn't know.
T? enumNamed<T extends Enum>(List<T> values, String name) {
  for (final value in values) {
    if (value.name == name) return value;
  }
  return null;
}

final class _Reader {
  /// Whether a name was met that this version doesn't know.
  bool isNewer = false;

  T? _named<T extends Enum>(List<T> values, String? name) {
    if (name == null) return null;
    final value = enumNamed(values, name);
    if (value == null) isNewer = true;
    return value;
  }

  bool _isSecond(String? name, String first, String second) {
    if (name != null && name != first && name != second) isNewer = true;
    return name == second;
  }

  List<DataField> fields(List<Map<String, Object?>> json) {
    final ids = <String>{};
    return List.unmodifiable([
      for (final field in json)
        DataField(
          id: _newId(field, ids),
          name: textAt(field, 'name') ?? badData('A field needs its name.'),
          nth: countAt(field, 'nth') ?? 0,
          of: countAt(field, 'of', least: 1) ?? 1,
          type: _named(FieldType.values, textAt(field, 'type') ?? badData('A field needs its type.')) ?? FieldType.text,
          unit: textAt(field, 'unit'),
        ),
    ]);
  }

  VisualChart chart(Map<String, Object?> json) {
    final ids = <String>{};
    final sort = mapAt(json, 'sort'), top = mapAt(json, 'top');
    return VisualChart._(
      kind: _named(ChartKind.values, textAt(json, 'kind')),
      isStacked: _isSecond(textAt(json, 'mode'), 'grouped', 'stacked'),
      dimension: idAt(json, 'dimension'),
      bucket: _named(DateBucket.values, textAt(json, 'bucket')),
      series: idAt(json, 'series'),
      measures: List.unmodifiable([
        for (final measure in listAt<Map<String, Object?>>(json, 'measures') ?? const <Map<String, Object?>>[])
          VisualMeasure(
            id: _newId(measure, ids),
            field: idAt(measure, 'field'),
            aggregation:
                _named(Aggregation.values, textAt(measure, 'aggregation') ?? badData('A value needs its summary.')) ??
                Aggregation.count,
            name: textAt(measure, 'name'),
          ),
      ]),
      x: idAt(json, 'x'),
      y: idAt(json, 'y'),
      columns: List.unmodifiable(listAt<String>(json, 'columns') ?? const <String>[]),
      sort: sort == null
          ? null
          : (by: idAt(sort, 'by'), descending: _isSecond(textAt(sort, 'direction'), 'ascending', 'descending')),
      top: top == null
          ? null
          : (
              n: countAt(top, 'n', least: 1) ?? badData('A top list needs its length.'),
              measure: idAt(top, 'measure') ?? badData('A top list needs its value.'),
            ),
      bins: List.unmodifiable([for (final edge in listAt<num>(json, 'bins') ?? const <num>[]) edge.toDouble()]),
      marks: List.unmodifiable(
        (listAt<String>(json, 'marks') ?? const <String>[]).map((mark) => _named(ChartMark.values, mark)).nonNulls,
      ),
    );
  }

  static String _newId(Map<String, Object?> json, Set<String> taken) {
    final id = idAt(json, 'id') ?? badData('An entry needs its id.');
    return taken.add(id) ? id : badData('Two entries have the same id.');
  }
}
