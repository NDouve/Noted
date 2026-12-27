// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

/// How the values of a group become one number.
enum Aggregation {
  sum,
  average,
  min,
  max,
  median,

  /// The values that aren't null, or the rows.
  count,
  distinctCount;

  bool get needsNumbers => this != count && this != distinctCount;

  Accumulator start() => switch (this) {
    sum => _Sum(),
    average => _Average(),
    min => _Extreme(math.min),
    max => _Extreme(math.max),
    median => _Median(),
    count => _Count(),
    distinctCount => _Distinct(),
  };
}

/// One aggregate while its values come in.
abstract interface class Accumulator {
  /// Takes a value, which is never null.
  void add(Object value);

  /// The aggregate: null without values, except for the counts. It isn't
  /// finite when the numbers went beyond the range of a double.
  double? get result;
}

/// Adds numbers and keeps what each addition rounds away (Neumaier).
final class CompensatedSum {
  double _sum = 0, _lost = 0;

  void add(double value) {
    final next = _sum + value;
    _lost += _sum.abs() >= value.abs() ? (_sum - next) + value : (value - next) + _sum;
    _sum = next;
  }

  double get value => _sum + _lost;
}

final class _Sum implements Accumulator {
  final CompensatedSum _sum = CompensatedSum();
  bool _isEmpty = true;

  @override
  void add(Object value) {
    _isEmpty = false;
    _sum.add(value as double);
  }

  @override
  double? get result => _isEmpty ? null : _sum.value;
}

final class _Average implements Accumulator {
  final CompensatedSum _sum = CompensatedSum();
  int _count = 0;

  @override
  void add(Object value) {
    _count++;
    _sum.add(value as double);
  }

  @override
  double? get result => _count == 0 ? null : _sum.value / _count;
}

final class _Extreme implements Accumulator {
  _Extreme(this._pick);

  final double Function(double, double) _pick;

  @override
  double? result;

  @override
  void add(Object value) => result = result == null ? value as double : _pick(result!, value as double);
}

final class _Median implements Accumulator {
  final List<double> _values = [];

  @override
  void add(Object value) => _values.add(value as double);

  @override
  double? get result {
    if (_values.isEmpty) return null;
    final sorted = Float64List.fromList(_values)..sort();
    final middle = sorted.length ~/ 2;
    if (sorted.length.isOdd) return sorted[middle];
    final sum = sorted[middle - 1] + sorted[middle];
    return sum.isFinite ? sum / 2 : sorted[middle - 1] / 2 + sorted[middle] / 2;
  }
}

final class _Count implements Accumulator {
  int _count = 0;

  @override
  void add(Object value) => _count++;

  @override
  double? get result => _count.toDouble();
}

final class _Distinct implements Accumulator {
  final Set<Object> _values = {};

  @override
  void add(Object value) => _values.add(value);

  @override
  double? get result => _values.length.toDouble();
}
