// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

/// Whole numbers in a growing array.
final class IntBuffer {
  Int32List _items = Int32List(16);
  int _length = 0;

  int get length => _length;
  int operator [](int index) => _items[index];
  void operator []=(int index, int value) => _items[index] = value;

  void add(int value) {
    if (_length == _items.length) _items = Int32List(_length * 2)..setRange(0, _length, _items);
    _items[_length++] = value;
  }

  void clear() => _length = 0;

  /// The numbers, in an array of just their size.
  Int32List take() => _items.sublist(0, _length);
}

/// Longitudes and latitudes in a growing array. Its lengths and indexes are in
/// vertices.
final class CoordinateBuffer {
  Float64List _items = Float64List(32);
  int _length = 0;

  int get length => _length;

  void add(double longitude, double latitude) {
    _reserve(1);
    _items[2 * _length] = longitude;
    _items[2 * _length + 1] = latitude;
    _length++;
  }

  /// Adds the vertex at [index] again.
  void repeat(int index) => add(_items[2 * index], _items[2 * index + 1]);

  void addAll(CoordinateBuffer other) {
    _reserve(other._length);
    _items.setRange(2 * _length, 2 * (_length + other._length), other._items);
    _length += other._length;
  }

  bool same(int a, int b) => _items[2 * a] == _items[2 * b] && _items[2 * a + 1] == _items[2 * b + 1];

  void clear() => _length = 0;

  /// The coordinates, in an array of just their size.
  Float64List take() => _items.sublist(0, 2 * _length);

  void _reserve(int more) {
    final wanted = 2 * (_length + more);
    if (wanted <= _items.length) return;
    final doubled = 2 * _items.length;
    _items = Float64List(wanted > doubled ? wanted : doubled)..setRange(0, 2 * _length, _items);
  }
}

/// The parts of one kind that a placemark has.
final class PlacemarkParts {
  final CoordinateBuffer coordinates = CoordinateBuffer();
  final IntBuffer _starts = IntBuffer();
  int _open = 0;
  int _mark = 0;

  bool get isEmpty => _starts.length == 0;

  /// The vertices of the part that is being read.
  int get openLength => coordinates.length - _open;

  void mark() => _mark = _starts.length;
  bool get addedSinceMark => _starts.length > _mark;

  void open() => _open = coordinates.length;

  /// Ends the part; one without a vertex isn't a part. True when a [ring] had
  /// to be closed with one more vertex.
  bool close({required bool ring}) {
    if (openLength == 0) return false;
    _starts.add(_open);
    if (!ring || coordinates.same(_open, coordinates.length - 1)) return false;
    coordinates.repeat(_open);
    return true;
  }

  /// Moves the parts to the end of a layer's.
  void moveTo(IntBuffer partStarts, CoordinateBuffer layer) {
    for (var i = 0; i < _starts.length; i++) {
      partStarts.add(layer.length + _starts[i]);
    }
    layer.addAll(coordinates);
    _starts.clear();
    coordinates.clear();
  }
}

/// Reads the text of a `coordinates` element, which can come in any number of
/// pieces, cut anywhere: `longitude,latitude[,height]`, separated by white
/// space. White space beside a comma belongs to the comma.
final class CoordinateScanner {
  CoordinateScanner({required this.onVertex, required this.onDamaged});

  final void Function(double longitude, double latitude, double height) onVertex;
  final Never Function(String reason) onDamaged;

  /// The longest number, in characters.
  static const int _numberLength = 100;

  /// The beginning of a number that the last piece ended in.
  String _carry = '';
  final Float64List _tuple = Float64List(3);
  int _count = 0;
  bool _comma = false;

  void add(String text) {
    var from = -1;
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      final space = unit == 0x20 || (unit >= 0x09 && unit <= 0x0D);
      if (!space && unit != 0x2C) {
        if (from < 0) from = i;
        continue;
      }
      if (from >= 0 || _carry.isNotEmpty) _number(from < 0 ? '' : text.substring(from, i));
      from = -1;
      if (space) continue;
      if (_count == 0 || _comma) _bad();
      _comma = true;
    }
    if (from < 0) return;
    if (_carry.length + text.length - from > _numberLength) _bad();
    _carry += text.substring(from);
  }

  void end() {
    if (_carry.isNotEmpty) _number('');
    if (_comma) _bad();
    if (_count > 0) _vertex();
  }

  void _number(String rest) {
    if (_carry.length + rest.length > _numberLength) _bad();
    final text = _carry + rest;
    _carry = '';
    // "NaN" and "Infinity" are numbers to the parser.
    final value = _digits.hasMatch(text) ? double.tryParse(text) : null;
    if (value == null || !value.isFinite) _bad();
    if (_count > 0 && !_comma) _vertex();
    if (_count == 3) _bad();
    _tuple[_count++] = value;
    _comma = false;
  }

  static final RegExp _digits = RegExp(r'^[-+0-9.eE]+$');

  void _vertex() {
    if (_count < 2) _bad();
    if (!(_tuple[0].abs() <= 180 && _tuple[1].abs() <= 90)) {
      onDamaged('has a coordinate that isn’t a longitude and latitude.');
    }
    onVertex(_tuple[0], _tuple[1], _count == 3 ? _tuple[2] : 0);
    _count = 0;
  }

  Never _bad() => onDamaged('has coordinates that can’t be read.');
}
