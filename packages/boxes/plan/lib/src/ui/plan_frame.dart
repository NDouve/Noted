// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../plan_model.dart';
import 'plan_look.dart';
import 'plan_scene.dart';
import 'plan_strokes.dart' show clipSegment;
import 'plan_viewport.dart';

/// The height of a pin on the screen, from its point to its top.
const double planPinHeight = 24;

/// The width of the marker of an entry this version can't use.
const double planMarkerSize = 14;

/// What is selected and what the pointer is over.
@immutable
final class PlanMarks {
  const PlanMarks({this.selected = const {}, this.places = const {}, this.hovered});

  /// Ids of items.
  final Set<String> selected;

  /// Entries this version can't use have no id.
  final Set<PlanPlace> places;

  final String? hovered;

  bool isSelected(PlanShape shape) =>
      shape is UnusableShape ? places.contains(shape.place) : selected.contains(shape.id);

  bool isHovered(PlanShape shape) => shape is! UnusableShape && shape.id == hovered;

  @override
  bool operator ==(Object other) =>
      other is PlanMarks &&
      setEquals(other.selected, selected) &&
      setEquals(other.places, places) &&
      other.hovered == hovered;

  @override
  int get hashCode => Object.hash(selected.length, places.length, hovered);
}

/// The laid-out texts of a plan, the [limit] used last.
final class PlanTexts {
  /// More than one view can ask for: two for each label it tries.
  static const int limit = 2 * PlanFrame.mostLabels + 100;

  static const double _widest = 180;

  /// How many texts were laid out, for the tests that count work.
  static int layouts = 0;

  final LinkedHashMap<(PlanTextKind, PlanTone, String), TextPainter> _kept = LinkedHashMap();
  PlanLook? _look;

  TextPainter of(PlanLook look, PlanTextKind kind, PlanTone tone, String text) {
    if (look != _look) {
      dispose();
      _look = look;
    }
    final key = (kind, tone, text);
    var painter = _kept.remove(key);
    if (painter == null) {
      layouts++;
      painter = TextPainter(
        text: TextSpan(text: text, style: look.style(kind, tone)),
        textDirection: TextDirection.ltr,
        textScaler: look.scaler,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: _widest);
      if (_kept.length >= limit) _kept.remove(_kept.keys.first)!.dispose();
    }
    return _kept[key] = painter;
  }

  void dispose() {
    for (final painter in _kept.values) {
      painter.dispose();
    }
    _kept.clear();
  }
}

/// A label that has its place.
final class PlacedLabel {
  const PlacedLabel(this.shape, this.lines, this.rect, {required this.isSelected});

  final PlanShape shape;
  final List<TextPainter> lines;
  final Rect rect;
  final bool isSelected;
}

/// What one view of a plan shows: the shapes in it, and the labels that have
/// room.
final class PlanFrame {
  PlanFrame({
    required this.scene,
    required this.viewport,
    required this.marks,
    required this.look,
    required PlanTexts texts,
  }) {
    final area = viewport.planRect((Offset.zero & viewport.size).inflate(_reach));
    if (!viewport.size.isEmpty) {
      scene.index.any(area, (entry) {
        _entries.add(entry);
        return false;
      });
    }
    _entries.sort();
    shapes = [for (final entry in _entries) scene.shapes[entry]];
    _Labels(this, texts).place();
  }

  /// How far a pin, a label or a wall's edge is from its item, at most.
  static const double _reach = 32;

  /// The most labels one view tries. The ones after them count as hidden.
  static const int mostLabels = 5000;

  final PlanScene scene;
  final PlanViewport viewport;
  final PlanMarks marks;
  final PlanLook look;

  final List<int> _entries = [];

  /// The shapes in the view, in the order they are drawn.
  late final List<PlanShape> shapes;

  final List<PlacedLabel> labels = [];

  /// How many labels in the view had no room.
  int hiddenLabels = 0;

  /// The width of a wall on the screen: about 12 cm, but never a hairline.
  double get wallWidth => (0.12 * viewport.scale).clamp(2.5, 9.0);

  /// Where [shape] is drawn. A pin and a marker have one size at every scale.
  Rect drawnRect(PlanShape shape) {
    final rect = screenRect(shape.bounds);
    return switch (shape) {
      PinShape() => Rect.fromLTRB(
        rect.left - planPinHeight / 2,
        rect.top - planPinHeight,
        rect.right + planPinHeight / 2,
        rect.bottom,
      ),
      UnusableShape() => rect.inflate(planMarkerSize / 2),
      _ => rect,
    };
  }

  Rect screenRect(Rect bounds) => Rect.fromPoints(
    viewport.toScreen(PlanPoint(bounds.left, bounds.top)),
    viewport.toScreen(PlanPoint(bounds.right, bounds.bottom)),
  );
}

/// Finds room for the labels: the selected items' first, then names, symbols'
/// labels, and lengths from the longest wall down.
final class _Labels {
  _Labels(this.frame, this.texts);

  static const double _gap = 3;

  final PlanFrame frame;
  final PlanTexts texts;

