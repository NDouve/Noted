// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';
import 'package:noted_box_report/report_model.dart';

import 'model_test_support.dart';

const _text = FieldType.text, _number = FieldType.number, _date = FieldType.date;

/// The kind, the dimension and the measures of a chart, by name.
(ChartKind?, String?, List<String>) _chart(VisualData data) => (
  data.chart.kind,
  nameOf(data, data.chart.dimension),
  [for (final measure in data.chart.measures) measureName(data, measure)],
);

void main() {
  group('a first source draws', () {
    void check(String name, Map<String, FieldType> types, (ChartKind?, String?, List<String>) chart) => test(name, () {
      final (kind, dimension, measures) = _chart(picked(types));
      expect((kind, dimension), (chart.$1, chart.$2));
      expect(measures, chart.$3);
    });

    check(
      'text and numbers: columns',
      {'N': _number, 'Region': _text, 'M': _number},
      (ChartKind.column, 'Region', ['Sum of N']),
    );
    check(
      'dates and numbers: a line',
      {'Yes': FieldType.boolean, 'Day': _date, 'Region': _text, 'N': _number},
      (ChartKind.line, 'Day', ['Sum of N']),
    );
    check(
      'only numbers: the sum of the first',
      {'A': _number, 'B': FieldType.integer},
      (ChartKind.kpi, null, ['Sum of A']),
    );
    check(
      'no numbers: the rows by the first field',
      {'Yes': FieldType.boolean, 'Region': _text},
      (ChartKind.column, 'Yes', ['Rows']),
    );
    check(
      'neither text nor dates: the first field that is no number',
      {'N': _number, 'Yes': FieldType.boolean},
      (ChartKind.column, 'Yes', ['Sum of N']),
    );
    check('nothing: no chart', {}, (null, null, []));

    test('instants by the day', () {
      expect(picked({'At': FieldType.datetime, 'N': _number}).chart.bucket, DateBucket.day);
      expect(picked({'Day': _date, 'N': _number}).chart.bucket, isNull);
    });

    test('its fields as inferred, each with an id of its own', () {
      final data = picked({'A': _text});
      final twice = VisualCommands.pickSource(
        VisualData.empty(),
        data.source!,
        const [TableColumn('A'), TableColumn('A', 1)],
        const [_text, _number],
      );
      expect([for (final f in twice.fields) (f.name, f.nth, f.type)], [('A', 0, _text), ('A', 1, _number)]);
      expect({for (final f in twice.fields) f.id, data.fields.single.id}, hasLength(3));
    });
  });

  group('another source', () {
    late VisualData data;
    setUp(() {
      data = picked({'Region': _text, 'Amount': _number, 'Day': _date});
      data = VisualCommands.setUnit(data, idOf(data, 'Amount'), 'kg');
      data = VisualCommands.setKind(data, ChartKind.pie);
      data = VisualCommands.setTitle(data, 'T');
    });

    test('with the fields it shows keeps the chart, by name and not by place', () {
      final next = picked({'New': _number, 'Amount': FieldType.integer, 'Region': _text}, data, 'other');
      expect(next.chart.kind, ChartKind.pie);
      expect(next.json['chart'], data.json['chart']);
      expect(idOf(next, 'Region'), idOf(data, 'Region'));
      expect(next.field(idOf(data, 'Amount'))!.unit, 'kg');
      expect(next.title, 'T');
      expect([for (final f in data.fields) f.id], isNot(contains(idOf(next, 'New'))));
    });

    test('without one of them gets a default chart', () {
      final next = picked({'Area': _text, 'Amount': _number}, data, 'other');
      expect((next.chart.kind, _chart(next).$2), (ChartKind.column, 'Area'));
      expect(next.title, 'T');
    });

    test('without one the kind does not show keeps the chart, and forgets that one', () {
      data = VisualCommands.setSeries(data, idOf(data, 'Day'));
      data = VisualCommands.addMeasure(data, field: idOf(data, 'Day'));
      final second = data.chart.measures.last.id;
      data = VisualCommands.setSort(data, by: second, descending: true);
      data = VisualCommands.setTop(data, 3, second);
      final next = picked({'Region': _text, 'Amount': _number}, data, 'other');
      expect(next.chart.kind, ChartKind.pie);
      expect((next.chart.series, next.chart.sort, next.chart.top), (null, null, null));
      expect(next.chart.measures, hasLength(1));
    });

    test('a field keeps a type that still takes the values', () {
      data = VisualCommands.setFieldType(data, idOf(data, 'Region'), _number);
      data = VisualCommands.setFieldType(data, idOf(data, 'Day'), _text);
      final next = picked({'Region': _text, 'Amount': FieldType.integer, 'Day': FieldType.integer}, data);
      expect({for (final f in next.fields) f.name: f.type}, {'Region': _text, 'Amount': _number, 'Day': _text});
      data = VisualCommands.setFieldType(data, idOf(data, 'Amount'), FieldType.integer);
      expect(picked({'Region': _text, 'Amount': _number}, data, 'other').fields.last.type, FieldType.integer);
    });
  });

  group('the same source picked again keeps the chart', () {
    test('also one that reads no field', () {
      var data = picked({'Region': _text, 'Amount': _number});
      final id = data.chart.measures.single.id;
      data = VisualCommands.setKind(data, ChartKind.kpi);
      data = VisualCommands.setAggregation(VisualCommands.setMeasureField(data, id, null), id, Aggregation.count);
      expect(usedFields(data.chart), isEmpty);
      expect(picked({'Region': _text, 'Amount': _number, 'New': _text}, data).json['chart'], data.json['chart']);
      expect(picked({'Region': _text, 'Amount': _number}, data, 'other').json['chart'], isNot(data.json['chart']));
    });

    test('also when a column it shows is gone, and its field stays to say so', () {
      final data = picked({'Region': _text, 'Amount': _number});
      final next = picked({'Area': _text, 'Amount': _number, 'New': _text}, data);
      expect(next.json['chart'], data.json['chart']);
      expect([for (final f in next.fields) f.name], ['Area', 'Amount', 'New', 'Region']);
      final moved = VisualCommands.setDimension(next, idOf(next, 'Area'));
      expect(
        [
          for (final f in picked({'Area': _text, 'Amount': _number}, moved).fields) f.name,
        ],
        ['Area', 'Amount'],
      );
    });

    test('but a file read with other headers is another source', () {
      FileRef file({required bool header, String? delimiter}) =>
          FileRef(file: const {'hash': 'h', 'data': ''}, isCsv: true, header: header, delimiter: delimiter);
      VisualData pick(VisualData from, FileRef source, String name) =>
          VisualCommands.pickSource(from, source, columnsNamed([name]), const [_text]);
      final data = pick(VisualData.empty(), file(header: true, delimiter: ';'), 'Region');
      expect(pick(data, file(header: true), 'Area').json['chart'], data.json['chart']);
      expect(pick(data, file(header: false, delimiter: ';'), 'A').json['chart'], isNot(data.json['chart']));
    });
  });

  test('a field remembers how many columns had its name', () {
    VisualData pick(List<String> names, [VisualData? from]) => VisualCommands.pickSource(
      from ?? VisualData.empty(),
      SheetRef(box: 's', sheet: 'x'),
      columnsNamed(names),
      [for (final _ in names) _number],
    );
    final data = pick(['Region', 'Amount', 'Amount']);
    final fields = (data.json['fields']! as List<Object?>).cast<Map<String, Object?>>();
    expect([for (final f in fields) (f['nth'], f['of'])], [(null, null), (null, 2), (1, 2)]);
    expect([for (final f in visualOf(data.json).fields) f.of], [1, 2, 2]);
    final amounts = [for (final f in data.fields.skip(1)) f.id];
    expect(amounts, isNot(contains(idOf(pick(['Region', 'Amount'], data), 'Amount'))));

    final slicer = SlicerCommands.pickField(slicerOf({'v': 1}), const TableColumn('Amount', 0, 2), _number);
    expect(slicer.json['field'], {'name': 'Amount', 'of': 2, 'type': 'number'});
    expect((slicerOf(slicer.json).field!.of, slicerOf(slicerJson()).field!.of), (2, 1));
  });

  group('the kind', () {
    test('there and back loses nothing', () {
      var data = visualOf(visualJson());
      for (final kind in ChartKind.values) {
        final there = VisualCommands.setKind(data, kind);
        expect(there.chart.kind, kind);
        expect(VisualCommands.setKind(there, ChartKind.bar), data, reason: kind.name);
      }
      data = VisualCommands.setKind(data, ChartKind.kpi);
      expect(data.chart.columns, ['f1']);
    });

    test('a kind for fewer values shows the first ones', () {
      var data = picked({'Region': _text, 'A': _number, 'B': _number, 'C': _number});
      data = VisualCommands.addMeasure(data, field: idOf(data, 'B'), aggregation: Aggregation.average);
      data = VisualCommands.addMeasure(data, field: idOf(data, 'C'), aggregation: Aggregation.max);
      List<int> shown() => [
        for (final (i, measure) in data.chart.measures.indexed)
          if (chartQuery(data).measures.any((used) => used.id == measure.id)) i,
      ];
      expect(shown(), [0, 1, 2]);
      for (final (kind, places) in [
        (ChartKind.kpi, [0]),
        (ChartKind.pie, [0]),
        (ChartKind.donut, [0]),
        (ChartKind.combo, [0, 1]),
        (ChartKind.line, [0, 1, 2]),
      ]) {
        data = VisualCommands.setKind(data, kind);
        expect(shown(), places, reason: kind.name);
        chartQuery(data).toQuery();
      }
      data = VisualCommands.setStacked(VisualCommands.setKind(data, ChartKind.column), isStacked: true);
      expect(shown(), [0]);
      expect(data.chart.measures, hasLength(3));
    });

    test('what a kind needs and nobody picked is filled in', () {
      final data = picked({'A': _number, 'B': _number, 'Region': _text});
      final scatter = VisualCommands.setKind(data, ChartKind.scatter);
      expect((nameOf(scatter, scatter.chart.x), nameOf(scatter, scatter.chart.y)), ('A', 'B'));
      final histogram = VisualCommands.setKind(data, ChartKind.histogram);
      expect(nameOf(histogram, histogram.chart.x), 'A');
      final number = picked({'A': _number});
      expect(number.chart.dimension, isNull);
      expect(VisualCommands.setKind(number, ChartKind.column).chart.dimension, idOf(number, 'A'));
      final bare = VisualCommands.removeMeasure(data, data.chart.measures.single.id);
      expect(_chart(VisualCommands.setKind(bare, ChartKind.line)).$3, ['Sum of A']);
      final empty = VisualCommands.setKind(VisualCommands.setDimension(bare, null), ChartKind.table);
      expect(empty.chart.columns, [for (final field in data.fields) field.id]);
      final picks = VisualCommands.setKind(VisualCommands.setX(data, idOf(data, 'B')), ChartKind.scatter);
      expect((nameOf(picks, picks.chart.x), nameOf(picks, picks.chart.y)), ('B', 'A'));
    });

    test('a scatter chart of one number asks for a second one', () {
      final data = VisualCommands.setKind(picked({'A': _number, 'Region': _text}), ChartKind.scatter);
      expect((nameOf(data, data.chart.x), data.chart.y), ('A', null));
      expect(
        () => chartQuery(data).toQuery(),
        throwsA(isA<ReportRefusal>().having((e) => e.sentence, 'text', 'Pick a second number field, for “Up”.')),
      );
    });
  });

  group('the question of a chart', () {
    late VisualData data;
    setUp(() => data = picked({'Day': _date, 'Region': _text, 'A': _number, 'B': _number}));

    test('leaves out what its kind or its fields have no use for', () {
      final region = idOf(data, 'Region');
      data = VisualCommands.setBucket(data, DateBucket.month);
      expect(chartQuery(data).bucket, DateBucket.month);
      data = VisualCommands.setDimension(data, region);
      expect(chartQuery(data).bucket, isNull);
      expect(data.chart.bucket, DateBucket.month);

      data = VisualCommands.setSort(data, by: idOf(data, 'A'), descending: true);
      expect(chartQuery(data).sort, isNull);
      final rows = VisualCommands.setColumns(VisualCommands.setKind(data, ChartKind.table), [region]);
      expect(chartQuery(rows).sort!.by, idOf(data, 'A'));
      expect(chartQuery(rows).toQuery(), isA<RowQuery>());

      data = VisualCommands.addMeasure(data);
      data = VisualCommands.setTop(data, 2, data.chart.measures.last.id);
      expect(chartQuery(data).top!.count, 2);
      expect(chartQuery(VisualCommands.setKind(data, ChartKind.pie)).top, isNull);
      final table = VisualCommands.setKind(VisualCommands.setSeries(data, region), ChartKind.table);
      final ungrouped = chartQuery(VisualCommands.setDimension(table, null));
      expect((ungrouped.series, ungrouped.top), (null, null));
    });

    test('a combo chart has a second axis when the units differ', () {
      data = VisualCommands.addMeasure(data, field: idOf(data, 'B'), aggregation: Aggregation.sum);
      data = VisualCommands.setKind(data, ChartKind.combo);
      expect(chartQuery(data).secondaryAxis, isNull);
      expect(chartQuery(data).marks, [ChartMark.column, ChartMark.line]);
      data = VisualCommands.setUnit(data, idOf(data, 'B'), '%');
      expect(chartQuery(data).secondaryAxis, data.chart.measures[1].id);
      data = VisualCommands.setAggregation(data, data.chart.measures[1].id, Aggregation.count);
      expect(chartQuery(data).secondaryAxis, isNull);
    });

    test('names the fields it reads', () {
      List<String?> used(VisualData data) => [for (final id in usedFields(data.chart)) nameOf(data, id)];
      data = VisualCommands.setSeries(data, idOf(data, 'Region'));
      expect(used(data), ['Day', 'Region', 'A']);
      expect(used(VisualCommands.setKind(data, ChartKind.pie)), ['Day', 'A']);
      expect(used(VisualCommands.setKind(data, ChartKind.kpi)), ['A']);
      expect(used(VisualCommands.setKind(data, ChartKind.scatter)), ['A', 'B', 'Region']);
      expect(used(VisualCommands.setKind(data, ChartKind.histogram)), ['A']);
      expect(used(VisualCommands.setKind(VisualCommands.setColumns(data, [idOf(data, 'B')]), ChartKind.table)), ['B']);
    });
  });

  test('a command that names nothing there, or changes nothing, gives the same object', () {
    final data = visualOf(visualJson());
    for (final next in [
      VisualCommands.setTitle(data, 'Sales'),
      VisualCommands.setKind(data, ChartKind.bar),
      VisualCommands.setStacked(data, isStacked: true),
      VisualCommands.setDimension(data, 'f1'),
      VisualCommands.setDimension(data, 'nobody'),
      VisualCommands.setSeries(data, 'nobody'),
      VisualCommands.setColumns(data, ['f1', 'nobody']),
      VisualCommands.addMeasure(data, field: 'nobody'),
      VisualCommands.setMeasureField(data, 'm1', 'nobody'),
      VisualCommands.setAggregation(data, 'nobody', Aggregation.max),
      VisualCommands.removeMeasure(data, 'nobody'),
      VisualCommands.setSort(data, by: 'm1', descending: true),
      VisualCommands.setTop(data, 0),
      VisualCommands.setTop(data, 3, 'nobody'),
      VisualCommands.setBins(data, [1, 1]),
      VisualCommands.setBins(data, [0, double.infinity]),
      VisualCommands.setUnit(data, 'f2', 'kg'),
      VisualCommands.setUnit(data, 'nobody', 'kg'),
      VisualCommands.setFieldType(data, 'f2', _number),
    ]) {
      expect(next, same(data));
    }
  });

  test('the parts of a chart change alone', () {
    final data = visualOf(visualJson());
    expect(VisualCommands.setBucket(data, null).chart.bucket, isNull);
    expect(VisualCommands.setY(data, 'f1').chart.y, 'f1');
    expect(VisualCommands.setBins(data, [0, 2.5, 5]).json['chart'], containsPair('bins', [0, 2.5, 5]));
    expect(VisualCommands.setBins(data, []).chart.bins, isEmpty);
    expect(VisualCommands.setTop(data, 7).chart.top, (n: 7, measure: 'm1'));
    expect(VisualCommands.setTop(data, null).chart.top, isNull);
    expect(VisualCommands.setSort(data, descending: false).chart.sort, (by: null, descending: false));
    expect(VisualCommands.clearSort(data).chart.sort, isNull);
    final bare = VisualCommands.removeMeasure(data, 'm1');
    expect(bare.chart.measures, isEmpty);
    expect((bare.chart.sort, bare.chart.top), (null, null));
    expect(measureName(data, VisualCommands.setMeasureName(data, 'm1', '').chart.measures.single), 'Sum of Amount');
    expect(VisualCommands.setUnit(data, 'f2', '').fields[1].unit, isNull);
  });

  group('an undo step', () {
    test('puts the data back, and a redo the change', () {
      final before = visualOf(visualJson()), after = VisualCommands.setTitle(before, 'New');
      final change = ReportChange.of(before, after)!;
      expect(change.data, same(after));
      final (undone, redo) = change.undo!.apply(visualOf(after.json));
      expect(undone, before);
      final (redone, again) = redo.apply(undone);
      expect(redone, after);
      expect(again.apply(redone).$1, before);
    });

    test('leaves data alone that is not what it made', () {
      final before = visualOf(visualJson()), after = VisualCommands.setTitle(before, 'New');
      final other = VisualCommands.setTitle(before, 'Other');
      final (kept, back) = ReportChange.of(before, after)!.undo!.apply(other);
      expect(kept, same(other));
      expect(back.apply(kept).$1, other);
    });

    test('is none for equal data', () {
      expect(ReportChange.of(visualOf(visualJson()), visualOf(visualJson())), isNull);
    });
  });

  group('a slicer', () {
    final data = slicerOf(slicerJson());
    Object? pickOf(SlicerData data) => data.json['pick'];

    test('another source or field takes the pick away', () {
      final field = SlicerCommands.pickField(data, const TableColumn('Amount', 1), _number);
      expect(field.json['field'], {'name': 'Amount', 'nth': 1, 'type': 'number'});
      expect(field.json.containsKey('pick'), isFalse);
      final file = FileRef(file: const {'hash': 'h', 'name': 'secret.csv', 'data': 'QQ=='}, isCsv: true);
      final other = SlicerCommands.pickSource(data, file);
      expect(other.json, {
        'v': 1,
        'title': 'Where',
        'source': {'kind': 'file', 'hash': 'h'},
      });
      expect(slicerOf(other.json), other);
      expect(SlicerCommands.pickSource(data, SheetRef(box: 'x', sheet: 'y')).field, isNull);
    });

    test('another source keeps the field that is there, and a pick that fits it', () {
      final to = SheetRef(box: 'x', sheet: 'y');
      const columns = [TableColumn('Other'), TableColumn('Region')];
      final moved = SlicerCommands.pickSource(data, to, columns, [_number, _text]);
      expect(sameSource(moved.source, to), isTrue);
      expect([moved.json['field'], moved.json['pick']], [data.json['field'], data.json['pick']]);
      // Text stays text, as in a chart.
      expect(SlicerCommands.pickSource(data, to, columns, [_number, _number]).json['pick'], data.json['pick']);
      final gone = SlicerCommands.pickSource(data, to, columnsNamed(['Region', 'Region']), [_text, _text]);
      expect((gone.field, gone.json['pick']), (null, null));

      SlicerData of(String type, Map<String, Object?> pick) => slicerOf({
        'v': 1,
        'field': {'name': 'Region', 'type': type},
        'pick': pick,
      });
      final range = of('integer', {'mode': 'range', 'min': 2});
      final numbers = SlicerCommands.pickSource(range, to, columns, [_text, _number]);
      expect([numbers.field!.type, numbers.json['pick']], [FieldType.integer, range.json['pick']]);
      final days = SlicerCommands.pickSource(range, to, columns, [_text, _date]);
      expect((days.field!.type, days.json['pick']), (_date, null));
      // Numbers are shown as a range, where a list would be out of sight.
      final yes = of('boolean', {
        'mode': 'values',
        'values': [null],
      });
      expect(SlicerCommands.pickSource(yes, to, columns, [_text, _number]).json['pick'], isNull);
    });

    test('picks values, a range, everything or nothing', () {
      expect(pickOf(SlicerCommands.pickValues(data, ['A', null, 'A'])), {
        'mode': 'values',
        'values': ['A', null],
      });
      expect(pickOf(SlicerCommands.pickValues(data, [])), {'mode': 'all'});
      expect(pickOf(SlicerCommands.pickAll(data)), {'mode': 'all'});
      expect(pickOf(SlicerCommands.pickNone(data)), {'mode': 'none'});

      final number = SlicerCommands.pickField(data, const TableColumn('N'), FieldType.integer);
      expect(pickOf(SlicerCommands.pickValues(number, [2.0])), {
        'mode': 'values',
        'values': [2],
      });
      final range = SlicerCommands.pickRange(number, 1.5, null);
      expect(pickOf(range), {'mode': 'range', 'min': 1.5});
      expect(pickOf(SlicerCommands.pickValues(range, [3.0])), {
        'mode': 'values',
        'values': [3],
      });
      expect(pickOf(SlicerCommands.pickRange(range, null, null)), {'mode': 'all'});

      final day = SlicerCommands.pickField(data, const TableColumn('D'), _date);
      expect(pickOf(SlicerCommands.pickRange(day, DataDate.of(2024, 1, 2), DataDate.of(2024, 3, 1))), {
        'mode': 'range',
        'min': '2024-01-02',
        'max': '2024-03-01',
      });
    });

    test('a pick that does not fit its field changes nothing', () {
      final number = SlicerCommands.pickField(data, const TableColumn('N'), _number);
      expect(SlicerCommands.pickRange(number, 2.0, 1.0), same(number));
      expect(SlicerCommands.pickRange(number, double.nan, null), same(number));
      expect(SlicerCommands.pickValues(number, ['x']), same(number));
      expect(SlicerCommands.pickRange(data, 'A', 'B'), same(data));
      final bare = slicerOf({'v': 1});
      expect(SlicerCommands.pickValues(bare, ['x']), same(bare));
    });

    test('filters only with a pick that fits', () {
      SlicerData of(String type, Map<String, Object?> pick) => slicerOf({
        'v': 1,
        'field': {'name': 'A', 'type': type},
        'pick': pick,
      });
      expect(of('text', {'mode': 'values', 'values': <Object?>[]}).isFiltering, isFalse);
      expect(of('number', {'mode': 'range'}).isFiltering, isFalse);
      expect(of('number', {'mode': 'range', 'max': 1}).isFiltering, isTrue);
      expect(of('text', {'mode': 'none'}).isFiltering, isTrue);
      expect(of('number', {'mode': 'range', 'min': 2, 'max': 1}).filter, isNull);
      expect(of('date', {'mode': 'range', 'min': 'soon'}).filter, isNull);
      expect(of('date', {'mode': 'range', 'min': '2024-01-01'}).filter, isNotNull);
    });
  });
}
