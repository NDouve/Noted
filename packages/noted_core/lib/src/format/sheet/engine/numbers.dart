// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'limits.dart';

/// Numbers to put in order. Adding and sorting count work, and the sort can
/// pause.
final class NumberList {
  /// What holding a number costs beside its visit, so the numbers one call
  /// holds at the work limit stay under 50 MB.
  static const int _held = 8;

  /// Runs of this many are sorted at once, then merged in pairs.
  static const int _run = 1024;

  Float64List _numbers = Float64List(16);
  int length = 0;

  void add(double number, WorkMeter meter) {
    meter.charge(_held);
    if (length == _numbers.length) _numbers = Float64List(length * 2)..setAll(0, _numbers);
    _numbers[length++] = number;
  }

  double operator [](int i) => _numbers[i];

  Float64List _merged = Float64List(0);

  /// The width of the sorted runs being merged; 0 while they are made.
  int _width = 0;

  /// The next number to write, the start of its pair of runs, and the next
  /// number of each run.
  int _at = 0;
  int _pair = 0;
  int _low = 0;
  int _high = 0;

  /// Sorts the numbers. If it pauses, calling it again goes on.
  void sort(WorkMeter meter) {
    if (_width == 0) {
      while (_at < length) {
        final end = math.min(_at + _run, length);
        meter.charge((end - _at) * 10);
        Float64List.sublistView(_numbers, _at, end).sort();
        _at = end;
        meter.pause();
      }
      _merged = Float64List(length);
      _startPass(_run);
    }
    while (_width < length) {
      while (_at < length) {
        _merge(meter);
      }
      final merged = _merged;
      _merged = _numbers;
      _numbers = merged;
      _startPass(_width * 2);
    }
  }

  void _startPass(int width) {
    _width = width;
    _at = 0;
    _startPair();
  }

  void _startPair() {
    _pair = _at;
    _low = _at;
    _high = math.min(_at + _width, length);
  }

  /// Merges the next part of a pair.
  void _merge(WorkMeter meter) {
    final middle = math.min(_pair + _width, length);
    final pairEnd = math.min(_pair + 2 * _width, length);
    final end = math.min(_at + _run, pairEnd);
    meter.charge(end - _at);
    while (_at < end) {
      final takeLow = _high >= pairEnd || (_low < middle && _numbers[_low] <= _numbers[_high]);
      _merged[_at++] = _numbers[takeLow ? _low++ : _high++];
    }
    if (_at == pairEnd) _startPair();
    meter.pause();
  }
}