  late final PlanViewport _viewport = frame.viewport;
  late final Rect _view = Offset.zero & _viewport.size;

  // The rectangles that are taken, by the squares of the screen they touch.
  static const double _square = 64;
  final Map<(int, int), List<Rect>> _taken = {};

  void place() {
    final wanted = [
      for (final shape in frame.shapes)
        if (_order(shape) case final order?) (shape, frame.marks.isSelected(shape), order),
    ];
    wanted.sort((a, b) {
      if (a.$2 != b.$2) return a.$2 ? -1 : 1;
      final order = a.$3.compareTo(b.$3);
      if (order != 0) return order;
      // The list is sorted afresh for each view, so equals need an order.
      final longer = _lengthOf(b.$1).compareTo(_lengthOf(a.$1));
      return longer != 0 ? longer : a.$1.id.compareTo(b.$1.id);
    });
    for (final (i, (shape, isSelected, _)) in wanted.indexed) {
      final label = i < PlanFrame.mostLabels ? _find(shape, isSelected: isSelected) : null;
      if (label == null) {
        frame.hiddenLabels++;
        continue;
      }
      frame.labels.add(label);
      _forSquares(label.rect, (square) {
        (_taken[square] ??= []).add(label.rect);
        return false;
      });
    }
  }

  static int? _order(PlanShape shape) => switch (shape) {
    RoomShape(isLost: false) => 0,
    RoomShape() => 1,
    SymbolShape(:final label) => label.isEmpty ? null : 2,
    WallShape() => 3,
    OpeningShape() || PinShape() || UnusableShape() => null,
  };

  static double _lengthOf(PlanShape shape) => shape is WallShape ? shape.wall.length : 0;

  PlacedLabel? _find(PlanShape shape, {required bool isSelected}) {
    PlanTone tone(PlanTone normal) => isSelected
        ? PlanTone.selected
        : shape.needsRepair
        ? PlanTone.error
        : normal;
    TextPainter text(PlanTextKind kind, PlanTone normal, String text) => texts.of(frame.look, kind, tone(normal), text);

    switch (shape) {
      case WallShape(:final wall):
        // Too short for any length: no text is laid out to find that out.
        if (!isSelected && wall.length * _viewport.scale < 20) return null;
        final lines = [text(PlanTextKind.measure, PlanTone.normal, frame.scene.data.labels.length(wall.length))];
        return _at(shape, lines, _besideWall(shape, _sizeOf(lines)), isSelected: isSelected);
      case SymbolShape(:final label):
        final lines = [text(PlanTextKind.note, PlanTone.normal, label)];
        final size = _sizeOf(lines), box = frame.screenRect(shape.bounds);
        final inside =
            shape.symbol.kind == SymbolKind.rectangle && size.width < box.width - 6 && size.height < box.height - 6;
        return _at(shape, lines, [
          if (inside) box.center,
          box.bottomCenter + Offset(0, size.height / 2 + _gap),
          box.topCenter - Offset(0, size.height / 2 + _gap),
          box.centerRight + Offset(size.width / 2 + _gap, 0),
          box.centerLeft - Offset(size.width / 2 + _gap, 0),
        ], isSelected: isSelected);
      case RoomShape(:final face, :final isLost):
        final name = text(PlanTextKind.name, isLost ? PlanTone.muted : PlanTone.normal, shape.name);
        final note = shape.sharesFace
            ? 'two names for one room'
            : isLost
            ? 'not on a closed room'
            : face == null
            ? null
            : switch (face.area) {
                final area? => frame.scene.data.labels.area(area),
                null => 'no area',
              };
        final both = [name, if (note != null) text(PlanTextKind.note, PlanTone.muted, note)];
        return _at(shape, both, _inRoom(shape, _sizeOf(both)), isSelected: isSelected) ??
            _at(shape, [name], _inRoom(shape, _sizeOf([name])), isSelected: isSelected);
      case OpeningShape() || PinShape() || UnusableShape():
        return null;
    }
  }

  static Size _sizeOf(List<TextPainter> lines) =>
      Size(lines.map((line) => line.width).reduce(math.max), lines.map((line) => line.height).reduce((a, b) => a + b));

  /// The label in the first of [centers] with room. A selected item's label is
  /// at the first one when none has.
  PlacedLabel? _at(PlanShape shape, List<TextPainter> lines, List<Offset> centers, {required bool isSelected}) {
    final size = _sizeOf(lines) + const Offset(2 * _gap, 0);
    Rect? free;
    for (final overSymbols in [false, if (shape is RoomShape) true]) {
      for (final center in centers) {
        final rect = Rect.fromCenter(center: center, width: size.width, height: size.height);
        if (!_isFree(rect, shape, overSymbols: overSymbols)) continue;
        free = rect;
        break;
      }
      if (free != null) break;
    }
    if (free == null && isSelected && centers.isNotEmpty) {
      free = _pushedIn(Rect.fromCenter(center: centers.first, width: size.width, height: size.height));
    }
    return free == null ? null : PlacedLabel(shape, lines, free, isSelected: isSelected);
  }

