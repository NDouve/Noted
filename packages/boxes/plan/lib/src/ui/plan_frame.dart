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
import 'plan_strokes.dart' show PlanPattern, clipSegment;
import 'plan_symbols.dart';
import 'plan_viewport.dart';

/// The width of a warning sign that is at an item, not in a label.
const double planSignSize = 14;

/// The width of the marker of an entry this version can't use.
const double planMarkerSize = 14;

/// What is selected.
@immutable
final class PlanMarks {
  const PlanMarks({this.selected = const {}, this.places = const {}});

  /// Ids of items.
  final Set<String> selected;

  /// Entries this version can't use have no id.
  final Set<PlanPlace> places;

  int get length => selected.length + places.length;
  bool get isEmpty => length == 0;

  bool isSelected(PlanShape shape) =>
      shape is UnusableShape ? places.contains(shape.place) : selected.contains(shape.id);

  @override
  bool operator ==(Object other) =>
      other is PlanMarks &&
      setEquals(other.selected, selected) &&
      setEquals(other.places, places);

  @override
  int get hashCode => Object.hash(selected.length, places.length);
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
  const PlacedLabel(this.shape, this.lines, this.rect, {required this.signWidth, required this.isSelected});

  final PlanShape shape;
  final List<TextPainter> lines;
  final Rect rect;

  /// The width of the warning sign before the first line; 0 without one.
  final double signWidth;
  final bool isSelected;
}

/// A warning sign at an item that has none in a label.
typedef PlacedSign = ({PlanShape shape, Offset center});

