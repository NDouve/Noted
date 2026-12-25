// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui';

import '../../plan_model.dart';
import '../model/plan_geometry.dart' show directionOf;
import 'plan_frame.dart';
import 'plan_index.dart';
import 'plan_scene.dart';
import 'plan_viewport.dart';

/// How exactly a pointer aims, in logical pixels.
enum PlanAim {
  /// A mouse or a pen.
  fine(snap: pointerSnapRadius, hit: 8, slop: 6),

  /// A finger: its targets are 44 pixels wide.
  coarse(snap: touchSnapRadius, hit: 22, slop: 10);

  const PlanAim({required this.snap, required this.hit, required this.slop});

  /// The snap radius.
  final double snap;

  /// How far from an item's edge a press still takes it.
  final double hit;

  /// How far a press moves before it is a drag.
  final double slop;
}

/// Finds what is at a place of one view, through the plan's index.
final class PlanHits {
  PlanHits(this.frame);

  /// How many shapes were measured, for the tests that count work.
  static int measured = 0;

  /// The most shapes one search measures: more than a plan at its caps has. A
  /// file can hold any number in one place.
  static const int most = 6000;

  /// How far from its bounds an item is drawn, at most.
  static const double _drawnPast = 32;

  final PlanFrame frame;

  PlanScene get _scene => frame.scene;
  PlanViewport get _view => frame.viewport;

  // A room is taken by its name: the rest of it is free for a marquee.
  late final List<PlacedLabel> _names = [
    for (final label in frame.labels)
      if (label.shape is RoomShape) label,
  ];
  late final PlanIndex _nameIndex = PlanIndex([for (final name in _names) name.rect]);

  /// Whether the item can change: its layer is shown and not locked.
  bool isOpen(PlanShape shape) => switch (shape.layer) {
    null => true,
    final layer => !_scene.data.layer(layer).locked,
  };

  /// What a press at [at] takes: an item under it before one near it, then the
  /// nearest, then the one drawn last. A room's name comes after everything
  /// else at the same distance. Null when nothing that can change is there.
  PlanShape? at(Offset at, PlanAim aim) {
    PlanShape? best;
    var least = double.infinity, order = -1, count = 0;
    _scene.index.any(_around(at, aim.hit + _drawnPast), (entry) {
      final shape = _scene.shapes[entry];
      if (shape is RoomShape || !isOpen(shape)) return false;
      measured++;
      final distance = _distance(shape, at);
      if (distance <= aim.hit && (distance < least || distance == least && entry > order)) {
        best = shape;
        least = distance;
        order = entry;
      }
      return ++count >= most;
    });
    _nameIndex.any(Rect.fromCircle(center: at, radius: aim.hit), (entry) {
      final name = _names[entry];
      if (!isOpen(name.shape)) return false;
      measured++;
      final distance = _toRect(at, name.rect);
      if (distance <= aim.hit && distance < least) {
        best = name.shape;
        least = distance;
      }
      return ++count >= most;
    });
    return best;
  }

  /// The walls that touch the square of [radius] pixels around [at].
  List<WallShape> wallsNear(Offset at, double radius) {
    final walls = <WallShape>[];
    var count = 0;
    _scene.index.any(_around(at, radius), (entry) {
      measured++;
      if (_scene.shapes[entry] case final WallShape wall) walls.add(wall);
      return ++count >= most;
    });
    return walls;
  }

  /// The wall nearest to [at] within reach of it, the one drawn last of two.
  WallShape? wallAt(Offset at, PlanAim aim) {
    WallShape? best;
    var least = double.infinity;
    for (final wall in wallsNear(at, aim.hit + frame.wallWidth)) {
      final distance = _distance(wall, at);
      if (distance > aim.hit || distance > least) continue;
      if (distance == least && wall.id.compareTo(best!.id) < 0) continue;
      best = wall;
      least = distance;
    }
    return best;
  }

  /// The items that can change and are whole inside [area] of the plan.
  List<PlanShape> within(Rect area) {
    final found = <int>[];
    _scene.index.any(area, (entry) {
      measured++;
      final shape = _scene.shapes[entry], bounds = shape.bounds;
      if (bounds.left >= area.left &&
          bounds.top >= area.top &&
          bounds.right <= area.right &&
          bounds.bottom <= area.bottom &&
          isOpen(shape)) {
        found.add(entry);
      }
      return false;
    });
    return [for (final entry in found..sort()) _scene.shapes[entry]];
  }

  Rect _around(Offset at, double radius) => _view.planRect(Rect.fromCircle(center: at, radius: radius));

  /// How far [at] is from what is drawn of [shape]; 0 on it.
  double _distance(PlanShape shape, Offset at) {
    double line(PlanPoint a, PlanPoint b, double width) =>
        math.max(0, distanceToLine(at, _view.toScreen(a), _view.toScreen(b)) - width / 2);
    switch (shape) {
      case WallShape(:final wall):
        return line(wall.a, wall.b, frame.wallWidth);
      case OpeningShape(:final near, :final far, :final leafEnd):
        final gap = line(near, far, frame.wallWidth);
        return leafEnd == null ? gap : math.min(gap, line(shape.hinge, leafEnd, 0));
      case SymbolShape(:final symbol):
        final from = _view.toPlan(at) - symbol.at;
        double past(PlanPoint along, double size) => math.max(0, from.dot(along).abs() - size / 2);
        final across = past(directionOf(symbol.angle), symbol.width);
        final up = past(directionOf(symbol.angle + 90), symbol.height);
        return math.sqrt(across * across + up * up) * _view.scale;
      case PinShape():
        return _toRect(at, frame.drawnRect(shape));
      case UnusableShape(:final points):
        final marker = Rect.fromCenter(
          center: _view.toScreen(points.first),
          width: planMarkerSize,
          height: planMarkerSize,
        );
        return math.min(_toRect(at, marker), line(points.first, points.last, 2));
      case RoomShape():
        return double.infinity;
    }
  }

  static double _toRect(Offset at, Rect rect) {
    final across = math.max(0.0, math.max(rect.left - at.dx, at.dx - rect.right));
    final down = math.max(0.0, math.max(rect.top - at.dy, at.dy - rect.bottom));
    return math.sqrt(across * across + down * down);
  }
}

/// How far [at] is from the line from [a] to [b].
double distanceToLine(Offset at, Offset a, Offset b) {
  final along = b - a, square = along.distanceSquared;
  final share = square == 0 ? 0.0 : (((at - a).dx * along.dx + (at - a).dy * along.dy) / square).clamp(0.0, 1.0);
  return (at - (a + along * share)).distance;
}
