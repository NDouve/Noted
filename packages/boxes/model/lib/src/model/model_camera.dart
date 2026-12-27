// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'model_geometry.dart';

/// A rotation as a quaternion, from the model's axes to the view's: X to the
/// right, Y up and Z to the viewer.
final class ModelTurn {
  const ModelTurn._(this.x, this.y, this.z, this.w);

  /// The numbers of a saved view as they are, whose length is 1 to a
  /// thousandth. [of] brings them to 1 before they are looked through.
  const ModelTurn.stored(this.x, this.y, this.z, this.w);

  /// The four numbers brought to length 1; null when that can't be done.
  static ModelTurn? of(double x, double y, double z, double w) {
    final largest = math.max(math.max(x.abs(), y.abs()), math.max(z.abs(), w.abs()));
    if (!(largest > 0 && largest.isFinite)) return null;
    final a = x / largest, b = y / largest, c = z / largest, d = w / largest;
    final length = math.sqrt(a * a + b * b + c * c + d * d);
    return ModelTurn._(a / length, b / length, c / length, d / length);
  }

  static const double _half = math.sqrt1_2;

  /// Looking along +Y, with X to the right and Z up.
  static const ModelTurn front = ModelTurn._(-_half, 0, 0, _half);
  static const ModelTurn back = ModelTurn._(0, _half, _half, 0);
  static const ModelTurn left = ModelTurn._(-0.5, 0.5, 0.5, 0.5);
  static const ModelTurn right = ModelTurn._(-0.5, -0.5, -0.5, 0.5);

  /// Looking down, with X to the right and Y up.
  static const ModelTurn top = ModelTurn._(0, 0, 0, 1);

  /// Looking up, with X to the right.
  static const ModelTurn bottom = ModelTurn._(1, 0, 0, 0);

  /// From the front right corner, above: the three sides at one angle.
  static final ModelTurn corner = () {
    // The front view turned by 45 degrees about Z, then tilted by the angle
    // whose tangent is one over the square root of two.
    const turn = math.pi / 8;
    final tilt = (math.atan(math.sqrt1_2) - math.pi / 2) / 2;
    final a = math.sin(tilt), d = math.cos(tilt), c = -math.sin(turn), e = math.cos(turn);
    return ModelTurn.of(a * e, -a * c, d * c, d * e)!;
  }();

  final double x;
  final double y;
  final double z;
  final double w;

  /// The model's directions to the right, up and to the viewer.
  ModelPoint get toRight => (x: 1 - 2 * (y * y + z * z), y: 2 * (x * y - z * w), z: 2 * (x * z + y * w));
  ModelPoint get toTop => (x: 2 * (x * y + z * w), y: 1 - 2 * (x * x + z * z), z: 2 * (y * z - x * w));
  ModelPoint get toViewer => (x: 2 * (x * z - y * w), y: 2 * (y * z + x * w), z: 1 - 2 * (x * x + y * y));

  @override
  bool operator ==(Object other) => other is ModelTurn && other.x == x && other.y == y && other.z == z && other.w == w;

  @override
  int get hashCode => Object.hash(x, y, z, w);

  @override
  String toString() => 'ModelTurn($x, $y, $z, $w)';
}

/// A place on the view, in logical pixels from its top left. [depth] is in
/// pixels too, and larger nearer to the viewer; the view's center is at 0.
typedef ModelScreenPoint = ({double x, double y, double depth});

/// How a model is looked at, without perspective: the model's [center] is in
/// the middle, and the view's shorter side is [span] long, in the file's unit.
/// It is made from numbers that are finite, and a span above 0.
final class ModelCamera {
  ModelCamera({required this.turn, required this.center, required this.span, required this.width, required this.height})
    : _right = turn.toRight,
      _up = turn.toTop,
      _viewer = turn.toViewer;

  /// Shows all of [bounds], with [margin] logical pixels around it, or less in
  /// a small view.
  factory ModelCamera.fit(
    ModelBounds bounds, {
    ModelTurn? turn,
    required double width,
    required double height,
    double margin = 24,
  }) {
    final by = turn ?? ModelTurn.corner;
    double extent(ModelPoint axis) =>
        axis.x.abs() * bounds.width + axis.y.abs() * bounds.depth + axis.z.abs() * bounds.height;
    final across = extent(by.toRight), high = extent(by.toTop);
    final shorter = math.min(width, height);
    var span = math.max(across, high);
    if (shorter > 0) {
      final space = margin.clamp(0.0, shorter / 4);
      span = shorter * math.max(across / (width - 2 * space), high / (height - 2 * space));
    }
    // What has no size from here, but for rounding, still gets a view.
    if (!(span > 1e-9 * bounds.diagonal)) span = bounds.diagonal > 0 ? bounds.diagonal : 1;
    return ModelCamera(turn: by, center: bounds.center, span: span, width: width, height: height);
  }

  final ModelTurn turn;
  final ModelPoint center;
  final double span;

  /// The view's size in logical pixels.
  final double width;
  final double height;

  final ModelPoint _right;
  final ModelPoint _up;
  final ModelPoint _viewer;

  /// The logical pixels a unit of the file is long.
  double get scale => math.min(width, height) / span;

  /// Where a point of the model is on the view.
  ModelScreenPoint toScreen(ModelPoint point) {
    final x = point.x - center.x, y = point.y - center.y, z = point.z - center.z;
    return (
      x: width / 2 + (x * _right.x + y * _right.y + z * _right.z) * scale,
      y: height / 2 - (x * _up.x + y * _up.y + z * _up.z) * scale,
      depth: (x * _viewer.x + y * _viewer.y + z * _viewer.z) * scale,
    );
  }

  /// The point of the model at a place on the view.
  ModelPoint toModel(double x, double y, {double depth = 0}) {
    final right = (x - width / 2) / scale, up = (height / 2 - y) / scale, near = depth / scale;
    return (
      x: center.x + right * _right.x + up * _up.x + near * _viewer.x,
      y: center.y + right * _right.y + up * _up.y + near * _viewer.y,
      z: center.z + right * _right.z + up * _up.z + near * _viewer.z,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ModelCamera &&
      other.turn == turn &&
      other.center == center &&
      other.span == span &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(turn, center, span, width, height);

  @override
  String toString() => 'ModelCamera($turn, $center, $span, $width x $height)';
}
