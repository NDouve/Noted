// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';
import 'package:noted_box_report/report_model.dart';
import 'package:noted_box_report/src/chart/chart_data.dart';
import 'package:noted_box_report/src/chart/chart_table.dart';

import 'model_test_support.dart';
import 'report_test_support.dart';

const _codec = VisualCodec();

/// The snapshot of [data] with [table] summed up.
Future<String> _snapshot(VisualData data, SourceTable table, {String source = 'Sheet'}) async {
  final result = await answer(chartQuery(data).toQuery(), table);
  keepResult(data, resultToKeep(data, result, source));
  return _codec.snapshotText(data);
}

/// The text of the file, behind its byte order mark.
Future<String> _csv(VisualData data, SourceTable table) async {
  final bytes = resultToCsv(data, await answer(chartQuery(data).toQuery(), table));
  expect(bytes.take(3), [0xEF, 0xBB, 0xBF]);
  return utf8.decode(bytes.sublist(3));
}

VisualData _regions() {
  final data = picked({'Region': text, 'Amount': number});
  return VisualCommands.setUnit(data, idOf(data, 'Amount'), 'kg');
}

void main() {
  test('values as shown', () {
    expect(
      {
        for (final value in <Object?>[
          null,
          '',
          'a',
          0.0,
          -0.0,
          12.0,
          1234567.0,
          -1234.5,
          999.999,
          1 / 3,
          0.1 + 0.2,
          10 / 3,
          2000 / 3,
          0.00012345678,
          1e-9,
          1.5e18,
          7,
          true,
          DataDate.of(2024, 2, 29),
          DataTime.parse('2024-02-29T10:30:00+01:00'),
          const DataFault('x'),
        ])
          shownValue(value),
      },
      {
        '—',
        '(empty text)',
        'a',
        '0',
        '12',
        '1,234,567',
        '-1,234.5',
        '1,000',
        '0.333333',
        '0.3',
        '3.3333',
        '666.67',
        '0.000123457',
        '1e-9',
        '1.5e18',
        '7',
        'true',
        '2024-02-29',
        '2024-02-29T09:30:00Z',
      },
    );
  });

  test('a snapshot has the title, the kind, the source, the units once and the rows as shown', () async {
    var data = picked({'Region': text, 'Amount': number});
    data = VisualCommands.setUnit(VisualCommands.setTitle(data, 'Sales'), idOf(data, 'Amount'), 'kg');
    final table = MemoryTable(
      ['Region', 'Amount'],
      [
        ['North', 1200.0],
        ['South', null],
        [null, 0.5],
      ],
    );
    final snapshot = await _snapshot(data, table, source: 'Sheet · Region');
    expect(
      snapshot,
      'Sales\nColumn chart\nSource: Sheet · Region\n\nRegion\tSum of Amount (kg)\nNorth\t1,200\nSouth\t—\n(blank)\t0.5',
    );
    expect((snapshotHasRows(snapshot), snapshotNamesSource(snapshot)), (true, true));
  });

  test('without a result there are no rows and no name of a sheet; a file has its name', () {
    final data = VisualCommands.setTitle(picked({'A': number}), 'Source: mine');
    expect(_codec.snapshotText(data), 'Source: mine\nNumber\nValues not worked out yet');
    expect((snapshotHasRows('Source: mine\nNumber'), snapshotNamesSource('Source: mine\nNumber')), (false, false));
    expect(_codec.snapshotText(_codec.create()), 'Visual');
    final file = VisualCommands.pickSource(
      _codec.create(),
      FileRef(file: const {'hash': 'h', 'name': 'a\nb.csv', 'data': 'QQ=='}, isCsv: true),
      const [TableColumn('A')],
      const [number],
    );
    expect(_codec.snapshotText(file), 'Number\nSource: a b.csv\nValues not worked out yet');
    expect(snapshotNamesSource(_codec.snapshotText(file)), isTrue);
  });

  test('a result of no rows is worked out; a title and a cell are not taken for the line that says it is not', () {
    const line = 'Values not worked out yet';
    final data = VisualCommands.setTitle(picked({'A': number}), line);
    expect(snapshotIsPending(_codec.snapshotText(data)), isTrue);
    keepResult(data, null);
    expect(_codec.snapshotText(data), '$line\nNumber');
    for (final text in ['$line\nNumber', line, 'Number', 'Number\n\nRegion\n$line', 'Number\nSource: $line']) {
      expect(snapshotIsPending(text), isFalse, reason: text);
    }
    expect(snapshotHasRows('Number\n$line'), isFalse);
  });

  test('a cell stays on its line and in its column', () async {
    var data = picked({'A\tB\nC': text, 'N': number});
    data = VisualCommands.setTitle(data, 'x\n\ny');
    final table = MemoryTable(
      ['A\tB\nC', 'N'],
      [
        ['one\ttwo\r\nthree\u2028four\u0085five', 1.0],
        ['x' * 300, 2.0],
      ],
    );
    final snapshot = await _snapshot(data, table);
    expect(snapshot.split('\n'), [
      'x y',
      'Column chart',
      'Source: Sheet',
      '',
      'A B C\tSum of N',
      'one two three four five\t1',
      '${'x' * snapshotCellLength}…\t2',
    ]);
  });

  test('at most 20 rows, 20 columns and 8 KB', () async {
    VisualData wide(int columns) {
      final data = VisualCommands.setKind(picked({for (var i = 0; i < columns; i++) 'C$i': text}), ChartKind.table);
      return VisualCommands.setColumns(data, [for (final field in data.fields) field.id]);
    }

    MadeTable made(int columns, int rows, String cell) =>
        MadeTable([for (var i = 0; i < columns; i++) 'C$i'], rows, (row, _) => '$row$cell');

    final many = (await _snapshot(wide(2), made(2, 25, ''))).split('\n');
    expect(many, hasLength(4 + 20 + 1));
    expect((many[4], many.last), ('0\t0', '... more rows'));
    expect((await _snapshot(wide(2), made(2, 20, ''))).split('\n').last, '19\t19');

    final columns = (await _snapshot(wide(30), made(30, 1, ''))).split('\n').last.split('\t');
    expect((columns.length, columns.last), (21, '…'));

    final large = await _snapshot(wide(20), made(20, 20, '€' * 90));
    expect(utf8.encode(large).length, lessThanOrEqualTo(8 * 1024));
    expect(large.split('\n').last, '... more rows');
    expect(utf8.encode(large).length, greaterThan(4000));
  });

  test('a result is handed on only when source, fields and chart are the same', () async {
    final data = picked({'Region': text, 'Amount': number});
    final table = MemoryTable(
      ['Region', 'Amount'],
      [
        ['North', 1.0],
      ],
    );
    await _snapshot(data, table);
    bool hasRows(VisualData next) {
      final change = ReportChange.of(data, next)!;
      return snapshotHasRows(_codec.snapshotText(change.data));
    }

    expect(hasRows(VisualCommands.setTitle(data, 'New')), isTrue);
    expect(hasRows(VisualCommands.setKind(data, ChartKind.pie)), isFalse);
    expect(hasRows(VisualCommands.setUnit(data, idOf(data, 'Amount'), 'kg')), isFalse);
    expect(hasRows(picked({'Region': text, 'Amount': number}, VisualCommands.setTitle(data, 'x'))), isTrue);
    final other = VisualCommands.pickSource(data, SheetRef(box: 'o', sheet: 's'), table.columns, const [text, number]);
    expect(other.json['chart'], data.json['chart']);
    expect(hasRows(other), isFalse);
    expect(jsonEncode(_codec.encode(data)), isNot(contains('North')));
  });

  test('page history holds no result, and an undo hands on one that still fits', () async {
    final data = picked({'Region': text, 'Amount': number});
    await _snapshot(
      data,
      MemoryTable(
        ['Region', 'Amount'],
        [
          ['North', 1.0],
        ],
      ),
    );
    final titled = ReportChange.of(data, VisualCommands.setTitle(data, 'New'))!;
    final edit = titled.undo! as ReportEdit;
    expect((keptResult(edit.before), keptResult(edit.after)), (null, null));
    expect(snapshotHasRows(_codec.snapshotText(titled.undo!.apply(titled.data).$1! as VisualData)), isTrue);
    final pie = ReportChange.of(data, VisualCommands.setKind(data, ChartKind.pie))!;
    expect(snapshotHasRows(_codec.snapshotText(pie.undo!.apply(pie.data).$1! as VisualData)), isFalse);
  });

  test('a file kept another way is the same source, with its result', () {
    final data = VisualCommands.pickSource(
      _codec.create(),
      FileRef(file: const {'name': 'a.csv', 'size': 1, 'hash': 'h', 'data': 'QQ==', 'zz': 1}, isCsv: true),
      const [TableColumn('A')],
      const [number],
    );
    keepResult(data, const KeptResult(sourceName: 'a.csv', lines: ['A', '1']));
    final moved = data.withFile(name: 'h.csv');
    expect(moved.file!.file, {'name': 'a.csv', 'size': 1, 'hash': 'h', 'zz': 1, 'file': 'h.csv'});
    expect(keptResult(moved), isNotNull);
    expect(moved.withFile(data: 'QQ=='), data);
  });

  test('the snapshot of a slicer: title, field and pick', () {
    String of(SlicerData data) => const SlicerCodec().snapshotText(data);
    final data = slicerOf(slicerJson());
    expect(of(data), 'Where\nChart filter\nRegion: North, (blank)');
    expect(of(SlicerCommands.pickAll(data)), 'Where\nChart filter\nRegion: all');
    expect(of(SlicerCommands.pickNone(data)), 'Where\nChart filter\nRegion: none');
    expect(of(slicerOf({'v': 1})), 'Chart filter');
    final amount = SlicerCommands.pickField(slicerOf({'v': 1}), const TableColumn('N'), number);
    // As in its fields: it can be a year.
    expect(of(SlicerCommands.pickRange(amount, 2024.0, null)), 'Chart filter\nN: from 2024');
    expect(of(SlicerCommands.pickRange(amount, null, 5.0)), 'Chart filter\nN: to 5');
    expect(of(SlicerCommands.pickRange(amount, 1.0, 5.0)), 'Chart filter\nN: 1 to 5');
    final many = of(SlicerCommands.pickValues(data, [for (var i = 0; i < 2000; i++) '€€€€€ $i\t']));
    expect(utf8.encode(many).length, lessThanOrEqualTo(8 * 1024));
    expect(many, endsWith(', …'));
    expect(many, isNot(contains('\t')));
  });

  test('a part of the calendar has one name everywhere, and its first day in a CSV', () async {
    for (final (bucket, name, start) in [
      (DateBucket.month, 'Mar 2024', '2024-03-01'),
      (DateBucket.quarter, 'Q1 2024', '2024-01-01'),
      (DateBucket.week, '2024-03-11', '2024-03-11'),
    ]) {
      var data = picked({'Day': date, 'N': number});
      data = VisualCommands.setBucket(data, bucket);
      final table = MemoryTable(
        ['Day', 'N'],
        [
          [DataDate.of(2024, 3, 14), 1.0],
        ],
      );
      final query = chartQuery(data), result = await answer(query.toQuery(), table);
      expect(ChartData.of(query, result).detailsOf(0).title, name);
      expect(ChartTableData(query, result).textAt(0, 0), name);
      expect(await _snapshot(data, table), endsWith('\n$name\t1'));
      expect(await _csv(data, table), endsWith('\r\n$start,1\r\n'));
    }
  });

  test('a year that names a group has no commas', () async {
    var data = picked({'Year': number, 'Code': number, 'N': number});
    data = VisualCommands.setKind(data, ChartKind.column);
    data = VisualCommands.setDimension(data, idOf(data, 'Year'));
    data = VisualCommands.setSeries(data, idOf(data, 'Code'));
    data = VisualCommands.setMeasureField(data, data.chart.measures.single.id, idOf(data, 'N'));
    final table = MemoryTable(
      ['Year', 'Code', 'N'],
      [
        [2024.0, 1010.0, 1500.0],
      ],
    );
    expect(await _snapshot(data, table), endsWith('\n2024\t1010\t1,500'));
  });

  group('CSV', () {
    test('has a header with units, numbers in full, ISO dates and nothing for no value', () async {
      final data = VisualCommands.setKind(_regions(), ChartKind.bar);
      final table = MemoryTable(
        ['Region', 'Amount'],
        [
          ['A', 1234567.125],
          ['B', null],
          ['C', -1 / 3],
        ],
      );
      expect(await _csv(data, table), 'Region,Sum of Amount (kg)\r\nA,1234567.125\r\nB,\r\nC,-0.3333333333333333\r\n');
      final days = picked({'Day': date, 'N': number});
      final dated = MemoryTable(
        ['Day', 'N'],
        [
          [DataDate.of(2024, 2, 29), 1.0],
        ],
      );
      expect(await _csv(days, dated), 'Day,Sum of N\r\n2024-02-29,1\r\n');
    });

    test('has every row, also those that are not drawn', () async {
      final table = MadeTable(['Region', 'Amount'], 3000, (row, column) => column == 0 ? 'r$row' : 1.0);
      expect('\r\n'.allMatches(await _csv(_regions(), table)), hasLength(3001));
    });

    test('guards a text a spreadsheet would run, in the header too, and no number', () async {
      final data = picked({'=cmd': text, 'N': number});
      final table = MemoryTable(
        ['=cmd', 'N'],
        [
          ['+1', -1.0],
          ['=HYPERLINK("x";1)', 2.0],
          ['@a', 3.0],
          ['a,b', 4.0],
          ['a\nb', 5.0],
        ],
      );
      expect((await _csv(data, table)).split('\r\n'), [
        "'=cmd,Sum of N",
        "'+1,-1",
        '"\'=HYPERLINK(""x"";1)",2',
        "'@a,3",
        '"a\nb",5',
        '"a,b",4',
        '',
      ]);
    });
  });

  test('the columns of a result are named, with their bucket and unit', () async {
    var data = picked({'Day': date, 'Region': text, 'A': number, 'B': number});
    data = VisualCommands.setBucket(VisualCommands.setUnit(data, idOf(data, 'A'), 'kg'), DateBucket.month);
    data = VisualCommands.addMeasure(VisualCommands.setSeries(data, idOf(data, 'Region')));
    data = VisualCommands.setMeasureName(data, data.chart.measures.last.id, 'How many');
    final table = MemoryTable(
      ['Day', 'Region', 'A', 'B'],
      [
        [DataDate.of(2024, 2, 29), 'x', 1.0, 2.0],
      ],
    );
    Future<List<String>> headers(VisualData data) async => [
      for (final column in resultColumns(data, await answer(chartQuery(data, bins: [0, 5]).toQuery(), table)))
        column.header,
    ];
    expect(await headers(data), ['Day (month)', 'Region', 'Sum of A (kg)', 'How many']);
    expect(
      [
        for (final name in ['Date', 'Month', 'birth month', 'Months', 'Monthly', 'Amonth', ''])
          groupTitle(name, DateBucket.month),
      ],
      ['Date (month)', 'Month', 'birth month', 'Months', 'Monthly', 'Amonth (month)', ' (month)'],
    );
    expect(groupTitle('Date', null), 'Date');
    final query = chartQuery(data), result = await answer(query.toQuery(), table);
    expect(ChartTableData(query, result).columns.first.title, 'Day (month)');
    expect(ChartData.of(query, result).summary, contains(' by Day (month)'));
    expect(await headers(VisualCommands.setKind(data, ChartKind.scatter)), ['A (kg)', 'B', 'Region']);
    expect(await headers(VisualCommands.setKind(data, ChartKind.histogram)), ['A from (kg)', 'A to (kg)', 'Rows']);
    final rows = VisualCommands.setColumns(VisualCommands.setKind(data, ChartKind.table), [idOf(data, 'A')]);
    expect(await headers(rows), ['A (kg)']);
  });
}
