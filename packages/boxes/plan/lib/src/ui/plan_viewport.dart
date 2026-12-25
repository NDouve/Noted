// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../plan_model.dart';

/// The scale of a plan with nothing in it, in logical pixels per meter.
const double defaultPlanScale = 100;

/// The largest scale a fit gives: a plan of one chair isn't blown up to the
/// whole window.
const double largestFittedScale = 400;

const double smallestPlanScale = 5;
const double largestPlanScale = 5000;

/// The part of a plan that shows in a [size]: the point at its middle, and how
/// large a meter is.
@immutable
final class PlanViewport {
  const PlanViewport({required this.size, required this.center, required this.scale});

  /// Shows all of [content], a rectangle in the plan. Null is an empty plan,
  /// with its origin in the middle. There are [leastSpace] pixels around it, or
  /// a quarter of a small view.
  factory PlanViewport.fitted(Size size, Rect? content, {double leastSpace = 8}) {
    if (content == null) return PlanViewport(size: size, center: const PlanPoint(0, 0), scale: defaultPlanScale);
    // Room for the lengths beside the outer walls.
    final space = (size.shortestSide * 0.12).clamp(math.max(8.0, math.min(leastSpace, size.shortestSide / 4)), 56.0);
    final scale = math.min(
      math.max(1, size.width - 2 * space) / math.max(1e-6, content.width),
      math.max(1, size.height - 2 * space) / math.max(1e-6, content.height),
    );
    return PlanViewport(
      size: size,
      center: PlanPoint(content.center.dx, content.center.dy),
      scale: math.min(scale, largestFittedScale),
    );
  }

  final Size size;
  final PlanPoint center;

  /// Logical pixels per meter.
  final double scale;

  Offset toScreen(PlanPoint point) =>
      Offset(size.width / 2 + (point.x - center.x) * scale, size.height / 2 - (point.y - center.y) * scale);

  PlanPoint toPlan(Offset point) =>
      PlanPoint(center.x + (point.dx - size.width / 2) / scale, center.y - (point.dy - size.height / 2) / scale);

  /// The rectangle of the plan under [area] of the screen: its top is the
  /// lowest y.
  Rect planRect(Rect area) {
    final a = toPlan(area.bottomLeft), b = toPlan(area.topRight);
    return Rect.fromLTRB(a.x, a.y, b.x, b.y);
  }

  /// Where the rectangle [bounds] of the plan is on the screen.
  Rect screenRect(Rect bounds) => Rect.fromPoints(
    toScreen(PlanPoint(bounds.left, bounds.top)),
    toScreen(PlanPoint(bounds.right, bounds.bottom)),
  );

  /// The view with the plan moved by [delta] on the screen.
  PlanViewport pannedBy(Offset delta) =>
      _at(PlanPoint(center.x - delta.dx / scale, center.y + delta.dy / scale), scale);

  /// The view at [scale] with the plan's point under [focal] still there.
  PlanViewport scaledTo(double scale, Offset focal) {
    final kept = toPlan(focal);
    return _at(
      PlanPoint(kept.x - (focal.dx - size.width / 2) / scale, kept.y + (focal.dy - size.height / 2) / scale),
      scale,
    );
  }

  PlanViewport resized(Size size) => PlanViewport(size: size, center: center, scale: scale);

  PlanViewport _at(PlanPoint center, double scale) {
    double bounded(double value) => value.clamp(-PlanLimits.coordinate, PlanLimits.coordinate);
    return PlanViewport(size: size, center: PlanPoint(bounded(center.x), bounded(center.y)), scale: scale);
  }

  @override
  bool operator ==(Object other) =>
      other is PlanViewport && other.size == size && other.center == center && other.scale == scale;

  @override
  int get hashCode => Object.hash(size, center, scale);
}

/// Where the user left a plan, whatever the size of its view.
typedef PlanPlaceInView = ({PlanPoint center, double scale});

/// The pan and zoom of a plan that is worked in. It is fitted until the user
/// moves it, and an edit never moves it.
final class PlanViewController extends ChangeNotifier {
  PlanViewController({this.onMoved});

  /// Hears where the user moved the plan to, and null when it is fitted again.
  final void Function(PlanPlaceInView? place)? onMoved;

  PlanViewport? _viewport;
  PlanPlaceInView? _start;
  Rect? _content;
  bool _moved = false;

  /// The view. It is there once [layout] was called.
  PlanViewport get viewport => _viewport!;
  bool get isLaidOut => _viewport != null;

  /// Starts over at [place], or fitted, at the next [layout].
  void restart(PlanPlaceInView? place) {
    _viewport = null;
    _start = place;
    _moved = place != null;
  }

  /// Takes the [size] of the view and the bounds of what the plan shows. Tells
  /// no listener: it is called while they are built.
  void layout(Size size, Rect? content) {
    _content = content;
    final now = _viewport;
    if (now == null) {
      _viewport = switch (_start) {
        (:final center, :final scale) => PlanViewport(size: size, center: center, scale: scale),
        null => PlanViewport.fitted(size, content),
      };
    } else if (now.size != size) {
      _viewport = _moved ? now.resized(size) : PlanViewport.fitted(size, content);
    }
  }

  /// The least scale: a large plan can always be shown whole.
  double get leastScale => math.min(smallestPlanScale, PlanViewport.fitted(viewport.size, _content).scale);

  void panBy(Offset delta) => _move(viewport.pannedBy(delta));

  /// Zooms to [scale] about [focal], or about the middle.
  void scaleTo(double scale, [Offset? focal]) {
    if (!scale.isFinite) return;
    _move(viewport.scaledTo(scale.clamp(leastScale, largestPlanScale), focal ?? viewport.size.center(Offset.zero)));
  }

  void zoomBy(double factor, [Offset? focal]) => scaleTo(viewport.scale * factor, focal);

  /// Pans as little as shows [area] of the plan, or part of one that is larger
  /// than the view.
  void reveal(Rect area) {
    final size = viewport.size, on = viewport.screenRect(area);
    final edge = math.min(24.0, size.shortestSide / 8);
    double shift(double low, double high, double space) {
      if (high - low > space - 2 * edge) return high < edge || low > space - edge ? space / 2 - (low + high) / 2 : 0;
      return low < edge ? edge - low : math.min(0, space - edge - high);
    }

    final by = Offset(shift(on.left, on.right, size.width), shift(on.top, on.bottom, size.height));
    if (by.distance > 0.5) panBy(by);
  }

  /// Shows the whole plan.
  void fit() {
    _moved = false;
    _viewport = PlanViewport.fitted(viewport.size, _content);
    onMoved?.call(null);
    notifyListeners();
  }

  void _move(PlanViewport next) {
    if (next == _viewport) return;
    _moved = true;
    _viewport = next;
    onMoved?.call((center: next.center, scale: next.scale));
    notifyListeners();
  }
}
