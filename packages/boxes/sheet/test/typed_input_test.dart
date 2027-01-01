// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_box_sheet/src/model/typed_input.dart';

/// A value as a short text: its type's letter and its text.
String? short(CellContent? content) => switch (content) {
  null => null,
  NumberValue(:final text) => 'n $text',
  TextValue(:final value) => 't $value',
  BooleanValue(:final text) => 'b $text',
  DateValue(:final text) => 'd $text',
  FormulaContent(:final source) => 'f $source',
  final other => '$other',
};

void main() {
  test('typed text', () {
    const table = <String, String?>{
      '': null,
      '=A1+1': 'f =A1+1',
      '=': 'f =',
      ' =A1': 't  =A1',
      "'": 't ',
      "'12": 't 12',
      "''twas": "t 'twas",
      'TRUE': 'b TRUE',
      'false': 'b FALSE',
      'yes': 't yes',
      '0': 'n 0',
      '12': 'n 12',
      '-12.5': 'n -12.5',
      '+5': 'n 5',
      '.5': 'n 0.5',
      '-.5': 'n -0.5',
      '12.': 'n 12',
      '0.10': 'n 0.1',
      '1e5': 'n 100000',
      '1E-3': 'n 0.001',
      '1,234': 'n 1234',
      '12,345,678.5': 'n 12345678.5',
      '123456789012345': 'n 123456789012345',
      '0.000123456789012345': 'n 0.000123456789012345',
      // Not surely a number.
      '1234567890123456': 't 1234567890123456',
      '1000000000000000': 't 1000000000000000',
      '0.1234567890123456': 't 0.1234567890123456',
      '007': 't 007',
      '-007': 't -007',
      '00': 't 00',
      '1,23': 't 1,23',
      '12,34,567': 't 12,34,567',
      '1234,567': 't 1234,567',
      ',123': 't ,123',
      '0,123': 't 0,123',
      '1.234,5': 't 1.234,5',
      '1 234': 't 1 234',
      ' 12': 't  12',
      '1e999': 't 1e999',
      '1e-999': 't 1e-999',
      '1e99999': 't 1e99999',
      'NaN': 't NaN',
      'Infinity': 't Infinity',
      '.': 't .',
      '-': 't -',
      'e5': 't e5',
      '0x10': 't 0x10',
      '--1': 't --1',
      // Formats.
      '12%': 'n 0.12',
      '12.5%': 'n 0.125',
      '-7%': 'n -0.07',
      '1,200%': 'n 12',
      '%': 't %',
      '12%%': 't 12%%',
      r'$5': 'n 5',
      r'-$5.25': 'n -5.25',
      '€1,234.5': 'n 1234.5',
      '£.5': 'n 0.5',
      '¥100': 'n 100',
      r'$': r't $',
      r'$-5': r't $-5',
      r'$ 5': r't $ 5',
      r'$5%': r't $5%',
      r'$007': r't $007',
      '5€': 't 5€',
      // Dates.
      '2024-02-29': 'd 2024-02-29',
      '2024-02-29T12:30:00': 'd 2024-02-29T12:30:00',
      '2024-02-29 12:30:00': 'd 2024-02-29T12:30:00',
      '2023-02-29': 't 2023-02-29',
      '1899-12-31': 't 1899-12-31',
      '2024-2-9': 't 2024-2-9',
      '1/2/24': 't 1/2/24',
      '#N/A': 't #N/A',
    };
    table.forEach((text, wanted) => expect(short(readTyped(text).content), wanted, reason: '"$text"'));
  });

  test('the format a text brings', () {
    ({SheetFormatKind? kind, int? decimals, bool grouping, String? currency})? format(String text) {
      final format = readTyped(text).format;
      if (format == null) return null;
      return (kind: format.kind, decimals: format.decimals, grouping: format.grouping, currency: format.currency);
    }

    const percent = SheetFormatKind.percent, currency = SheetFormatKind.currency;
    expect(format('12%'), (kind: percent, decimals: 0, grouping: false, currency: null));
    expect(format('12.345%'), (kind: percent, decimals: 3, grouping: false, currency: null));
    expect(format('€5'), (kind: currency, decimals: 0, grouping: true, currency: '€'));
    expect(format('€5.5'), (kind: currency, decimals: 2, grouping: true, currency: '€'));
    expect(format('1,234'), isNull);
    expect(format('2024-02-29'), isNull);
  });

  test('pasted text', () {
    const table = <String, String?>{
      '': null,
      '12%': 'n 0.12',
      'TRUE': 'b TRUE',
      '-5': 'n -5',
      '=A1': 't =A1',
      "'=A1": 't =A1',
      "'-5": 't -5',
      "'+45": 't +45',
      "''x": "t 'x",
      "'twas": "t 'twas",
      '@me': 't @me',
    };
    table.forEach((text, wanted) => expect(short(readPasted(text).content), wanted, reason: '"$text"'));
  });

  test('a field of an imported file', () {
    const table = <String, String?>{
      '': null,
      '12.5': 'n 12.5',
      '-5': 'n -5',
      '1e+21': 'n 1e+21',
      '123456789012345': 'n 123456789012345',
      '1234567890123456': 't 1234567890123456',
      '007': 't 007',
      '+4512345678': 't +4512345678',
      '1,234': 't 1,234',
      '12%': 't 12%',
      r'$5': r't $5',
      'TRUE': 'b TRUE',
      'true': 't true',
      '2024-02-29': 'd 2024-02-29',
      '1e999': 't 1e999',
      '=A1': 't =A1',
      "'=A1": 't =A1',
      "'twas": "t 'twas",
    };
    table.forEach((text, wanted) => expect(short(readImported(text)), wanted, reason: '"$text"'));
  });

  test('the editor\'s text, typed again, gives the same cell', () {
    final percent = SheetStyle.fromJson({
      'n': {'k': 'percent', 'p': 0},
    });
    for (final (content, style, text) in <(CellContent, SheetStyle?, String)>[
      (const NumberValue(1234.5), null, '1234.5'),
      (const NumberValue(0.125), percent, '12.5%'),
      (const NumberValue(0.07), percent, '7%'),
      (const FormulaContent('=A1'), null, '=A1'),
      (const TextValue('plain'), null, 'plain'),
      (const TextValue('007'), null, '007'),
      (const TextValue('12'), null, "'12"),
      (const TextValue('=A1'), null, "'=A1"),
      (const TextValue("'x"), null, "''x"),
      (const TextValue('true'), null, "'true"),
      (const TextValue('12%'), null, "'12%"),
      (const BooleanValue(true), null, 'TRUE'),
      (DateValue.of(2024, 2, 29, 60)!, null, '2024-02-29T00:01:00'),
    ]) {
      final cell = SheetCell.of(content: content, style: style)!;
      expect(editTextOf(cell), text);
      expect(readTyped(text).content, content, reason: text);
    }
    expect(editTextOf(null), '');
    expect(editTextOf(SheetCell.of(content: const NumberValue(1 / 3), style: percent)), '0.3333333333333333');
  });

  test('a very long text is read at once', () {
    final watch = Stopwatch()..start();
    for (final text in ['1' * 2000000, '1,' * 1000000, '\$${'1' * 2000000}']) {
      expect(readTyped(text).content, isA<TextValue>());
    }
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });
}
