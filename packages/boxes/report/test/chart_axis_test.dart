// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show TextDirection;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';
import 'package:noted_box_report/src/chart/chart_format.dart';
import 'package:noted_box_report/src/chart/date_ticks.dart';
import 'package:noted_box_report/src/chart/value_scale.dart';

void main() {
  test('numbers are written with commas, and in powers of ten where digits say nothing', () {
    for (final (value, text) in const [
      (0.0, '0'),
      (-0.0, '0'),
      (1234.0, '1,234'),
      (-1234567.891, '-1,234,567.89'),
      (1.5, '1.5'),
      (0.1, '0.1'),
      (1 / 3, '0.333333'),
      (0.00001234, '0.00001234'),
      (1e15, '1e15'),
      (1.5e300, '1.5e300'),
      (-2.5e-9, '-2.5e-9'),
      (100.0, '100'),
    ]) {
      expect(numberText(value), text);
    }
  });

  test('ticks have the decimals of their step, and short large numbers', () {
    expect(tickText(0.30000000000000004, 0.1, 0.5), '0.3');
    expect(tickText(1, 0.25, 1), '1.00');
    expect(tickText(5000, 1000, 9000), '5,000');
    expect(tickText(20000, 5000, 20000), '20K');
    expect(tickText(2500000, 500000, 3000000), '2.5M');
    expect(tickText(-3e9, 1e9, 3e9), '-3B');
    expect(tickText(2e12, 1e12, 3e12), '2T');
    // Steps that a short number wouldn't tell apart.
    expect(tickText(1000001, 1, 1000005), '1,000,001');
    expect(tickText(2e18, 1e18, 3e18), '2e18');
    expect(tickText(2e-9, 1e-9, 3e-9), '2e-9');
    expect(tickText(0, 1e-9, 3e-9), '0');
  });

  test('shares never read as nothing or everything when they aren\'t', () {
    expect([0.0, 0.0004, 0.042, 0.42, 0.997, 1.0].map(shareText), ['0%', '<0.1%', '4.2%', '42%', '>99%', '100%']);
  });

  test('units stand behind a value', () {
    expect([withUnit('3', '€'), withUnit('3', '%'), withUnit('3', null), withUnit('3', '')], ['3 €', '3%', '3', '3']);
  });

  test('a text has the direction of its first letter', () {
    expect(directionOf('שלום abc'), TextDirection.rtl);
    expect(directionOf('12 مرحبا'), TextDirection.rtl);
    expect(directionOf('abc שלום'), TextDirection.ltr);
    expect(directionOf('123'), TextDirection.ltr);
  });

  test('a long text is cut between characters, and has one line', () {
    expect(shortened('a\r\nb\tc'), 'a b c');
    expect(shortened('x' * (longestText + 1)), '${'x' * longestText}…');
    expect(prefixOf('ab😀', 3), 'ab');
    expect(prefixOf('ab😀', 4), 'ab😀');
  });

  group('the scale of values', () {
    List<double> ticks(double low, double high, {int intervals = 5, bool fromZero = false, bool tight = false}) =>
        ValueScale.nice((min: low, max: high), intervals: intervals, fromZero: fromZero, tight: tight).ticks;

    test('goes in round steps past the data', () {
      expect(ticks(0, 182), [0, 50, 100, 150, 200]);
      expect(ticks(-41, 303), [-100, 0, 100, 200, 300, 400]);
      expect(ticks(0, 1), [0, 0.2, 0.4, 0.6, 0.8, 1].map((tick) => closeTo(tick, 1e-12)));
      expect(ticks(3, 97, intervals: 1), [0, 100]);
    });

    test('ends with the data when it is tight', () {
      final scale = ValueScale.nice((min: 3, max: 97), intervals: 5, tight: true);
      expect(scale.ticks, [20, 40, 60, 80]);
      expect((scale.at(3), scale.at(97)), (0, 1));
    });

    test('gives one value room at both sides, and zero alone goes to 1', () {
      final one = ValueScale.nice((min: 7, max: 7), intervals: 4);
      expect(one.at(7), closeTo(0.5, 1e-9));
      expect(ValueScale.nice((min: 1000, max: 1000), intervals: 2).at(950), greaterThanOrEqualTo(0));
      final zero = ValueScale.nice((min: 0, max: 0), intervals: 2, fromZero: true);
      expect((zero.ticks.first, zero.ticks.last, zero.at(0)), (0, 1, 0));
      expect(ValueScale.nice((min: 0, max: 0), intervals: 2).at(0), 0.5);
    });

    test('knows when zero is inside', () {
      expect(ValueScale.nice((min: -1, max: 1), intervals: 2).spansZero, isTrue);
      expect(ValueScale.nice((min: 0, max: 1), intervals: 2).spansZero, isFalse);
      expect(ValueScale.nice((min: -5, max: 0), intervals: 2).spansZero, isFalse);
    });

    test('is finite for every pair of doubles, and has few ticks', () {
      const values = [
        -double.maxFinite,
        -1.7e308,
        -1e19,
        -1.0,
        -1e-300,
        -5e-324,
        0.0,
        5e-324,
        1e-309,
        1e-300,
        1e-7,
        1.0,
        1.0000000000000002,
        9007199254740990.0,
        9007199254740991.0,
        1e19,
        1e25,
        1.7e308,
        double.maxFinite,
      ];
      for (final low in values) {
        for (final high in values.where((value) => value >= low)) {
          for (final intervals in [1, 4, 8]) {
            for (final tight in [false, true]) {
              final reason = '$low to $high in $intervals${tight ? ', tight' : ''}';
              final scale = ValueScale.nice((min: low, max: high), intervals: intervals, tight: tight);
              expect(scale.ticks.length, lessThanOrEqualTo(2 * intervals + 6), reason: reason);
              expect(scale.ticks.every((tick) => tick.isFinite), isTrue, reason: reason);
              expect(scale.step > 0 && scale.step.isFinite, isTrue, reason: reason);
              for (final value in [low, high]) {
                expect(scale.at(value), inInclusiveRange(-1e-6, 1 + 1e-6), reason: reason);
              }
              for (final tick in scale.ticks) {
                expect(tickText(tick, scale.step, scale.largest), isNotEmpty, reason: reason);
              }
            }
          }
        }
      }
    });
  });

  group('the dates on an axis', () {
    double day(int year, [int month = 1, int day = 1]) => DataDate.of(year, month, day)!.day.toDouble();
    List<String> texts(List<DateTick> ticks) => [
      for (final tick in ticks) tick.under == null ? tick.text : '${tick.text}/${tick.under}',
    ];

    test('are days, weeks from Monday, months or years by the length of time', () {
      expect(texts(dateTicks(day(2024, 2, 27), day(2024, 3, 2), most: 6)), [
        '27 Feb/2024',
        '28 Feb',
        '29 Feb',
        '1 Mar',
        '2 Mar',
      ]);
      // 1 and 8 January 2024 were Mondays.
      expect(texts(dateTicks(day(2023, 12, 28), day(2024, 1, 20), most: 4)), ['1 Jan/2024', '8 Jan', '15 Jan']);
      expect(texts(dateTicks(day(2023, 11, 15), day(2024, 2, 20), most: 4)), ['Dec/2023', 'Jan/2024', 'Feb']);
      expect(texts(dateTicks(day(2023, 3), day(2024, 3), most: 5)), ['Apr/2023', 'Jul', 'Oct', 'Jan/2024']);
      expect(texts(dateTicks(day(2001), day(2024), most: 5)), ['2005', '2010', '2015', '2020']);
      expect(texts(dateTicks(day(1), day(9999), most: 5)), ['2000', '4000', '6000', '8000']);
    });

    test('are the quarters or months of a bucket, never something between', () {
      final quarters = dateTicks(day(2023, 7), day(2024, 4), most: 8, bucket: DateBucket.quarter);
      expect(texts(quarters), ['Q3/2023', 'Q4', 'Q1/2024', 'Q2']);
      // Also where there is room for every month.
      final half = dateTicks(day(2024), day(2024, 6), most: 20, bucket: DateBucket.quarter);
      expect(texts(half), ['Q1/2024', 'Q2']);
      final months = dateTicks(day(2024), day(2024, 3), most: 20, bucket: DateBucket.month);
      expect(texts(months), ['Jan/2024', 'Feb', 'Mar']);
      final weeks = dateTicks(day(2024), day(2024, 1, 15), most: 20, bucket: DateBucket.week);
      expect(texts(weeks), ['1 Jan/2024', '8 Jan', '15 Jan']);
    });

    test('are times within a few days', () {
      double time(String text) => daysOf(DataTime.parse(text))!;
      List<String> between(String from, String to) => texts(dateTicks(time(from), time(to), most: 4, hasTime: true));
      expect(between('2024-02-28T22:10:00Z', '2024-02-29T07:30:00Z'), ['00:00/29 Feb 2024', '03:00', '06:00']);
      expect(between('1969-12-31T23:59:58Z', '1970-01-01T00:00:01Z'), [
        '23:59:58/31 Dec 1969',
        '23:59:59',
        '00:00:00/1 Jan 1970',
        '00:00:01',
      ]);
    });

    test('go up, inside the range, and are few, for any length of time', () {
      final random = math.Random(7);
      for (var i = 0; i < 2000; i++) {
        final low = random.nextDouble() * 3e6 - 7e5, length = math.pow(10.0, random.nextDouble() * 11 - 5).toDouble();
        final high = math.min(low + length, 2932896.0), most = 2 + random.nextInt(10);
        if (high <= low) continue;
        final bucket = [null, ...DateBucket.values][random.nextInt(5)];
        final ticks = dateTicks(low, high, most: most, bucket: bucket, hasTime: bucket == null);
        final reason = '$low to $high, $most, $bucket';
        expect(ticks.length, lessThanOrEqualTo(most + 2), reason: reason);
        for (final (at, tick) in ticks.indexed) {
          expect(tick.at, inInclusiveRange(low - 1e-6, high + 1e-6), reason: reason);
          if (at > 0) expect(tick.at, greaterThan(ticks[at - 1].at), reason: reason);
        }
      }
    });

    test('have the name of their bucket in full', () {
      final date = DataDate.of(2024, 4, 1)!;
      expect(bucketText(DateBucket.month, date), 'Apr 2024');
      expect(bucketText(DateBucket.quarter, date), 'Q2 2024');
      expect([bucketText(null, date), bucketText(DateBucket.week, date)], [null, null]);
    });
  });
}
