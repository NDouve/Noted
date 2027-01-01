// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import '../../photos_model.dart';
import 'active_photos.dart';
import 'photo_navigation.dart';
import 'photo_pane.dart';
import 'photos_line_up.dart';
import 'photos_session.dart';

/// What a press on a photo does.
enum PhotosTool {
  select,
  pin,
  arrow,
  line,
  outline,
  text,
  setScale,
  pan;

  /// The kind of mark it makes.
  MarkKind? get kind => switch (this) {
    pin => MarkKind.pin,
    arrow => MarkKind.arrow,
    line => MarkKind.line,
    outline => MarkKind.outline,
    text => MarkKind.text,
    select || setScale || pan => null,
  };

  /// Whether a finger draws with it, or places something.
  bool get draws => this != select && this != pan;

  /// Whether it draws from one point to a second one.
  bool get isLine => this == arrow || this == line || this == setScale;
}

/// How exactly a pointer points, in pixels of the screen.
enum PhotoAim {
  /// A mouse or a pen.
  fine(hit: 8, slop: 6),

  /// A finger: its targets are 44 pixels wide.
  coarse(hit: 22, slop: 10);

  const PhotoAim({required this.hit, required this.slop});

  /// How far from a mark a press still takes it.
  final double hit;

  /// How far a press moves before it is a drag.
  final double slop;

  static PhotoAim of(PointerEvent event) => event.kind == PointerDeviceKind.touch ? coarse : fine;
}

/// A press that isn't over.
final class _Press {
  _Press(this.event, this.aim, {required this.adds, this.side});

  final PointerDownEvent event;
  final PhotoAim aim;

  /// Adds to the selection.
  final bool adds;

  /// The photo of a comparison it is on, when that isn't the one that is worked
  /// on; or any one, while two are lined up.
  PhotoSide? side;

  /// Its drag made the start of a line, which goes with it.
  bool startsLine = false;

  bool get isEraser => event.kind == PointerDeviceKind.invertedStylus;

  /// It went far enough to be a drag.
  bool isDrag = false;
}

/// What a drag, or the arrow keys, have under way.
sealed class _Drag {}

final class _Move extends _Drag {
  /// Of [marks], those of [photo], from [grabbed].
  _Move(this.marks, Photo photo, this.grabbed)
    : _limits = MarkMoveLimits.of([for (final mark in marks) (mark, photo)]);

  final List<PhotoMark> marks;
  final PhotoPoint grabbed;
  final MarkMoveLimits _limits;

  PhotoPoint _shift = const PhotoPoint(0, 0);
  PhotoPoint get shift => _shift;
  set shift(PhotoPoint value) => _shift = _limits.nearest(value);
}

final class _MovePoint extends _Drag {
  _MovePoint(this.mark, this.index) : to = mark.points[index];

  final PhotoMark mark;
  final int index;
  PhotoPoint to;
}

/// An outline that is drawn by hand.
final class _Freehand extends _Drag {
  _Freehand(PhotoPoint from) : points = [from];

  final List<PhotoPoint> points;
}

/// A point of a line-up that is dragged.
final class _MoveLineUpPoint extends _Drag {
  _MoveLineUpPoint(this.side, this.index, this.to, this.grabbed);

  final PhotoSide side;
  final int index;
  PhotoPoint to;

  /// From the pointer to the point, on the screen: it doesn't jump.
  final Offset grabbed;
}

/// Turns pointers and keys into the work of [ActivePhotos.tool] on the photo in
/// sight. It has no widget, and writes only through [box].
///
/// It tells its listeners about what follows the pointer; [box] tells about all
/// else.
final class PhotosMachine extends ChangeNotifier {
  PhotosMachine(this.box, this.navigation);

  final ActivePhotos box;
  final PhotoNavigation navigation;

  /// How long after a pen a finger is taken for the hand that holds it.
  static const Duration palmTime = Duration(milliseconds: 250);

  /// How far an arrow key moves the crosshair, and a mark, on the screen. With
  /// Shift it is ten times as far.
  static const double crosshairStep = 4;
  static const double nudgeStep = 1;

  _Press? _press;
  _Drag? _drag;

  // The start of a line, or the corners of an outline.
  List<PhotoPoint> _placed = [];