/// What one view of a plan shows: the shapes in it, and the labels that have
/// room.
final class PlanFrame {
  PlanFrame({
    required this.scene,
    required this.viewport,
    required this.marks,
    required this.look,
    required PlanTexts texts,
    this.keptClear = const [],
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

  /// How often one view compares a label with something. The labels after that
  /// count as hidden.
  static const int mostLooks = 100000;

  final PlanScene scene;
  final PlanViewport viewport;
  final PlanMarks marks;
  final PlanLook look;

  /// Where no label is: under what is drawn over the plan.
  final List<Rect> keptClear;

  final List<int> _entries = [];

  /// The shapes in the view, in the order they are drawn.
  late final List<PlanShape> shapes;

  final List<PlacedLabel> labels = [];

  /// The signs at items that need repair: dashes and a color can be too small,
  /// or drawn over, to tell.
  final List<PlacedSign> signs = [];

  /// How many labels in the view had no room. An area that was left out below
  /// its room's name is one.
  int hiddenLabels = 0;

  /// How often a label was compared with something, for the tests that count
  /// work.
  int looks = 0;

  /// The most squares of the screen one view enters its items into. An item
  /// after them is compared with every label instead, which counts as looks.
  static const int mostFilled = 100000;

  /// How many squares were entered, for the tests that count work.
  int filled = 0;

  /// The width of a wall on the screen: about 12 cm, but never a hairline.
  double get wallWidth => (0.12 * viewport.scale).clamp(2.5, 9.0);

  /// The height of a pin on the screen, from its point to its top. In a small
  /// drawing it is smaller, so it covers less, but can still be made out.
  double get pinHeight => (0.4 * viewport.scale).clamp(12.0, 24.0);

  /// Where [shape] is drawn.
  Rect drawnRect(PlanShape shape) {
    final rect = screenRect(shape.bounds);
    return switch (shape) {
      PinShape() => Rect.fromLTRB(
        rect.left - pinHeight / 2,
        rect.top - pinHeight,
        rect.right + pinHeight / 2,
        rect.bottom,
      ),
      UnusableShape() => rect.inflate(planMarkerSize / 2),
      _ => rect,
    };
  }

  Rect screenRect(Rect bounds) => viewport.screenRect(bounds);

  double _sizeOf(SymbolShape shape) => math.max(shape.symbol.width, shape.symbol.height) * viewport.scale;

  /// Whether [shape] is too small for a detail to be made out.
  bool isSmall(SymbolShape shape) => _sizeOf(shape) < 10;

  /// The pattern of [shape]'s outline: its layer's for all of it, or none, and
  /// its shape tells the layer then.
  PlanPattern patternOf(SymbolShape shape) {
    final pattern = PlanPattern.of(shape.symbol.layer);
    if (isSmall(shape)) return PlanPattern.solid;
    final outline = symbolLines(shape.symbol.kind).outline;
    return outline.every((line) => pattern.readsOn(_lengthOf(shape, line))) ? pattern : PlanPattern.solid;
  }

  double _lengthOf(SymbolShape shape, List<Offset> line) {
    final points = [for (final point in line) viewport.toScreen(shape.at(point))];
    var length = 0.0;
    for (var i = 1; i < points.length; i++) {
      length += (points[i] - points[i - 1]).distance;
    }
    return length;
  }
}

/// Entries by the squares of the screen they touch.
final class _Squares<T> {
  _Squares(this._frame) : _side = math.max(32, _frame.viewport.size.longestSide / 128) {
    final view = _frame.viewport.size;
    _columns = (view.width / _side).floor() + 1;
    _rows = (view.height / _side).floor() + 1;
  }

  /// A rectangle over more squares than this is in [_large].
  static const int _mostOfOne = 32;

  final PlanFrame _frame;
  final double _side;
  late final int _columns;
  late final int _rows;
  late final List<List<T>?> _entries = List.filled(_columns * _rows, null);

  /// The entries that would fill too many squares: each is tested every time.
  final List<T> _large = [];

  void add(Rect rect, T entry) {
    final squares = (_column(rect.right) - _column(rect.left) + 1) * (_row(rect.bottom) - _row(rect.top) + 1);
    if (squares > _mostOfOne || !_fill(rect, entry)) _large.add(entry);
  }

  /// False when no more squares are filled.
  bool _fill(Rect rect, T entry) => !_any(rect, (at) {
    if (_frame.filled >= PlanFrame.mostFilled) return true;
    _frame.filled++;
    (_entries[at] ??= []).add(entry);
    return false;
  });

  /// Into the squares along the line only: a slanted one has most of the screen
  /// in its rectangle.
  void addLine(Offset a, Offset b, T entry) {
    final part = clipSegment(a, b, Rect.fromLTWH(0, 0, _columns * _side, _rows * _side));
    if (part == null) return;
    var from = Offset.lerp(a, b, part.$1)!, to = Offset.lerp(a, b, part.$2)!;
    if (from.dx > to.dx) (from, to) = (to, from);
    for (var x = _column(from.dx); x <= _column(to.dx); x++) {
      final here = clipSegment(from, to, Rect.fromLTRB(x * _side, 0, (x + 1) * _side, _rows * _side));
      if (here == null) continue;
      final part = Rect.fromPoints(Offset.lerp(from, to, here.$1)!, Offset.lerp(from, to, here.$2)!);
      if (!_fill(part, entry)) return _large.add(entry);
    }
  }

  /// Whether [test] is true for an entry that may touch [rect].
  bool any(Rect rect, bool Function(T entry) test) =>
      _large.any(test) || _any(rect, (at) => _entries[at]?.any(test) ?? false);

  int _column(double x) => (x / _side).floor().clamp(0, _columns - 1);
  int _row(double y) => (y / _side).floor().clamp(0, _rows - 1);

  bool _any(Rect rect, bool Function(int square) test) {
    for (var y = _row(rect.top); y <= _row(rect.bottom); y++) {
      for (var x = _column(rect.left); x <= _column(rect.right); x++) {
        if (test(y * _columns + x)) return true;
      }
    }
    return false;
  }
}

/// Finds room for the labels: the selected items' first, then names, symbols'
/// labels, and lengths from the longest wall down.
final class _Labels {
  _Labels(this.frame, this.texts);

  static const double _gap = 3;

  // Closer than this to another wall, or to something else that has a size, a
  // length could be read as that one's.
  static const double _clearOfWalls = 16;
  static const double _clearOfItems = 8;

  final PlanFrame frame;
  final PlanTexts texts;

  late final PlanViewport _viewport = frame.viewport;
  late final Rect _view = Offset.zero & _viewport.size;

  late final _Squares<Rect> _taken = _Squares(frame);

  /// What a label is clear of; a wall by its line, all else by its rectangle.
  late final _Squares<(PlanShape, Rect)> _drawn = _drawnByPlace();

  // More than the plan was checked for: its lines aren't asked.
  late final bool _isChecked = frame.scene.data.analysis.isChecked;

  bool get _isSpent => frame.looks >= PlanFrame.mostLooks;

  _Squares<(PlanShape, Rect)> _drawnByPlace() {
    final squares = _Squares<(PlanShape, Rect)>(frame);
    for (final shape in frame.shapes) {
      switch (shape) {
        case WallShape(:final wall):
          final a = _viewport.toScreen(wall.a), b = _viewport.toScreen(wall.b);
          squares.addLine(a, b, (shape, Rect.fromPoints(a, b)));
        case OpeningShape() || SymbolShape() || PinShape() || UnusableShape():
          final rect = frame.drawnRect(shape);
          if (rect.overlaps(_view)) squares.add(rect, (shape, rect));
        case RoomShape():
          break;
      }
    }
    return squares;
  }

  void place() {
    for (final rect in frame.keptClear) {
      _taken.add(rect, rect);
    }
    final wanted = <(PlanShape, bool, int)>[];
    for (final shape in frame.shapes) {
      if (_order(shape) case final order?) {
        wanted.add((shape, frame.marks.isSelected(shape), order));
      } else if (shape.needsRepair) {
        _sign(shape);
      }
    }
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
        if (shape.needsRepair) _sign(shape);
        continue;
      }
      frame.labels.add(label);
      _taken.add(label.rect, label.rect);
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
    if (_isSpent && !isSelected) return null;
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
        return _at(
          shape,
          lines,
          (size) => _besideWall(shape, size, isSelected: isSelected),
          hasSign: shape.needsRepair,
          isSelected: isSelected,
        );
      case SymbolShape(:final label):
        final lines = [text(PlanTextKind.note, PlanTone.normal, label)];
        final box = frame.screenRect(shape.bounds);
        return _at(
          shape,
          lines,
          (size) => [
            if (shape.symbol.kind == SymbolKind.rectangle && _isInside(shape, box.center, size)) box.center,
            box.bottomCenter + Offset(0, size.height / 2 + _gap),
            box.topCenter - Offset(0, size.height / 2 + _gap),
            box.centerRight + Offset(size.width / 2 + _gap, 0),
            box.centerLeft - Offset(size.width / 2 + _gap, 0),
          ],
          hasSign: shape.needsRepair,
          isSelected: isSelected,
        );
      case RoomShape(:final face, :final isLost):
        final name = text(PlanTextKind.name, isLost ? PlanTone.muted : PlanTone.normal, shape.name);
        final note = shape.sharesFace
            ? 'two names for one room'
            : isLost
            ? 'not in a closed room'
            : face == null
            ? null
            : switch (face.area) {
                final area? => frame.scene.data.labels.area(area),
                null => 'no area',
              };
        final hasProblem = shape.needsRepair || isLost;
        List<Offset> centers(Size size) => _inRoom(shape, size);
        final both = [name, if (note != null) text(PlanTextKind.note, PlanTone.muted, note)];
        final whole = _at(shape, both, centers, hasSign: hasProblem && note == null, isSelected: isSelected);
        if (whole != null) return whole;
        // The sign says what another line did.
        final alone = _at(shape, [name], centers, hasSign: hasProblem, isSelected: isSelected);
        if (alone != null && !shape.sharesFace && !isLost && face?.area != null) frame.hiddenLabels++;
        return alone;
      case OpeningShape() || PinShape() || UnusableShape():
        return null;
    }
  }

