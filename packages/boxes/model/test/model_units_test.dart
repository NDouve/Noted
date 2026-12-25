// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_data_support.dart';

void main() {
  test('the size of 450 x 600 x 180 mm, from every unit of a file', () {
    for (final unit in ModelFileUnit.values) {
      final size = point(450 / unit.millimeters, 600 / unit.millimeters, 180 / unit.millimeters);
      expect(ModelUnits.mm.size(size, unit), '450 x 600 x 180 mm', reason: unit.code);
      expect(ModelUnits.inch.size(size, unit), '17.717 x 23.622 x 7.087 in', reason: unit.code);
    }
  });

  test('a length is to 0.01 mm or 0.001 in, half away from zero', () {
    for (final (value, text) in [
      (0.0, '0 mm'),
      (0.004, '< 0.01 mm'),
      (1e-300, '< 0.01 mm'),
      (0.005, '0.01 mm'),
      (1.005, '1.01 mm'),
      (712.5, '712.5 mm'),
      (999.996, '1,000 mm'),
      (1234567.891, '1,234,567.89 mm'),
      (100.0, '100 mm'),
      (-1.005, '-1.01 mm'),
      (double.nan, '? mm'),
      (double.infinity, '? mm'),
    ]) {
      expect(ModelUnits.mm.length(value, ModelFileUnit.mm), text);
    }
    expect(ModelUnits.inch.length(1.0005, ModelFileUnit.inch), '1.001 in');
    expect(ModelUnits.inch.length(25.4, ModelFileUnit.mm), '1 in');
    expect(ModelUnits.inch.length(2, ModelFileUnit.foot), '24 in');
    expect(ModelUnits.mm.length(1e300, ModelFileUnit.mm), '1e+300 mm');
  });

  test('a length that isn\'t 0 is never written as 0, each side of a size by itself', () {
    expect(ModelUnits.inch.length(0.0004, ModelFileUnit.inch), '< 0.001 in');
    expect(ModelUnits.inch.length(0.0005, ModelFileUnit.inch), '0.001 in');
    expect(ModelUnits.mm.length(5e-324, ModelFileUnit.micron), '< 0.01 mm');
    expect(ModelUnits.inch.length(0, ModelFileUnit.mm), '0 in');
    expect(ModelUnits.mm.size(point(450, 0.001, 0), ModelFileUnit.mm), '450 x < 0.01 x 0 mm');
  });

  test('a very long length is rounded as its exact value is', () {
    expect(ModelUnits.inch.length(99178764, ModelFileUnit.meter), '3,904,675,748.031 in');
    final random = Random(1);
    for (var i = 0; i < 20000; i++) {
      final meters = random.nextInt(1 << 27) + 1;
      // In thousandths of an inch: meters * 1000 / 25.4 * 1000, half up.
      final exact = (BigInt.from(meters) * BigInt.from(20000000) + BigInt.from(254)) ~/ BigInt.from(508);
      final shown = ModelUnits.inch.length(meters.toDouble(), ModelFileUnit.meter);
      final [whole, ...rest] = shown.replaceAll(',', '').replaceAll(' in', '').split('.');
      expect('$whole${rest.join().padRight(3, '0')}', '$exact', reason: '$meters m');
    }
  });

  test('a distance is of the exact points, near, far and huge', () {
    expect(modelDistance(point(1, 2, 3), point(1, 2, 3)), 0);
    expect(modelDistance(point(0, 0, 0), point(3, 4, 0)), 5);
    expect(modelDistance(point(1, 1, 1), point(3, 4, 7)), 7);
    expect(modelDistance(point(1e6 + 0.25, 0, 0), point(1e6, 0, 0)), 0.25);
    expect(modelDistance(point(0, 0, 0), point(3e200, 4e200, 0)), closeTo(5e200, 1e185));
    expect(modelDistance(point(0, 0, 0), point(3e-200, 0, 4e-200)), closeTo(5e-200, 1e-215));
  });

  test('the codes in the data', () {
    expect([for (final units in ModelUnits.values) units.code], ['mm', 'in']);
    expect(ModelUnits.tryParse('in'), ModelUnits.inch);
    expect(ModelUnits.tryParse('inch'), isNull);
  });
}
