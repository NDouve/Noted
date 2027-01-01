// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';

void main() {
  group('a typed length', () {
    const metric = {
      '2': 2.0,
      '2.5': 2.5,
      '.5': 0.5,
      '2.': 2.0,
      ' 2.5 m ': 2.5,
      '2.5M': 2.5,
      '42 cm': 0.42,
      '125mm': 0.125,
      '1/2': 0.5,
      '2 1/2 m': 2.5,
      '5 ft': 1.524,
      "5'": 1.524,
      '6 in': 0.1524,
      '6"': 0.1524,
      '1/2 in': 0.0127,
      '5 ft 6 in': 1.6764,
      "5'6\"": 1.6764,
      "5' 6 1/2\"": 1.6891,
      "5' 1/2\"": 1.5367,
      // A tablet keyboard's quotes.
      '5\u2019 6\u201d': 1.6764,
      '5\u2032 6\u2033': 1.6764,
    };
    for (final MapEntry(key: text, value: meters) in metric.entries) {
      test('"$text"', () => expect(parseLength(text, PlanUnits.metric), closeTo(meters, 1e-12)));
    }

    test('without a unit is in feet on an imperial plan', () {
      expect(parseLength('5', PlanUnits.imperial), closeTo(1.524, 1e-12));
      expect(parseLength('5 1/2', PlanUnits.imperial), closeTo(1.6764, 1e-12));
      expect(parseLength('5 m', PlanUnits.imperial), 5);
    });

    for (final text in [
      '', ' ', '0', '0 m', '0/2', '-1 m', '+1', 'frog', 'm', 'NaN', 'Infinity', '1e3', '1,5', '1,000 m', //
      '1 m 2 ft', '5 ft 20 cm', '1 m 20 cm', '6 in 5 ft', '5 ft 6', '5.5 ft 6 in', '1/0', '1/2/3', '1.5/2', '2 m m',
    ]) {
      test('"$text" is refused', () {
        for (final units in PlanUnits.values) {
          expect(parseLength(text, units), isNull);
        }
      });
    }

    test('of any size is finite or refused', () {
      expect(parseLength('9' * 400, PlanUnits.metric), isNull);
      expect(parseLength('9' * 50, PlanUnits.metric), isNotNull);
    });
  });

  test('a typed angle', () {
    expect(parseAngle('30'), 30);
    expect(parseAngle(' -30.5° '), -30.5);
    expect(parseAngle('725'), 725);
    for (final text in ['', 'NaN', 'Infinity', '1,5', '1e3', 'x', '3 0', '30 rad']) {
      expect(parseAngle(text), isNull, reason: text);
    }
  });

  group('a label', () {
    test('has the chosen decimals, half away from zero', () {
      String label(double meters, int decimals) => PlanLabels(decimals: decimals).length(meters);
      expect(label(2.5, 0), '3 m');
      expect(label(3.5, 0), '4 m');
      expect(label(0.125, 2), '0.13 m');
      // 1.005 is a hair less than that as a double.
      expect(label(1.005, 2), '1.01 m');
      expect(label(1.0049, 2), '1.00 m');
      expect(label(1.23456, 4), '1.2346 m');
      expect(label(100000, 2), '100000.00 m');
      expect(const PlanLabels().area(12), '12.00 m²');
    });

    test('is in decimal feet on an imperial plan', () {
      const labels = PlanLabels(units: PlanUnits.imperial);
      expect(labels.length(0.3048), '1.00 ft');
      expect(labels.length(1.6891), '5.54 ft');
      expect(labels.area(4), '43.06 ft²');
    });

    test('in feet and inches goes to the nearest 1/16 in and carries', () {
      const labels = PlanLabels(units: PlanUnits.imperial, feetInches: true);
      String inches(double count) => labels.length(count * 0.0254);
      expect(inches(66.5), "5' 6 1/2\"");
      expect(inches(66), "5' 6\"");
      expect(inches(60), "5' 0\"");
      expect(inches(60.25), "5' 1/4\"");
      expect(inches(60.375), "5' 3/8\"");
      expect(inches(0.0625), "0' 1/16\"");
      expect(inches(0.03125), "0' 1/16\"");
      expect(inches(0.03), "0' 0\"");
      expect(inches(71.9), "5' 11 7/8\"");
      expect(inches(71.96), "5' 11 15/16\"");
      expect(inches(71.97), "6' 0\"");
      expect(labels.area(4), '43.06 ft²');
      expect(const PlanLabels(feetInches: true).length(1), '1.00 m', reason: 'a metric plan has no inches');
    });

    test('for a field shows 1/32 and 1/64 in where 1/16 in would be another length', () {
      const labels = PlanLabels(units: PlanUnits.imperial, feetInches: true);
      String inches(double count) => labels.editableLength(count * 0.0254);
      expect(inches(63.3125), "5' 3 5/16\"");
      expect(inches(63.03125), "5' 3 1/32\"");
      expect(inches(63.046875), "5' 3 3/64\"");
      expect(inches(0.015625), "0' 1/64\"");
      expect(inches(71.99), "5' 11 63/64\"");
      expect(inches(71.995), "6' 0\"");
      expect(const PlanLabels(feetInches: true, units: PlanUnits.imperial, scaled: false).editableLength(1.524), '5.00');
    });

    test('for a field has more decimals, up to 4, until it is the length', () {
      String metric(double meters, [int decimals = 2]) => PlanLabels(decimals: decimals).editableLength(meters);
      expect(metric(1.23), '1.23 m');
      expect(metric(1.234), '1.234 m');
      expect(metric(1.2345), '1.2345 m');
      expect(metric(1.23456), '1.2346 m');
      expect(metric(1 / 3), '0.3333 m');
      expect(metric(1.5, 0), '1.5 m');
      expect(metric(2, 0), '2 m');
      expect(metric(1.5, 4), '1.5000 m');
      // The end of a slanted wall is rounded, so its length is a hair off.
      expect(metric(2.000000001), '2.00 m');
      expect(metric(double.maxFinite), isNot(matches('Infinity|NaN')));
      expect(metric(double.infinity), '? m');
      const feet = PlanLabels(units: PlanUnits.imperial);
      expect(feet.editableLength(1.524), '5.00 ft');
      expect(feet.editableLength(1.6891), '5.5417 ft');
      expect(const PlanLabels(scaled: false).editableLength(1.234), '1.234');
      // Not a label on the drawing.
      expect((const PlanLabels().length(1.234), feet.length(1.6891)), ('1.23 m', '5.54 ft'));
    });

    test('without a scale has no unit', () {
      expect(const PlanLabels(scaled: false).length(4), '4.00');
      expect(const PlanLabels(scaled: false).area(12), '12.00');
      expect(const PlanLabels(units: PlanUnits.imperial, feetInches: true, scaled: false).length(1.524), '5.00');
    });

    test('of any length and area is a text', () {
      for (final units in PlanUnits.values) {
        for (final feetInches in [false, true]) {
          for (final scaled in [false, true]) {
            for (var decimals = 0; decimals <= PlanLimits.decimals; decimals++) {
              final labels = PlanLabels(units: units, feetInches: feetInches, scaled: scaled, decimals: decimals);
              // From 5.5e307 m on it is no finite number of feet.
              for (final huge in [
                1e14, 1e18, 1e21, 1e200, 5e306, 5.4e307, 5.5e307, 1e308, double.maxFinite, double.infinity, double.nan, //
              ]) {
                expect(labels.editableLength(huge), isNot(matches('Infinity|NaN')));
                expect(labels.editableLength(-huge), isNot(matches('Infinity|NaN')));
                expect(labels.length(huge), isNot(matches('Infinity|NaN')));
                expect(labels.length(-huge), isNot(matches('Infinity|NaN')));
                expect(labels.area(huge), isNot(matches('Infinity|NaN')));
              }
            }
          }
        }
      }
      const labels = PlanLabels(units: PlanUnits.imperial, feetInches: true);
      expect(labels.length(3.048e13), '100000000000000\'');
      expect(labels.length(double.infinity), '?\'');
      expect((labels.editableLength(1e308), labels.area(1e308)), ('?\'', '? ft²'));
      const feet = PlanLabels(units: PlanUnits.imperial);
      expect((feet.length(1e308), feet.editableLength(1e308)), ('? ft', '? ft'));
      expect(const PlanLabels().editableLength(1e308), '1e+308 m');
      expect(const PlanLabels().length(double.nan), '? m');
      expect(const PlanLabels().length(1e200), '1e+200 m');
      expect(angleLabel(double.infinity), '?°');
    });

    test('of an angle', () {
      expect(angleLabel(30), '30.0°');
      expect(angleLabel(12.25), '12.3°');
      expect(angleLabel(-12.25), '-12.3°');
      expect(angleLabel(-0.01), '0.0°');
    });
  });

  test('the grid is 10 cm, or 6 in on an imperial plan', () {
    expect(PlanUnits.metric.grid, 0.1);
    expect(PlanUnits.imperial.grid, closeTo(0.1524, 1e-12));
  });
}
