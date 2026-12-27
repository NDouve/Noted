// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';

import 'report_test_support.dart';

final List<DataField> _fields = [
  field('g', text),
  field('s', text),
  field('v', number),
  field('d', date),
  field('t', datetime),
  field('b', boolean),
];

/// A table with the columns that [records] use.
MemoryTable _table(List<Map<String, Object?>> records) =>
    MemoryTable.ofRecords({for (final record in records) ...record.keys}.toList(), records);

Measure _measure(Aggregation aggregation, [String? field = 'v', String id = 'm']) =>
    Measure(id: id, field: field, aggregation: aggregation);

final Measure _sum = _measure(Aggregation.sum);

GroupQuery _group({
  String? dimension = 'g',
  DateBucket? bucket,
  String? series,
  List<Measure>? measures,
  QuerySort? sort,
  TopGroups? top,
  List<Filter> filters = const [],
  bool keepsDimensions = true,
  bool isWhole = false,
  List<ValueAxis> valueAxes = const [],
}) => GroupQuery(
  fields: _fields,
  filters: filters,
  dimension: dimension,
  bucket: bucket,
  series: series,
  measures: measures ?? [_sum],
  sort: sort,
  top: top,
  keepsDimensions: keepsDimensions,
  isWhole: isWhole,
  valueAxes: valueAxes,
);

/// A table that breaks its promise: it has one more row each time it is asked.
final class _GrowingTable implements SourceTable {
  int asked = 0;

  @override
  final List<TableColumn> columns = columnsNamed(['g', 'v']);
  @override
  int get rowCount => ++asked;
  @override
  bool get isUntyped => false;
  @override
  Object? valueAt(int row, int column) => column == 0 ? 'A' : 1.0;
}

/// The rows of the answer, dates as text.
Future<List<List<Object?>>> _rowsOf(Query query, List<Map<String, Object?>> records) async {
  final result = await answer(query, _table(records));
  expect(result.refusal, isNull);
  return [
    for (final row in result.rows) [for (final value in row) value is DataDate || value is DataTime ? '$value' : value],
  ];
}

Future<void> _expectRefusal(Query query, SourceTable table, NoteCode code, String sentence) async {
  final result = await answer(query, table);
  expect(result.refusal, isNotNull);
  expect((result.refusal!.code, result.refusal!.sentence), (code, sentence));
  expect(resultJson(result), {
    'aggregated rows': isEmpty,
    'axis': isEmpty,
    'notes': [code.code],
  });
  expect([result.matchedRows, result.totals, result.invalidValues, result.topCut], [0, isEmpty, isEmpty, null]);
}

