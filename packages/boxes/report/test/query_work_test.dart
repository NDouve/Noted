// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';

import 'report_test_support.dart';

const _limits = ReportLimits();

final List<DataField> _fields = [field('g', integer), field('s', integer), field('v', number)];

const List<Aggregation> _all = Aggregation.values;

/// Rows in [groups] groups of two series.
MadeTable _table(int rows, {int groups = 100, void Function(int row)? onRead}) => MadeTable(
  ['g', 's', 'v'],
  rows,
  (row, column) => switch (column) {
    0 => (row % groups).toDouble(),
    1 => (row ~/ groups % 2).toDouble(),
    _ => (row * 7919 % 10007).toDouble(),
  },
  onRead: onRead,
);

GroupQuery _query({int measures = 8, String? series = 's', TopGroups? top = const TopGroups(10, 'm0')}) => GroupQuery(
  fields: _fields,
  dimension: 'g',
  series: series,
  measures: [for (var i = 0; i < measures; i++) Measure(id: 'm$i', field: 'v', aggregation: _all[i % _all.length])],
  sort: const QuerySort(by: 'm4', descending: true),
  top: top,
);

void main() {
  group('work', () {
    test('at the caps reads each value once, however many groups and measures', () async {
      for (final groups in [1, 100, 2500]) {
        final table = _table(_limits.rows, groups: groups), token = RunToken();
        final result = await answer(_query(), table, token: token);
        expect(result.refusal, isNull);
        expect(result.matchedRows, _limits.rows);
        expect(table.reads, 3 * _limits.rows, reason: '$groups groups');
        // Three reads and eight measures a row, and the sorting of the groups.
        expect(token.work, lessThan(11 * _limits.rows + 5000 * 13 * 2), reason: '$groups groups');
        expect(token.pauses, greaterThanOrEqualTo(_limits.rows ~/ ReportLimits.rowsPerSlice - 1));
      }
    });

    test('grows with the rows, not faster', () async {
      Future<int> work(Query query, int rows) async {
        final token = RunToken();
        await answer(query, _table(rows, groups: rows ~/ 25), token: token);
        return token.work;
      }

      final queries = [
        _query(),
        RowQuery(
          fields: _fields,
          columns: const ['g', 'v'],
          sort: const QuerySort(by: 'v'),
        ),
        PointQuery(fields: _fields, x: 'g', y: 'v'),
        BinQuery(fields: _fields, field: 'v', edges: [for (var edge = 0.0; edge < 1000; edge++) edge * 11]),
      ];
      for (final query in queries) {
        final small = await work(query, 12500), large = await work(query, 100000);
        expect(small, greaterThan(12500));
        // Eight times the rows, and up to 17 / 14 for a sort.
        expect(large / small, lessThan(8 * 1.25), reason: '${query.runtimeType}');
      }
    });

    test('of a type inference reads each value once', () async {
      final table = _table(_limits.rows), token = RunToken();
      expect(await inferTypes(table, token: token), [integer, integer, integer]);
      expect(table.reads, 3 * _limits.rows);
      expect(token.pauses, _limits.rows ~/ ReportLimits.rowsPerSlice - 1);
    });
  });

  group('a cancelled run', () {
    final queries = {
      'groups': _query(),
      'rows': RowQuery(
        fields: _fields,
        columns: const ['v'],
        sort: const QuerySort(by: 'v'),
      ),
      'points': PointQuery(fields: _fields, x: 'g', y: 'v'),
      'bins': BinQuery(fields: _fields, field: 'v', edges: const [0, 1]),
    };

    test('gives nothing and reads nothing after its slice', () async {
      for (final MapEntry(key: name, value: query) in queries.entries) {
        final token = RunToken();
        var last = -1;
        final table = _table(
          50000,
          onRead: (row) {
            last = row;
            if (row == 5000) token.cancel();
          },
        );
        expect(await runQuery(query, TableSource(table), token: token), isNull, reason: name);
        expect(last, 3 * ReportLimits.rowsPerSlice - 1, reason: name);
      }
    });

    test('before its start reads nothing', () async {
      final table = _table(10), token = RunToken()..cancel();
      expect(await runQuery(_query(), TableSource(table), token: token), isNull);
      expect(await inferTypes(table, token: token), isNull);
      expect(table.reads, 0);
    });

    test('of a type inference gives nothing', () async {
      final token = RunToken();
      final table = _table(50000, onRead: (row) => row == 100 ? token.cancel() : null);
      expect(await inferTypes(table, token: token), isNull);
      expect(table.reads, 3 * ReportLimits.rowsPerSlice);
    });

    test('ends while it sorts', () async {
      final token = RunToken();
      const rows = 50000;
      final table = _table(rows, onRead: (row) => row == rows - 1 ? token.cancel() : null);
      expect(await runQuery(queries['rows']!, TableSource(table), token: token), isNull);
      expect(token.work, rows + ReportLimits.comparisonsPerSlice);
    });
  });

  test('a run lets others go on between its slices', () async {
    var ticks = 0, isDone = false;
    void tick() {
      if (isDone) return;
      ticks++;
      Timer.run(tick);
    }

    Timer.run(tick);
    final token = RunToken();
    await answer(_query(), _table(50000), token: token);
    isDone = true;
    expect(token.pauses, greaterThanOrEqualTo(24));
    expect(ticks, greaterThanOrEqualTo(24));
  });

  group('caps', () {
    Future<void> tooLarge(Query query, SourceTable table, String sentence) async {
      final token = RunToken();
      final result = await answer(query, table, token: token);
      expect((result.refusal?.code, result.refusal?.sentence), (NoteCode.tooLarge, sentence));
      expect([result.rows, result.totals, result.matchedRows], [isEmpty, isEmpty, 0]);
    }

    test('have the numbers of the design', () {
      expect(
        (_limits.fileBytes, _limits.rows, _limits.fields, _limits.cells, _limits.groups, _limits.measures),
        (20 * 1024 * 1024, 100000, 200, 1000000, 5000, 8),
      );
      expect((_limits.drawnGroups, _limits.drawnPoints), (200, 5000));
    });

    test('of a table are checked before a value is read', () async {
      MadeTable sized(int rows, int columns) =>
          MadeTable([for (var i = 0; i < columns; i++) 'c$i'], rows, (_, _) => fail('A value was read.'));
      final query = RowQuery(fields: [field('c0', text)], columns: const ['c0']);
      await tooLarge(query, sized(100001, 1), 'The source has more than 100,000 rows.');
      await tooLarge(query, sized(1, 201), 'The source has more than 200 columns.');
      await tooLarge(query, sized(5001, 200), 'The source has more than 1,000,000 cells.');
      await expectLater(inferTypes(sized(100001, 1)), refuses(NoteCode.tooLarge, contains('100,000 rows')));
    });

    test('of groups stop the run at the first one over', () async {
      final query = _query(measures: 5, series: null, top: null);
      expect((await answer(query, _table(20000, groups: 5000))).rows, hasLength(5000));
      final table = _table(20000, groups: 5001);
      await tooLarge(query, table, 'The result has more than 5,000 groups.');
      expect(table.reads, 2 * 5000 + 1);
      final bins = BinQuery(fields: _fields, field: 'v', edges: [for (var i = 0; i <= 5001; i++) i.toDouble()]);
      await tooLarge(bins, _table(1), 'The result has more than 5,000 groups.');
    });

    test('of measures', () async {
      expect((await answer(_query(measures: 8), _table(10))).refusal, isNull);
      await tooLarge(_query(measures: 9), _table(10), 'A visual can have 8 values at most.');
    });

    test('a drawing that is cut says so', () {
      expect(ReportLimits.cutLine(200, 1234567), 'Showing 200 of 1,234,567.');
      expect(ReportLimits.cutLine(200, 200), isNull);
    });
  });
}
