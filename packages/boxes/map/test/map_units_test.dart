// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

void main() {
  const metric = MapUnits.metric, imperial = MapUnits.imperial;

  test('are saved by name', () {
    expect((MapUnits.tryParse('metric'), MapUnits.tryParse('imperial')), (metric, imperial));
    for (final other in ['Metric', 'nautical', '', null, 1]) {
      expect(MapUnits.tryParse(other), isNull);
    }
  });

  test('metric lengths', () {
    for (final (meters, label) in [
      (0.0, '0.00 m'), (0.004, '0.00 m'), (1.005, '1.01 m'), (45.72, '45.72 m'), (99.996, '100.0 m'), //
      (123.45, '123.5 m'), (999.94, '999.9 m'), (999.96, '1.00 km'), (1000.0, '1.00 km'), (1254.0, '1.25 km'),
      (123456.0, '123.5 km'), (12345678.0, '12,346 km'),
    ]) {
      expect(metric.length(meters), label, reason: '$meters');
    }
  });

  test('imperial lengths', () {
    for (final (feet, label) in [
      (1.0, '1.00 ft'), (150.0, '150.0 ft'), (1500.0, '1,500 ft'), (5279.0, '5,279 ft'), (5279.7, '1.00 mi'), //
      (5280.0, '1.00 mi'), (5280.0 * 12.5, '12.50 mi'), (5280.0 * 1204, '1,204 mi'),
    ]) {
      expect(imperial.length(feet * 0.3048), label, reason: '$feet');
    }
  });

  test('areas', () {
    for (final (area, label) in [
      (12.0, '12.00 m²'), (850.0, '850.0 m²'), (9999.4, '9,999 m²'), (9999.6, '1.00 ha'), (25000.0, '2.50 ha'), //
      (12345678900.0, '1,234,568 ha'),
    ]) {
      expect(metric.area(area), label, reason: '$area');
    }
    for (final (area, label) in [
      (0.09290304, '1.00 ft²'), (43559 * 0.09290304, '43,559 ft²'), (43560 * 0.09290304, '1.00 acres'), //
      (12.4 * 4046.8564224, '12.40 acres'), (2589988.110336, '640.0 acres'),
    ]) {
      expect(imperial.area(area), label, reason: '$area');
    }
  });

  test('the factors are exact', () {
    expect(metersPerMile, closeTo(5280 * metersPerFoot, 1e-9));
    expect(squareMetersPerAcre, closeTo(43560 * metersPerFoot * metersPerFoot, 1e-9));
    expect(
      (metersPerFoot, metersPerMile, squareMetersPerHectare, squareMetersPerAcre),
      (0.3048, 1609.344, 10000, 4046.8564224),
    );
  });

  test('no number is written as one', () {
    for (final units in MapUnits.values) {
      for (final value in [double.nan, double.infinity, double.negativeInfinity]) {
        expect((units.length(value), units.area(value)), ('?', '?'));
      }
      expect(units.length(1e300), isNotEmpty);
    }
  });

  group('the scale bar', () {
    test('is the longest round length that fits', () {
      for (final (units, perPixel, label, pixels) in [
        (metric, 1.0, '100 m', 100.0), (metric, 0.99, '50 m', 50 / 0.99), (metric, 2.5, '200 m', 80.0), //
        (metric, 9.99, '500 m', 500 / 9.99),
        (metric, 10.0, '1 km', 100.0),
        (metric, 12345.0, '1,000 km', 1000000 / 12345),
        (metric, 0.03, '2 m', 2 / 0.03),
        (metric, 0.003, '0.2 m', 0.2 / 0.003),
        (metric, 0.0006, '0.05 m', 0.05 / 0.0006),
        (imperial, 0.3048, '100 ft', 100.0), (imperial, 10.0, '2,000 ft', 60.96), (imperial, 16.09344, '1 mi', 100.0),
        (imperial, 16.0, '5,000 ft', 95.25), (imperial, 100.0, '5 mi', 80.4672),
      ]) {
        final bar = units.scaleBar(perPixel, 100)!;
        expect(bar.label, label, reason: '$units $perPixel');
        expect(bar.pixels, closeTo(pixels, 1e-6), reason: '$units $perPixel');
        expect(bar.meters, closeTo(bar.pixels * perPixel, 1e-6));
      }
    });

    test('always fits and is never much shorter', () {
      for (final units in MapUnits.values) {
        for (var perPixel = 0.001; perPixel < 200000; perPixel *= 1.07) {
          final pixels = units.scaleBar(perPixel, 120)!.pixels;
          expect(pixels, inInclusiveRange(120 / 2.6, 120.001), reason: '$units $perPixel');
        }
      }
    });

    test('needs a scale', () {
      for (final perPixel in [0.0, -1.0, double.nan, double.infinity, 1e-300]) {
        expect(metric.scaleBar(perPixel, 100), isNull);
      }
      expect(metric.scaleBar(1, 0), isNull);
    });
  });
}
