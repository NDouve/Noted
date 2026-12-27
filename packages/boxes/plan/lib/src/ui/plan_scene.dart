// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import '../../plan_model.dart';
import '../model/plan_geometry.dart' show directionOf;
import '../model/plan_snapshot.dart' show oneLine, roomName;
import '../model/plan_walls.dart' show isPointOutOfBounds;
import 'plan_index.dart';
import 'plan_summary.dart';

/// The farthest a point is drawn. A file can hold any number, and past the
/// plan's own bounds there is nothing to see.
const double _farthest = 1e9;

/// Something of the plan that is drawn.
sealed class PlanShape {
  PlanShape(this.item, this.layer, {required this.bounds, required this.needsRepair});

  final PlanItem item;
  final PlanLayer? layer;

  /// In meters; its top is the lowest y. What is drawn at a fixed size on the
  /// screen has only its point here.
  final Rect bounds;

  final bool needsRepair;

  /// The id, or the empty text for an item this version can't use.
  String get id => switch (item) {
    UsableItem(:final id) => id,
    UnusableItem() => '',
  };
}

/// A stretch of a wall, in meters from its `a`.
typedef WallStretch = ({double from, double to});

final class WallShape extends PlanShape {
  WallShape._(
    this.wall,
    this.solid, {
    required super.bounds,
    required this.roomLeft,
    required this.roomRight,
    required super.needsRepair,
  }) : super(wall, PlanLayer.structure);

  final PlanWall wall;

  /// Where no door or window is.
  final List<WallStretch> solid;

  /// Whether a closed room is on that side of a→b.
  final bool roomLeft;
  final bool roomRight;
}

final class OpeningShape extends PlanShape {
  OpeningShape._(this.opening, this.near, this.far, this.leafEnd, {required super.bounds, required super.needsRepair})
    : super(opening, PlanLayer.structure);

  final PlanOpening opening;

  /// Its two ends on the wall.
  final PlanPoint near;
  final PlanPoint far;

  /// Where a door's open leaf ends; null for a window.
  final PlanPoint? leafEnd;

  /// The end a door turns about, and the end it closes on.
  PlanPoint get hinge => opening.hinge == WallEnd.b ? far : near;
  PlanPoint get latch => opening.hinge == WallEnd.b ? near : far;
}

final class SymbolShape extends PlanShape {
  SymbolShape._(this.symbol, {required super.bounds, required super.needsRepair}) : super(symbol, symbol.layer);

  final PlanSymbol symbol;

  /// Its label on one line, or the empty text.
  late final String label = oneLine(symbol.label);

  late final PlanPoint _across = directionOf(symbol.angle) * (symbol.mirrored ? -symbol.width : symbol.width);
  late final PlanPoint _up = directionOf(symbol.angle + 90) * symbol.height;

  /// The point of the plan at [unit], in a square from -0.5 to 0.5.
  PlanPoint at(Offset unit) => symbol.at + _across * unit.dx + _up * unit.dy;

  /// The other way round; not finite for a symbol without a size.
  Offset unitAt(PlanPoint point) {
    final from = point - symbol.at;
    return Offset(from.dot(_across) / _across.dot(_across), from.dot(_up) / _up.dot(_up));
  }
}

/// A named room: over its closed face, or at the place its name was left.
final class RoomShape extends PlanShape {
  RoomShape._(
    this.room,
    this.face, {
    required super.bounds,
    required this.isLost,
    required this.sharesFace,
    required super.needsRepair,
  }) : super(room, PlanLayer.structure);

  final PlanRoom room;

  /// Null when the name is on no closed room, or the plan isn't checked.
  final PlanFace? face;

  /// The plan is checked, and the name is on no closed room.
  final bool isLost;

  /// Another name is for the same closed room, so neither is on it.
  final bool sharesFace;

  late final String name = roomName(room);
}

final class PinShape extends PlanShape {
  PinShape._(this.pin, {required super.bounds, required super.needsRepair}) : super(pin, PlanLayer.structure);

  final PlanPin pin;
}

/// An entry this version can't use, where it can be read.
final class UnusableShape extends PlanShape {
  UnusableShape._(UnusableItem item, this.place, this.points, {required super.bounds, required super.needsRepair})
    : super(item, item.layer ?? (place.list == PlanList.symbols ? null : PlanLayer.structure));

  final PlanPlace place;

  /// One point, or the two ends of a wall.
  final List<PlanPoint> points;
}