  // Where a tool is: under the pointer [_pointer], or moved there by the keys.
  PhotoPoint? _cursor;
  Offset? _pointer;
  (PhotoPoint, PhotoPoint)? _scaleLine;
  String? _hovered;

  final Set<LogicalKeyboardKey> _arrows = {};

  int? _pen;
  Duration? _penSeen;
  final Set<int> _fingers = {};
  final Set<int> _palms = {};

  Duration? _tapTime;
  Offset _tapAt = Offset.zero;

  // What is under way ---------------------------------------------------------

  /// The id of the mark under the pointer, in the Select tool.
  String? get hovered => _hovered;

  /// The line-up under way; null for none.
  PhotosLineUp? get lineUp => _lineUp;
  PhotosLineUp? _lineUp;

  /// The point of the line-up the arrow keys move.
  ({PhotoSide side, int index})? get lineUpPoint => _lineUpPoint;
  ({PhotoSide side, int index})? _lineUpPoint;

  /// The point of the line-up that is dragged, and where it is now.
  ({PhotoSide side, int index, PhotoPoint to})? get draggedLineUpPoint => switch (_drag) {
    _MoveLineUpPoint(:final side, :final index, :final to) => (side: side, index: index, to: to),
    _ => null,
  };

  /// Where the keys have the next point of the line-up, on the photo that waits
  /// for it.
  PhotoPoint? get lineUpCrosshair => _lineUp?.next == null ? null : _cursor;

  /// Asks for the same places on both photos of the comparison.
  void beginLineUp() {
    reset();
    _lineUp = PhotosLineUp();
    notifyListeners();
  }

  /// The line that waits for its real length.
  (PhotoPoint, PhotoPoint)? get scaleLine => _scaleLine;

  /// Whether a line or an outline waits for its next point.
  bool get isDrawing => _placed.isNotEmpty;

  /// Whether something would be lost.
  bool get isBusy => _drag != null || isDrawing || _scaleLine != null || !(_lineUp?.isEmpty ?? true);

  /// Where the keys have the tool.
  PhotoPoint? get crosshair => _pointer == null && _lineUp == null && box.tool.draws ? _cursor : null;

  /// What isn't written yet.
  List<MarkShape> get previews {
    final photo = box.photo;
    if (photo == null) return const [];
    MarkShape drawn(MarkKind kind, List<PhotoPoint> points) {
      final length = kind.isMeasured ? pathLength(points) : 0.0;
      return MarkShape(
        kind,
        points,
        color: box.color,
        number: kind == MarkKind.pin ? photo.nextPinNumber : 0,
        tag: length > 0 ? lengthTag(PhotoLength(length, photo.scale?.metersPerPixel), box.data.unit) : '',
      );
    }

    MarkShape scale(PhotoPoint a, PhotoPoint b, String tag) =>
        MarkShape(MarkKind.line, [a, b], color: MarkColor.white, tag: tag, isDashed: true);
    switch (_drag) {
      case final _Move drag:
        return [
          for (final mark in drag.marks)
            MarkShape.of(mark, photo, box.data.unit, points: [for (final point in mark.points) point + drag.shift]),
        ];
      case _MovePoint(:final mark, :final index, :final to):
        return [
          MarkShape.of(mark, photo, box.data.unit, points: [...mark.points]..[index] = to),
        ];
      case _Freehand(:final points):
        return [drawn(MarkKind.outline, points)];
      case _MoveLineUpPoint() || null:
        break;
    }
    final cursor = _cursor, tool = box.tool;
    if (tool == PhotosTool.setScale) {
      if (_scaleLine case (final a, final b)) return [scale(a, b, 'Its real length?')];
      if (_placed.isNotEmpty) return [scale(_placed.first, cursor ?? _placed.first, '')];
      return [if (photo.scale case final set?) scale(set.a, set.b, box.data.unit.length(set.meters))];
    }
    if (_placed.isNotEmpty) {
      return [
        drawn(tool.kind!, [..._placed, cursor ?? _placed.last]),
      ];
    }
    // Under a finger that isn't up.
    if (tool == PhotosTool.pin && cursor != null && _press != null) {
      return [
        drawn(MarkKind.pin, [cursor]),
      ];
    }
    return const [];
  }

