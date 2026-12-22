// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui';

import '../../plan_model.dart';
import '../model/plan_geometry.dart' show directionOf;
import 'plan_scene.dart';
import 'plan_symbols.dart';
import 'plan_viewport.dart';

/// What the pointer or the keyboard would do now. None of it is in the plan.
sealed class PlanPreview {
  const PlanPreview();
}

/// The tracing image, moved by [shift].
final class ImagePreview extends PlanPreview {
  const ImagePreview(this.image, this.shift);

  final PlanImage image;
  final PlanPoint shift;
}

/// Where a wall, a measure or a symbol would begin.
final class SpotPreview extends PlanPreview {
  const SpotPreview(this.at);

  final PlanSnap at;
}

/// A line from [from]: a wall, or a measure.
final class LinePreview extends PlanPreview {
  const LinePreview(this.from, this.to, {required this.isMeasure, required this.isRefused});

  final PlanPoint from;

  /// Null while there is only the anchor.
  final PlanSnap? to;

  final bool isMeasure;

  /// It can't be a wall, or it was refused as one.
  final bool isRefused;
}

/// A door or a window on [wall].
final class OpeningPreview extends PlanPreview {
  const OpeningPreview(this.kind, this.wall, this.offset, {required this.refusal, this.isPending = false});

  final OpeningKind kind;
  final PlanWall wall;
  final double offset;

  /// Why it doesn't fit, or null.
  final PlanRefusalReason? refusal;

  /// A finger put it there, and a tap on it places it.
  final bool isPending;

  PlanPoint get near => wall.pointAt(offset);
  PlanPoint get far => wall.pointAt(offset + kind.width);

  /// Where the open leaf of a new door ends; null for a window.
  PlanPoint? get leafEnd {
    if (kind == OpeningKind.window) return null;
    final along = far - near;
    return near + PlanPoint(-along.y, along.x);
  }
}

/// A closed room that would get a name.
final class FacePreview extends PlanPreview {
  const FacePreview(this.face);

  final PlanFace face;
}

final class SymbolPreview extends PlanPreview {
  const SymbolPreview(this.kind, this.at, {required this.angle, required this.mirrored});

  final SymbolKind kind;
  final PlanSnap at;
  final double angle;
  final bool mirrored;

  /// The point of the plan at [unit], in a square from -0.5 to 0.5.
  PlanPoint pointAt(Offset unit) =>
      at.point +
      directionOf(angle) * (kind.width * unit.dx * (mirrored ? -1 : 1)) +
      directionOf(angle + 90) * (kind.height * unit.dy);
}

/// A pin that would be placed, or waits for its page.
final class PinPreview extends PlanPreview {
  const PinPreview(this.at);

  final PlanSnap at;
}

/// The rectangle that selects what is whole inside it.
final class MarqueePreview extends PlanPreview {
  const MarqueePreview(this.from, this.to);

  final PlanPoint from;
  final PlanPoint to;

  /// Its top is the lowest y.
  Rect get area => Rect.fromPoints(Offset(from.x, from.y), Offset(to.x, to.y));
}

/// Items on the way to another place: moved by [shift], or turned by [turn]
/// degrees about [center].
final class DragPreview extends PlanPreview {
  const DragPreview(this.ghost, {this.shift = const PlanPoint(0, 0), this.turn = 0, this.center, this.snap, this.end});

  final PlanGhost ghost;
  final PlanPoint shift;
  final double turn;
  final PlanPoint? center;

  /// What set the place, when something did.
  final PlanSnap? snap;

  /// The other end of the wall whose end is dragged.
  final PlanPoint? end;

  PlanPoint moved(PlanPoint point) {
    final center = this.center;
    if (center == null) return point + shift;
    final from = point - center, across = directionOf(turn);
    return center + PlanPoint(from.x * across.x - from.y * across.y, from.x * across.y + from.y * across.x);
  }
}

/// What goes along with a drag, worked out once when it begins: each move of
/// the pointer only places it.
final class PlanGhost {
  PlanGhost._(this._rigid, this.stretched, this._sliding, this.walls);

  /// The items with [ids], with what is joined to them.
  factory PlanGhost.of(PlanScene scene, Set<String> ids) {
    final graph = scene.data.analysis.walls;
    final joints = {
      for (final (i, wall) in graph.walls.indexed)
        if (ids.contains(wall.id))
          for (final end in WallEnd.values) graph.jointOf(i, end),
    };
    return PlanGhost._with(scene, ids, joints);
  }