/// What a plan shows, worked out once for each version of its data: a pan or a
/// zoom reads it only.
final class PlanScene {
  /// With [isPicture] it has nothing that is only there for the one who edits:
  /// no mark of a problem, and no name that has lost its room.
  PlanScene(this.data, {this.isPicture = false}) {
    built++;
    _build();
    index = PlanIndex([for (final shape in shapes) shape.bounds]);
  }

  /// How many scenes were made, for the tests that count work.
  static int built = 0;

  final PlanData data;
  final bool isPicture;

  /// How many names without a room a picture leaves out.
  int namesLeftOut = 0;

  /// The tracing image, while it is visible and can be drawn. It is no shape:
  /// nothing selects it or snaps to it.
  PlanImage? image;

  /// What the visible layers have, in the order it is drawn.
  final List<PlanShape> shapes = [];

  late final PlanIndex index;

  /// The closed rooms that show: none while the walls around them are hidden.
  late final List<PlanFace> faces = data.layer(PlanLayer.structure).visible ? data.analysis.faces : const [];

  late final PlanIndex _faceIndex = PlanIndex([for (final face in faces) _around(face.points)!]);

  /// The smallest closed room around [point], of the ones that show.
  PlanFace? faceAt(PlanPoint point) {
    PlanFace? smallest;
    var least = double.infinity;
    _faceIndex.any(Rect.fromLTRB(point.x, point.y, point.x, point.y), (entry) {
      final face = faces[entry];
      if (!face.contains(point)) return false;
      // One is inside the other then, so its rectangle is too.
      final bounds = _around(face.points)!, size = bounds.width * bounds.height;
      if (size < least) {
        smallest = face;
        least = size;
      }
      return false;
    });
    return smallest;
  }

  /// The ids of the items with a problem.
  late final Set<String> repairs = {
    for (final problem in data.analysis.problems)
      // The wall that meets the opening's wall isn't at fault.
      ...problem.kind == PlanProblemKind.jointInOpening ? problem.ids.take(1) : problem.ids,
  };

  bool _marks(String id) => !isPicture && repairs.contains(id);

  /// What assistive technology says for it.
  late final String summary = planSummary(data);

  /// Around everything within the plan's bounds; null when there is nothing.
  Rect? content;

  void _build() {
    final analysis = data.analysis;
    if (data.image case final it? when it.isVisible) {
      if (_around(it.corners) case final bounds?) {
        image = it;
        _show(bounds, it.corners);
      }
    }
    bool shows(PlanLayer? layer) => layer == null || data.layer(layer).visible;

    if (shows(PlanLayer.structure)) _structure(analysis);
    for (final layer in PlanLayer.values.skip(1)) {
      if (!shows(layer)) continue;
      for (final symbol in data.symbols) {
        if (symbol.layer != layer) continue;
        final bounds = _around(symbol.corners);
        if (bounds == null) continue;
        _add(SymbolShape._(symbol, bounds: bounds, needsRepair: _marks(symbol.id)), symbol.bounded);
      }
    }
    if (shows(PlanLayer.structure)) {
      for (final pin in data.pins) {
        final bounds = _around([pin.at]);
        if (bounds != null) _add(PinShape._(pin, bounds: bounds, needsRepair: _marks(pin.id)), [pin.at]);
      }
    }
    for (final list in PlanList.values) {
      for (final (index, item) in data.itemsOf(list).indexed) {
        if (item is! UnusableItem) continue;
        final points = item.points, bounds = _around(points);
        // One point has a mark only.
        if (bounds == null || (isPicture && points.length < 2)) continue;
        final shape = UnusableShape._(
          item,
          (list: list, index: index),
          points,
          bounds: bounds,
          needsRepair: !isPicture,
        );
        if (shows(shape.layer)) _add(shape, points);
      }
    }
  }

