// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A CSV as a collection: what each value becomes, the way back from Noted's own
// export, the caps, and hostile files.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/import/collection_import.dart';
import 'package:noted/src/import/converted_box.dart';
import 'package:noted/src/import/csv_delimiter.dart';
import 'package:noted_box_collection/collection_model.dart';

ConvertedBox _import(
  String text, {
  String name = 'a.csv',
  CsvDelimiter? delimiter,
  CollectionLimits caps = const CollectionLimits(),
}) => convertToCollectionNow(name, utf8.encode(text), delimiter: delimiter, caps: caps);

CollectionData _data(ConvertedBox made) {
  expect(made.error, isNull);
  return switch (decodeCollectionFile(made.file!.bytes)) {
    CollectionFileOk(:final data) => data,
    CollectionFileRefused(:final reason) => throw StateError(reason),
  };
}

/// The values of [data]'s records in the order of its fields, blank ones null.
List<List<Object?>> _values(CollectionData data) => [
  for (final record in data.records) [for (final field in data.fields) record.values[field.id]],
];

CollectionData _read(Object? json) => const CollectionCodec().decode(json, const CollectionCodec().dataVersion);

void main() {
  test('the first row has the names, and a column gets the type all its values read as', () {
    final made = _import(
      'Tool,Watts,Bought,Lent,Manual,Notes\r\n'
      'Saw,650,2024-03-02,Yes,https://example.com,"two\r\nlines, ""quoted"""\r\n'
      'Drill,,2025-11-20,No,,\r\n',
    );
    final data = _data(made);
    expect(made.file!.name, 'a.noted-collection.json');
    expect(made.report, isEmpty);
    expect(data.fields.map((field) => (field.name, field.type)), [
      ('Tool', CollectionFieldType.text),
      ('Watts', CollectionFieldType.number),
      ('Bought', CollectionFieldType.date),
      ('Lent', CollectionFieldType.checkbox),
      ('Manual', CollectionFieldType.url),
      ('Notes', CollectionFieldType.longText),
    ]);
    expect(_values(data), [
      ['Saw', 650, '2024-03-02', true, 'https://example.com', 'two\nlines, "quoted"'],
      ['Drill', null, '2025-11-20', false, null, null],
    ]);
    expect(data.views.single.kind, CollectionViewKind.table);
  });

  test('a value that doesn\'t fit keeps the whole column as text, so nothing is lost', () {
    final data = _data(_import('Size,Code,Day\n12,007,2024-01-02\nabout 9,12,3/4/24\n'));
    expect(data.fields.map((field) => field.type), everyElement(CollectionFieldType.text));
    expect(_values(data), [
      ['12', '007', '2024-01-02'],
      ['about 9', '12', '3/4/24'],
    ]);
  });

  test('Noted\'s own CSV comes back: values, guards, line breaks, quotes, and units in the names', () {
    final before = _read({
      'v': 1,
      'fields': [
        {'id': 'a', 'name': 'Name', 'type': 'text'},
        {'id': 'b', 'name': 'Power', 'type': 'number', 'unit': 'W'},
        {'id': 'c', 'name': 'Notes', 'type': 'longText'},
        {'id': 'd', 'name': 'Bought', 'type': 'date'},
        {'id': 'e', 'name': 'Lent', 'type': 'checkbox'},
        {'id': 'f', 'name': 'Manual', 'type': 'url'},
        {'id': 'g', 'name': '=Odd', 'type': 'text'},
      ],
      'records': [
        {
          'id': 'r1',
          'made': '2026-01-01T00:00:00Z',
          'values': {
            'a': '=SUM(A1)', 'b': -5.5, 'c': 'one, "two"\nthree; four\t', 'd': '2026-12-24', //
            'e': true, 'f': 'https://example.com', 'g': "'quoted",
          },
        },
        {
          'id': 'r2',
          'made': '2026-01-01T00:00:00Z',
          'values': {'a': '-12', 'b': 1200, 'c': '@here', 'd': '1999-01-01', 'e': false, 'g': '+1'},
        },
      ],
      'views': [
        {'id': 'v', 'name': 'Table', 'kind': 'table'},
      ],
    });
    final file = collectionToCsv(before);
    final made = convertToCollectionNow('a.csv', file.bytes);
    final after = _data(made);
    expect(file.notice, isNull);
    expect(made.report, isEmpty);
    expect(after.fields.map((field) => field.name), ['Name', 'Power (W)', 'Notes', 'Bought', 'Lent', 'Manual', '=Odd']);
    expect(after.fields.map((field) => field.type), before.fields.map((field) => field.type));
    expect(_values(after), _values(before));
    expect(utf8.decode(collectionToCsv(after).bytes), utf8.decode(file.bytes));
  });

  test('the delimiter is the likeliest one, or the one that was chosen', () {
    expect(_data(_import('a;b\n1;2\n')).fields, hasLength(2));
    expect(_data(_import('a\tb\n1\t2\n', name: 'a.tsv')).fields, hasLength(2));
    expect(_data(_import('a;b\n1,5;2\n', delimiter: CsvDelimiter.comma)).fields.first.name, 'a;b');
  });

  test('what the rows had that the box doesn\'t is said', () {
    final made = _import('${'n' * 120},b\n1,2\n,\n\n3,4\n');
    expect(_data(made).records, hasLength(2));
    expect(made.report, [startsWith('1 column name was cut to 100 characters'), '2 blank rows were left out.']);
  });

  test('empty lines before the names are skipped; rows wider than the names get columns', () {
    final data = _data(_import('\n\nName\nSaw,650\n'));
    expect(data.fields.map((field) => field.name), ['Name', 'Column 2']);
    expect(_values(data), [
      ['Saw', 650],
    ]);
  });

  test('only a heading makes the fields and no records', () {
    final data = _data(_import('Name,Power'));
    expect((data.fields.length, data.records.length), (2, 0));
  });

  test('a file without any text has nothing to import', () {
    for (final text in ['', '\ufeff', '\n\n\r\n', ',,\n,,\n', '""']) {
      final made = _import(text);
      expect((made.file, made.error), (null, 'has nothing to import'), reason: jsonEncode(text));
    }
  });

  // Read as the other CSV imports read it (0191): accents are kept, and said.
  test('a file that isn\'t UTF-8 is read as Western European, and says so', () {
    final made = convertToCollectionNow(
      'a.csv',
      Uint8List.fromList([...ascii.encode('Name,Place\nCaf'), 0xE9, ...ascii.encode(',Li'), 0xE8, ...ascii.encode('ge\n')]),
    );
    expect(_values(_data(made)), [
      ['Caf\u00e9', 'Li\u00e8ge'],
    ]);
    expect(made.report, isEmpty);
    expect(made.notice, '"a.csv" isn\'t UTF-8: read as Western European. Check the accents.');
    final binary = convertToCollectionNow('a.csv', Uint8List.fromList([for (var i = 0; i < 5000; i++) (i * 7919) % 256]));
    expect((binary.file == null) != (binary.error == null), isTrue);
  });

  test('a UTF-16 file is read as that', () {
    const text = 'Name,Place\nCaf\u00e9,Li\u00e8ge\n';
    final made = convertToCollectionNow(
      'a.csv',
      Uint8List.fromList([0xFF, 0xFE, for (final c in text.codeUnits) ...[c & 0xFF, c >> 8]]),
    );
    expect(_values(_data(made)), [
      ['Caf\u00e9', 'Li\u00e8ge'],
    ]);
    expect(made.notice, isNull);
  });
  test('a file over a cap makes no file, and names the limit', () {
    const caps = CollectionLimits(records: 2, fields: 3, textLength: 10, encodedBytes: 1000);
    for (final (text, error) in [
      ('a\n1\n2\n3\n', 'has more than 2 records. A Collection box holds 2 records'),
      ('a,b,c,d\n', 'has more than 3 columns. A Collection box holds 3 fields'),
      ('a\n1,2,3,4\n', 'has more than 3 columns. A Collection box holds 3 fields'),
      ('a\n1,,,,,,,2\n', 'has more than 3 columns. A Collection box holds 3 fields'),
      ('a\n${'x' * 11}\n', startsWith('has a longer text in record 1, "a". ')),
    ]) {
      final made = _import(text, caps: caps);
      expect(made.file, isNull, reason: text);
      expect(made.report, isEmpty, reason: text);
      expect(made.error, error, reason: text);
      expect(made.error, isNot(endsWith('.')));
    }
    final large = _import('a\n${'x' * 90}\n${'y' * 90}\n', caps: const CollectionLimits(encodedBytes: 200));
    expect(large.error, startsWith('has too much data. '));
  });

  test('blank fields past the names are no columns', () {
    final data = _data(_import('a,b\n1,2${',' * 200}\n'));
    expect((data.fields.length, data.records.length), (2, 1));
  });

  test('a quote that is never closed is reported with its line', () {
    String note(int line) => 'A quote on line $line is never closed, so everything after it is in one value.';
    for (final end in ['\n', '\r\n', '\r']) {
      final open = _import(['Name,Note', 'Saw,"two', 'lines"', 'Drill,"never', 'Lamp,x', ''].join(end));
      expect(open.report, [note(4)], reason: '${end.codeUnits}');
      expect(_data(open).records, hasLength(2));
    }
    expect(_import('"Name,Qty\nSaw,1\n').report, contains(note(1)));
    // Closed, doubled or in the middle of a value: nothing to say.
    expect(_import('Name,Note\nSaw,"a ""b"""\nDrill,5" bit\n').report, isEmpty);
  });

  test('a file of delimiters, quotes or line breaks is read once, without a pile of fields', () {
    final size = 4 * 1024 * 1024;
    final watch = Stopwatch()..start();
    expect(_import('a\n${',' * size}', delimiter: CsvDelimiter.comma).error, isNull);
    expect(_import(',' * size, delimiter: CsvDelimiter.comma).error, 'has nothing to import');
    expect(_import('a\n${'\n' * size}', delimiter: CsvDelimiter.comma).report, hasLength(1));
    final open = _import('"${'a,\n' * (size ~/ 3)}', delimiter: CsvDelimiter.comma);
    expect(open.report, hasLength(2));
    expect(open.report.first, 'A quote on line 1 is never closed, so everything after it is in one value.');
    expect(open.report.last, startsWith('1 column name was cut'));
    expect(open.file!.bytes.length, lessThan(2000));
    expect(watch.elapsed, lessThan(const Duration(seconds: 30)));
  });

  test('the isolate gives the same', () async {
    final bytes = utf8.encode('Name,Power\nSaw,650\n\nDrill,800\n');
    final there = await convertToCollection('a.csv', bytes), here = convertToCollectionNow('a.csv', bytes);
    expect(_values(_data(there)), _values(_data(here)));
    expect(there.report, ['1 blank row was left out.']);
    expect(there.file!.name, here.file!.name);
  });
}
