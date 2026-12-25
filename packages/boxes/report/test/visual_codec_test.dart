// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:collection';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';
import 'package:noted_box_report/report_model.dart';
import 'package:noted_core/noted_core.dart';

import 'model_test_support.dart';

const _visual = VisualCodec();
const _slicer = SlicerCodec();

Matcher get _unreadable => throwsA(isA<FormatException>());

void main() {
  test('what a codec says of its box', () {
    expect((_visual.typeId, _visual.dataVersion, _visual.sizing), ('noted.visual', 1, BoxSizing.fixed));
    expect((_slicer.typeId, _slicer.dataVersion, _slicer.sizing), ('noted.slicer', 1, BoxSizing.fixed));
    expect(_visual.aiExposure(visualOf(visualJson())), isA<AiPlaceholder>());
    expect(_slicer.aiExposure(slicerOf(slicerJson())), isA<AiPlaceholder>());
  });

  test('only a box as created is empty', () {
    expect(_visual.encode(_visual.create()), {'v': 1});
    expect(_visual.isEmpty(_visual.create()), isTrue);
    expect(_slicer.isEmpty(_slicer.create()), isTrue);
    expect(_visual.isEmpty(visualOf({'v': 1, 'title': 'T'})), isFalse);
    expect(_visual.isEmpty(visualOf({'v': 1, 'later': 0})), isFalse);
    expect(_slicer.isEmpty(slicerOf({'v': 1, 'title': 'T'})), isFalse);
    expect(_visual.isEmpty(VisualCommands.setTitle(VisualCommands.setTitle(_visual.create(), 'T'), '')), isTrue);
  });

  test('everything in the form is read', () {
    final data = visualOf(visualJson());
    expect(data.isNewer, isFalse);
    expect(data.title, 'Sales');
    final source = data.source! as SheetRef;
    expect((source.box, source.sheet, source.header), ('s', 'id-Main', true));
    expect(source.range, (top: 0, left: 0, bottom: 9, right: 2));
    expect(
      [for (final f in data.fields) (f.id, f.name, f.nth, f.type, f.unit)],
      [('f1', 'Region', 0, FieldType.text, null), ('f2', 'Amount', 1, FieldType.number, 'kg')],
    );
    final chart = data.chart;
    expect(
      (chart.kind, chart.isStacked, chart.dimension, chart.bucket, chart.series),
      (ChartKind.bar, true, 'f1', DateBucket.month, 'f1'),
    );
    final measure = chart.measures.single;
    expect((measure.id, measure.field, measure.aggregation, measure.name), ('m1', 'f2', Aggregation.sum, 'Total'));
    expect((chart.x, chart.y), ('f2', 'f2'));
    expect(chart.columns, ['f1']);
    expect(chart.bins, [0.0, 1.5]);
    expect(chart.sort, (by: 'm1', descending: true));
    expect(chart.top, (n: 3, measure: 'm1'));
    expect(chart.marks, [ChartMark.line, ChartMark.column]);
    expect(jsonEncode(_visual.encode(data)), jsonEncode(visualJson()));
  });

  test('unknown keys stay at every level, through every edit', () {
    Map<String, Object?> marked(Map<String, Object?> json) => {
      for (final MapEntry(:key, :value) in json.entries)
        key: switch (value) {
          final Map<String, Object?> map => marked(map),
          final List<Object?> list => [for (final item in list) item is Map<String, Object?> ? marked(item) : item],
          _ => value,
        },
      'zz': {'later': 1},
    };
    int marks(Object? json) => '"zz"'.allMatches(jsonEncode(json)).length;

    final data = visualOf(marked(visualJson()));
    final all = marks(data.json);
    expect(all, 9);
    final edits = <String, VisualData>{
      'title': VisualCommands.setTitle(data, 'Other'),
      'kind': VisualCommands.setKind(data, ChartKind.line),
      'stacked': VisualCommands.setStacked(data, isStacked: false),
      'dimension': VisualCommands.setDimension(data, 'f2'),
      'bucket': VisualCommands.setBucket(data, DateBucket.week),
      'series': VisualCommands.setSeries(data, null),
      'x': VisualCommands.setX(data, 'f1'),
      'y': VisualCommands.setY(data, 'f1'),
      'columns': VisualCommands.setColumns(data, ['f2']),
      'add': VisualCommands.addMeasure(data),
      'measure field': VisualCommands.setMeasureField(data, 'm1', null),
      'aggregation': VisualCommands.setAggregation(data, 'm1', Aggregation.max),
      'name': VisualCommands.setMeasureName(data, 'm1', ''),
      'sort': VisualCommands.setSort(data, descending: false),
      'top': VisualCommands.setTop(data, 5),
      'bins': VisualCommands.setBins(data, [1, 2]),
      'marks': VisualCommands.setMarks(data, ChartMark.column, ChartMark.column),
      'unit': VisualCommands.setUnit(data, 'f1', 't'),
      'type': VisualCommands.setFieldType(data, 'f1', FieldType.date),
      'source': VisualCommands.pickSource(
        data,
        data.source!,
        const [TableColumn('Region'), TableColumn('Amount', 1)],
        const [FieldType.text, FieldType.date],
      ),
    };
    edits.forEach((name, next) {
      expect(next, isNot(data), reason: name);
      expect(marks(next.json), all, reason: name);
    });

    final slicer = slicerOf(marked(slicerJson()));
    final kept = marks(slicer.json);
    expect(kept, 5);
    final slicerEdits = <String, SlicerData>{
      'title': SlicerCommands.setTitle(slicer, 'Other'),
      'all': SlicerCommands.pickAll(slicer),
      'none': SlicerCommands.pickNone(slicer),
      'values': SlicerCommands.pickValues(slicer, ['South']),
    };
    slicerEdits.forEach((name, next) {
      expect(next, isNot(slicer), reason: name);
      expect(marks(next.json), kept, reason: name);
    });
  });

  group('a name only a newer version knows', () {
    Map<String, Object?> file(Map<String, Object?> more) => {
      'source': {
        'kind': 'file',
        'format': 'csv',
        'file': {'hash': 'h'},
        ...more,
      },
    };
    final visuals = <String, Map<String, Object?>>{
      'source': {
        'source': {'kind': 'web', 'url': 1},
      },
      'format': file({'format': 'xlsx'}),
      'delimiter': file({'delimiter': '|'}),
      'field type': {
        'fields': [
          {'id': 'a', 'name': 'A', 'type': 'money'},
        ],
      },
      'kind': {
        'chart': {'kind': 'radar'},
      },
      'mode': {
        'chart': {'mode': 'percent'},
      },
      'bucket': {
        'chart': {'bucket': 'year'},
      },
      'aggregation': {
        'chart': {
          'measures': [
            {'id': 'm', 'aggregation': 'variance'},
          ],
        },
      },
      'direction': {
        'chart': {
          'sort': {'direction': 'random'},
        },
      },
      'marks': {
        'chart': {
          'marks': ['dot'],
        },
      },
    };
    visuals.forEach((name, more) {
      test('$name: the data stays and takes no edit', () {
        final json = {'v': 1, ...more};
        final data = visualOf(json);
        expect(data.isNewer, isTrue);
        expect(jsonEncode(_visual.encode(data)), jsonEncode(json));
        final edited = [
          VisualCommands.setTitle(data, 'x'),
          VisualCommands.setKind(data, ChartKind.pie),
          VisualCommands.setUnit(data, 'a', 'x'),
          VisualCommands.pickSource(data, SheetRef(box: 'b', sheet: 's'), const [], const []),
        ];
        expect(edited, everyElement(same(data)));
        expect(ReportChange.of(data, visualOf({'v': 1})), isNull);
      });
    });

    test('in a slicer: the same', () {
      for (final more in <Map<String, Object?>>[
        {
          'source': {'kind': 'web'},
        },
        {
          'field': {'name': 'A', 'type': 'money'},
        },
        {
          'pick': {'mode': 'like', 'values': 3},
        },
      ]) {
        final data = slicerOf({'v': 1, ...more});
        expect(data.isNewer, isTrue, reason: '$more');
        expect(data.filter, isNull);
        expect(data.json, {'v': 1, ...more});
        expect(SlicerCommands.setTitle(data, 'x'), same(data));
        expect(SlicerCommands.pickNone(data), same(data));
      }
    });
  });

  test('data that is no Visual or Slicer is unreadable', () {
    for (final json in <Object?>[
      null,
      [1],
      {'v': 2},
      {'v': 1, 'title': 3},
      {'v': 1, 'source': 'sheet'},
      {
        'v': 1,
        'source': {'box': 'b'},
      },
      {
        'v': 1,
        'source': {'kind': 'sheet', 'sheet': 's'},
      },
      {
        'v': 1,
        'source': {
          'kind': 'sheet',
          'box': 'b',
          'sheet': 's',
          'range': {'top': 5, 'left': 0, 'bottom': 4, 'right': 0},
        },
      },
      {
        'v': 1,
        'source': {
          'kind': 'file',
          'format': 'csv',
          'file': {'name': 'x'},
        },
      },
      {'v': 1, 'fields': {}},
      {
        'v': 1,
        'fields': [
          {'id': 'a', 'type': 'text'},
        ],
      },
      {
        'v': 1,
        'fields': [
          {'id': 'a', 'name': 'A', 'type': 'text'},
          {'id': 'a', 'name': 'B', 'type': 'text'},
        ],
      },
      {'v': 1, 'chart': 1},
      {
        'v': 1,
        'chart': {
          'top': {'n': 0, 'measure': 'm'},
        },
      },
      {
        'v': 1,
        'chart': {
          'bins': [1, 'x'],
        },
      },
      {
        'v': 1,
        'chart': {
          'bins': [double.infinity],
        },
      },
    ]) {
      expect(() => _visual.decode(json, 1), _unreadable, reason: '$json');
    }
    for (final json in <Object?>[
      {'v': 0},
      {
        'v': 1,
        'source': {'kind': 'file'},
      },
      {
        'v': 1,
        'field': {'type': 'text'},
      },
      {
        'v': 1,
        'pick': {'mode': 'values'},
      },
      {
        'v': 1,
        'pick': {
          'mode': 'values',
          'values': [<String>[]],
        },
      },
    ]) {
      expect(() => _slicer.decode(json, 1), _unreadable, reason: '$json');
    }
    var deep = <String, Object?>{};
    for (var i = 0; i < 200; i++) {
      deep = {'a': deep};
    }
    expect(() => _visual.decode({'v': 1, 'x': deep}, 1), _unreadable);
  });

  group('the size of a box', () {
    /// Data of [bytes] bytes as JSON.
    Map<String, Object?> sized(int bytes) {
      final json = {'v': 1, 'pad': 'é"\n\u0001😀'};
      final rest = bytes - utf8.encode(jsonEncode(json)).length;
      return {'v': 1, 'pad': 'é"\n\u0001😀${'x' * rest}'};
    }

    test('is its bytes as JSON: at the cap it is read, over it not', () {
      expect(utf8.encode(jsonEncode(sized(reportBoxBytes))).length, reportBoxBytes);
      expect(visualOf(sized(reportBoxBytes)).isNewer, isFalse);
      expect(() => _visual.decode(sized(reportBoxBytes + 1), 1), _unreadable);
      expect(() => _slicer.decode(sized(reportBoxBytes + 1), 1), _unreadable);
    });

    test('over the cap nothing more is looked at', () {
      final list = _CountedList(List.filled(1000000, 'text'));
      expect(() => _visual.decode({'v': 1, 'x': list}, 1), _unreadable);
      expect(list.reads, lessThan(20000));
    });

    test('does not count an embedded file, and only that', () {
      final data = 'A' * (4 * 100000);
      Map<String, Object?> json(String key) => {
        'v': 1,
        'source': {
          'kind': 'file',
          'format': 'csv',
          'file': {'hash': 'h', key: data},
        },
      };
      expect(visualOf(json('data')).file!.file['data'], data);
      expect(() => _visual.decode(json('name'), 1), _unreadable);
      expect(() => _visual.decode({'v': 1, 'data': data}, 1), _unreadable);
    });

    test('an edit over the cap is refused with its reason, and nothing changes', () {
      final before = visualOf(visualJson());
      final change = ReportChange.of(before, VisualCommands.setTitle(before, 'x' * reportBoxBytes))!;
      expect(change.refusal, contains('64 KB'));
      expect(change.data, same(before));
      expect(change.undo, isNull);
      final slicer = slicerOf(slicerJson());
      final many = SlicerCommands.pickValues(slicer, [for (var i = 0; i < 20000; i++) 'value $i']);
      expect(ReportChange.of(slicer, many)!.refusal, contains('64 KB'));
      expect(ReportChange.of(before, VisualCommands.setTitle(before, 'fits'))!.refusal, isNull);
    });
  });

  test('folderFiles: the file in the folder, also of a chart from a newer version', () {
    Map<String, Object?> json(String format, Map<String, Object?> file) => {
      'v': 1,
      'source': {
        'kind': 'file',
        'format': format,
        'file': {'hash': 'h', ...file},
      },
    };
    expect(_visual.folderFiles(visualOf(json('csv', {'file': 'h.csv'}))), ['h.csv']);
    expect(_visual.folderFiles(visualOf(json('xlsx', {'file': 'h.xlsx'}))), ['h.xlsx']);
    expect(_visual.folderFiles(visualOf(json('csv', {'data': 'QQ=='}))), isEmpty);
    expect(_visual.folderFiles(visualOf(visualJson())), isEmpty);
    expect(_visual.permissions, {const BoxPermission('attachments')});
  });

  test('merge: equal data, or data one side left alone, is no conflict; all else is', () {
    final base = visualOf(visualJson());
    final mine = VisualCommands.setTitle(base, 'Mine'), theirs = VisualCommands.setUnit(base, 'f2', 't');
    VisualData? merged(VisualData base, VisualData mine, VisualData theirs) =>
        switch (_visual.merge(base, mine, theirs)) {
          Merged(:final data) => data,
          Conflicted() => null,
        };
    expect(merged(base, mine, VisualCommands.setTitle(base, 'Mine')), mine);
    expect(merged(base, visualOf(visualJson()), theirs), theirs);
    expect(merged(base, mine, visualOf(visualJson())), mine);
    expect(merged(base, mine, theirs), isNull);
    final slicer = slicerOf(slicerJson());
    expect(
      _slicer.merge(slicer, SlicerCommands.pickNone(slicer), SlicerCommands.setTitle(slicer, 'x')),
      isA<Conflicted<SlicerData>>(),
    );
    expect(_slicer.merge(slicer, slicer, SlicerCommands.pickNone(slicer)), isA<Merged<SlicerData>>());
  });

  test('same source: box, sheet, range and header, or the hash of the file', () {
    final sheet = SheetRef(box: 'b', sheet: 's', header: true);
    expect(sameSource(sheet, SheetRef(box: 'b', sheet: 's', header: true)), isTrue);
    expect(sameSource(sheet, SheetRef(box: 'c', sheet: 's', header: true)), isFalse);
    expect(sameSource(sheet, SheetRef(box: 'b', sheet: 't', header: true)), isFalse);
    expect(sameSource(sheet, SheetRef(box: 'b', sheet: 's')), isFalse);
    const area = (top: 0, left: 0, bottom: 1, right: 1);
    expect(sameSource(sheet, SheetRef(box: 'b', sheet: 's', header: true, range: area)), isFalse);
    final file = FileRef(file: const {'hash': 'h', 'name': 'a.csv'}, isCsv: true, delimiter: ';');
    expect(sameSource(FileHashRef('h'), file), isTrue);
    expect(sameSource(FileHashRef('i'), file), isFalse);
    expect(sameSource(sheet, file), isFalse);
    expect(sameSource(null, null), isFalse);
  });
}

final class _CountedList extends ListBase<Object?> {
  _CountedList(this._items);

  final List<Object?> _items;
  int reads = 0;

  @override
  int get length => _items.length;

  @override
  set length(int value) => throw UnsupportedError('Read only.');

  @override
  Object? operator [](int index) {
    reads++;
    return _items[index];
  }

  @override
  void operator []=(int index, Object? value) => throw UnsupportedError('Read only.');
}
