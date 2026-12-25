// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';

import 'report_test_support.dart';

void main() {
  test('records become rows, keys columns, in the order they appear', () async {
    final table = await json('\uFEFF [ {"a": 1, "b": "x"} , {"c": true, "a": null}, {}, {"b": false} ] \n');
    expect(namesOf(table), ['a', 'b', 'c']);
    expect(cellsOf(table), [
      [1.0, 'x', null],
      [null, null, true],
      [null, null, null],
      [null, false, null],
    ]);
    expect(table.isUntyped, isFalse);
    expect((await json('[]')).rowCount, 0);
  });

  test('text has its escapes read', () async {
    final table = await json(r'[{"a":"\"\\\/\b\f\n\r\t\u00e9\ud83d\uDE00 ü","\u0062":"é"}]');
    expect(namesOf(table), ['a', 'b']);
    expect(cellsOf(table).single, ['"\\/\b\f\n\r\té\u{1F600} ü', 'é']);
  });

  test('numbers are read, and never changed without a word', () async {
    final table = await json(
      '[{"a":-1.5e2,"b":-0,"c":9007199254740991,"d":9007199254740993,"e":-12345678901234567890,"f":1e999,"g":0.1}]',
    );
    final row = cellsOf(table).single;
    expect(row, [
      -150.0,
      0.0,
      9007199254740991.0,
      '9007199254740993',
      '-12345678901234567890',
      const DataFault('range'),
      0.1,
    ]);
    expect((row[1]! as double).isNegative, isFalse);
    expect(await inferTypes(await json('[{"id":9007199254740993},{"id":1}]')), [text]);
  });

  test('a repeated key is refused, however it is written', () async {
    await expectLater(
      json('[{"a":1},\n{"a":1,"b":2,"a":3}]'),
      refuses(NoteCode.badFile, 'Line 2: “a” appears twice in one record.'),
    );
    await expectLater(json(r'[{"a":1,"\u0061":1}]'), refuses(NoteCode.badFile, contains('twice')));
    expect((await json('[{"a":1},{"a":2}]')).rowCount, 2);
  });

  test('anything but a list of flat records is refused', () async {
    const refusals = {
      '': 'Line 1: the file must be a list of records, [{…}, {…}].',
      '{"a":1}': 'Line 1: the file must be a list of records, [{…}, {…}].',
      '[1]': 'Line 1: the list must hold records, {…}, and nothing else.',
      '[\n[{"a":1}]]': 'Line 2: the list must hold records, {…}, and nothing else.',
      '[{"a":1},]': 'Line 1: the list must hold records, {…}, and nothing else.',
      '[{"a":\n{"b":1}}]': 'Line 2: “a” holds a list or a record. Only flat records can be read.',
      '[{"a":[]}]': 'Line 1: “a” holds a list or a record. Only flat records can be read.',
      '[{"a":1}]x': 'Line 1: there is text behind the list.',
      '[{"a":1}][{"a":2}]': 'Line 1: there is text behind the list.',
      '[{"a":1}': 'Line 1: a comma or ] is missing.',
      '[{"a":1 "b":2}]': 'Line 1: a comma or } is missing.',
      '[{"a":1,}]': 'Line 1: a key in quotation marks is missing.',
      '[{a:1}]': 'Line 1: a key in quotation marks is missing.',
      '[{"a" 1}]': 'Line 1: a colon is missing.',
      '[{"a": "x}]': 'Line 1: a quotation mark is opened and never closed.',
      '[{"a": "x\ny"}]': 'Line 1: a line break or control character stands inside quotation marks.',
      r'[{"a": "\x"}]': 'Line 1: a backslash starts nothing that JSON knows.',
      r'[{"a": "\u12G4"}]': 'Line 1: a backslash starts nothing that JSON knows.',
      r'[{"a": "\u12': 'Line 1: a backslash starts nothing that JSON knows.',
      r'[{"a": "\': 'Line 1: a backslash starts nothing that JSON knows.',
    };
    for (final MapEntry(key: content, value: sentence) in refusals.entries) {
      await expectLater(json(content), refuses(NoteCode.badFile, sentence), reason: content);
    }
  });

  test('numbers and words that JSON doesn\'t know are refused', () async {
    for (final word in [
      'NaN',
      'Infinity',
      '-Infinity',
      '01',
      '+1',
      '.5',
      '1.',
      '1e',
      '0x1',
      'True',
      'nul',
      '-',
      "'x'",
      '',
    ]) {
      await expectLater(
        json('[{"a":$word}]'),
        refuses(NoteCode.badFile, 'Line 1: “a” has no value that JSON knows.'),
        reason: word,
      );
    }
  });

  test('half a character is refused', () async {
    for (final half in [r'\ud83d', r'\ude00', r'\ud83dx', r'\ud83d\ud83d', r'\ude00\ud83d']) {
      await expectLater(
        json('[{"a":"$half"}]'),
        refuses(NoteCode.badFile, r'Line 1: the text has half a character (\uD800 to \uDFFF).'),
        reason: half,
      );
    }
    final raw = Uint8List.fromList([...'[{"a":"'.codeUnits, 0xED, 0xA0, 0xBD, ...'"}]'.codeUnits]);
    await expectLater(JsonTable.parse(raw), refuses(NoteCode.badFile, contains('UTF-8')));
  });

  group('caps', () {
    const small = ReportLimits(rows: 3, fields: 4, cells: 8);

    test('each is refused in a sentence', () async {
      await expectLater(json('[{},{},{},{}]', limits: small), refuses(NoteCode.tooLarge, contains('3 rows')));
      await expectLater(
        json('[{"a":1,"b":1,"c":1,"d":1,"e":1}]', limits: small),
        refuses(NoteCode.tooLarge, contains('4 columns')),
      );
      await expectLater(
        json('[{"a":1,"b":1,"c":1},{},{}]', limits: small),
        refuses(NoteCode.tooLarge, contains('8 cells')),
      );
      await expectLater(
        json('[{},{},{"a":1,"b":1,"c":1}]', limits: small),
        refuses(NoteCode.tooLarge, contains('8 cells')),
      );
      expect((await json('[{"a":1,"b":1,"c":1,"d":1},{}]', limits: small)).rowCount, 2);
    });

    test('the file is refused before a byte of it is read', () async {
      final token = RunToken();
      await expectLater(
        JsonTable.parse(Uint8List(20 * ReportLimits.megabyte + 1), token: token),
        refuses(NoteCode.tooLarge, 'The file is larger than 20 MB.'),
      );
      expect(token.work, 0);
    });

    test('millions of nested lists are refused at the first', () async {
      const depth = 10 * ReportLimits.megabyte;
      final bytes = Uint8List(depth)..fillRange(0, depth, 0x5B);
      await expectLater(JsonTable.parse(bytes), refuses(NoteCode.badFile, contains('must hold records')));
      bytes.setAll(0, '[{"a":'.codeUnits);
      await expectLater(JsonTable.parse(bytes), refuses(NoteCode.badFile, contains('flat records')));
    });

    test('a number of megabytes is refused', () async {
      final bytes = Uint8List(20 * ReportLimits.megabyte)..fillRange(0, 20 * ReportLimits.megabyte, 0x31);
      bytes.setAll(0, '[{"a":'.codeUnits);
      await expectLater(
        JsonTable.parse(bytes),
        refuses(NoteCode.badFile, 'Line 1: “a” has a number that is too long.'),
      );
    });

    test('a long key is cut in a sentence, between characters', () async {
      final key = '\u{1F600}' * 100;
      await expectLater(
        json('[{"$key":1,"$key":1}]'),
        refuses(NoteCode.badFile, 'Line 1: “${'\u{1F600}' * 40}…” appears twice in one record.'),
      );
    });
  });

  test('a cancelled run gives nothing, and stops at its next pause', () async {
    final bytes = bytesOf('[${'{"a":1},' * 99999}{"a":1}]');
    final whole = RunToken();
    expect((await JsonTable.parse(bytes, token: whole))!.rowCount, 100000);
    expect(whole.work, bytes.length);
    expect(whole.pauses, bytes.length ~/ ReportLimits.bytesPerSlice);

    final token = RunToken();
    final run = JsonTable.parse(bytes, token: token);
    token.cancel();
    expect(await run, isNull);
    expect(token.pauses, 1);
    expect(token.work, lessThan(ReportLimits.bytesPerSlice + 100));

    final early = RunToken()..cancel();
    expect(await JsonTable.parse(bytes, token: early), isNull);
    expect(early.work, 0);
  });
}
