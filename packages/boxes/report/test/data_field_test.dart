// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';

import 'report_test_support.dart';

final Matcher _misfit = isA<DataFault>();

/// One column of text in which points may separate thousands.
final class _GroupingTable implements SourceTable, PointsMayGroup {
  _GroupingTable(this.values);

  final List<String?> values;

  @override
  final List<TableColumn> columns = columnsNamed(['a']);
  @override
  int get rowCount => values.length;
  @override
  bool get isUntyped => true;
  @override
  bool get pointsMayGroup => true;
  @override
  Object? valueAt(int row, int column) => values[row];
}

void main() {
  group('conversion', () {
    test('numbers follow fixed rules', () {
      const good = {
        '12': 12.0,
        ' 12 ': 12.0,
        '-1.5': -1.5,
        '+5': 5.0,
        '00123': 123.0,
        '1.': 1.0,
        '.5': 0.5,
        '1e3': 1000.0,
        '1.5E-3': 0.0015,
      };
      good.forEach((text, value) => expect(convertValue(number, text), value, reason: text));
      for (final text in [
        '1,5', '1 000', '1_000', '0x10', '\t12', '12\u00A0', '١٢', '--1', 'e5', '.', '-', '1e', '12kWh', //
        'NaN', 'Infinity', '-Infinity', 'nan', '1e999', '-1e999',
      ]) {
        expect(convertValue(number, text), _misfit, reason: text);
      }
    });

    test('empty text is a missing number and a real text', () {
      for (final type in [number, integer, boolean, date, datetime]) {
        expect(convertValue(type, ''), isNull, reason: type.name);
      }
      expect(convertValue(number, '  '), isNull);
      expect(convertValue(text, ''), '');
      expect(convertValue(text, '  '), '  ');
      expect(convertValue(text, null), isNull);
    });

    test('minus zero is zero', () {
      expect((convertValue(number, '-0')! as double).isNegative, isFalse);
      expect((convertValue(number, -0.0)! as double).isNegative, isFalse);
    });

    test('an integer that a double would change isn\'t a number', () {
      expect(convertValue(number, '9007199254740991'), 9007199254740991);
      expect(convertValue(number, '-9007199254740991'), -9007199254740991);
      for (final text in [
        '9007199254740992',
        '9007199254740993',
        '-9007199254740993',
        '9007199254740993.0',
        '1${'0' * 400}',
      ]) {
        expect(convertValue(number, text), _misfit, reason: text);
        expect(convertValue(integer, text), _misfit, reason: text);
      }
      expect(convertValue(number, '9.007199254740993e15'), 9007199254740992);
      expect(convertValue(integer, '9.007199254740993e15'), _misfit);
    });

    test('an integer has no fraction', () {
      expect(convertValue(integer, '12'), 12);
      expect(convertValue(integer, '2.0'), 2);
      expect(convertValue(integer, 2.0), 2);
      expect(convertValue(integer, '2.5'), _misfit);
      expect(convertValue(integer, 2.5), _misfit);
      expect(convertValue(integer, 1e300), _misfit);
    });

    test('types don\'t stand in for each other', () {
      expect(convertValue(boolean, 'TRUE'), true);
      expect(convertValue(boolean, 'false'), false);
      expect(convertValue(boolean, '1'), _misfit);
      expect(convertValue(boolean, 1.0), _misfit);
      expect(convertValue(number, true), _misfit);
      expect(convertValue(date, 45000.0), _misfit);
      expect(convertValue(date, '2024-02-29T00:00:00Z'), _misfit);
      expect(convertValue(datetime, '2024-02-29'), _misfit);
      expect(convertValue(datetime, const DataDate(0)), _misfit);
      expect(convertValue(number, double.nan), _misfit);
      expect(convertValue(number, double.infinity), _misfit);
    });

    test('a text field takes any value, and an error cell fits nowhere', () {
      expect(convertValue(text, 12.0), '12');
      expect(convertValue(text, true), 'true');
      expect(convertValue(text, DataDate.of(2024, 2, 29)), '2024-02-29');
      for (final type in FieldType.values) {
        expect(convertValue(type, const DataFault('#DIV/0!')), _misfit, reason: type.name);
      }
    });
  });

  group('inference', () {
    Future<FieldType> typeOf(List<Object?> values, {bool isUntyped = true}) async => (await inferTypes(
      MemoryTable(
        ['a'],
        [
          for (final value in values) [value],
        ],
        isUntyped: isUntyped,
      ),
    ))!.single;

    test('all values have to agree', () async {
      // The next one may have a fraction.
      expect(await typeOf(['1', '2', '-3']), number);
      expect(await typeOf(['1', '2.5']), number);
      expect(await typeOf(['2.5', '1']), number);
      expect(await typeOf(['1', 'x']), text);
      expect(await typeOf([...List.filled(5000, '1'), 'x']), text);
      expect(await typeOf(['true', 'FALSE']), boolean);
      expect(await typeOf(['true', '1']), text);
      expect(await typeOf(['2024-02-29', '2024-03-01']), date);
      expect(await typeOf(['2024-02-29T00:00:00Z']), datetime);
      expect(await typeOf(['2024-02-29', '2024-02-29T00:00:00Z']), text);
    });

    test('missing values and error cells have no say', () async {
      expect(await typeOf(['', '1', null, const DataFault('#N/A')]), number);
      expect(await typeOf(['', null]), text);
      expect(await typeOf([]), text);
    });

    test('identifiers stay text', () async {
      expect(await typeOf(['00123', '00124']), text);
      expect(await typeOf(['1', '-012']), text);
      expect(await typeOf(['+4912345']), text);
      expect(await typeOf(['9007199254740993']), text);
      expect(await typeOf(['0', '0.5', '-0.5', '10']), number);
    });

    test('numbers that can all be grouped thousands stay text where points may group', () async {
      Future<FieldType> grouped(List<String?> values) async => (await inferTypes(_GroupingTable(values)))!.single;
      for (final values in [
        ['1.234'],
        ['1.234', '12.500.000'],
        ['-1.234', '', null, ' 999.000 '],
        // An integer says nothing about the point.
        ['1.234', '12'],
        ['950', '1.200'],
        ['0', '1.200', '2.500'],
      ]) {
        expect(await grouped(values), text, reason: '$values');
      }
      for (final odd in ['1.5', '1.25', '1234.567', '0.500', '1.2345', '1e3', '1.234e2']) {
        expect(await grouped(['1.234', odd]), number, reason: odd);
        expect(await grouped([odd, '1.234']), number, reason: odd);
      }
      expect(await grouped(['12', '13']), number);
      expect(await grouped(['12', '1.234.567']), text);
      expect(await typeOf(['1.234', '5.678']), number);
    });

    test('typed text is text, unless it is a date', () async {
      expect(await typeOf(['12', '13'], isUntyped: false), text);
      expect(await typeOf(['true'], isUntyped: false), text);
      expect(await typeOf(['2024-02-29'], isUntyped: false), date);
      expect(await typeOf([1.0, 2.0], isUntyped: false), number);
      expect(await typeOf([1.0, 2.5], isUntyped: false), number);
      expect(await typeOf([1.0, true], isUntyped: false), text);
      expect(await typeOf([DataDate.of(2024, 2, 29)], isUntyped: false), date);
    });
  });
}