  void _structure(PlanAnalysis analysis) {
    // Each corner of a face begins its wall, with the room to the left.
    final roomLeft = <String>{}, roomRight = <String>{};
    for (final face in analysis.faces) {
      for (var i = 0; i < face.key.length; i++) {
        final wall = data[face.key[i]];
        if (wall is! PlanWall) continue;
        final along = face.points[(i + 1) % face.points.length] - face.points[i];
        (along.dot(wall.b - wall.a) > 0 ? roomLeft : roomRight).add(wall.id);
      }
    }
    final openings = <String, List<PlanOpening>>{};
    for (final opening in data.openings) {
      (openings[opening.wall] ??= []).add(opening);
    }
    final onWalls = <OpeningShape>[];
    for (final wall in data.walls) {
      final bounds = _around([wall.a, wall.b]);
      if (bounds == null) continue;
      final its = openings[wall.id] ?? const [];
      _add(
        WallShape._(
          wall,
          _solidOf(wall, its),
          bounds: bounds,
          roomLeft: roomLeft.contains(wall.id),
          roomRight: roomRight.contains(wall.id),
          needsRepair: _marks(wall.id),
        ),
        [wall.a, wall.b],
      );
      if (wall.length == 0) continue;
      for (final opening in its) {
        final near = wall.pointAt(opening.offset), far = wall.pointAt(opening.far);
        PlanPoint? leafEnd;
        if (opening.swing case final swing?) {
          final along = far - near;
          final side = swing == WallSide.left ? PlanPoint(-along.y, along.x) : PlanPoint(along.y, -along.x);
          leafEnd = (opening.hinge == WallEnd.b ? far : near) + side;
        }
        final hinge = opening.hinge == WallEnd.b ? far : near, latch = opening.hinge == WallEnd.b ? near : far;
        final around = _around([near, far, ?leafEnd, if (leafEnd != null) ..._arcReach(hinge, latch, leafEnd)]);
        if (around == null) continue;
        onWalls.add(
          OpeningShape._(opening, near, far, leafEnd, bounds: around, needsRepair: _marks(opening.id)),
        );
      }
    }
    for (final opening in onWalls) {
      _add(opening, [opening.near, opening.far]);
    }
    final sharing = {
      for (final problem in analysis.problems)
        if (problem.kind == PlanProblemKind.roomsShareFace) ...problem.ids,
    };
    for (final room in data.rooms) {
      final face = analysis.faceOfRoom[room.id], points = face?.points ?? [room.at];
      final bounds = _around(points);
      if (bounds == null) continue;
      final isLost = analysis.isChecked && face == null, sharesFace = sharing.contains(room.id);
      // One of two names for a room has a place of its own.
      if (isPicture && isLost && !sharesFace) {
        namesLeftOut++;
        continue;
      }
      _add(
        RoomShape._(
          room,
          face,
          bounds: bounds,
          isLost: isLost && !isPicture,
          sharesFace: sharesFace && !isPicture,
          needsRepair: _marks(room.id),
        ),
        points,
      );
    }
  }

  /// Where the arc from [latch] to [leafEnd] about [hinge] is farthest to the
  /// right, the left, up and down, if that isn't at an end of it.
  static Iterable<PlanPoint> _arcReach(PlanPoint hinge, PlanPoint latch, PlanPoint leafEnd) {
    final closed = latch - hinge, open = leafEnd - hinge, radius = closed.length;
    return [
      for (final way in const [PlanPoint(1, 0), PlanPoint(-1, 0), PlanPoint(0, 1), PlanPoint(0, -1)])
        if (way.dot(closed) > 0 && way.dot(open) > 0) hinge + way * radius,
    ];
  }

  static List<WallStretch> _solidOf(PlanWall wall, List<PlanOpening> openings) {
    final length = wall.length;
    final solid = <WallStretch>[];
    var from = 0.0;
    for (final opening in openings.toList()..sort((a, b) => a.offset.compareTo(b.offset))) {
      if (opening.offset >= length) break;
      if (opening.offset > from) solid.add((from: from, to: opening.offset));
      from = math.max(from, opening.far);
    }
    if (from < length || length == 0) solid.add((from: from, to: length));
    return solid;
  }

  void _add(PlanShape shape, List<PlanPoint> bounded) {
    shapes.add(shape);
    _show(shape.bounds, bounded);
  }

  // The plan's bounds are for the points that are [bounded], as the analysis
  // has it. A symbol or a door reaches past them.
  void _show(Rect bounds, List<PlanPoint> bounded) {
    if (bounded.any(isPointOutOfBounds)) return;
    content = content?.expandToInclude(bounds) ?? bounds;
  }

  /// The rectangle around [points]; null when one can't be drawn.
  static Rect? _around(List<PlanPoint> points) {
    if (points.isEmpty) return null;
    var left = double.infinity, low = double.infinity, right = -double.infinity, high = -double.infinity;
    for (final point in points) {
      // False for NaN too.
      if (!(point.x.abs() <= _farthest && point.y.abs() <= _farthest)) return null;
      left = math.min(left, point.x);
      right = math.max(right, point.x);
      low = math.min(low, point.y);
      high = math.max(high, point.y);
    }
    return Rect.fromLTRB(left, low, right, high);
  }
}
