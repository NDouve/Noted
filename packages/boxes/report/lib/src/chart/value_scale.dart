// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import '../data/query_result.dart';

/// The line of numbers of an axis: what it shows, and its ticks.
final class ValueScale {
  ValueScale._(this.ticks, this.step, this._low, this._high, this._factor);

  /// The scale of [range] in at most about [intervals] steps of 1, 2, 2.5 or 5
  /// times a power of ten.
  ///
  /// It ends on ticks unless it is [tight]: then it ends where the data does.
  /// One value gets room at both sides, and an axis that only has zero, and
  /// stands on it, goes to 1.
  ///
  /// An axis that [isWhole] has ticks at whole numbers only.
  factory ValueScale.nice(
    AxisRange range, {
    required int intervals,
    bool fromZero = false,
    bool tight = false,
    bool isWhole = false,
  }) {
    var low = range.min, high = range.max;
    if (low == high) {
      if (fromZero && low == 0) {
        high = 1;
      } else {
        final room = math.max(low.abs() * 0.05, 1.0);
        low = math.max(low - room, -double.maxFinite);
        high = math.min(high + room, double.maxFinite);
      }
    }
    // Near the ends of a double, the span or a power of ten isn't one.
    final largest = math.max(low.abs(), high.abs());
    final factor = largest > 1e290 ? 1e-20 : (largest < 1e-280 ? 1e30 : 1.0);
    low *= factor;
    high *= factor;
    // Few steps could go past the last double there is.
    final least = largest > 1e290 ? 4 : 1;
    final finest = math.max(largest * _finest, isWhole ? 1.0 : 0.0) * factor;
    final rough = math.max((high - low) / math.max(least, intervals), finest);
    // A whole 10 would be raised in 64 bits, and overflow.
    final power = math.pow(10.0, (math.log(rough) / math.ln10 + 1e-9).floor()).toDouble();
    final nice = [1, 2, if (!isWhole || power > factor) 2.5, 5, 10];
    final step = power * nice.firstWhere((nice) => rough <= power * nice * (1 + 1e-9), orElse: () => 10);
    final first = tight ? (low / step - 1e-9).ceilToDouble() : (low / step + 1e-9).floorToDouble();
    final last = tight ? (high / step + 1e-9).floorToDouble() : (high / step - 1e-9).ceilToDouble();
    return ValueScale._(
      [
        for (var i = 0; i <= last - first; i++)
          if ((first + i) * step / factor case final tick when tick.isFinite) tick == 0 ? 0 : tick,
      ],
      math.max(step / factor, double.minPositive),
      tight ? low : first * step,
      tight ? high : last * step,
      factor,
    );
  }

  /// A step below this part of the largest value would have equal ticks.
  static const double _finest = 1e-12;

  final List<double> ticks;
  final double step;
  final double _low;
  final double _high;
  final double _factor;

  double get largest => ticks.fold(0, (most, tick) => math.max(most, tick.abs()));

  /// Whether zero is between the ends, and not on one.
  bool get spansZero => _low < 0 && _high > 0;

  /// Where [value] is, from 0 at the low end to 1.
  double at(double value) => (value * _factor - _low) / (_high - _low);
}
