// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'photo_point.dart';
import 'photos_limits.dart';

/// Two matching places: [at] on one photo, and [to] on another or in the frame.
typedef PhotoPair = ({PhotoPoint at, PhotoPoint to});

/// Moves, turns and scales evenly; never mirrors.
final class PhotoTransform {
  const PhotoTransform._(this._a, this._b, this._x, this._y);

  static const PhotoTransform identity = PhotoTransform._(1, 0, 0, 0);

  /// The one that brings each `at` of [pairs] nearest to its `to`, by least
  /// squares. Null when they give none.
  static PhotoTransform? fit(List<PhotoPair> pairs) {
    if (pairs.length < 2) return null;
    var atX = 0.0, atY = 0.0, toX = 0.0, toY = 0.0;
    for (final (:at, :to) in pairs) {
      atX += at.x / pairs.length;
      atY += at.y / pairs.length;
      toX += to.x / pairs.length;
      toY += to.y / pairs.length;
    }
    var along = 0.0, across = 0.0, size = 0.0;
    for (final (:at, :to) in pairs) {
      final px = at.x - atX, py = at.y - atY, qx = to.x - toX, qy = to.y - toY;
      along += px * qx + py * qy;
      across += px * qy - py * qx;
      size += px * px + py * py;
    }
    final a = along / size, b = across / size;
    final made = PhotoTransform._(a, b, toX - (a * atX - b * atY), toY - (b * atX + a * atY));
    return made.scale > 0 && made.scale.isFinite && made._x.isFinite && made._y.isFinite ? made : null;
  }

  // x' = a x - b y + _x, y' = b x + a y + _y.
  final double _a;
  final double _b;
  final double _x;
  final double _y;

  double get scale => math.sqrt(_a * _a + _b * _b);

  /// The turn in radians, clockwise as y runs down.
  double get turn => math.atan2(_b, _a);

  /// Where the photo's top left corner comes.
  PhotoPoint get offset => PhotoPoint(_x, _y);

  PhotoPoint apply(PhotoPoint point) => PhotoPoint(_a * point.x - _b * point.y + _x, _b * point.x + _a * point.y + _y);

  /// The one that takes this back.
  PhotoTransform get inverse {
    final size = _a * _a + _b * _b, a = _a / size, b = -_b / size;
    return PhotoTransform._(a, b, -(a * _x - b * _y), -(b * _x + a * _y));
  }

  /// This one, then [next]. From photo X to photo Y in one frame:
  /// `x.transform.then(y.transform.inverse)`.
  PhotoTransform then(PhotoTransform next) {
    final offset = next.apply(this.offset);
    return PhotoTransform._(next._a * _a - next._b * _b, next._b * _a + next._a * _b, offset.x, offset.y);
  }
}

/// How a photo lies in the frame the lined-up photos share.
final class PhotoAlign {
  const PhotoAlign._(this.isFrame, this.pairs, this.transform);

  /// Whether the frame is this photo's own pixels.
  final bool isFrame;

  /// The matched places, 2 or 3, `to` in the frame. Empty for the frame photo.
  final List<PhotoPair> pairs;

  /// From the photo's pixels to the frame.
  final PhotoTransform transform;

  /// Whether the places were matched on the frame photo itself. Those are finer
  /// than a photo's own places when they went through the line-up of another
  /// photo, whose error they have too.
  bool get isDirect => pairs.every(
    (pair) => roundTo(pair.to.x, 100) == pair.to.x && roundTo(pair.to.y, 100) == pair.to.y,
  );

  /// The greatest distance left between a matched pair, in the photo's pixels.
  /// Null for the frame photo, and for two pairs: they always fit exactly.
  double? get errorPixels {
    if (pairs.length < 3) return null;
    var most = 0.0;
    for (final (:at, :to) in pairs) {
      most = math.max(most, transform.apply(at).distanceTo(to));
    }
    return most / transform.scale;
  }
}

/// The align [json] is, or null when it can't be used.
PhotoAlign? readAlign(Object? json) {
  if (json is! Map) return null;
  if (json['frame'] == true) return const PhotoAlign._(true, [], PhotoTransform.identity);
  final points = json['points'];
  if (points is! List || points.length < 2 || points.length > 3) return null;
  final pairs = <PhotoPair>[];
  for (final pair in points) {
    if (pair is! Map) return null;
    final at = readPoint(pair['at']), to = readPoint(pair['to']);
    if (at == null || to == null || !isInFrameLimits(to)) return null;
    pairs.add((at: at, to: to));
  }
  if (arePointsTooClose([for (final pair in pairs) pair.at])) return null;
  final transform = PhotoTransform.fit(pairs);
  // A hair of rounding at either end is no other scale.
  return transform == null ||
          transform.scale < PhotosLimits.alignScaleLeast - 1e-9 ||
          transform.scale > PhotosLimits.alignScaleMost + 1e-9
      ? null
      : PhotoAlign._(false, List.unmodifiable(pairs), transform);
}

bool isInFrameLimits(PhotoPoint point) =>
    point.x.abs() <= PhotosLimits.frameCoordinate && point.y.abs() <= PhotosLimits.frameCoordinate;

/// Whether two of a photo's [points] are too near each other to line it up.
bool arePointsTooClose(List<PhotoPoint> points) {
  for (var i = 0; i < points.length; i++) {
    for (var j = 0; j < i; j++) {
      if (points[i].distanceTo(points[j]) < PhotosLimits.alignPixels) return true;
    }
  }
  return false;
}