  Rect _pushedIn(Rect rect) => rect.shift(
    Offset(
      math.max(0, _view.left - rect.left) + math.min(0, _view.right - rect.right),
      math.max(0, _view.top - rect.top) + math.min(0, _view.bottom - rect.bottom),
    ),
  );

  /// Beside the part of the wall that shows, clear of its openings: outside
  /// the room when a room is on one side only.
  List<Offset> _besideWall(WallShape shape, Size text) {
    final wall = shape.wall, length = wall.length;
    final a = _viewport.toScreen(wall.a), b = _viewport.toScreen(wall.b);
    final part = clipSegment(a, b, _view);
    if (part == null) return const [];
    // A wall a file holds can be a point, which has no sides.
    if ((b - a).distance < 0.001) return [a - Offset(0, text.height / 2 + frame.wallWidth / 2 + _gap)];
    final from = part.$1 * length, to = part.$2 * length;
    var best = (from: from, to: from);
    for (final stretch in shape.solid) {
      final clear = (from: math.max(from, stretch.from), to: math.min(to, stretch.to));
      if (clear.to - clear.from > best.to - best.from) best = clear;
    }
    if (best.to <= best.from) best = (from: from, to: to);

    final along = (b - a) / (b - a).distance;
    // Up on the screen, or else to the left.
    var side = Offset(along.dy, -along.dx);
    if (side.dy > 0.001 || (side.dy.abs() <= 0.001 && side.dx > 0)) side = -side;
    if (shape.roomLeft != shape.roomRight) {
      final left = Offset(along.dy, -along.dx);
      side = shape.roomLeft ? -left : left;
    }
    final off = side.dx.abs() * (text.width / 2 + _gap) + side.dy.abs() * text.height / 2 + frame.wallWidth / 2 + _gap;
    return [
      for (final share in const [0.5, 0.25, 0.75])
        for (final way in [side, -side])
          Offset.lerp(a, b, (best.from + (best.to - best.from) * share) / length)! + way * off,
    ];
  }

  List<Offset> _inRoom(RoomShape shape, Size text) {
    final face = shape.face;
    if (face == null) {
      final at = _viewport.toScreen(shape.room.at);
      return [
        for (final steps in const [0, 1, -1]) at + Offset(0, steps * (text.height + _gap)),
      ];
    }
    final room = frame.screenRect(shape.bounds).intersect(_view);
    // No place in it can have room, so none is tried.
    if (room.width < text.width || room.height < text.height) return const [];
    // The middle of the room, or the nearest place to it that shows.
    final middle = _pushedIn(
      Rect.fromCenter(
        center: _viewport.toScreen(face.labelPoint),
        width: text.width + 4 * _gap,
        height: text.height + 2 * _gap,
      ),
    ).center;
    final spread = [
      for (var x = 1; x < 8; x++)
        for (var y = 1; y < 8; y++)
          if (Offset(room.left + room.width * x / 8, room.top + room.height * y / 8) case final at
              when face.contains(_viewport.toPlan(at)))
            at,
    ];
    return [
      for (final (across, down) in const [(0, 0), (0, -1), (0, 1), (-1, 0), (1, 0), (0, -2), (0, 2), (-1, -1), (1, 1)])
        if (middle + Offset(across * (text.width / 2 + 8), down * (text.height + 4)) case final at
            when face.contains(_viewport.toPlan(at)))
          at,
      // Then all over what shows of it, the nearest first.
      ...spread..sort((a, b) => (a - middle).distanceSquared.compareTo((b - middle).distanceSquared)),
    ];
  }

  bool _isFree(Rect rect, PlanShape own, {required bool overSymbols}) {
    if (rect.left < _view.left || rect.top < _view.top || rect.right > _view.right || rect.bottom > _view.bottom) {
      return false;
    }
    if (_forSquares(rect, (square) => _taken[square]?.any(rect.overlaps) ?? false)) return false;
    // More than the plan was checked for: its lines aren't asked.
    final scene = frame.scene;
    if (!scene.data.analysis.isChecked) return true;
    return !scene.index.any(_viewport.planRect(rect.inflate(planPinHeight)), (entry) {
      final shape = scene.shapes[entry];
      if (identical(shape, own)) return false;
      return switch (shape) {
        WallShape(:final wall) =>
          clipSegment(_viewport.toScreen(wall.a), _viewport.toScreen(wall.b), rect.inflate(frame.wallWidth / 2)) !=
              null,
        SymbolShape() when overSymbols => false,
        OpeningShape() || SymbolShape() || PinShape() || UnusableShape() => frame.drawnRect(shape).overlaps(rect),
        RoomShape() => false,
      };
    });
  }

  /// Whether [test] is true for a square [rect] touches.
  static bool _forSquares(Rect rect, bool Function((int, int) square) test) {
    for (var x = (rect.left / _square).floor(); x <= rect.right / _square; x++) {
      for (var y = (rect.top / _square).floor(); y <= rect.bottom / _square; y++) {
        if (test((x, y))) return true;
      }
    }
    return false;
  }
}