  /// Whether a text of [size] at [center] is clear of the sides of [shape], which
  /// can be turned.
  bool _isInside(SymbolShape shape, Offset center, Size size) {
    final box = Rect.fromCenter(center: center, width: size.width + 2 * _gap, height: size.height + 2 * _gap);
    return [box.topLeft, box.topRight, box.bottomLeft, box.bottomRight].every((corner) {
      final unit = shape.unitAt(_viewport.toPlan(corner));
      return unit.dx.abs() <= 0.5 && unit.dy.abs() <= 0.5;
    });
  }

  /// The label in the first of [centers] with room, which are for its size. A
  /// selected item's label is at the first one when none has.
  PlacedLabel? _at(
    PlanShape shape,
    List<TextPainter> lines,
    List<Offset> Function(Size size) centers, {
    required bool hasSign,
    required bool isSelected,
  }) {
    final signWidth = hasSign ? lines.first.height : 0.0;
    final size = Size(
      math.max(lines.first.width + signWidth, lines.last.width) + 2 * _gap,
      lines.fold(0, (sum, line) => sum + line.height),
    );
    final places = centers(size);
    PlacedLabel at(Rect rect) => PlacedLabel(shape, lines, rect, signWidth: signWidth, isSelected: isSelected);
    for (final center in places) {
      final rect = Rect.fromCenter(center: center, width: size.width, height: size.height);
      if (_isFree(rect, shape)) return at(rect);
    }
    if (!isSelected || places.isEmpty) return null;
    final rect = _pushedIn(Rect.fromCenter(center: places.first, width: size.width, height: size.height));
    return frame.keptClear.any(rect.overlaps) ? null : at(rect);
  }

  /// Puts a warning sign at [shape], where the least is covered.
  void _sign(PlanShape shape) {
    Offset? on(PlanPoint from, PlanPoint to, double share) {
      final a = _viewport.toScreen(from), b = _viewport.toScreen(to);
      final part = clipSegment(a, b, _view);
      return part == null ? null : Offset.lerp(a, b, part.$1 + (part.$2 - part.$1) * share);
    }

    const size = Size.square(planSignSize);
    final box = frame.drawnRect(shape).intersect(_view);
    final places = switch (shape) {
      // Its crossed square is a sign.
      UnusableShape() => const <Offset>[],
      WallShape(:final wall) => [
        for (final share in const [0.5, 0.3, 0.7]) ?on(wall.a, wall.b, share),
      ],
      OpeningShape(:final near, :final far) => [?on(near, far, 0.5)],
      RoomShape(:final face, :final room) => [..._inRoom(shape, size), _viewport.toScreen(face?.labelPoint ?? room.at)],
      SymbolShape() => [if (box.width >= 0 && box.height >= 0) box.center],
      PinShape() => [box.centerRight + const Offset(planSignSize / 2, 0)],
    };
    if (places.isEmpty) return;
    Rect around(Offset center) => Rect.fromCenter(center: center, width: size.width, height: size.height);
    final center = places.firstWhere(
      (place) => shape is RoomShape ? _isFree(around(place), shape) : !_isTaken(around(place)),
      orElse: () => places.last,
    );
    frame.signs.add((shape: shape, center: center));
    _taken.add(around(center), around(center));
  }