  /// Drops everything that is under way, but not [keeps], the line that waits
  /// for its length.
  void reset({(PhotoPoint, PhotoPoint)? keeps}) {
    if (_lineUp != null) {
      _lineUp = null;
      box.refresh();
    }
    _lineUpPoint = null;
    _placed = [];
    _scaleLine = keeps;
    _hovered = null;
    _pointer = null;
    _cursor = null;
    _tapTime = null;
    suspend();
  }

  /// Drops the stroke that is under way. The points placed before it stay, so
  /// that the view can be moved for the next one, and so does a line that waits
  /// for its length, with what is typed for it.
  void suspend() {
    if (_press case final press?) {
      if (press.startsLine) _placed = [];
      if (press.aim == PhotoAim.coarse) _leave();
    }
    _press = null;
    _drag = null;
    _arrows.clear();
    notifyListeners();
  }

  /// Ends the innermost thing that is under way; false when there is none.
  bool escape() {
    if (_lineUp != null && _drag == null) {
      if (_cursor == null && _lineUpPoint == null) {
        reset();
      } else {
        // First what the keys have there.
        _cursor = null;
        _lineUpPoint = null;
        notifyListeners();
      }
      return true;
    }
    if (_press == null && !isBusy) return false;
    if (_press == null && _drag == null) isDrawing ? _placed = [] : _scaleLine = null;
    suspend();
    return true;
  }

  // Pointers --------------------------------------------------------------------

  /// Whether a press pans that no modifier or button makes a pan.
  bool pans(PointerDownEvent event) =>
      // On two photos over each other there is nothing else for it to do.
      !box.mode.takesMarks ||
      event.kind != PointerDeviceKind.invertedStylus &&
      (box.tool == PhotosTool.pan || event.kind == PointerDeviceKind.touch && box.pencilOnly && box.tool.draws);

  static bool _isPen(PointerEvent event) =>
      event.kind == PointerDeviceKind.stylus || event.kind == PointerDeviceKind.invertedStylus;

  bool _isPalm(PointerEvent event) {
    final seen = _penSeen;
    return _pen != null || (seen != null && event.timeStamp >= seen && event.timeStamp - seen < palmTime);
  }

  /// [side] is the photo of a comparison it is on.
  void down(PointerDownEvent event, {PhotoSide? side}) {
    if (event.kind == PointerDeviceKind.touch) {
      if (_isPalm(event)) {
        _palms.add(event.pointer);
        return;
      }
      _fingers.add(event.pointer);
    } else if (_isPen(event)) {
      _pen = event.pointer;
      _penSeen = event.timeStamp;
      // Those that are down are the hand's.
      if (_fingers.isNotEmpty) {
        _palms.addAll(_fingers);
        _fingers.clear();
        navigation.reset();
        if (_press?.aim == PhotoAim.coarse) suspend();
      }
    }
    if (navigation.down(event)) {
      if (_press != null || navigation.isPinch) suspend();
      return;
    }
    if (_press != null) return;
    settle();
    box.dismissNotice();
    if (_lineUp != null) {
      if (event.buttons == kPrimaryButton) _press = _Press(event, PhotoAim.of(event), adds: false, side: side);
      return;
    }
    // Which one is worked on changes when it is a press, and no pinch.
    final elsewhere = side == box.sight.side ? null : side;
    if (event.buttons & kSecondaryButton != 0 || _isContextClick(event)) {
      if (box.tool == PhotosTool.select && _goTo(elsewhere)) _selectUnder(event.localPosition, PhotoAim.of(event));
      return;
    }
    if (event.buttons != kPrimaryButton || box.photo == null) return;
    final adds = box.adds || HardwareKeyboard.instance.isShiftPressed;
    final press = _Press(event, PhotoAim.of(event), adds: adds, side: elsewhere);
    _press = press;
    if (elsewhere == null && box.text == null && box.tool.draws && !press.isEraser) _pointAt(event.localPosition, press.aim);
  }

  // Works on the photo of [side] from now on; false when something that is typed
  // is refused.
  bool _goTo(PhotoSide? side) {
    if (side == null || side == box.sight.side) return true;
    box.goToOtherSide();
    return side == box.sight.side;
  }