  /// The walls that meet in the [end] of the wall with [id].
  factory PlanGhost.ofEnd(PlanScene scene, String id, WallEnd end) {
    final graph = scene.data.analysis.walls, wall = graph.indexOf(id);
    return PlanGhost._with(scene, const {}, {if (wall != null) graph.jointOf(wall, end)});
  }

  factory PlanGhost._with(PlanScene scene, Set<String> ids, Set<int> joints) {
    final graph = scene.data.analysis.walls;
    final whole = <String>{}, touched = <String>{};
    final stretched = <({PlanPoint fixed, PlanPoint moving})>[];
    for (final (i, wall) in graph.walls.indexed) {
      final a = joints.contains(graph.jointOf(i, WallEnd.a)), b = joints.contains(graph.jointOf(i, WallEnd.b));
      if (!a && !b) continue;
      touched.add(wall.id);
      if (a && b) {
        whole.add(wall.id);
      } else {
        stretched.add(a ? (fixed: wall.b, moving: wall.a) : (fixed: wall.a, moving: wall.b));
      }
    }
    final rigid = <PlanShape>[];
    final sliding = <(OpeningShape, PlanPoint)>[];
    for (final shape in scene.shapes) {
      switch (shape) {
        case WallShape():
          if (whole.contains(shape.id)) rigid.add(shape);
        case OpeningShape(:final opening):
          if (whole.contains(opening.wall)) {
            rigid.add(shape);
          } else if (ids.contains(shape.id)) {
            final along = shape.far - shape.near, length = along.length;
            if (length > 0) sliding.add((shape, along * (1 / length)));
          }
        case SymbolShape() || PinShape() || RoomShape(face: null):
          if (ids.contains(shape.id)) rigid.add(shape);
        case RoomShape() || UnusableShape():
          break;
      }
    }
    return PlanGhost._(rigid, stretched, sliding, touched);
  }

  final List<PlanShape> _rigid;

  /// The walls with one end that moves.
  final List<({PlanPoint fixed, PlanPoint moving})> stretched;

  /// Openings without their wall, with the direction they slide in.
  final List<(OpeningShape, PlanPoint)> _sliding;

  /// The ids of the walls that change, which nothing snaps to.
  final Set<String> walls;

  bool get isEmpty => _rigid.isEmpty && stretched.isEmpty && _sliding.isEmpty;

  PlanViewport? _viewport;
  Path _path = Path();

  /// The items that keep their shape, where they are now on the screen. Made
  /// once for a view.
  Path pathIn(PlanViewport viewport) {
    if (viewport == _viewport) return _path;
    _viewport = viewport;
    final path = _path = Path();
    for (final shape in _rigid) {
      switch (shape) {
        case WallShape(:final wall):
          _line(path, viewport, [wall.a, wall.b]);
        case OpeningShape():
          _opening(path, viewport, shape, const PlanPoint(0, 0));
        case SymbolShape():
          for (final line in symbolLines(shape.symbol.kind).outline) {
            _line(path, viewport, [for (final point in line) shape.at(point)]);
          }
        case PinShape(:final pin):
          path.addOval(Rect.fromCircle(center: viewport.toScreen(pin.at), radius: 6));
        case RoomShape(:final room):
          path.addOval(Rect.fromCircle(center: viewport.toScreen(room.at), radius: 6));
        case UnusableShape():
          break;
      }
    }
    return path;
  }

  /// The openings that slide, after a move by [shift].
  Path slidIn(PlanViewport viewport, PlanPoint shift) {
    final path = Path();
    for (final (shape, along) in _sliding) {
      _opening(path, viewport, shape, along * shift.dot(along));
    }
    return path;
  }

  static void _opening(Path path, PlanViewport viewport, OpeningShape shape, PlanPoint by) {
    _line(path, viewport, [shape.near + by, shape.far + by]);
    if (shape.leafEnd case final leafEnd?) _line(path, viewport, [shape.hinge + by, leafEnd + by]);
  }

  static void _line(Path path, PlanViewport viewport, List<PlanPoint> points) {
    for (final (i, point) in points.indexed) {
      final at = viewport.toScreen(point);
      i == 0 ? path.moveTo(at.dx, at.dy) : path.lineTo(at.dx, at.dy);
    }
  }
}

/// The direction from [from] to [to] in degrees, counter-clockwise from +x.
double degreesOf(PlanPoint from, PlanPoint to) {
  final along = to - from;
  return math.atan2(along.y, along.x) * 180 / math.pi;
}