void main() {
  group('aggregates', () {
    Future<double?> aggregate(Aggregation aggregation, List<Object?> values) async {
      final result = await answer(
        _group(dimension: null, measures: [_measure(aggregation)]),
        MemoryTable(
          ['v'],
          [
            for (final value in values) [value],
          ],
        ),
      );
      return result.rows.single.single as double?;
    }

    test('a sum keeps what each addition rounds away', () async {
      expect(await aggregate(Aggregation.sum, [1.0, 1e100, 1.0, -1e100]), 2);
      expect(await aggregate(Aggregation.sum, List.filled(10, 0.1)), 1);
      expect(await aggregate(Aggregation.average, [1.0, 1e100, 1.0, -1e100]), 0.5);
    });

    test('no result is minus zero', () async {
      for (final aggregation in [Aggregation.sum, Aggregation.min, Aggregation.median]) {
        expect((await aggregate(aggregation, [-0.0]))!.isNegative, isFalse, reason: aggregation.name);
      }
      expect((await aggregate(Aggregation.median, [-5e-324, 0.0]))!.isNegative, isFalse);
      expect(await aggregate(Aggregation.distinctCount, [0.0, -0.0]), 1);
    });

    test('a median is the middle, or between the middle two', () async {
      expect(await aggregate(Aggregation.median, [9.0, 1.0, 5.0]), 5);
      expect(await aggregate(Aggregation.median, [10.0, 1.0, 9.0, 2.0]), 5.5);
      expect(await aggregate(Aggregation.median, [1.7e308, 1.7e308]), 1.7e308);
    });

    test('values that don\'t fit are left out and counted', () async {
      final query = _group(
        measures: [_sum, _measure(Aggregation.count, 'v', 'n'), _measure(Aggregation.count, null, 'all')],
      );
      final result = await answer(
        query,
        _table([
          {'g': 'A', 'v': 2.0},
          {'g': 'A', 'v': 'x'},
          {'g': 'A', 'v': const DataFault('#DIV/0!')},
          {'g': 'A', 'v': null},
          {'g': 'A', 'v': ''},
        ]),
      );
      expect(result.rows.single, ['A', 2, 1, 5]);
      expect([for (final entry in result.invalidValues) (entry.field.id, entry.count)], [('v', 2)]);
    });

    test('a sum beyond the range of a double is an error', () async {
      await _expectRefusal(
        _group(),
        _table([
          {'g': 'A', 'v': 1.7e308},
          {'g': 'A', 'v': 1.7e308},
        ]),
        NoteCode.notFinite,
        'A sum is too large a number to calculate with.',
      );
    });

    test('distinct values are told apart exactly', () async {
      final query = _group(dimension: null, measures: [_measure(Aggregation.distinctCount, 's')]);
      final rows = await _rowsOf(query, [
        for (final value in ['a', 'A', 'é', 'e\u0301', '', ' ', 'a', null]) {'s': value},
      ]);
      expect(rows.single.single, 6);
    });

    test('totals come from the rows, also those outside the top', () async {
      final result = await answer(
        _group(measures: [_measure(Aggregation.average)], top: const TopGroups(1, 'm')),
        _table([
          {'g': 'A', 'v': 1},
          {'g': 'A', 'v': 1},
          {'g': 'A', 'v': 1},
          {'g': 'B', 'v': 5},
        ]),
      );
      expect(result.rows, [
        ['B', 5],
      ]);
      expect(result.totals, {'m': 2});
      expect(result.topCut, (kept: 1, of: 2, cutoff: 5));
    });
  });

  group('order', () {
    test('groups go up by code points, null last', () async {
      final records = [
        for (final value in [null, '\u{1F600}', 'b', '\uFF5E', '', 'B']) {'g': value, 'v': 1},
      ];
      Future<List<Object?>> order(QuerySort? sort) async => [
        for (final row in await _rowsOf(_group(sort: sort), records)) row.first,
      ];
      expect(await order(null), ['', 'B', 'b', '\uFF5E', '\u{1F600}', null]);
      expect(await order(const QuerySort(descending: true)), ['\u{1F600}', '\uFF5E', 'b', 'B', '', null]);
    });

    test('equal measures keep the dimension going up', () async {
      final records = [
        for (final (name, value) in [('C', 1), ('B', 2), ('A', 1), ('N', null)]) {'g': name, 'v': value},
      ];
      expect(await _rowsOf(_group(sort: const QuerySort(by: 'm')), records), [
        ['A', 1],
        ['C', 1],
        ['B', 2],
        ['N', null],
      ]);
      expect(await _rowsOf(_group(sort: const QuerySort(by: 'm', descending: true)), records), [
        ['B', 2],
        ['A', 1],
        ['C', 1],
        ['N', null],
      ]);
    });

    test('a dimension moves with its series, by the measure over all its rows', () async {
      final records = [
        {'g': 'A', 's': 'X', 'v': 10},
        {'g': 'A', 's': 'Y', 'v': 0},
        {'g': 'A', 's': 'Y', 'v': 0},
        {'g': 'B', 's': 'Y', 'v': 6},
        {'g': 'B', 's': 'X', 'v': 5},
      ];
      final average = [_measure(Aggregation.average)];
      const sort = QuerySort(by: 'm', descending: true);
      // A is 10 / 3 over its rows, though its series average 5.
      expect(await _rowsOf(_group(series: 's', measures: average, sort: sort), records), [
        ['B', 'X', 5],
        ['B', 'Y', 6],
        ['A', 'X', 10],
        ['A', 'Y', 0],
      ]);
      expect(await _rowsOf(_group(series: 's', measures: average, sort: sort, keepsDimensions: false), records), [
        ['A', 'X', 10],
        ['B', 'Y', 6],
        ['B', 'X', 5],
        ['A', 'Y', 0],
      ]);
    });

    test('rows stay in the order of the table, also when sorted', () async {
      final records = [
        for (final (name, value) in [('d', 2), ('c', null), ('b', 1), ('a', 2), ('z', null)]) {'g': name, 'v': value},
      ];
      Future<List<Object?>> order(QuerySort? sort) async => [
        for (final row in await _rowsOf(RowQuery(fields: _fields, columns: const ['g'], sort: sort), records))
          row.single,
      ];
      expect(await order(null), ['d', 'c', 'b', 'a', 'z']);
      expect(await order(const QuerySort(by: 'v')), ['b', 'd', 'a', 'c', 'z']);
      expect(await order(const QuerySort(by: 'v', descending: true)), ['d', 'a', 'b', 'c', 'z']);
    });
  });

  group('top', () {
    final records = [
      {'g': 'A', 's': 'X', 'v': 10},
      {'g': 'A', 's': 'Y', 'v': 0},
      {'g': 'A', 's': 'Y', 'v': 0},
      {'g': 'B', 's': 'X', 'v': 5},
      {'g': 'C', 's': 'X', 'v': 5},
      {'g': 'N', 's': 'X', 'v': null},
    ];

    test('ranks a dimension by its own rows and keeps all its series', () async {
      Future<List<List<Object?>>> top(int count) =>
          _rowsOf(_group(series: 's', measures: [_measure(Aggregation.average)], top: TopGroups(count, 'm')), records);
      // A is 10 / 3 over its rows; the average of its averages would tie at 5.
      expect(await top(1), [
        ['B', 'X', 5],
        ['C', 'X', 5],
      ]);
      expect((await top(3)).map((row) => row.first), ['A', 'A', 'B', 'C']);
    });

    test('keeps ties, says so, and leaves out a dimension without a value', () async {
      final tied = await answer(_group(top: const TopGroups(2, 'm')), _table(records));
      expect(tied.rows.map((row) => row.first), ['A', 'B', 'C']);
      expect(tied.notes, [NoteCode.missingAggregate, NoteCode.topNTies]);
      expect(tied.topCut, (kept: 3, of: 4, cutoff: 5));
      final all = await answer(_group(top: const TopGroups(9, 'm')), _table(records));
      expect(all.rows.map((row) => row.first), ['A', 'B', 'C']);
      expect(all.notes, [NoteCode.missingAggregate]);
    });

    test('ranks before it sorts', () async {
      final rows = await _rowsOf(
        _group(
          top: const TopGroups(1, 'm'),
          sort: const QuerySort(by: 'm'),
        ),
        records,
      );
      expect(rows, [
        ['A', 10],
      ]);
    });
  });

  group('dates', () {
    test('buckets start on Monday, the first of the month and of the quarter', () async {
      Future<List<Object?>> starts(DateBucket bucket, List<String> days) async => [
        for (final row in await _rowsOf(_group(dimension: 'd', bucket: bucket), [
          for (final day in days) {'d': day, 'v': 1},
        ]))
          row.first,
      ];
      expect(await starts(DateBucket.week, ['2024-02-25', '2024-02-26', '2024-03-03', '2024-03-04']), [
        '2024-02-19',
        '2024-02-26',
        '2024-03-04',
      ]);
      expect(await starts(DateBucket.week, ['1969-12-28', '1969-12-29', '1970-01-01']), ['1969-12-22', '1969-12-29']);
      expect(await starts(DateBucket.month, ['2024-02-29', '2024-02-01', '2024-03-31']), ['2024-02-01', '2024-03-01']);
      expect(await starts(DateBucket.quarter, ['2024-03-31', '2024-04-01', '2024-12-31']), [
        '2024-01-01',
        '2024-04-01',
        '2024-10-01',
      ]);
      expect(await starts(DateBucket.week, ['0001-01-01']), ['0001-01-01']);
    });

    test('an instant falls on its day in UTC', () async {
      final records = [
        {'t': '2024-03-01T00:30:00+01:00', 'v': 1},
        {'t': '2024-02-29T23:30:00-01:00', 'v': 2},
        {'t': null, 'v': 4},
      ];
      expect(await _rowsOf(_group(dimension: 't', bucket: DateBucket.month), records), [
        ['2024-02-01', 1],
        ['2024-03-01', 2],
        [null, 4],
      ]);
      expect((await _rowsOf(_group(dimension: 't'), records)).first, ['2024-02-29T23:30:00Z', 1]);
    });

    test('only a date field has buckets', () async {
      await _expectRefusal(
        _group(bucket: DateBucket.week),
        _table([
          {'g': 'A', 'v': 1},
        ]),
        NoteCode.invalidQuery,
        '“g” isn\'t a date field, so it has no weeks.',
      );
    });
  });

  group('filters', () {
    Future<List<Object?>> passing(
      List<Filter> filters,
      List<Map<String, Object?>> records, {
      String shown = 'g',
    }) async => [
      for (final row in await _rowsOf(RowQuery(fields: _fields, filters: filters, columns: [shown]), records))
        row.single,
    ];
    Filter filter(String id, FilterPick pick, {bool isCompatible = true}) =>
        Filter(_fields.singleWhere((field) => field.id == id), pick, isCompatible: isCompatible);

    final numbers = [
      for (final value in [1, 2, 3, 4, null]) {'g': '$value', 'v': value},
    ];

    test('a range has both its ends, and can be open', () async {
      expect(await passing([filter('v', const PickRange(2, 3))], numbers), ['2', '3']);
      expect(await passing([filter('v', const PickRange(null, 2))], numbers), ['1', '2']);
      expect(await passing([filter('v', const PickRange(3, null))], numbers), ['3', '4']);
      expect(await passing([filter('v', const PickRange(null, null))], numbers), ['1', '2', '3', '4']);
      expect(await passing([filter('v', const PickRange(3, 3))], numbers), ['3']);
    });

    test('a range of days takes instants by their day in UTC', () async {
      final records = [
        for (final time in [
          '2024-02-28T23:59:59.999999Z',
          '2024-02-29T00:00:00Z',
          '2024-02-29T23:59:59.999999Z',
          '2024-03-01T00:30:00+01:00',
          '2024-03-01T00:00:00Z',
          null,
        ])
          {'t': time},
      ];
      final rows = await passing([filter('t', const PickRange('2024-02-29', '2024-02-29'))], records, shown: 't');
      expect(rows, ['2024-02-29T00:00:00Z', '2024-02-29T23:59:59.999999Z', '2024-02-29T23:30:00Z']);
    });

    test('a pick is one of its values, null apart from empty text', () async {
      final records = [
        for (final value in ['A', 'a', '', null]) {'g': value},
      ];
      expect(
        await passing([
          filter('g', const PickValues(['A', ''])),
        ], records),
        ['A', ''],
      );
      expect(
        await passing([
          filter('g', const PickValues([null])),
        ], records),
        [null],
      );
      expect(await passing([filter('g', const PickValues([]))], records), hasLength(4));
      expect(await passing([filter('g', const PickAll())], records), hasLength(4));
      expect(await passing([filter('g', const PickNone())], records), isEmpty);
      expect(
        await passing(
          [
            filter('v', const PickValues([2, -0.0])),
          ],
          [
            ...numbers,
            {'g': 'zero', 'v': 0},
          ],
        ),
        ['2', 'zero'],
      );
    });

    test('a row has to pass all filters', () async {
      expect(
        await passing([
          filter('v', const PickRange(2, 4)),
          filter('g', const PickValues(['1', '2'])),
        ], numbers),
        ['2'],
      );
      expect(await passing([filter('v', const PickRange(1, 2)), filter('v', const PickRange(2, 3))], numbers), ['2']);
    });

    test('a slicer of another source, or without its column, filters nothing and is named', () async {
      final other = filter('g', const PickNone(), isCompatible: false);
      final gone = Filter(field('x', text, name: 'v', nth: 1), const PickNone());
      final result = await answer(
        RowQuery(fields: _fields, filters: [other, gone], columns: const ['g']),
        _table(numbers),
      );
      expect(result.rows, hasLength(5));
      expect(result.notes, [NoteCode.incompatibleSlicer]);
      expect(result.ignoredFilters, [other, gone]);
    });

    test('a pick that can\'t be is refused', () async {
      final table = _table([
        {'g': 'A', 'v': 1, 'd': '2024-02-29'},
      ]);
      Future<void> refused(Filter filter, String sentence) =>
          _expectRefusal(_group(filters: [filter]), table, NoteCode.invalidQuery, sentence);
      await refused(filter('v', const PickRange(3, 2)), 'The range of “v” ends before it starts.');
      await refused(
        filter('d', const PickRange('2024-03-01', '2024-02-01')),
        'The range of “d” ends before it starts.',
      );
      await refused(filter('v', const PickRange(double.nan, 2)), 'A picked value doesn\'t fit the field “v”.');
      await refused(filter('v', const PickValues(['x'])), 'A picked value doesn\'t fit the field “v”.');
      await refused(
        filter('g', const PickRange('a', 'b')),
        '“g” is neither a number nor a date field, so it has no range.',
      );
    });

    test('a field that filters is counted in all rows, once each', () async {
      final result = await answer(
        _group(
          filters: [
            filter('g', const PickValues(['A'])),
            // Takes the rows without a number, which the sum then reads too.
            filter('v', const PickValues([1, null])),
          ],
        ),
        _table([
          {'g': 'A', 'v': 1},
          {'g': 'A', 'v': 'x'},
          {'g': 'B', 'v': 'x'},
        ]),
      );
      expect(result.matchedRows, 2);
      expect(result.invalidValues.single.count, 2);
    });
  });

  group('axes', () {
    final records = [
      {'g': 'A', 's': 'X', 'v': 3},
      {'g': 'A', 's': 'Y', 'v': 4},
      {'g': 'A', 's': 'Z', 'v': -1},
      {'g': 'B', 's': 'X', 'v': 5},
    ];
    Future<AxisRange?> axis(ValueAxis axis, [List<Map<String, Object?>>? rows]) async =>
        (await answer(_group(series: 's', valueAxes: [axis]), _table(rows ?? records))).axes.values.single;

    test('are the values\' own range, or start from zero', () async {
      final positive = records.where((record) => record['s'] != 'Z').toList();
      expect(await axis(const ValueAxis(['m']), positive), (min: 3, max: 5));
      expect(await axis(const ValueAxis(['m'], fromZero: true), positive), (min: 0, max: 5));
    });

    test('of a stack add up positive and negative values apart', () async {
      expect(await axis(const ValueAxis(['m'], fromZero: true, isStacked: true)), (min: -1, max: 7));
    });

    test('are empty when nothing has a value', () async {
      for (final isStacked in [true, false]) {
        final range = await axis(ValueAxis(const ['m'], fromZero: true, isStacked: isStacked), [
          {'g': 'A', 's': 'X', 'v': null},
        ]);
        expect(range, isNull);
      }
    });

    test('of a stack beyond the range of a double are an error', () async {
      // The groups and the total are finite; the stack of A isn't.
      await _expectRefusal(
        _group(
          series: 's',
          valueAxes: const [
            ValueAxis(['m'], fromZero: true, isStacked: true),
          ],
        ),
        _table([
          {'g': 'A', 's': 'X', 'v': 1.7e308},
          {'g': 'B', 's': 'X', 'v': -1.7e308},
          {'g': 'A', 's': 'Y', 'v': 1.7e308},
        ]),
        NoteCode.notFinite,
        'A stack is too large a number to calculate with.',
      );
    });
  });

  group('parts of a whole', () {
    Future<List<NoteCode>> notes(List<num?> values, {TopGroups? top}) async => (await answer(
      _group(isWhole: true, top: top),
      _table([
        for (final (i, value) in values.indexed) {'g': '$i', 'v': value},
      ]),
    )).notes;

    test('can\'t be negative or add up to nothing', () async {
      expect(await notes([1, 0]), isEmpty);
      expect(await notes([1, -1]), [NoteCode.negativePie]);
      expect(await notes([-1]), [NoteCode.negativePie]);
      expect(await notes([0, null]), [NoteCode.missingAggregate, NoteCode.zeroPieTotal]);
    });

    test('are judged before the top is taken', () async {
      expect(await notes([1, -1], top: const TopGroups(1, 'm')), [NoteCode.negativePie]);
      expect(await notes([1, 0], top: const TopGroups(1, 'm')), isEmpty);
    });
  });

  test('a query asks for the number of rows once', () async {
    final table = _GrowingTable();
    final result = await answer(_group(), table);
    expect((table.asked, result.matchedRows), (1, 1));
  });

  group('points and bins', () {
    test('points keep their order, duplicates and series', () async {
      final result = await answer(
        PointQuery(fields: [..._fields, field('w', number)], x: 'v', y: 'w', series: 's'),
        _table([
          {'v': 2, 'w': 1, 's': 'X'},
          {'v': 1, 'w': 1, 's': null},
          {'v': 2, 'w': 1, 's': 'X'},
          {'v': 2, 'w': 'x', 's': 'X'},
        ]),
      );
      expect(result.keys, ['x', 'y', 'series']);
      expect(result.rows, [
        [2, 1, 'X'],
        [1, 1, null],
        [2, 1, 'X'],
      ]);
      expect(result.notes, [NoteCode.missingPoint]);
      expect(result.matchedRows, 4);
    });

    test('rows without a point are an empty result', () async {
      final result = await answer(
        PointQuery(fields: _fields, x: 'v', y: 'v'),
        _table([
          {'v': null},
        ]),
      );
      expect(result.notes, [NoteCode.emptyResult, NoteCode.missingPoint]);
      expect((result.axes.x, result.axes.y), (null, null));
    });

    test('a bin has its lower edge, and the last one both', () async {
      final result = await answer(
        BinQuery(fields: _fields, field: 'v', edges: const [0, 1, 2, 3]),
        _table([
          for (final value in [0, 1, 1.5, 2, 3, 3.1, -0.1, null]) {'v': value},
        ]),
      );
      expect(result.rows.map((row) => row.last), [1, 2, 2]);
      expect(result.notes, [NoteCode.outsideBinDomain]);
    });

    test('edges have to go up', () async {
      final table = _table([
        {'v': 1},
      ]);
      Future<void> refused(List<double> edges, String sentence) =>
          _expectRefusal(BinQuery(fields: _fields, field: 'v', edges: edges), table, NoteCode.invalidQuery, sentence);
      await refused([1], 'A histogram needs at least two bin edges.');
      for (final edges in [
        [1.0, 1.0],
        [2.0, 1.0],
        [1.0, double.infinity],
        [double.nan, 1.0],
        [-0.0, 0.0],
      ]) {
        await refused(edges, 'Each bin edge must be a number above the one before it.');
      }
    });
  });

  group('refusals', () {
    final table = _table([
      {'g': 'A', 'v': 1},
    ]);

    test('a column that is gone is named, and none takes its place', () async {
      final query = GroupQuery(
        fields: [
          field('g', text),
          field('v', number, name: 'kwh', nth: 1),
        ],
        dimension: 'g',
        measures: [_sum],
      );
      await _expectRefusal(
        query,
        MemoryTable(
          ['g', 'kwh', 'other'],
          [
            ['A', 1.0, 2.0],
          ],
        ),
        NoteCode.invalidField,
        'The source has no column “kwh”.',
      );
      await _expectRefusal(
        _group(dimension: 'missing'),
        table,
        NoteCode.invalidField,
        'The source has no column “missing”.',
      );
    });

    test('a query that asks for nothing sensible says why', () async {
      Future<void> refused(Query query, String sentence) =>
          _expectRefusal(query, table, NoteCode.invalidQuery, sentence);
      await refused(_group(measures: [_measure(Aggregation.sum, 'g')]), '“g” isn\'t a number field.');
      await refused(PointQuery(fields: _fields, x: 'g', y: 'v'), '“g” isn\'t a number field.');
      await refused(_group(measures: [_sum, _sum]), 'Two values have the same id.');
      await refused(_group(dimension: null, measures: []), 'Pick a field or a value first.');
      await refused(_group(dimension: null, series: 'g'), 'A series or a top list needs a field to group by.');
      await refused(_group(top: const TopGroups(0, 'm')), 'A top list needs at least one place.');
      await refused(_group(top: const TopGroups(1, 'x')), 'The visual has no value “x”.');
      await refused(_group(sort: const QuerySort(by: 'x')), 'The visual has no value “x”.');
      await refused(RowQuery(fields: _fields, columns: const []), 'A table needs at least one field.');
      await refused(
        RowQuery(fields: _fields, columns: const ['g'], sort: const QuerySort()),
        'Pick the field to sort by.',
      );
    });

    test('a source that can\'t be read gives its reason alone', () async {
      const refusal = ReportRefusal(NoteCode.locked, 'The source is encrypted.');
      final result = (await runQuery(_group(), const UnavailableSource(refusal)))!;
      expect(result.refusal, refusal);
      expect(result.notes, [NoteCode.locked]);
      expect(result.rows, isEmpty);
    });
  });
}