  // The system's secondary click there.
  static bool _isContextClick(PointerDownEvent event) =>
      defaultTargetPlatform == TargetPlatform.macOS &&
      event.kind == PointerDeviceKind.mouse &&
      HardwareKeyboard.instance.isControlPressed;

  void move(PointerMoveEvent event) {
    if (_palms.contains(event.pointer)) return;
    if (event.pointer == _pen) _penSeen = event.timeStamp;
    if (navigation.move(event)) return;
    final press = _press;
    if (press == null || press.event.pointer != event.pointer) return;
    if (!press.isDrag) {
      if ((event.localPosition - press.event.localPosition).distance <= press.aim.slop) return;
      press.isDrag = true;
      _lineUp == null ? _beginDrag(press, event) : _dragLineUp(press, event);
    }
    if (_press != null && !press.isEraser) _dragTo(event.localPosition, press.aim);
  }

  void up(PointerUpEvent event) {
    if (_lift(event)) return;
    final press = _press;
    if (press == null || press.event.pointer != event.pointer) return;
    final at = event.localPosition;
    if (_lineUp != null) {
      final drag = _drag;
      _press = null;
      _drag = null;
      if (drag is _MoveLineUpPoint) {
        _lineUp!.move(drag.side, drag.index, drag.to);
      } else if (!press.isDrag) {
        _tapLineUp(press, at);
      }
      return notifyListeners();
    }
    if (press.isEraser) {
      suspend();
      if (_goTo(press.side) && _selectUnder(at, press.aim)) box.offerDelete();
      return;
    }
    if (press.isDrag && box.text != null) {
      // A drag beside a field ends it, and nothing else.
      suspend();
      box.commitOrRecall();
    } else if (press.isDrag) {
      _dragTo(at, press.aim);
      _press = null;
      _endDrag(press);
    } else if (press.aim == PhotoAim.coarse &&
        box.tool == PhotosTool.select &&
        event.timeStamp - press.event.timeStamp >= kLongPressTimeout) {
      // A hold asks for a menu, on what is under it. In another tool it is a
      // slow tap.
      suspend();
      if (_goTo(press.side)) _selectUnder(at, press.aim);
    } else {
      _press = null;
      _tap(press, at, event.timeStamp);
    }
    // A finger that is up points at nothing.
    if (press.aim == PhotoAim.coarse) _leave();
    notifyListeners();
  }

  void cancel(PointerCancelEvent event) {
    if (_lift(event)) return;
    if (_press?.event.pointer == event.pointer) suspend();
  }

  /// The end of a press; true when it is no work of a tool.
  bool _lift(PointerEvent event) {
    if (event.pointer == _pen) {
      _pen = null;
      _penSeen = event.timeStamp;
    }
    _fingers.remove(event.pointer);
    if (_palms.remove(event.pointer)) return true;
    return navigation.up(event);
  }

  void hover(PointerHoverEvent event, {PhotoSide? side}) {
    if (_isPen(event)) _penSeen = event.timeStamp;
    if (_lineUp != null) return;
    if (side != null && side != box.sight.side) return leave();
    if (_press != null || _drag != null || box.text != null) return;
    _pointAt(event.localPosition, PhotoAim.of(event));
  }

  /// The pointer left the photo.
  void leave() {
    if (_press != null || _drag != null) return;
    _leave();
    notifyListeners();
  }

  void _leave() {
    if (_pointer == null) return;
    _pointer = null;
    _cursor = null;
    _hovered = null;
  }

  /// The view moved under the pointer.
  void refresh() {
    final at = _pointer, press = _press;
    if (at == null || box.text != null || _lineUp != null) return;
    if (press != null && press.isDrag) {
      _dragTo(at, press.aim);
    } else if (_drag == null) {
      _pointAt(at, PhotoAim.fine);
    }
  }

  void _pointAt(Offset at, PhotoAim aim) {
    final photo = box.photo;
    if (photo == null) return;
    _pointer = at;
    _hovered = null;
    if (box.tool.draws) {
      _cursor = photo.nearest(box.pane!.toPhoto(at));
    } else if (box.tool == PhotosTool.select && handleAt(at, aim) == null) {
      _hovered = box.pane!.markAt(at, aim.hit)?.mark!.id;
    }
    notifyListeners();
  }

