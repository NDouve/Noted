// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_box_collection/src/ui/collection_editor.dart';
import 'package:noted_core/noted_core.dart' show flowCsvUnguard;

import 'model_test_support.dart';

/// The fields of a CSV text, read the plain way.
List<List<String>> csvRows(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  var at = 0;
  while (at < text.length) {
    final field = StringBuffer();
    if (text[at] == '"') {
      at++;
      while (text[at] != '"' || (at + 1 < text.length && text[at + 1] == '"')) {
        if (text[at] == '"') at++;
        field.write(text[at++]);
      }
      at++;
    } else {
      while (text[at] != ',' && text[at] != '\r') {
        field.write(text[at++]);
      }
    }
    row.add('$field');
    if (text[at] == ',') {
      at++;
      continue;
    }
    expect(text.substring(at, at + 2), '\r\n');
    at += 2;
    rows.add(row);
    row = [];
  }
  return rows;
}

final CollectionData sample = box({
  'r1': {
    'text': '=SUM(A1)', 'longText': 'a,"b"\r\nc', 'number': -5.5, 'date': '2026-12-24', 'checkbox': true, //
    'choice': 'saw', 'choices': ['lamp', 'saw'], 'url': 'example.com', 'page': {'page': pageA, 'title': 'Home'},
  },
  'r2': {
    'number': {'text': '-about 12'},
    'date': {'odd': 1},
    'checkbox': false,
  },
  'r3': {},
});

CollectionData built(List<List<String>> rows, {CollectionLimits limits = const CollectionLimits()}) {
  final builder = CollectionBuilder(limits: limits, clock: () => now);
  rows.every(builder.addRow);
  return (builder.finish() as CollectionBuilt).data;
}

