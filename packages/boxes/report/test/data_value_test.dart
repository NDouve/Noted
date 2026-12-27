// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';

import 'report_test_support.dart';

void main() {
  test('a date has the day number and the parts that DateTime gives', () {
    for (var day = -719162; day <= 2932896; day += 97) {
      final expected = DateTime.utc(1970).add(Duration(days: day));
      final (:year, :month, day: monthDay) = DataDate(day).parts;
      expect((year, month, monthDay), (expected.year, expected.month, expected.day));
      expect(DataDate.of(year, month, monthDay), DataDate(day));
    }
  });

  test('a date is read from its ISO form only', () {
    expect('${DataDate.parse('2024-02-29')}', '2024-02-29');
    expect('${DataDate.parse('0001-01-01')}', '0001-01-01');
    for (final text in ['2023-02-29', '1900-02-29', '2024-13-01', '2024-00-10', '2024-04-31', '0000-01-01']) {
      expect(DataDate.parse(text), isNull, reason: text);
    }
    for (final text in [
      '2024-2-29',
      '20240229',
      '29.02.2024',
      ' 2024-02-29',
      '2024-02-29Z',
      '2024/02/29',
      '٢٠٢٤-02-29',
    ]) {
      expect(DataDate.parse(text), isNull, reason: text);
    }
  });

  test('an instant needs its offset and is kept in UTC', () {
    expect('${DataTime.parse('2024-02-29T00:30:00+01:00')}', '2024-02-28T23:30:00Z');
    expect('${DataTime.parse('2024-02-28T23:30:00-0130')}', '2024-02-29T01:00:00Z');
    expect('${DataTime.parse('2024-02-29T10:30Z')}', '2024-02-29T10:30:00Z');
    expect('${DataTime.parse('2024-02-29T10:30:05.25+00')}', '2024-02-29T10:30:05.250000Z');
    expect(DataTime.parse('2024-02-29T10:30:00.1234567Z'), DataTime.parse('2024-02-29T10:30:00.123456Z'));
    for (final text in [
      '2024-02-29T10:30:00',
      '2024-02-29',
      '2024-02-29 10:30:00Z',
      '2023-02-29T10:30:00Z',
      '2024-02-29T24:00:00Z',
      '2024-02-29T10:60:00Z',
      '2024-02-29T10:30:60Z',
      '2024-02-29T10:30:00+24:00',
      '2024-02-29T10:30:00Z ',
    ]) {
      expect(DataTime.parse(text), isNull, reason: text);
    }
  });

  test('an offset doesn\'t carry an instant out of the years 1 to 9999', () {
    expect(DataTime.parse('0001-01-01T00:00:00+01:00'), isNull);
    expect(DataTime.parse('9999-12-31T23:00:00-01:00'), isNull);
    expect(DataTime.parse('9999-12-31T22:59:59-01:00'), isNotNull);
  });

  test('text is ordered by code points, not by UTF-16 units', () {
    expect('\u{1F600}'.compareTo('\uFF5E'), isNegative);
    expect(compareText('\u{1F600}', '\uFF5E'), isPositive);
    expect(compareText('\uFF5E', '\u{1F600}'), isNegative);
    expect(compareText('\u{1F600}', '\u{1F601}'), isNegative);
    expect(compareText('\u{1F600}', 'a'), isPositive);
    expect(compareText('B', 'a'), isNegative);
    expect(compareText('a', 'ab'), isNegative);
    expect(compareText('ab', 'ab'), isZero);
  });

  test('null comes last in both directions', () {
    expect(compareValues(null, 1.0), isPositive);
    expect(compareValues(null, 1.0, descending: true), isPositive);
    expect(compareValues(1.0, null, descending: true), isNegative);
    expect(compareValues(1.0, 2.0, descending: true), isPositive);
    expect(compareValues(false, true), isNegative);
  });

  test('a number reads the same on every device', () {
    expect(
      [
        for (final value in [12.0, -0.0, 1.5, 1e20, 1e21, 1e-7]) valueText(value),
      ],
      ['12', '0', '1.5', '100000000000000000000', '1e+21', '1e-7'],
    );
    expect(valueText(true), 'true');
    expect(valueText(null), '');
  });

  test('columns are numbered among equal names, and have letters', () {
    expect(columnsNamed(['a', 'b', 'a', '', '']), const [
      TableColumn('a', 0, 2),
      TableColumn('b'),
      TableColumn('a', 1, 2),
      TableColumn('', 0, 2),
      TableColumn('', 1, 2),
    ]);
    expect(const TableColumn('a'), isNot(const TableColumn('a', 0, 2)));
    expect(
      [
        for (final index in [0, 25, 26, 51, 52, 701, 702]) columnLetter(index),
      ],
      ['A', 'Z', 'AA', 'AZ', 'BA', 'ZZ', 'AAA'],
    );
  });

  test('a column is found by its header, wherever it stands', () {
    final value = field('f', number, name: 'kwh', nth: 1, of: 2);
    expect(value.columnIn(MemoryTable(['kwh', 'new', 'kwh'], [])), 2);
    expect(value.columnIn(MemoryTable(['new', 'kwh'], [])), isNull);
  });

  test('with another number of columns of its name than when it was picked a field has none', () {
    final first = field('f', number, name: 'kwh', of: 2), only = field('f', number, name: 'kwh');
    expect(first.columnIn(MemoryTable(['kwh', 'kwh'], [])), 0);
    expect(first.columnIn(MemoryTable(['kwh'], [])), isNull);
    expect(first.columnIn(MemoryTable(['kwh', 'kwh', 'kwh'], [])), isNull);
    expect(only.columnIn(MemoryTable(['kwh', 'kwh'], [])), isNull);
    expect(
      [
        for (final column in columnsNamed(['a', '', 'a', 'b'])) column.of,
      ],
      [2, 1, 2, 1],
    );
  });
}