  // The menu acts on the selection, so what it was opened on is in it.
  bool _selectUnder(Offset at, PhotoAim aim) {
    final mark = box.pane?.markAt(at, aim.hit)?.mark;
    if (mark == null || !box.commitOrRecall()) return false;
    if (!box.selection.contains(mark.id)) box.select([mark.id]);
    return true;
  }

  // Whether something can be placed at [at]; else says why. A press beside the
  // photo's edge is on it.
  bool _isOnPhoto(Offset at, [PhotoPane? of]) {
    final pane = of ?? box.pane!, point = pane.toPhoto(at);
    if (pane.photo.nearest(point).distanceTo(point) * pane.scale <= PhotoAim.coarse.hit) return true;
    box.refuse(photosRefusalMessage(PhotosRefusalReason.outsidePhoto));
    return false;
  }

  void _tap(_Press press, Offset at, Duration time) {
    if (!_goTo(press.side)) return;
    final last = _tapTime;
    final isDouble = last != null && time - last < kDoubleTapTimeout && (at - _tapAt).distance <= 2 * press.aim.slop;
    _tapTime = isDouble ? null : time;
    _tapAt = at;
    // A press beside a field ends it, and does what it does.
    if (!box.commitOrRecall() || box.photo == null) return;
    if (box.tool == PhotosTool.select) {
      final mark = box.pane!.markAt(at, press.aim.hit)?.mark;
      if (mark == null) {
        if (!press.adds) box.select(const []);
      } else {
        box.select([mark.id], toggles: press.adds);
        if (isDouble && !press.adds) box.editSelection();
      }
    } else if (box.tool.draws && _isOnPhoto(at)) {
      _pointAt(at, press.aim);
      _put(_cursor!, press.aim);
    }
  }

  // Drags -----------------------------------------------------------------------

  void _beginDrag(_Press press, PointerMoveEvent event) {
    // A drag beside a field ends it, once it is no pinch and isn't cancelled.
    if (press.isEraser || box.text != null) return;
    if (press.side != null) {
      // What was half made on the other one goes, and the press with it.
      _press = _goTo(press.side) ? press : null;
      if (_press == null) return;
      press.side = null;
    }
    final at = press.event.localPosition, pane = box.pane!, tool = box.tool;
    if (tool == PhotosTool.select) {
      _hovered = null;
      final handle = handleAt(at, press.aim), under = pane.markAt(at, press.aim.hit)?.mark;
      if (handle != null) {
        _drag = _MovePoint(box.selectedMark!, handle);
      } else if (under != null && (box.selection.contains(under.id) || press.aim == PhotoAim.fine)) {
        if (!box.selection.contains(under.id)) box.select([under.id], toggles: press.adds);
        _drag = _Move(box.selectedMarks, pane.photo, pane.toPhoto(at));
      } else {
        // On the photo itself: it goes with the pointer.
        _press = null;
        navigation
          ..take(event)
          ..view.panBy(event.localPosition - at);
      }
      return;
    }
    if (!_isOnPhoto(at)) {
      _press = null;
      return;
    }
    if (isDrawing) return;
    final from = pane.photo.nearest(pane.toPhoto(at));
    if (tool == PhotosTool.outline) _drag = _Freehand(from);
    if (tool.isLine) {
      _dropScaleLine();
      _placed = [from];
      press.startsLine = true;
    }
  }

  void _dragTo(Offset at, PhotoAim aim) {
    if (_drag case final _MoveLineUpPoint drag) {
      final pane = box.paneOf(drag.side)!;
      drag.to = pane.photo.nearest(pane.toPhoto(at + drag.grabbed));
      return notifyListeners();
    }
    if (box.text != null || _lineUp != null) return;
    final pane = box.pane!, to = pane.toPhoto(at), inside = pane.photo.nearest(to);
    _pointer = at;
    switch (_drag) {
      case final _Move drag:
        drag.shift = to - drag.grabbed;
      case final _MovePoint drag:
        drag.to = inside;
      case _Freehand(:final points):
        // Nothing is seen of less than a pixel.
        if (points.last.distanceTo(inside) * pane.scale >= 1) points.add(inside);
      case null || _MoveLineUpPoint():
        _cursor = inside;
    }
    notifyListeners();
  }