void main() {
  test('readTable: plain values in saved order, kept texts marked', () {
    final table = readTable(sample)!;
    expect(table.columns.map((column) => (column.id, column.type)), [
      for (final type in CollectionFieldType.values) (type.name, type),
    ]);
    expect(table.columns[2].unit, 'W');
    expect(table.rowAt(0).map((cell) => cell.value), [
      '=SUM(A1)', 'a,"b"\r\nc', -5.5, '2026-12-24', true, 'Saw', ['Lamp', 'Saw'], 'example.com', 'Home', //
    ]);
    final second = table.rowAt(1);
    expect((second[2].value, second[2].isKept), ('-about 12', true));
    expect((second[3].value, second[3].isUnreadable), (null, true));
    expect(table.rowAt(2).map((cell) => cell.value), everyElement(isNull));
    expect(table.idAt(2), 'r3');
  });

  test('readTable with a view: its records and fields, in its order', () {
    final data = box(
      {
        for (final (i, date) in ['2026-12-30', '2026-12-25', '2027-02-01'].indexed)
          'r$i': {'date': date, 'text': 't$i'},
      },
      view: {
        'fields': [
          {'id': 'date'},
          {'id': 'number', 'hidden': true},
        ],
        'sort': [
          {'field': 'date'},
        ],
        'filter': {
          'rules': [
            {'field': 'date', 'op': 'nextDays', 'value': 7},
          ],
        },
      },
    );
    final table = readTable(data, viewId: 'v', today: DateTime(2026, 12, 24))!;
    expect([for (var i = 0; i < table.length; i++) table.idAt(i)], ['r1', 'r0']);
    expect(table.columns.first.id, 'date');
    expect(table.columns.map((column) => column.id), isNot(contains('number')));
    expect(readTable(data, viewId: 'gone'), isNull);
  });

  for (final (kind, order) in [
    ('cards', ['r3', 'r4', 'r1', 'r2']),
    // Only cards show their groups.
    ('table', ['r4', 'r3', 'r2', 'r1']),
  ]) {
    test('readTable with a grouped and sorted view of $kind: the order the box shows', () {
      final data = box(
        {
          'r1': {'choice': 'lamp', 'number': 1},
          'r2': {'number': 2},
          'r3': {'choice': 'saw', 'number': 3},
          'r4': {'choice': 'lamp', 'number': 4},
        },
        view: {
          'kind': kind,
          'group': 'choice',
          'sort': [
            {'field': 'number', 'desc': true},
          ],
        },
      );
      final table = readTable(data, viewId: 'v')!;
      expect([for (var i = 0; i < table.length; i++) table.idAt(i)], order);
      final editor = CollectionEditor(module: CollectionModule(), boxId: 'b', data: data);
      addTearDown(editor.dispose);
      expect(editor.records, order);
    });
  }

  test('the snapshot: a line of headings, then a line a record', () {
    expect(collectionSnapshotOf(codec.create()), '');
    final lines = collectionSnapshotOf(sample).split('\n');
    expect(lines, hasLength(4));
    expect(lines.first, startsWith('The text\tThe longText\tThe number (W)\t'));
    expect(lines[1], '=SUM(A1)\ta,"b" c\t-5.5\t2026-12-24\tYes\tSaw\tLamp; Saw\texample.com\tHome');
    expect(lines[2], '\t\t-about 12\t?\tNo\t\t\t\t');
    final long = collectionSnapshotOf(
      box({
        'r': {'text': 'x' * 201},
        's': {'text': 'y' * 200},
      }),
    ).split('\n');
    expect(long[1].split('\t').first, '${'x' * 200}…');
    expect(long[2].split('\t').first, 'y' * 200);
  });

  test('the snapshot stays within its size and says how many are left out', () {
    CollectionData of(int count) => box({
      for (var i = 0; i < count; i++) 'r$i': {'text': 'é' * 150},
    });
    final text = collectionSnapshotOf(of(300));
    expect(utf8.encode(text).length, inInclusiveRange(32 * 1024 - 400, 32 * 1024));
    final lines = text.split('\n');
    expect(lines.last, '… ${300 - (lines.length - 2)} more records');
    final fit = lines.length - 2;
    expect(collectionSnapshotOf(of(fit)), isNot(contains('…')));
    expect(collectionSnapshotOf(of(fit + 1)), endsWith('\n… 1 more record'));
  });

  test('CSV: every record and field, quoted, guarded, with the unit in the heading', () {
    final file = collectionToCsv(sample);
    expect(file.bytes.take(3), [0xef, 0xbb, 0xbf]);
    final text = utf8.decode(file.bytes);
    final rows = csvRows(text.startsWith('\ufeff') ? text.substring(1) : text);
    expect(rows.first[2], 'The number (W)');
    expect(rows[1], [
      "'=SUM(A1)", 'a,"b"\r\nc', '-5.5', '2026-12-24', 'Yes', 'Saw', 'Lamp; Saw', 'example.com', 'noted:page/$pageA', //
    ]);
    expect(rows[2], ['', '', "'-about 12", '', 'No', '', '', '', '']);
    expect(rows[3], everyElement(''));
    expect(file.notice, '1 value from a newer version of Noted left blank.');
    expect(
      collectionToCsv(
        box({
          'r': {'text': 'x'},
        }),
      ).notice,
      isNull,
    );
    // Whatever a view hides or filters.
    final hidden = changed(
      on(changed(on(sample).setHidden('v', 'text', hidden: true)).data)
          .setSort('v', const [CollectionSort('number', descending: true)]),
    ).data;
    expect(collectionToCsv(hidden).bytes, file.bytes);
  });

  test('CSV out and in again gives the same texts and types', () {
    final data = box({
      'r1': {
        'text': '=1',
        'longText': 'a\nb',
        'number': -5,
        'date': '2026-12-24',
        'checkbox': true,
        'choice': 'saw',
        'url': 'a.example',
      },
      'r2': {
        'text': "'twas",
        'longText': 'x',
        'number': 12.5,
        'date': '2024-02-29',
        'checkbox': false,
        'choice': 'lamp',
        'url': 'http://b',
      },
    });
    final rows = csvRows(utf8.decode(collectionToCsv(data).bytes).replaceFirst('\ufeff', ''));
    final again = built(rows);
    expect(again.fields.map((field) => field.type), [
      CollectionFieldType.text, CollectionFieldType.longText, CollectionFieldType.number, CollectionFieldType.date, //
      CollectionFieldType.checkbox,
      CollectionFieldType.text,
      CollectionFieldType.text,
      CollectionFieldType.url,
      CollectionFieldType.text,
    ]);
    for (final (i, record) in data.records.indexed) {
      expect(
        readTable(again)!.rowAt(i).map((cell) => cell.value),
        readTable(data)!.rowAt(i).map((cell) => cell.value),
        reason: record.id,
      );
    }
  });

  group('tab-separated text', () {
    test('quotes, line breaks and tabs as Excel writes them', () {
      expect(parseTabbedText('a\tb\r\nc\t'), [
        ['a', 'b'],
        ['c', ''],
      ]);
      expect(parseTabbedText('"a\tb"\t"c\nd"\n"e ""f"""\n'), [
        ['a\tb', 'c\nd'],
        ['e "f"'],
      ]);
      expect(parseTabbedText('5" nail\t"open'), [
        ['5" nail', '"open'],
      ]);
      expect(parseTabbedText('a\n\nb'), [
        ['a'],
        [''],
        ['b'],
      ]);
    });

    test('a copy is guarded and quoted, in the order asked', () {
      expect(copyValues(sample, ['r2', 'r1'], ['number', 'text']), "'-about 12\t\r\n-5.5\t'=SUM(A1)\r\n");
      final data = box({
        'r': {'text': 'a\tb', 'longText': '"q"'},
      });
      expect(copyValues(data, ['r', 'gone'], ['text', 'longText', 'gone']), '"a\tb"\t"""q"""\r\n');
      expect(parseTabbedText(copyValues(data, ['r'], ['text', 'longText'])), [
        ['a\tb', '"q"'],
      ]);
      expect(flowCsvUnguard("'=x"), '=x');
    });
  });

  group('the builder', () {
    test('names: blanks numbered, repeats counted, more columns than names', () {
      final data = built([
        ['Name', '', 'name', "'=Sum", ' two\nlines '],
        ['a', 'b', 'c', 'd', 'e', '', 'g'],
      ]);
      expect(data.fields.map((field) => field.name), [
        'Name',
        'Column 2',
        'name 2',
        '=Sum',
        'two lines',
        'Column 6',
        'Column 7',
      ]);
      expect(data.records.single.values.values, ['a', 'b', 'c', 'd', 'e', 'g']);
      expect(data.records.single.made, stamp);
      expect(data.views.single.kind, CollectionViewKind.table);
      expect(built([]).fields, isEmpty);
    });

    test('columns at the end with neither a name nor a value are left out', () {
      List<String> names(List<List<String>> rows) => [for (final field in built(rows).fields) field.name];
      expect(
        names([
          ['Name', 'Qty', '', ' ', ''],
          ['Saw', '1', '', '', ''],
        ]),
        ['Name', 'Qty'],
      );
      expect(
        names([
          ['Name', ...List.filled(70, '')],
          ['Saw', ...List.filled(70, '')],
        ]),
        ['Name'],
      );
      // A value in one keeps it, with those before it.
      expect(
        names([
          ['Name', '', '', '', ''],
          ['Saw', '', '', 'x', ''],
          ['Drill'],
        ]),
        ['Name', 'Column 2', 'Column 3', 'Column 4'],
      );
      expect(names([['', '', '']]), isEmpty);
    });

    test('the cap counts the columns that are left', () {
      CollectionBuild build(List<List<String>> rows) {
        final builder = CollectionBuilder();
        rows.every(builder.addRow);
        return builder.finish();
      }

      final most = const CollectionLimits().fields;
      List<String> row(int filled) => [for (var i = 0; i < filled; i++) 'a$i', ...List.filled(500, '')];
      expect((build([row(most), row(most)]) as CollectionBuilt).data.fields, hasLength(most));
      for (final over in [
        [row(most + 1)],
        [row(1), row(most + 1)],
      ]) {
        expect((build(over) as CollectionBuildRefused).reason, CollectionRefusalReason.tooManyFields);
      }
    });

    test('a column has a type only when every filled value reads as one', () {
      CollectionFieldType typeOf(List<String> values) => built([
        ['A', 'B'],
        for (final value in values) [value, 'x'],
      ]).fields.first.type!;
      expect(typeOf(['1', '', '-2.50']), CollectionFieldType.number);
      expect(typeOf(['2026-12-24', '24 Dec 2026']), CollectionFieldType.date);
      expect(typeOf(['yes', 'FALSE']), CollectionFieldType.checkbox);
      expect(typeOf(['a.example', 'https://b.example/x']), CollectionFieldType.url);
      for (final odd in ['+4512345678', '1,250', '007', '1234567890123456', 'x', "'5", '5 W']) {
        expect(typeOf(['1', odd]), CollectionFieldType.text, reason: odd);
      }
      expect(typeOf(['2026-12-24', '1/2/26']), CollectionFieldType.text);
      expect(typeOf(['1', 'yes']), CollectionFieldType.text);
      expect(typeOf(['x', 'a\nb']), CollectionFieldType.longText);
      expect(typeOf(['', '']), CollectionFieldType.text);
    });

    test('texts come over as they are, rows without any left out', () {
      final data = built([
        ['A', 'B'],
        ['', ''],
        ['+45 12', "'=x"],
        [],
        [' a ', ''],
      ]);
      expect(data.records.map((record) => [...record.values.values]), [
        ['+45 12', '=x'],
        [' a '],
      ]);
    });

    test('it says which headings it cut and how many blank rows it left out', () {
      List<String> notes(List<List<String>> rows) {
        final builder = CollectionBuilder();
        rows.forEach(builder.addRow);
        return (builder.finish() as CollectionBuilt).notes;
      }

      final long = 'a' * 100;
      expect(
        notes([
          [long, 'B'],
          ['1', '2'],
        ]),
        isEmpty,
      );
      expect(
        notes([
          ['${long}b'],
          ['1'],
          [''],
        ]),
        ['1 column name was cut to 100 characters: "${long}b".', '1 blank row was left out.'],
      );
      expect(
        notes([
          ['${long}c', "'=${long}d"],
          [],
          ['', ''],
          ['1'],
        ]),
        ['2 column names were cut to 100 characters: "${long}c", "=${long}d".', '2 blank rows were left out.'],
      );
      expect(
        notes([
          ['x' * 200, 'y' * 201],
        ]),
        ['2 column names were cut to 100 characters: "${'x' * 200}", "${'y' * 200}…".'],
      );
    });

    test('it stops at the first record over a cap, and there is no box', () {
      void stops(CollectionLimits limits, List<List<String>> rows, int at, String message) {
        final builder = CollectionBuilder(limits: limits);
        for (final (i, row) in rows.indexed) {
          expect(builder.addRow(row), i < at, reason: 'row $i');
        }
        expect((builder.finish() as CollectionBuildRefused).message, message);
      }

      stops(
        const CollectionLimits(records: 2),
        [
          ['A'],
          ['1'],
          ['2'],
          ['3'],
          ['4'],
        ],
        3,
        'has more than 2 records. A Collection box holds 2 records.',
      );
      stops(
        const CollectionLimits(fields: 2),
        [
          ['A'],
          ['1', '2'],
          ['1', '2', '3'],
        ],
        2,
        'has more than 2 columns. A Collection box holds 2 fields.',
      );
      stops(
        const CollectionLimits(fields: 2),
        [
          ['A', 'B', 'C'],
        ],
        0,
        'has more than 2 columns. A Collection box holds 2 fields.',
      );
      stops(
        const CollectionLimits(textLength: 3),
        [
          ['A'],
          ['abc'],
          ['abcd'],
        ],
        2,
        'has a longer text in record 2, "A". A value holds 3 characters.',
      );
      stops(
        const CollectionLimits(encodedBytes: 500),
        [
          ['A'],
          ['x' * 100],
          ['x' * 200],
          ['x' * 300],
          ['x'],
        ],
        3,
        'has too much data. A Collection box holds 500 bytes of data.',
      );
      // At the cap it is a box; what only the whole shows is refused at the end.
      expect(
        built([
          ['A'],
          ['1'],
          ['2'],
        ], limits: const CollectionLimits(records: 2)).records,
        hasLength(2),
      );
      final builder = CollectionBuilder(limits: const CollectionLimits(encodedBytes: 300));
      expect(
        [
          ['A' * 90],
          ['x'],
          ['y'],
        ].every(builder.addRow),
        isTrue,
      );
      expect((builder.finish() as CollectionBuildRefused).reason, CollectionRefusalReason.tooLarge);
    });
  });

  group('the file', () {
    String refusal(Object? json, {CollectionLimits limits = const CollectionLimits()}) => (decodeCollectionFile(
      utf8.encode(json is String ? json : jsonEncode(json)),
      limits: limits,
    ) as CollectionFileRefused).reason;

    test('it comes back equal, unknown keys included', () {
      final data = decoded(jsonOf(sample)..['later'] = 1);
      expect((decodeCollectionFile(encodeCollectionFile(data)) as CollectionFileOk).data, data);
      expect(isCollectionFileName('Tools.NOTED-COLLECTION.json'), isTrue);
      expect(isCollectionFileName('Tools.json'), isFalse);
    });

    test('what is not one, is newer or can not be read is refused', () {
      const none = 'is not a collection file';
      expect(refusal('{'), none);
      expect(refusal([]), none);
      expect(refusal({'format': 'noted-sheet', 'v': 1}), none);
      expect(refusal({'format': 'noted-collection', 'v': 'x'}), none);
      expect(
        refusal({
          'format': 'noted-collection',
          'v': 2,
          'data': {'v': 2},
        }),
        'was made by a newer version of Noted',
      );
      expect(
        refusal({
          'format': 'noted-collection',
          'v': 1,
          'data': {'v': 1, 'fields': 3},
        }),
        "holds a collection that can't be read",
      );
    });

    test('names a box would not take are refused, and data on a page keeps them', () {
      final saw = {'id': 'a', 'name': 'Saw'};
      Map<String, Object?> json({String field = 'B', String view = 'W', String choice = 'Drill'}) => {
        'v': 1,
        'fields': [
          {
            'id': 'f',
            'name': 'A',
            'type': 'choice',
            'options': [
              saw,
              {'id': 'b', 'name': choice},
            ],
          },
          {'id': 'g', 'name': field, 'type': 'text'},
        ],
        'views': [
          {'id': 'v', 'name': 'Table', 'kind': 'table'},
          {'id': 'w', 'name': view, 'kind': 'table'},
        ],
      };
      expect(decodeCollectionFile(utf8.encode(_file(json()))), isA<CollectionFileOk>());
      for (final (bad, reason) in [
        (json(field: 'a'), 'has two fields called "a"'),
        (json(view: 'TABLE'), 'has two views called "TABLE"'),
        (json(choice: 'saw'), 'has two choices called "saw" in the field "A"'),
        (json(field: 'x\ny'), 'has a line break in the name of a field'),
        (json(view: 'x\u2028y'), 'has a line break in the name of a view'),
        (json(choice: 'x\ry'), 'has a line break in the name of a choice'),
        (json(field: ''), 'has a field without a name'),
        (json(view: '  '), 'has a view without a name'),
        (json(choice: ''), 'has a choice without a name'),
        (json(field: ' x'), 'has a space at an end of the name of a field, " x"'),
        (json(choice: 'x '), 'has a space at an end of the name of a choice, "x "'),
        (json(choice: 'x;y'),'has a choice with a semicolon, "x;y". A semicolon separates choices'),
      ]) {
        expect(refusal(_file(bad)), reason);
        final onPage = decoded(bad);
        expect(changed(on(onPage).addRecord()).data.records, hasLength(1), reason: reason);
      }
      // A choice of one field may have the name of another field's.
      final two = json();
      (two['fields']! as List).add({
        'id': 'h',
        'name': 'C',
        'type': 'choices',
        'options': [saw..['id'] = 'c'],
      });
      expect(decodeCollectionFile(utf8.encode(_file(two))), isA<CollectionFileOk>());
    });

    test('a heading with a next-line character makes a file that is read', () {
      final data = built([
        ['a\u0085b'],
      ]);
      expect(data.fields.single.name, 'a b');
      expect(decodeCollectionFile(encodeCollectionFile(data)), isA<CollectionFileOk>());
    });

    test('its size is checked before it is read, and then every cap', () {
      const limits = CollectionLimits(encodedBytes: 1000);
      expect(refusal('{' * 1257, limits: limits), 'is over a limit. A Collection box holds 1,000 bytes of data.');
      expect(refusal('{' * 1256, limits: limits), 'is not a collection file');
      final file = utf8.decode(encodeCollectionFile(sample));
      String over(CollectionLimits limits) => refusal(file, limits: limits).replaceFirst('is over a limit. ', '');
      expect(over(CollectionLimits(encodedBytes: sample.bytes - 1)), startsWith('A Collection box holds'));
      expect(
        decodeCollectionFile(utf8.encode(file), limits: CollectionLimits(encodedBytes: sample.bytes)),
        isA<CollectionFileOk>(),
      );
      expect(over(const CollectionLimits(records: 2)), 'A Collection box holds 2 records.');
      expect(over(const CollectionLimits(fields: 8)), 'A Collection box holds 8 fields.');
      expect(over(const CollectionLimits(views: 0)), 'A Collection box holds 0 views.');
      expect(over(const CollectionLimits(choices: 2)), 'A field holds 2 choices.');
      expect(over(const CollectionLimits(textLength: 9)), 'A value holds 9 characters.');
      String named(void Function(Map<String, Object?> json) change) {
        final json = jsonOf(sample);
        change(json);
        return refusal({'format': 'noted-collection', 'v': 1, 'data': json});
      }

      Map<String, Object?> first(Map<String, Object?> json, String list, [int at = 0]) =>
          (json[list]! as List)[at] as Map<String, Object?>;
      expect(named((json) => first(json, 'fields')['name'] = 'x' * 101), contains('1 to 100 characters'));
      expect(named((json) => first(json, 'views')['name'] = 'x' * 101), contains('1 to 100 characters'));
      expect(named((json) => first(json, 'fields', 2)['unit'] = 'x' * 13), contains('at most 12 characters'));
      expect(named((json) => first(first(json, 'fields', 5), 'options')['name'] = 'x' * 101), contains('A choice has'));
    });
  });
}

String collectionSnapshotOf(CollectionData data) => codec.snapshotText(data);

String _file(Object? data) => jsonEncode({'format': 'noted-collection', 'v': 1, 'data': data});
