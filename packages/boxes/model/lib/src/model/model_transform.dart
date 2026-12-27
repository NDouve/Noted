// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'decimal_number.dart';

/// The `transform` of a 3MF: a point is a row, multiplied by three rows of
/// three, plus a fourth row.
final class ModelTransform {
  const ModelTransform._(this._m);

  static final ModelTransform identity = ModelTransform._(
    Float64List.fromList(const [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0]),
  );

  /// Null when [text] isn't twelve numbers with white space between.
  static ModelTransform? tryParse(String text) {
    // No twelve sensible numbers are longer.
    if (text.length > 2000) return null;
    final words = text.split(_space).where((word) => word.isNotEmpty).toList();
    if (words.length != 12) return null;
    final m = Float64List(12);
    for (var i = 0; i < 12; i++) {
      final value = parseDecimalText(words[i]);
      if (value == null) return null;
      m[i] = value;
    }
    return ModelTransform._(m);
  }

  static final RegExp _space = RegExp(r'[ \t\r\n]');

  final Float64List _m;

  double x(double x, double y, double z) => x * _m[0] + y * _m[3] + z * _m[6] + _m[9];
  double y(double x, double y, double z) => x * _m[1] + y * _m[4] + z * _m[7] + _m[10];
  double z(double x, double y, double z) => x * _m[2] + y * _m[5] + z * _m[8] + _m[11];

  /// This one first, then [outer].
  ModelTransform then(ModelTransform outer) {
    if (identical(this, identity)) return outer;
    if (identical(outer, identity)) return this;
    final out = Float64List(12), o = outer._m;
    for (var row = 0; row < 4; row++) {
      for (var column = 0; column < 3; column++) {
        var sum = row == 3 ? o[9 + column] : 0.0;
        for (var i = 0; i < 3; i++) {
          sum += _m[3 * row + i] * o[3 * i + column];
        }
        out[3 * row + column] = sum;
      }
    }
    return ModelTransform._(out);
  }

  /// 1, or -1 when it mirrors, or 0 when it flattens: when the volume it makes
  /// of a cube is only rounding. Rows are brought to length 1 first, so neither
  /// very small nor very large scales matter.
  int get side {
    final rows = Float64List(9);
    for (var row = 0; row < 3; row++) {
      final a = _m[3 * row], b = _m[3 * row + 1], c = _m[3 * row + 2];
      final largest = math.max(a.abs(), math.max(b.abs(), c.abs()));
      if (largest == 0) return 0;
      final x = a / largest, y = b / largest, z = c / largest;
      final length = math.sqrt(x * x + y * y + z * z);
      rows[3 * row] = x / length;
      rows[3 * row + 1] = y / length;
      rows[3 * row + 2] = z / length;
    }
    final volume =
        rows[0] * (rows[4] * rows[8] - rows[5] * rows[7]) -
        rows[1] * (rows[3] * rows[8] - rows[5] * rows[6]) +
        rows[2] * (rows[3] * rows[7] - rows[4] * rows[6]);
    if (volume.abs() <= 1e-12) return 0;
    return volume < 0 ? -1 : 1;
  }
}
