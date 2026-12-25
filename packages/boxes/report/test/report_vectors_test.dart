// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';

import 'report_test_support.dart';

/// Vectors the engine disagrees with, by id, with the reason. An entry that no
/// longer differs fails too.
const Map<String, String> disputedVectors = {};

void main() {
  final files = Directory('test/vectors').listSync().whereType<File>().where((file) => file.path.endsWith('.json'));
  final vectors = [
    for (final file in files)
      for (final vector in jsonDecode(file.readAsStringSync()) as List<Object?>) vector! as Map<String, Object?>,
  ];
  var ran = 0;

  test('all 465 vectors are here, each id once', () {
    expect(vectors, hasLength(465));
    expect(vectors.map((vector) => vector['id']).toSet(), hasLength(465));
    expect(vectors.map((vector) => vector['id']), containsAll(disputedVectors.keys));
  });

  for (final vector in vectors) {
    final id = vector['id']! as String;
    test(id, () async {
      final result = await _run(vector);
      ran++;
      final actual = resultJson(result), expected = vector['expected'];
      expect(
        isSame(actual, expected),
        !disputedVectors.containsKey(id),
        reason: 'expected ${jsonEncode(expected)}\n  actual ${jsonEncode(actual)}',
      );
    });
  }

  tearDownAll(() => debugPrint('Ran $ran of ${vectors.length} vectors, ${disputedVectors.length} disputed.'));
}

Future<QueryResult> _run(Map<String, Object?> vector) async {
  final source = vector['source']! as Map<String, Object?>;
  final types = (source['types'] ?? const <String, Object?>{}) as Map<String, Object?>;
  final fields = [for (final MapEntry(:key, :value) in types.entries) field(key, FieldType.values.byName('$value'))];
  final visual = vector['visual']! as Map<String, Object?>;
  final chart = ChartQuery(
    kind: ChartKind.values.byName('${visual['kind']}'),
    fields: fields,
    filters: [
      for (final slicer in vector['slicers']! as List<Object?>) _filter(slicer! as Map<String, Object?>, fields),
    ],
    dimension: visual['dimension'] as String?,
    bucket: visual['bucket'] == null ? null : DateBucket.values.byName('${visual['bucket']}'),
    series: visual['series'] as String?,
    measures: [
      for (final measure in (visual['measures'] ?? const <Object?>[]) as List<Object?>)
        if (measure case {'id': final String id, 'field': final String field, 'aggregation': final String name})
          Measure(id: id, field: field == '*' ? null : field, aggregation: Aggregation.values.byName(name)),
    ],
    sort: switch (visual['sort']) {
      {'by': 'measure', 'measure': final String measure, 'direction': final String direction} => QuerySort(
        by: measure,
        descending: direction == 'desc',
      ),
      _ => null,
    },
    top: switch (visual['topN']) {
      {'n': final int count, 'measure': final String measure} => TopGroups(count, measure),
      _ => null,
    },
    columns: [...?(visual['columns'] as List<Object?>?)?.cast<String>()],
    x: (visual['x'] ?? visual['field']) as String?,
    y: visual['y'] as String?,
    bins: [for (final edge in (visual['bins'] ?? const <Object?>[]) as List<Object?>) (edge! as num).toDouble()],
    isStacked: visual['mode'] == 'stacked',
    marks: [
      for (final mark in (visual['marks'] ?? const ['column', 'line']) as List<Object?>)
        ChartMark.values.byName('$mark'),
    ],
    secondaryAxis: visual['secondaryAxis'] as String?,
  );
  return (await runQuery(chart.toQuery(), await _source(source, [...types.keys])))!;
}

Future<QuerySource> _source(Map<String, Object?> source, List<String> names) async {
  // What the page says about a source it doesn't give.
  final state = source['locked'] == true ? 'locked' : source['state'];
  if (state != null) {
    final code = NoteCode.values.singleWhere((code) => code.code == state);
    return UnavailableSource(ReportRefusal(code, 'The source is $state.'));
  }
  if (source['path'] case final String path) {
    final bytes = File('test/$path').readAsBytesSync();
    return TableSource((path.endsWith('.csv') ? await DelimitedTable.parse(bytes) : await JsonTable.parse(bytes))!);
  }
  return TableSource(MemoryTable.ofRecords(names, source['rows']! as List<Object?>));
}

Filter _filter(Map<String, Object?> slicer, List<DataField> fields) =>
    // A locked source has no fields.
    Filter(fields.where((field) => field.id == slicer['field']).firstOrNull ?? field('g', text), switch (slicer) {
      {'mode': 'none'} => const PickNone(),
      {'values': final List<Object?> values} => PickValues(values),
      {'kind': 'numericRange' || 'dateRange'} => PickRange(slicer['min'], slicer['max']),
      _ => throw ArgumentError.value(slicer),
    }, isCompatible: slicer['compatible'] != false);
