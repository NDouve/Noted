// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'json_value.dart';

/// A place in pixels, x right and y down: of a photo as it is shown, or of the
/// frame photos are lined up in.
final class PhotoPoint {
  const PhotoPoint(this.x, this.y);

  final double x;
  final double y;

  bool get isFinite => x.isFinite && y.isFinite;

  PhotoPoint operator +(PhotoPoint other) => PhotoPoint(x + other.x, y + other.y);
  PhotoPoint operator -(PhotoPoint other) => PhotoPoint(x - other.x, y - other.y);

  double distanceTo(PhotoPoint other) {
    final dx = x - other.x, dy = y - other.y;
    return math.sqrt(dx * dx + dy * dy);
  }

  /// This place as a photo's data holds it, to 0.01 pixel.
  PhotoPoint get rounded => PhotoPoint(roundTo(x, 100), roundTo(y, 100));

  /// `[x, y]`.
  List<Object?> get json => List.unmodifiable([jsonNumber(x), jsonNumber(y)]);

  @override
  bool operator ==(Object other) => other is PhotoPoint && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);

  @override
  String toString() => '($x, $y)';
}

/// [value] to one part in [parts]. One so large that a double has no finer part
/// stays as it is: a file can hold any number.
double roundTo(double value, int parts) {
  final scaled = value * parts;
  return scaled.abs() < 9007199254740992 ? scaled.roundToDouble() / parts + 0.0 : value;
}

/// The point [json] is, or null when it isn't two finite numbers.
PhotoPoint? readPoint(Object? json) {
  debugWork++;
  return switch (json) {
    [final num x, final num y] when x.isFinite && y.isFinite => PhotoPoint(x.toDouble(), y.toDouble()),
    _ => null,
  };
}
