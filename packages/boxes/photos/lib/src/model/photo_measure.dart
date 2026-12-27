// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'photo_point.dart';
import 'photos_limits.dart';
import 'photos_text.dart';
import 'photos_units.dart';

/// What to say with every scale, once.
const String scaleSentence = 'Lengths are right only on the surface the scale was set on.';

/// What to show for a photo's date that isn't known.
const String noDateText = 'No date';

/// What to say beside a length in photo pixels.
const String noScaleText = 'No scale';

/// A photo's scale: two points and the length between them.
final class PhotoScale {
  const PhotoScale._(this.a, this.b, this.meters, this.metersPerPixel);

  final PhotoPoint a;
  final PhotoPoint b;
  final double meters;
  final double metersPerPixel;
}

/// The scale [json] is, or null when it can't be used.
PhotoScale? readScale(Object? json) {
  if (json is! Map) return null;
  final a = readPoint(json['a']), b = readPoint(json['b']), meters = json['meters'];
  if (a == null || b == null || meters is! num || !(meters > 0) || meters > PhotosLimits.scaleMeters) return null;
  final pixels = a.distanceTo(b);
  final perPixel = meters / pixels;
  return pixels >= PhotosLimits.scalePixels && perPixel > 0 ? PhotoScale._(a, b, meters.toDouble(), perPixel) : null;
}

/// How long a mark is: in photo pixels, and in meters when its photo has a
/// scale.
final class PhotoLength {
  const PhotoLength(this.pixels, this.metersPerPixel);

  final double pixels;
  final double? metersPerPixel;

  bool get isScaled => metersPerPixel != null;

  double? get meters => metersPerPixel == null ? null : pixels * metersPerPixel!;

  /// The number alone: in [unit], or in photo pixels with one decimal.
  String number(PhotosUnit unit) => meters == null ? fixed(pixels, 1) : unit.number(meters!);

  /// `12.30 cm`, or `123.0` without a scale: show [noScaleText] with that.
  String text(PhotosUnit unit) => meters == null ? number(unit) : unit.length(meters!);
}

/// The length of the path through [points], and back to the first when
/// [closed].
double pathLength(List<PhotoPoint> points, {bool closed = false}) {
  var length = 0.0;
  for (var i = 1; i < points.length; i++) {
    length += points[i - 1].distanceTo(points[i]);
  }
  return closed && points.length > 1 ? length + points.last.distanceTo(points.first) : length;
}
