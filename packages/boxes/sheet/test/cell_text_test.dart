// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/sheet_model.dart';

import 'model_test_support.dart';

void main() {
  String shown(CellValue value, Map<String, Object?>? format) =>
      formatValue(value, SheetStyle.fromJson({'n': ?format})?.format);

  test('display formats', () {
    final day = DateValue.of(2024, 2, 29)!, noon = DateValue.of(2024, 2, 29, 43200)!;
    const n = NumberValue.new;
    for (final (value, format, text) in <(CellValue, Map<String, Object?>?, String)>[
      // General.
      (n(12.5), null, '12.5'),
      (n(1234567), null, '1234567'),
      (n(0.1 + 0.2), null, '0.3'),
      (n(1e21), null, '1e+21'),
      (n(1.7976931348623157e308), null, '1.7976931348623157e+308'),
      (const TextValue('x'), {'k': 'number', 'p': 2}, 'x'),
      (const BooleanValue(true), {'k': 'percent'}, 'TRUE'),
      (const ErrorValue(FormulaError.name), {'k': 'date'}, '#NAME?'),
      // Number.
      (n(1234.565), {'k': 'number', 'p': 2}, '1234.57'),
      (n(1234.5), {'k': 'number', 'p': 2, 'g': true}, '1,234.50'),
      (n(-1234567), {'k': 'number', 'p': 0, 'g': true}, '-1,234,567'),
      (n(-0.001), {'k': 'number', 'p': 2}, '0.00'),
      (n(1.005), {'k': 'number', 'p': 2}, '1.01'),
      (n(1234.5), {'k': 'number', 'g': true}, '1,234.5'),
      (n(123), {'k': 'number', 'g': true}, '123'),
      (n(1), {'k': 'number', 'p': 11}, '1'),
      // Percent.
      (n(0.125), {'k': 'percent', 'p': 1}, '12.5%'),
      (n(0.125), {'k': 'percent', 'p': 0}, '13%'),
      (n(0.07), {'k': 'percent'}, '7%'),
      (n(12), {'k': 'percent', 'p': 0, 'g': true}, '1,200%'),
      // Currency.
      (n(5), {'k': 'currency', 'c': '€'}, '€5.00'),
      (n(-1234.5), {'k': 'currency', 'c': r'$', 'p': 2, 'g': true}, r'-$1,234.50'),
      (n(5), {'k': 'currency', 'c': 'abcdef', 'p': 0}, 'abcd5'),
      // Dates.
      (day, null, '2024-02-29'),
      (noon, null, '2024-02-29 12:00:00'),
      (noon, {'k': 'date'}, '2024-02-29'),
      (day, {'k': 'datetime'}, '2024-02-29 00:00:00'),
      (day, {'k': 'number', 'p': 0}, '45351'),
      (n(45351), {'k': 'date'}, '2024-02-29'),
      (n(45351.5), {'k': 'datetime'}, '2024-02-29 12:00:00'),
      (n(60), {'k': 'date'}, '#NUM!'),
      (n(-1), {'k': 'date'}, '#NUM!'),
      // What this version doesn't know is shown plain.
      (n(0.5), {'x': '# ?/?'}, '0.5'),
      (n(0.5), {'k': 'fraction'}, '0.5'),
    ]) {
      expect(shown(value, format), text, reason: '$value as $format');
    }
  });

  test('a cell shows its value, its result, … without one and ? when unknown', () {
    final data = box([
      [
        'x',
        {'f': '=1+1'},
        {'later': 1},
        {'s': 7},
      ],
    ]);
    String row(ShownValues shown) => [for (var c = 0; c < 5; c++) shown.textAt(0, 0, c)].join('|');
    expect(row(shownOf(data)), 'x|2|?||');
    expect(row(ShownValues(data)), 'x|…|?||');
  });
}