  void _endDrag(_Press press) {
    final drag = _drag;
    _drag = null;
    switch (drag) {
      case final _Move drag:
        box.moveSelection(drag.shift);
      case _MovePoint(:final mark, :final index, :final to):
        box.movePoint(mark.id, index, to);
      case _Freehand(:final points):
        _finishFreehand(points, press.aim);
      case _MoveLineUpPoint():
        break;
      case null:
        if (box.tool.isLine && _isNear(_placed.first, _cursor!, press.aim.slop)) {
          // Back where it began it is no line.
          _placed = [];
        } else {
          _put(_cursor!, press.aim);
        }
    }
  }

  bool _isNear(PhotoPoint a, PhotoPoint b, double pixels) => a.distanceTo(b) * box.pane!.scale <= pixels;

  void _finishFreehand(List<PhotoPoint> points, PhotoAim aim) {
    final scale = box.pane!.scale;
    // One that comes back to its start goes round something.
    final isClosed = _isNear(points.first, points.last, aim.hit) && pathLength(points) * scale > 6 * aim.hit;
    final thin = thinLine(
      isClosed ? points.sublist(0, points.length - 1) : points,
      tolerance: thinScreenPixels / scale,
    );
    if (thin.length > 1) box.addMark(MarkKind.outline, thin, isClosed: isClosed);
  }

  // Lining up -------------------------------------------------------------------

  // The point of the line-up at [at] of [side].
  int? _lineUpPointAt(PhotoSide side, Offset at, PhotoAim aim) {
    final pane = box.paneOf(side)!;
    int? best;
    var least = aim.hit;
    for (final (index, point) in _lineUp!.of(side).indexed) {
      final distance = (pane.toScreen(point) - at).distance;
      if (distance > least) continue;
      best = index;
      least = distance;
    }
    return best;
  }

  void _dragLineUp(_Press press, PointerMoveEvent event) {
    final side = press.side ?? box.sight.side, at = press.event.localPosition;
    if (_lineUpPointAt(side, at, press.aim) case final index?) {
      final point = _lineUp!.of(side)[index];
      _cursor = null;
      _lineUpPoint = null;
      _drag = _MoveLineUpPoint(side, index, point, box.paneOf(side)!.toScreen(point) - at);
      return;
    }
    _press = null;
    navigation
      ..take(event)
      ..view.panBy(event.localPosition - at);
  }

  void _tapLineUp(_Press press, Offset at) {
    final side = press.side ?? box.sight.side, pane = box.paneOf(side)!;
    if (!box.commitOrRecall()) return;
    _cursor = null;
    // One that is there is dragged, or moved by the arrow keys.
    if (_lineUpPointAt(side, at, press.aim) case final index?) {
      _lineUpPoint = (side: side, index: index);
    } else if (_isOnPhoto(at, pane)) {
      _putLineUp(side, pane.photo.nearest(pane.toPhoto(at)));
    }
  }

  void _putLineUp(PhotoSide side, PhotoPoint at) {
    _lineUpPoint = null;
    if (_lineUp!.put(side, at)) box.announce(_lineUp!.textFor(isTouch: box.isTouch));
  }

  /// Selects the next point of the line-up, or the one before. False past the
  /// last one.
  bool nextLineUpPoint({bool isBack = false}) {
    final all = [
      for (var index = 0; index < PhotosLineUp.most; index++)
        for (final side in PhotoSide.values)
          if (index < _lineUp!.of(side).length) (side: side, index: index),
    ];
    final last = _lineUpPoint == null ? -1 : all.indexOf(_lineUpPoint!);
    final next = isBack ? (last < 0 ? all.length : last) - 1 : last + 1;
    _cursor = null;
    _lineUpPoint = next < 0 || next >= all.length ? null : all[next];
    if (_lineUpPoint case final point?) {
      box.announce('Point ${point.index + 1} on ${point.side.label}');
      _revealLineUp(point.side, _lineUp!.of(point.side)[point.index]);
    }
    notifyListeners();
    return _lineUpPoint != null;
  }

