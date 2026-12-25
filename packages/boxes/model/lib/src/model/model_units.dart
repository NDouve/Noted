// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'model_geometry.dart';
import 'model_file_unit.dart';

/// The units a model's lengths are shown in: to 0.01 mm or 0.001 in. The code
/// is the value in the data.
enum ModelUnits {
  mm('mm', ModelFileUnit.mm, 2),
  inch('in', ModelFileUnit.inch, 3);

  const ModelUnits(this.code, this._unit, this._decimals);

  final String code;
  final ModelFileUnit _unit;
  final int _decimals;

  static ModelUnits? tryParse(Object? code) => values.where((units) => units.code == code).firstOrNull;

  /// `712.5 mm` or `1,204.125 in`, of a length in the file's unit; `?` when it
  /// is no finite number, and `< 0.01 mm` when it would be written as 0 but
  /// isn't.
  String length(double value, ModelFileUnit unit) => '${_number(value, unit)} $code';

  /// `450 x 600 x 180 mm`.
  String size(ModelPoint size, ModelFileUnit unit) =>
      '${[size.x, size.y, size.z].map((value) => _number(value, unit)).join(' x ')} $code';

  String _number(double value, ModelFileUnit unit) {
    final shown = unit == _unit ? value : value * unit.millimeters / _unit.millimeters;
    if (!shown.isFinite) return '?';
    final rounded = _round(shown, _decimals);
    // Not 0, so it doesn't look like no length.
    if (rounded == 0 && value != 0) return '< ${math.pow(10, -_decimals)}';
    return _written(rounded, _decimals);
  }
}

/// Half away from zero. A half that a double holds a hair short of still counts
/// as one; what makes up for that stays far below a digit, so nothing else is
/// rounded up.
double _round(double value, int decimals) {
  if (value.abs() >= 1e15) return value;
  final factor = math.pow(10, decimals).toDouble();
  final scaled = value.abs() * factor;
  final rounded = (scaled + math.min(1e-9 + scaled * 1e-15, 1e-6)).roundToDouble() / factor;
  return value < 0 && rounded != 0 ? -rounded : rounded;
}

/// With a comma between the thousands, and without zeros at the end.
String _written(double rounded, int decimals) {
  final text = rounded.toStringAsFixed(decimals);
  // Written with an exponent.
  if (text.contains('e')) return text;
  final point = text.indexOf('.');
  final fraction = text.substring(point).replaceFirst(RegExp(r'\.?0+$'), '');
  return text.substring(0, point).replaceAllMapped(RegExp(r'\d(?=(?:\d{3})+$)'), (match) => '${match[0]},') + fraction;
}
