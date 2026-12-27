// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'model_read_meter.dart';

/// Doubles in a growing array.
final class DoubleBuffer {
  DoubleBuffer(this._meter);

  final ModelReadMeter? _meter;
  Float64List _items = Float64List(24);
  int _length = 0;

  int get length => _length;
  double operator [](int index) => _items[index];

  void add3(double x, double y, double z) {
    if (_length + 3 > _items.length) {
      _items = Float64List(2 * _items.length)..setRange(0, _length, _items);
      _meter?.taken += _items.lengthInBytes;
    }
    _items[_length] = x;
    _items[_length + 1] = y;
    _items[_length + 2] = z;
    _length += 3;
  }

  /// The numbers, in an array of just their size.
  Float64List take() => _items.sublist(0, _length);
}

/// Whole numbers from 0 to 2^32 - 1 in a growing array.
final class IndexBuffer {
  IndexBuffer(this._meter);

  final ModelReadMeter? _meter;
  Uint32List _items = Uint32List(24);
  int _length = 0;

  int get length => _length;
  int operator [](int index) => _items[index];

  void add3(int a, int b, int c) {
    if (_length + 3 > _items.length) {
      _items = Uint32List(2 * _items.length)..setRange(0, _length, _items);
      _meter?.taken += _items.lengthInBytes;
    }
    _items[_length] = a;
    _items[_length + 1] = b;
    _items[_length + 2] = c;
    _length += 3;
  }

  /// The numbers, in an array of just their size.
  Uint32List take() => _items.sublist(0, _length);
}