  void _revealLineUp(PhotoSide side, PhotoPoint point) =>
      box.sight.viewOf(side).reveal(Rect.fromCircle(center: box.paneOf(side)!.toScreen(point), radius: 1));

  void _arrowLineUp(PhotoPoint by, double times) {
    final lineUp = _lineUp!, moved = _lineUpPoint, side = moved?.side ?? lineUp.next;
    if (side == null) return box.sight.view.panBy(Offset(-by.x, -by.y) * 16 * times);
    final pane = box.paneOf(side)!, pixels = moved == null ? crosshairStep : nudgeStep;
    final from = moved == null ? _cursor ?? _middleOf(pane) : lineUp.of(side)[moved.index];
    final screen = pane.toScreen(from) + Offset(by.x, by.y) * pixels * times;
    final to = pane.photo.nearest(pane.toPhoto(screen));
    moved == null ? _cursor = to : lineUp.move(side, moved.index, to);
    _revealLineUp(side, to);
    notifyListeners();
  }

  void _enterLineUp() {
    final lineUp = _lineUp!, side = lineUp.next;
    if (_lineUpPoint != null) {
      _lineUpPoint = null;
    } else if (_cursor case final at? when side != null) {
      _putLineUp(side, at);
      // On to the other photo, about where it was on this one.
      final next = lineUp.next == side.other && lineUp.of(side).length > lineUp.pairs ? side.other : null;
      final screen = box.paneOf(side)!.toScreen(at);
      _cursor = next == null ? null : box.paneOf(next)!.photo.nearest(box.paneOf(next)!.toPhoto(screen));
    } else if (lineUp.pairs > 1) {
      box.finishLineUp();
      return;
    } else {
      _cursor = _middleOf(box.paneOf(side!)!);
    }
    notifyListeners();
  }

  // Points ----------------------------------------------------------------------

  // Does the work of the tool at [at].
  void _put(PhotoPoint at, PhotoAim aim) {
    final tool = box.tool;
    switch (tool) {
      case PhotosTool.pin:
        box.addMark(MarkKind.pin, [at]);
      case PhotosTool.text:
        box.askText(at);
      case PhotosTool.arrow || PhotosTool.line || PhotosTool.setScale:
        if (_placed.isEmpty) {
          _dropScaleLine();
          _place(at);
        } else if (!_isNear(_placed.first, at, aim.slop)) {
          final from = _placed.first;
          _placed = [];
          if (tool == PhotosTool.setScale) {
            _scaleLine = (from, at);
            box.askScaleLength();
          } else {
            box.addMark(tool.kind!, [from, at]);
          }
        }
      case PhotosTool.outline:
        if (_placed.length > 2 && _isNear(_placed.first, at, aim.slop)) {
          _finishOutline(isClosed: true);
        } else if (_placed.isNotEmpty && _isNear(_placed.last, at, aim.slop)) {
          // On its first point it stays, for a second try.
          if (_placed.length > 1) _finishOutline(isClosed: false);
        } else if (_placed.length >= PhotosLimits.outlinePoints) {
          box.refuse(photosRefusalMessage(PhotosRefusalReason.tooManyOutlinePoints));
        } else {
          _place(at);
        }
      case PhotosTool.select || PhotosTool.pan:
        break;
    }
    notifyListeners();
  }

  // The field for its length goes with it.
  void _dropScaleLine() {
    if (_scaleLine == null) return;
    _scaleLine = null;
    box.refresh();
  }

  void _place(PhotoPoint at) {
    _placed.add(at);
    box.announce('Point ${_placed.length}');
  }

  /// Whether the corners that were placed make an outline.
  bool get canFinishOutline => box.tool == PhotosTool.outline && _placed.length > 1;

  /// Ends the outline on its last corner.
  void finishOutline() {
    if (!canFinishOutline) return;
    _finishOutline(isClosed: false);
    notifyListeners();
  }

  void _finishOutline({required bool isClosed}) {
    final points = _placed;
    _placed = [];
    box.addMark(MarkKind.outline, points, isClosed: isClosed);
  }

  // Handles ---------------------------------------------------------------------