  Rect _pushedIn(Rect rect) => rect.shift(
    Offset(
      math.max(0, _view.left - rect.left) + math.min(0, _view.right - rect.right),
      math.max(0, _view.top - rect.top) + math.min(0, _view.bottom - rect.bottom),
    ),
  );

  /// Beside the part of the wall that shows, clear of its openings: outside
  /// the room when a room is on one side only.
  List<Offset> _besideWall(WallShape shape, Size text, {required bool isSelected}) {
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
    // Longer than what shows of the wall, it would be beside something else too.
    if (!isSelected &&
        along.dx.abs() * text.width + along.dy.abs() * text.height > (part.$2 - part.$1) * (b - a).distance) {
      return const [];
    }
    // Up on the screen, or else to the left.
    var side = Offset(along.dy, -along.dx);
    if (side.dy > 0.001 || (side.dy.abs() <= 0.001 && side.dx > 0)) side = -side;
    if (shape.roomLeft != shape.roomRight) {
      final left = Offset(along.dy, -along.dx);
      side = shape.roomLeft ? -left : left;
    }
    final off = side.dx.abs() * text.width / 2 + side.dy.abs() * text.height / 2 + frame.wallWidth / 2 + _gap;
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
        width: text.width + 2 * _gap,
        height: text.height + 2 * _gap,
      ),
    ).center;
    bool isInside(Offset at) {
      if (_isSpent) return false;
      // One for each corner the test goes by.
      frame.looks += face.points.length;
      return face.contains(_viewport.toPlan(at));
    }

    final spread = [
      for (var x = 1; x < 8; x++)
        for (var y = 1; y < 8; y++)
          if (Offset(room.left + room.width * x / 8, room.top + room.height * y / 8) case final at when isInside(at))
            at,
    ];
    return [
      for (final (across, down) in const [(0, 0), (0, -1), (0, 1), (-1, 0), (1, 0), (0, -2), (0, 2), (-1, -1), (1, 1)])
        if (middle + Offset(across * (text.width / 2 + 5), down * (text.height + 4)) case final at when isInside(at))
          at,
      // Then all over what shows of it, the nearest first.
      ...spread..sort((a, b) => (a - middle).distanceSquared.compareTo((b - middle).distanceSquared)),
    ];
  }

  bool _isTaken(Rect rect) => _taken.any(rect, (other) {
    if (_isSpent) return true;
    frame.looks++;
    return other.overlaps(rect);
  });

  bool _isFree(Rect rect, PlanShape own) {
    if (rect.left < _view.left || rect.top < _view.top || rect.right > _view.right || rect.bottom > _view.bottom) {
      return false;
    }
    if (_isTaken(rect)) return false;
    if (!_isChecked) return true;
    final isLength = own is WallShape;
    return !_drawn.any(rect.inflate(isLength ? _clearOfWalls + frame.wallWidth / 2 : frame.wallWidth / 2), (entry) {
      // Nothing more fits once the looks are spent.
      if (_isSpent) return true;
      frame.looks++;
      final (shape, drawn) = entry;
      if (identical(shape, own) && own is! WallShape) return false;
      if (shape is WallShape) {
        final near = rect.inflate(frame.wallWidth / 2);
        if (!isLength || identical(shape, own)) return _isOnWall(shape, near);
        // Across from it, not past the end of its own wall.
        return _isOnWall(
              shape,
              Rect.fromLTRB(near.left - _clearOfWalls, rect.top, near.right + _clearOfWalls, rect.bottom),
            ) ||
            _isOnWall(
              shape,
              Rect.fromLTRB(rect.left, near.top - _clearOfWalls, rect.right, near.bottom + _clearOfWalls),
            );
      }
      final isOwnOpening = isLength && shape is OpeningShape && shape.opening.wall == own.id;
      return drawn.overlaps(isLength && !isOwnOpening ? rect.inflate(_clearOfItems) : rect);
    });
  }

  bool _isOnWall(WallShape shape, Rect rect) =>
      clipSegment(_viewport.toScreen(shape.wall.a), _viewport.toScreen(shape.wall.b), rect) != null;
}