  /// The points of the one selected mark that can be taken, by their index, on
  /// the screen. Of points close together one is there, until the user zooms
  /// in.
  Map<int, Offset> get handles {
    final mark = box.tool == PhotosTool.select ? box.selectedMark : null, pane = box.pane;
    if (mark == null || pane == null || mark.points.length < 2) return const {};
    final view = (Offset.zero & pane.viewport.size).inflate(20), apart = box.isTouch ? 32.0 : 16.0;
    final all = <int, Offset>{};
    Offset? last;
    for (final (index, point) in mark.points.indexed) {
      final at = pane.toScreen(point);
      if (!view.contains(at)) continue;
      if (mark.points.length > 2 && last != null && (at - last).distance < apart) continue;
      all[index] = last = at;
    }
    return all;
  }

  /// The index of the point whose handle is at [at].
  int? handleAt(Offset at, PhotoAim aim) {
    final handles = this.handles;
    // The middle of a short line is the line's.
    var least = handles.length == 2
        ? math.min(aim.hit, (handles.values.first - handles.values.last).distance / 4)
        : aim.hit;
    int? best;
    handles.forEach((index, place) {
      final distance = (place - at).distance;
      if (distance > least) return;
      best = index;
      least = distance;
    });
    return best;
  }

  // Keys ------------------------------------------------------------------------

  /// An arrow key: moves the crosshair of a tool, the selected marks, or the
  /// view. The moves of a held key are one.
  void arrow(LogicalKeyboardKey key, double x, double y, {required bool isLarge}) {
    final pane = box.pane;
    if (pane == null) return;
    final by = PhotoPoint(x, y), times = isLarge ? 10.0 : 1.0;
    PhotoPoint on(double pixels) {
      final from = pane.toPhoto(Offset.zero);
      return pane.toPhoto(Offset(by.x, by.y) * pixels * times) - from;
    }

    if (_lineUp != null) return _arrowLineUp(by, times);
    if (box.tool.draws) return _crosshairTo((_cursor ?? _middle) + on(crosshairStep));
    if (box.tool != PhotosTool.select || box.selection.isEmpty) {
      return box.sight.view.panBy(Offset(-x, -y) * 16 * times);
    }
    if (_press != null) return;
    final drag = _drag ??= _Move(box.selectedMarks, pane.photo, const PhotoPoint(0, 0));
    if (drag is! _Move) return;
    _arrows.add(key);
    drag.shift = drag.shift + on(nudgeStep);
    notifyListeners();
  }

  PhotoPoint get _middle => _middleOf(box.pane!);

  static PhotoPoint _middleOf(PhotoPane pane) =>
      pane.photo.nearest(pane.toPhoto(pane.viewport.size.center(Offset.zero)));

  void _crosshairTo(PhotoPoint to) {
    _pointer = null;
    _cursor = box.photo!.nearest(to);
    box.sight.view.reveal(Rect.fromCircle(center: box.pane!.toScreen(_cursor!), radius: 1));
    notifyListeners();
  }

  void arrowUp(LogicalKeyboardKey key) {
    if (_arrows.remove(key) && _arrows.isEmpty) settle();
  }

  /// Writes a move the arrow keys have under way, and drops a drag: something
  /// else is done now.
  void settle() {
    final drag = _drag;
    if (drag == null) return;
    if (_press != null || drag is! _Move) return suspend();
    _drag = null;
    _arrows.clear();
    box.moveSelection(drag.shift);
    notifyListeners();
  }

  /// The keyboard went elsewhere, so no key-up comes.
  void loseKeys() {
    if (_arrows.isNotEmpty) suspend();
  }

  /// Does what a click where the tool is would do. False when the tool has
  /// nothing to do.
  bool enter() {
    settle();
    if (box.photo == null) return false;
    if (_lineUp != null) {
      _enterLineUp();
      return true;
    }
    if (!box.mode.takesMarks) return false;
    if (box.tool == PhotosTool.select) return box.editSelection();
    if (!box.tool.draws) return false;
    // The pointer places corners by its own press.
    if (canFinishOutline && _pointer != null) {
      finishOutline();
      return true;
    }
    final at = _cursor;
    at == null ? _crosshairTo(_middle) : _put(at, PhotoAim.fine);
    return true;
  }
}
