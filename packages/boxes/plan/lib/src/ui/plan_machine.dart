// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart' show LinkablePage;

import '../../plan_model.dart';
import '../model/plan_geometry.dart' show footOf, joinDistance, openingSlack;
import '../model/plan_limits.dart' show refusalMessage;
import '../model/plan_walls.dart' show isPointOutOfBounds;
import 'active_plan.dart';
import 'plan_hits.dart';
import 'plan_navigation.dart';
import 'plan_numbers.dart' show commaMessage;
import 'plan_preview.dart';
import 'plan_scene.dart';

/// What a press does.
enum PlanTool {
  select,
  wall,
  door,
  window,
  room,
  symbol,
  measure,
  pin,
  pan,
  zoom,
  moveImage;

  /// Whether a finger draws with it, or places something.
  bool get draws => switch (this) {
    wall || door || window || room || symbol || measure || pin => true,
    select || pan || zoom || moveImage => false,
  };

  /// Whether it draws a line from one point to the next.
  bool get isLine => this == wall || this == measure;

  OpeningKind? get opening => switch (this) {
    door => OpeningKind.door,
    window => OpeningKind.window,
    _ => null,
  };
}

/// A length and an angle that are typed for the line under way.
@immutable
final class PlanTyped {
  const PlanTyped({this.length = '', this.angle = '', this.isAngle = false, this.isMarked = false});

  final String length;
  final String angle;

  /// Whether the next character goes to the angle.
  final bool isAngle;

  /// Whether the open number is selected, so what is typed next replaces it.
  final bool isMarked;

  bool get isEmpty => length.isEmpty && angle.isEmpty;
}

/// A press that isn't over.
final class _Press {
  _Press(this.event, this.aim, {required this.adds});

  final PointerDownEvent event;
  final PlanAim aim;

  /// Adds to the selection.
  final bool adds;

  bool get isEraser => event.kind == PointerDeviceKind.invertedStylus;

  /// It went far enough to be a drag.
  bool isDrag = false;

  /// The line under way began with this press.
  bool hasAnchored = false;
}

/// A drag in the Select or the Move image tool.
sealed class _Drag {
  const _Drag();
}

final class _Marquee extends _Drag {
  _Marquee(this.from) : to = from;

  final PlanPoint from;
  PlanPoint to;
}

final class _Move extends _Drag {
  _Move(this.ghost, {required this.grabbed, required this.reference});

  final PlanGhost ghost;

  /// Where the pointer took the items.
  final PlanPoint grabbed;

  /// The point of the item that snaps; null when none does.
  final PlanPoint? reference;

  PlanPoint shift = const PlanPoint(0, 0);
  PlanSnap? snap;
}

final class _MoveImage extends _Drag {
  _MoveImage(this.image, this.grabbed);

  final PlanImage image;

  /// Where the pointer took it.
  final PlanPoint grabbed;

  PlanPoint shift = const PlanPoint(0, 0);
}

final class _Turn extends _Drag {
  _Turn(this.ghost, this.center, this.from);

  final PlanGhost ghost;
  final PlanPoint center;

  /// The direction the pointer took the handle in.
  final double from;

  double degrees = 0;
}

final class _End extends _Drag {
  _End(this.ghost, this.wall, this.end);

  final PlanGhost ghost;
  final PlanWall wall;
  final WallEnd end;

  PlanPoint get start => wall.end(end);
  PlanPoint get other => wall.end(end == WallEnd.a ? WallEnd.b : WallEnd.a);

  PlanSnap? to;
}

/// The page the user is asked for: of a new pin at [at], or of one that is
/// there.
final class _PageRequest {
  _PageRequest(this.at);

  final PlanSnap? at;
}

/// The handles of a selection.
enum PlanHandle { a, b, turn }

/// Turns pointers and keys into the work of [ActivePlan.tool]: selecting,
/// dragging, and the previews of what is drawn. It has no widget, and writes
/// only through [plan].
///
/// It tells its listeners about a preview; [plan] tells about all else.
final class PlanMachine extends ChangeNotifier {
  PlanMachine(this.plan, this.navigation);

  final ActivePlan plan;
  final PlanNavigation navigation;

  /// How long after a pen a finger is taken for the hand that holds it.
  static const Duration palmTime = Duration(milliseconds: 250);

  /// How much farther than the snap radius a point stays snapped.
  static const double _holdMore = 3;

  _Press? _press;
  _Drag? _drag;

  // The pointer that was seen last, which another view moves the preview of.
  Offset? _pointer;
  PlanAim _aim = PlanAim.fine;

  // Lines. The end of a wall is the anchor of the next one.
  PlanPoint? _anchor;
  PlanPoint? _chainStart;
  int _chainWalls = 0;
  PlanSnap? _candidate;
  PlanPoint? _raw;
  PlanTyped? _typed;
  bool _isRefused = false;
  (PlanPoint, PlanPoint)? _measured;

  PlanSnap? _held;

  OpeningPreview? _opening;
  PlanFace? _face;
  PlanShape? _hovered;
  _PageRequest? _request;

  final Set<LogicalKeyboardKey> _arrows = {};

  int? _pen;
  Duration? _penSeen;
  final Set<int> _fingers = {};
  final Set<int> _palms = {};

  Duration? _tapTime;
  Offset _tapAt = Offset.zero;

  // What is under way ---------------------------------------------------------

  /// The item under the pointer.
  PlanShape? get hovered => _hovered;

  PlanTyped? get typed => _typed;

  /// Whether a number is typed, so letters aren't tools.
  bool get isTyping => _typed != null;

  /// Whether a line waits for its end.
  bool get isAnchored => _anchor != null;

  /// The line that was measured last.
  (PlanPoint, PlanPoint)? get measured => _measured;

  bool _awaitsScale = false;

  /// Whether the next line that is measured sets the scale. It stays while two
  /// fingers move the view, as the start of a line does.
  bool get awaitsScale => _awaitsScale;

  /// Has the next line that is measured set the scale.
  void awaitScale() {
    _awaitsScale = true;
    notifyListeners();
  }

  void dropScale() {
    if (!_awaitsScale) return;
    _awaitsScale = false;
    notifyListeners();
  }

  /// Drops the line that is measured, or was, and what it is for.
  void dropMeasured() {
    if (plan.tool != PlanTool.measure) return;
    _press = null;
    _endLine();
    _measured = null;
    _awaitsScale = false;
    _candidate = null;
    _raw = null;
    _held = null;
    notifyListeners();
  }

  /// Whether the last pointer was a finger, which hides what is under it.
  PlanAim get aim => _aim;

  /// Whether the user is picking the page of a pin.
  bool get isAskingPage => _request != null;

  /// Whether something would be lost.
  bool get isBusy => isDrawing || isAskingPage;

  /// The same, but for a page that is being chosen.
  bool get isDrawing => _drag != null || _anchor != null || (_opening?.isPending ?? false) || _awaitsScale;

  PlanPreview? get preview {
    switch (_drag) {
      case _Marquee(:final from, :final to):
        return MarqueePreview(from, to);
      case _Move(:final ghost, :final shift, :final snap):
        return DragPreview(ghost, shift: shift, snap: snap);
      case _Turn(:final ghost, :final center, :final degrees):
        return DragPreview(ghost, center: center, turn: degrees);
      case final _End drag:
        final to = drag.to;
        return to == null ? null : DragPreview(drag.ghost, shift: to.point - drag.start, snap: to, end: drag.other);
      case _MoveImage(:final image, :final shift):
        return ImagePreview(image, shift);
      case null:
        break;
    }
    final candidate = _candidate;
    switch (plan.tool) {
      case PlanTool.wall || PlanTool.measure:
        final anchor = _anchor, isMeasure = plan.tool == PlanTool.measure;
        if (anchor == null) {
          if (_measured case (final from, final to)?) {
            return LinePreview(from, PlanSnap(to, PlanSnapKind.none), isMeasure: true, isRefused: false);
          }
          return candidate == null ? null : SpotPreview(candidate);
        }
        final to = _entry()?.snap;
        final isShort =
            to != null && !isMeasure && to.point != anchor && anchor.distanceTo(to.point) < PlanLimits.wallLength;
        return LinePreview(
          anchor,
          to,
          isMeasure: isMeasure,
          isRefused: _isRefused || isShort || (to != null && isPointOutOfBounds(to.point)),
        );
      case PlanTool.door || PlanTool.window:
        return _opening;
      case PlanTool.room:
        return switch (_face) {
          null => null,
          final face => FacePreview(face),
        };
      case PlanTool.symbol:
        return candidate == null
            ? null
            : SymbolPreview(plan.symbolKind, candidate, angle: plan.symbolAngle, mirrored: plan.symbolMirrored);
      case PlanTool.pin:
        return switch (_request?.at ?? candidate) {
          null => null,
          final at => PinPreview(at),
        };
      case PlanTool.select || PlanTool.pan || PlanTool.zoom || PlanTool.moveImage:
        return null;
    }
  }

  // A line, a door or a window that was refused, and what the user was told.
  PlanPreview? _refused;
  PlanNotice? _refusedWith;

  /// What was refused, for as long as the notice says why.
  PlanPreview? get refused => _refusedWith != null && identical(plan.notice, _refusedWith) ? _refused : null;

  void _showRefused(PlanPreview what) {
    if (plan.notice case final notice? when notice.isProblem) {
      _refused = what;
      _refusedWith = notice;
    }
  }

  /// Drops everything that is under way, but with [keepsPage] not a page that is
  /// being chosen, and with [keepsLine] not the line that was measured.
  void reset({bool keepsPage = false, bool keepsLine = false}) {
    _refused = null;
    _refusedWith = null;
    _press = null;
    _drag = null;
    _anchor = null;
    _endLine();
    if (!keepsLine) _measured = null;
    _awaitsScale = false;
    _candidate = null;
    _raw = null;
    _held = null;
    _opening = null;
    _face = null;
    _hovered = null;
    _pointer = null;
    if (!keepsPage) _request = null;
    _arrows.clear();
    _tapTime = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _request = null;
    super.dispose();
  }

  /// Drops what the pointer or a held key does. A line keeps the end it has,
  /// and the number typed for it; a pin whose page is being picked stays.
  void suspend() {
    final press = _press;
    _press = null;
    _drag = null;
    if (press != null && press.hasAnchored) _endLine();
    _candidate = null;
    _raw = null;
    _held = null;
    _face = null;
    _hovered = null;
    _pointer = null;
    _opening = null;
    _arrows.clear();
    notifyListeners();
  }

  void _endLine() {
    _anchor = null;
    _chainStart = null;
    _chainWalls = 0;
    _typed = null;
    _isRefused = false;
  }

  /// Ends the innermost thing that is under way; false when there is none.
  bool escape() {
    if (_typed != null) {
      _typed = null;
      _isRefused = false;
    } else if (_request != null) {
      _request = null;
    } else if (_awaitsScale) {
      // Its line is for that.
      suspend();
      _endLine();
      _awaitsScale = false;
    } else if (_press != null || _drag != null) {
      suspend();
    } else if (_anchor != null) {
      _endLine();
    } else if (_measured != null) {
      _measured = null;
    } else if (_opening?.isPending ?? false) {
      _opening = null;
    } else {
      return false;
    }
    notifyListeners();
    return true;
  }

  // Pointers --------------------------------------------------------------------

  /// Whether a press pans that no modifier or button makes a pan.
  bool pans(PointerDownEvent event) {
    if (event.kind == PointerDeviceKind.invertedStylus) return false;
    return plan.tool == PlanTool.pan || (event.kind == PointerDeviceKind.touch && plan.pencilOnly && plan.tool.draws);
  }

  static bool _isPen(PointerEvent event) =>
      event.kind == PointerDeviceKind.stylus || event.kind == PointerDeviceKind.invertedStylus;

  static PlanAim _aimOf(PointerEvent event) => event.kind == PointerDeviceKind.touch ? PlanAim.coarse : PlanAim.fine;

  bool _isPalm(PointerEvent event) {
    final seen = _penSeen;
    return _pen != null || (seen != null && event.timeStamp >= seen && event.timeStamp - seen < palmTime);
  }

  void down(PointerDownEvent event) {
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
        if (_press?.aim == PlanAim.coarse) suspend();
      }
    }
    if (navigation.down(event)) {
      if (_press != null) suspend();
      return;
    }
    if (_press != null) return;
    settle();
    plan.dismissNotice();
    if (event.buttons & kSecondaryButton != 0 || _isContextClick(event)) return _context(event);
    if (event.buttons != kPrimaryButton) return;
    _press = _Press(event, _aimOf(event), adds: plan.adds || HardwareKeyboard.instance.isShiftPressed);
    if (plan.text != null || !plan.tool.draws || _press!.isEraser) return;
    // A second tap on it places it.
    if (_opening case final opening?
        when opening.isPending && _isOnOpening(opening, event.localPosition, _press!.aim)) {
      return;
    }
    _pointAt(event.localPosition, _press!.aim);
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
      _beginDrag(press);
    }
    if (_press != null && !press.isEraser) _dragTo(event.localPosition, press.aim);
  }

  void up(PointerUpEvent event) {
    if (_lift(event)) return;
    final press = _press;
    if (press == null || press.event.pointer != event.pointer) return;
    final at = event.localPosition;
    if (press.isEraser) {
      suspend();
      _erase(at);
      return;
    }
    if (press.isDrag && plan.text != null) {
      suspend();
      plan.commitOrRecall();
    } else if (press.isDrag) {
      _dragTo(at, press.aim);
      _press = null;
      _endDrag(press);
    } else if (press.aim == PlanAim.coarse &&
        plan.tool == PlanTool.select &&
        event.timeStamp - press.event.timeStamp >= kLongPressTimeout) {
      // A hold asks for a menu, on what is under it. In another tool it is a
      // slow tap.
      suspend();
      _selectUnder(at, press.aim);
    } else {
      _press = null;
      _tap(press, at, event.timeStamp);
    }
    if (press.aim == PlanAim.coarse) _leaveFinger();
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

  // A finger that is up points at nothing.
  void _leaveFinger() {
    _pointer = null;
    _hovered = null;
    if (_anchor == null || _typed == null) _candidate = _raw = null;
    _face = null;
    if (!(_opening?.isPending ?? false)) _opening = null;
  }

  void hover(PointerHoverEvent event) {
    if (_isPen(event)) _penSeen = event.timeStamp;
    if (_press != null || _drag != null || plan.text != null) return;
    _pointAt(event.localPosition, _aimOf(event));
  }

  /// The pointer left the plan.
  void leave() {
    if (_press != null || _drag != null) return;
    _pointer = null;
    _hovered = null;
    _face = null;
    _opening = null;
    if (_anchor == null) _candidate = null;
    notifyListeners();
  }

  /// The view moved under the pointer, or a key changed what it does.
  void refresh() {
    final at = _pointer;
    if (at == null || plan.text != null) return;
    if (_press == null || !_press!.isDrag) {
      if (_drag == null) _pointAt(at, _aim);
    } else if (!_press!.isEraser) {
      _dragTo(at, _aim);
    }
  }

  void _pointAt(Offset at, PlanAim aim) {
    _pointer = at;
    _aim = aim;
    final hits = plan.hits;
    _hovered = null;
    switch (plan.tool) {
      case PlanTool.select:
        if (_handleAt(at, aim) == null) _hovered = hits.at(at, aim);
      case PlanTool.wall || PlanTool.measure:
        _aimLine(plan.view.viewport.toPlan(at), at, aim);
      case PlanTool.door || PlanTool.window:
        _opening = _openingAt(at, aim);
      case PlanTool.room:
        _face = plan.scene.faceAt(plan.view.viewport.toPlan(at));
      case PlanTool.symbol || PlanTool.pin:
        _candidate = _snap(plan.view.viewport.toPlan(at), at, aim);
      case PlanTool.pan || PlanTool.zoom || PlanTool.moveImage:
        break;
    }
    notifyListeners();
  }

  void _aimLine(PlanPoint raw, Offset at, PlanAim aim) {
    _raw = raw;
    _isRefused = false;
    _candidate = _snap(raw, at, aim, anchor: _anchor);
  }

  void _context(PointerDownEvent event) {
    if (plan.tool == PlanTool.select) _selectUnder(event.localPosition, _aimOf(event));
  }

  // The menu acts on the selection, so what it was opened on is in it.
  void _selectUnder(Offset at, PlanAim aim) {
    final shape = plan.hits.at(at, aim);
    if (shape == null || plan.selection.isSelected(shape) || !plan.commitOrRecall()) return;
    plan.selectShapes([shape]);
  }

  void _erase(Offset at) {
    final shape = plan.hits.at(at, PlanAim.fine);
    if (shape == null || !plan.commitOrRecall()) return;
    _endLine();
    plan.selectShapes([shape]);
    plan.offerDelete();
  }

  // Taps ------------------------------------------------------------------------

  void _tap(_Press press, Offset at, Duration time) {
    final last = _tapTime;
    final isDouble = last != null && time - last < kDoubleTapTimeout && (at - _tapAt).distance <= 2 * press.aim.slop;
    _tapTime = isDouble ? null : time;
    _tapAt = at;
    // A press beside a field ends it, and does what it does.
    if (!plan.commitOrRecall()) return;
    switch (plan.tool) {
      case PlanTool.select:
        _tapSelect(press, at, isDouble: isDouble);
      case PlanTool.wall || PlanTool.measure:
        _pointAt(at, press.aim);
        if (_anchor case final anchor? when _typed == null && _isOn(anchor, at, press.aim)) {
          // On its own start a line ends; the first one stays, for a second try.
          if (_chainWalls > 0) _endLine();
          return;
        }
        enterLine();
      case PlanTool.door || PlanTool.window:
        final pending = _opening;
        final isAgain = pending != null && pending.isPending && _isOnOpening(pending, at, press.aim);
        if (!isAgain) _pointAt(at, press.aim);
        press.aim == PlanAim.coarse && !isAgain && _opening?.refusal == null ? _holdOpening() : placeOpening();
      case PlanTool.room:
        _pointAt(at, press.aim);
        nameFace(plan.view.viewport.toPlan(at));
      case PlanTool.symbol:
        _pointAt(at, press.aim);
        placeSymbol();
      case PlanTool.pin:
        _pointAt(at, press.aim);
        placePin();
      case PlanTool.zoom:
        plan.zoomBy(press.adds ? 1 / ActivePlan.zoomStep : ActivePlan.zoomStep, at);
      case PlanTool.pan || PlanTool.moveImage:
        break;
    }
  }

  void _tapSelect(_Press press, Offset at, {required bool isDouble}) {
    if (_handleAt(at, press.aim) != null && !isDouble) return;
    final shape = plan.hits.at(at, press.aim);
    if (shape == null) {
      if (!press.adds) plan.clearSelection();
    } else if (isDouble && !press.adds) {
      plan.selectShapes([shape]);
      plan.editSelection();
    } else {
      plan.selectShapes([shape], toggles: press.adds);
    }
  }

  bool _isOn(PlanPoint point, Offset at, PlanAim aim) => (plan.view.viewport.toScreen(point) - at).distance <= aim.slop;

  bool _isOnOpening(OpeningPreview opening, Offset at, PlanAim aim) {
    final view = plan.view.viewport;
    return distanceToLine(at, view.toScreen(opening.near), view.toScreen(opening.far)) <= aim.hit;
  }

  // Drags -----------------------------------------------------------------------

  void _beginDrag(_Press press) {
    // A drag beside a field ends it, once it is no pinch and isn't cancelled.
    if (press.isEraser || plan.text != null) return;
    final at = press.event.localPosition;
    if (plan.tool.isLine) {
      if (_anchor != null) return;
      _pointAt(at, press.aim);
      _arm();
      press.hasAnchored = _anchor != null;
      if (_anchor == null) _press = null;
      return;
    }
    final from = plan.view.viewport.toPlan(at);
    if (plan.tool == PlanTool.moveImage) {
      if (plan.canMoveImage()) {
        _drag = _MoveImage(plan.data.image!, from);
      } else {
        _press = null;
      }
      return;
    }
    if (plan.tool != PlanTool.select) return;
    final handle = _handleAt(at, press.aim);
    if (handle != null) return _dragHandle(handle, from);
    final shape = plan.hits.at(at, press.aim);
    if (shape == null) {
      _drag = _Marquee(from);
      return;
    }
    if (!plan.selection.isSelected(shape)) plan.selectShapes([shape], adds: press.adds);
    _hovered = null;
    if (!plan.canMove()) {
      _press = null;
      return;
    }
    _drag = _Move(
      PlanGhost.of(plan.scene, plan.selection.selected),
      grabbed: from,
      reference: switch (shape) {
        WallShape(:final wall) => wall.a.distanceTo(from) <= wall.b.distanceTo(from) ? wall.a : wall.b,
        SymbolShape(:final symbol) => symbol.at,
        PinShape(:final pin) => pin.at,
        RoomShape(:final room, face: null) => room.at,
        OpeningShape() || RoomShape() || UnusableShape() => null,
      },
    );
  }

  void _dragHandle(PlanHandle handle, PlanPoint from) {
    if (!plan.canMove()) {
      _press = null;
      return;
    }
    if (handle == PlanHandle.turn) {
      final center = plan.selectionCenter!;
      _drag = _Turn(PlanGhost.of(plan.scene, plan.selection.selected), center, degreesOf(center, from));
      return;
    }
    final wall = plan.selectedWall!, end = handle == PlanHandle.a ? WallEnd.a : WallEnd.b;
    _drag = _End(PlanGhost.ofEnd(plan.scene, wall.id, end), wall, end);
  }

  void _dragTo(Offset at, PlanAim aim) {
    _pointer = at;
    _aim = aim;
    if (plan.text != null) return;
    final raw = plan.view.viewport.toPlan(at);
    switch (_drag) {
      case null:
        if (plan.tool.draws) _pointAt(at, aim);
        return;
      case final _Marquee drag:
        drag.to = raw;
      case final _Move drag:
        final by = raw - drag.grabbed, reference = drag.reference;
        if (reference == null) {
          drag.shift = by;
        } else {
          final snap = _snap(reference + by, null, aim, except: drag.ghost.walls);
          drag.snap = snap;
          drag.shift = snap.point - reference;
        }
      case final _MoveImage drag:
        drag.shift = raw - drag.grabbed;
      case final _Turn drag:
        drag.degrees = _turned(degreesOf(drag.center, raw) - drag.from);
      case final _End drag:
        drag.to = _snap(raw, null, aim, anchor: drag.other, except: drag.ghost.walls);
    }
    notifyListeners();
  }

  /// In whole steps of 15 degrees near one, else of a tenth; from -180 to 180.
  double _turned(double degrees) {
    final turn = (degrees + 180) % 360 - 180;
    final step = (turn / 15).roundToDouble() * 15;
    return _snaps && (turn - step).abs() <= 5 ? step : (turn * 10).roundToDouble() / 10;
  }

  void _endDrag(_Press press) {
    final drag = _drag;
    _drag = null;
    _held = null;
    switch (drag) {
      case null:
        switch (plan.tool) {
          case PlanTool.wall || PlanTool.measure:
            final anchor = _anchor;
            // Back where it began it is no line.
            if (anchor == null) return;
            if (_typed == null && _isOn(anchor, _pointer!, press.aim)) {
              if (press.hasAnchored) _endLine();
              return;
            }
            enterLine();
          case PlanTool.door || PlanTool.window:
            press.aim == PlanAim.coarse && _opening != null && _opening!.refusal == null
                ? _holdOpening()
                : placeOpening();
          case PlanTool.room:
            nameFace(plan.view.viewport.toPlan(_pointer!));
          case PlanTool.symbol:
            placeSymbol();
          case PlanTool.pin:
            placePin();
          case PlanTool.select || PlanTool.pan || PlanTool.zoom || PlanTool.moveImage:
            break;
        }
      case final _Marquee drag:
        plan.selectShapes(plan.hits.within(MarqueePreview(drag.from, drag.to).area), adds: press.adds);
      case final _Move drag:
        plan.moveBy(drag.shift.x, drag.shift.y);
      case final _MoveImage drag:
        plan.moveImage(drag.shift);
      case final _Turn drag:
        plan.rotate(drag.degrees);
      case final _End drag:
        if (drag.to case final to?) plan.moveWallEnd(drag.wall.id, drag.end, to.point);
    }
  }

  // Lines -----------------------------------------------------------------------

  void _arm() {
    final at = _candidate;
    if (at == null || (plan.tool == PlanTool.wall && !plan.canDrawOn(PlanLayer.structure))) return;
    _measured = null;
    _anchor = _chainStart = at.point;
    _chainWalls = 0;
    _held = null;
  }

  /// Begins the line, or ends it where its preview does.
  void enterLine() {
    final anchor = _anchor;
    if (anchor == null) {
      _arm();
      notifyListeners();
      return;
    }
    final entry = _entry()!;
    final to = entry.snap?.point;
    if (to == null) {
      _isRefused = true;
      final typed = _typed;
      plan.refuse(
        typed != null && '${typed.length}${typed.angle}'.contains(',') ? commaMessage : refusalMessage(entry.refused!),
      );
    } else if (plan.tool == PlanTool.measure) {
      _endLine();
      _measured = (anchor, to);
      plan.announce(plan.data.labels.length(anchor.distanceTo(to)));
      if (_awaitsScale) {
        _awaitsScale = false;
        plan.showScale();
      }
    } else if (plan.addWall(anchor, to)) {
      _held = null;
      _typed = null;
      _candidate = null;
      _raw = null;
      _chainWalls++;
      final start = _chainStart!;
      _anchor = to;
      // A room that is closed is done.
      if (_chainWalls > 2 && to.distanceTo(start) <= joinDistance) _endLine();
    } else if (_anchor != null) {
      _isRefused = true;
      _showRefused(LinePreview(anchor, entry.snap, isMeasure: false, isRefused: true));
    }
    notifyListeners();
  }

  /// Where the line ends now, with what is typed.
  PlanEntry? _entry() {
    final anchor = _anchor;
    if (anchor == null) return null;
    final typed = _typed, candidate = _candidate;
    if (candidate == null && (typed == null || typed.isEmpty)) {
      return (snap: null, refused: PlanRefusalReason.samePoint);
    }
    return typedPoint(
      candidate ?? PlanSnap(anchor, PlanSnapKind.none),
      raw: _raw ?? anchor,
      anchor: anchor,
      units: plan.data.units,
      length: typed == null || typed.length.isEmpty ? null : typed.length,
      angle: typed == null || typed.angle.isEmpty ? null : typed.angle,
    );
  }

  /// Types [character] for the line under way. False when it is none for a
  /// number, or there is no line.
  bool type(String character) {
    if (_anchor == null || character.isEmpty || character.codeUnitAt(0) < 32 || character == '\x7f') return false;
    if (_typed == null && !RegExp('[0-9.]').hasMatch(character)) return false;
    final typed = _typed ?? const PlanTyped();
    final before = typed.isMarked ? '' : (typed.isAngle ? typed.angle : typed.length);
    if (before.length >= 60) return true;
    setTyped(length: typed.isAngle ? null : before + character, angle: typed.isAngle ? before + character : null);
    return true;
  }

  /// Selects the number that is typed, in the open field.
  void markTyped() {
    final typed = _typed;
    if (typed == null) return;
    _typed = PlanTyped(length: typed.length, angle: typed.angle, isAngle: typed.isAngle, isMarked: true);
    notifyListeners();
  }

  /// Sets the typed text of the line under way; null leaves one as it is.
  void setTyped({String? length, String? angle}) {
    if (_anchor == null) return;
    final typed = _typed ?? const PlanTyped();
    _typed = PlanTyped(length: length ?? typed.length, angle: angle ?? typed.angle, isAngle: typed.isAngle);
    _isRefused = false;
    notifyListeners();
  }

  /// Takes the last typed character away; false when nothing is typed.
  bool eraseTyped() {
    final typed = _typed;
    if (typed == null) return false;
    String shorter(String text) => text.isEmpty || typed.isMarked ? '' : text.substring(0, text.length - 1);
    setTyped(length: typed.isAngle ? null : shorter(typed.length), angle: typed.isAngle ? shorter(typed.angle) : null);
    if (_typed!.isEmpty) _typed = null;
    notifyListeners();
    return true;
  }

  /// Goes from the length to the angle, or back; false without a line.
  bool turnTyped() {
    if (_anchor == null) return false;
    final typed = _typed ?? const PlanTyped();
    _typed = PlanTyped(length: typed.length, angle: typed.angle, isAngle: !typed.isAngle);
    notifyListeners();
    return true;
  }

  // Snapping --------------------------------------------------------------------

  bool get _snaps => plan.snapping && !HardwareKeyboard.instance.isAltPressed;

  /// Whether what is measured may be in the tracing image, whose lines have
  /// nothing to do with the grid.
  bool get _measuresImage => plan.tool == PlanTool.measure && (plan.data.image?.isVisible ?? false);

  /// What a point snaps to now.
  Set<PlanSnapKind> get _kinds => !_measuresImage
      ? allSnaps
      : _awaitsScale && plan.scalesImage
      ? const {}
      : const {PlanSnapKind.endpoint, PlanSnapKind.midpoint, PlanSnapKind.perpendicular, PlanSnapKind.wall};

  /// What [raw] snaps to. Only the walls near it are asked. A null [at] is on
  /// [raw].
  PlanSnap _snap(PlanPoint raw, Offset? at, PlanAim aim, {PlanPoint? anchor, Set<String> except = const {}}) {
    if (!_snaps) return _held = PlanSnap(raw.normalized, PlanSnapKind.none);
    final view = plan.view.viewport;
    final near = plan.hits.wallsNear(at ?? view.toScreen(raw), aim.snap + _holdMore + 1);
    final some = _only(near);
    PlanSnap find(double radius, Set<PlanSnapKind> kinds) =>
        _nearest(raw, some, radius, kinds, anchor: anchor, except: except);
    final snap = find(aim.snap, _kinds), held = _held;
    // Kept a little longer, so it doesn't flicker at the edge. The next line of
    // the grid is as near as the last one, so the grid isn't held.
    if (held != null && held.kind.index <= PlanSnapKind.wall.index && snap.kind.index >= held.kind.index) {
      final wider = find(aim.snap + _holdMore, {held.kind});
      final isSame = held.kind == PlanSnapKind.wall ? wider.wall == held.wall : wider.point == held.point;
      if (wider.kind == held.kind && isSame) return _keep(wider);
    }
    return _keep(snap);
  }

  /// The plan with these [walls] only.
  PlanData _only(List<WallShape> walls) => plan.data.change(
    lists: {
      PlanList.walls: [for (final wall in walls) wall.wall],
    },
  );

  /// What [raw] snaps to in [some], within [radius] pixels.
  PlanSnap _nearest(
    PlanPoint raw,
    PlanData some,
    double radius,
    Set<PlanSnapKind> kinds, {
    PlanPoint? anchor,
    Set<String> except = const {},
  }) => snapPoint(
    some,
    raw,
    radius: radius / plan.view.viewport.scale,
    anchor: anchor,
    kinds: kinds,
    grid: plan.data.units.grid,
    except: except,
  );

  PlanSnap _keep(PlanSnap snap) {
    final held = _held;
    if (snap.kind != held?.kind || snap.wall != held?.wall) {
      final words = switch (snap.kind) {
        PlanSnapKind.endpoint ||
        PlanSnapKind.midpoint ||
        PlanSnapKind.perpendicular ||
        PlanSnapKind.wall => snapName(snap.kind),
        // Too many to say.
        _ => null,
      };
      if (words != null) plan.announce(words);
    }
    return _held = snap;
  }

  // Doors, windows, rooms and symbols ---------------------------------------------

  OpeningPreview? _openingAt(Offset at, PlanAim aim) {
    final kind = plan.tool.opening!, shape = plan.hits.wallAt(at, aim);
    if (shape == null) return null;
    final wall = shape.wall, length = wall.length, view = plan.view.viewport;
    if (length == 0) return null;
    var center = footOf(view.toPlan(at), wall.a, wall.b).clamp(0.0, 1.0) * length;
    if (_snaps && (center - length / 2).abs() * view.scale <= aim.snap) center = length / 2;
    final offset = center - kind.width / 2;
    return OpeningPreview(kind, wall, offset, refusal: _refusalAt(shape, offset, kind.width));
  }

  PlanRefusalReason? _refusalAt(WallShape shape, double offset, double width) {
    final far = offset + width;
    if (offset < -openingSlack || far > shape.wall.length + openingSlack) return PlanRefusalReason.openingOutsideWall;
    if (!shape.solid.any((part) => part.from <= offset + openingSlack && part.to >= far - openingSlack)) {
      return PlanRefusalReason.openingsOverlap;
    }
    final analysis = plan.data.analysis, index = analysis.walls.indexOf(shape.id);
    final isMet =
        analysis.isChecked &&
        index != null &&
        analysis.walls
            .stationsOf(index)
            .any((station) => station.distance > offset + openingSlack && station.distance < far - openingSlack);
    return isMet ? PlanRefusalReason.jointInOpening : null;
  }

  void _holdOpening() {
    final opening = _opening;
    if (opening == null) return placeOpening();
    if (!plan.canDrawOn(PlanLayer.structure)) return;
    _opening = OpeningPreview(opening.kind, opening.wall, opening.offset, refusal: null, isPending: true);
    plan.announce('Tap again to place the ${opening.kind.name}.');
  }

  /// Places the door or the window of the preview.
  void placeOpening() {
    final opening = _opening;
    if (opening == null) {
      if (plan.canDrawOn(PlanLayer.structure)) {
        plan.refuse('A ${plan.tool.opening!.name} goes on a wall.');
      }
      return;
    }
    if (plan.addOpening(opening.kind, opening.wall.id, opening.offset)) {
      _opening = null;
    } else {
      _showRefused(opening);
    }
    notifyListeners();
  }

  /// Names the closed room around [inside], or changes its name. The one that
  /// was [picked] can have another room around that point.
  void nameFace(PlanPoint inside, {PlanFace? picked}) {
    _face = null;
    plan.nameRoomAt(inside, picked: picked);
    notifyListeners();
  }

  void placeSymbol() {
    if (_candidate case final at?) plan.addSymbol(at.point);
  }

  // Pins --------------------------------------------------------------------------

  /// Asks for the page of a pin where the preview is, and adds it when one is
  /// picked.
  Future<void> placePin() async {
    final at = _candidate;
    if (at == null || isAskingPage || !plan.canPin(at.point)) return;
    await _askPage(at, (page) => plan.addPin(at.point, page));
  }

  /// Asks for another page for the pin with [id].
  Future<void> changePage(String id) => _askPage(null, (page) => plan.setPinPage(id, page));

  // What drops a preview drops the request, and a page that is picked after that
  // goes nowhere.
  Future<void> _askPage(PlanSnap? at, void Function(LinkablePage page) write) async {
    final request = _request = _PageRequest(at);
    notifyListeners();
    final page = await plan.choosePage();
    if (!identical(request, _request)) return;
    _request = null;
    // The page may be closed with no frame since.
    if (page != null && plan.isInFocus) write(page);
    notifyListeners();
  }

  // Handles ---------------------------------------------------------------------

  /// Where the handles of the selection are, on the screen.
  Map<PlanHandle, Offset> handles() {
    if (plan.tool != PlanTool.select) return const {};
    final view = plan.view.viewport;
    if (plan.selectedWall case final wall?) {
      return {PlanHandle.a: view.toScreen(wall.a), PlanHandle.b: view.toScreen(wall.b)};
    }
    final bounds = plan.selectionBounds;
    if (bounds == null || bounds.width == 0 && bounds.height == 0) return const {};
    final box = view.screenRect(bounds), gap = plan.isTouch ? 44.0 : 28.0;
    final above = box.top - gap, below = box.bottom + gap;
    // Below it when there is no room above.
    return {
      PlanHandle.turn: Offset(box.center.dx, above < 12 && below < view.size.height - 12 ? below : math.max(12, above)),
    };
  }

  /// What the handle that turns the selection covers, with its stem.
  List<Rect> get turnArea {
    final turn = handles()[PlanHandle.turn];
    if (turn == null) return const [];
    final box = plan.view.viewport.screenRect(plan.selectionBounds!);
    return [
      Rect.fromCircle(center: turn, radius: turnRadius + 3),
      Rect.fromPoints(turn, turn.dy > box.bottom ? box.bottomCenter : box.topCenter).inflate(3),
    ];
  }

  double get turnRadius => plan.isTouch ? 9 : 6;

  PlanHandle? _handleAt(Offset at, PlanAim aim) {
    final handles = this.handles();
    var reach = aim.hit;
    if (handles case {PlanHandle.a: final a, PlanHandle.b: final b}) {
      // The middle half of a short wall is the wall's.
      reach = math.min(reach, (a - b).distance / 4);
    }
    PlanHandle? best;
    var least = double.infinity;
    handles.forEach((handle, place) {
      final distance = (place - at).distance;
      if (distance > reach || distance >= least) return;
      best = handle;
      least = distance;
    });
    return best;
  }

  // Keys ------------------------------------------------------------------------

  /// An arrow key: moves the selection, the tracing image in its tool, what is
  /// about to be drawn, or the view. The moves of a held key are one.
  void arrow(LogicalKeyboardKey key, int x, int y, {required bool isLarge, required bool isRepeat}) {
    final times = isLarge ? 10 : 1;
    if (plan.tool.draws) {
      // Over an image as fine as the pointer.
      final step = _measuresImage ? 1 / plan.view.viewport.scale : plan.data.units.grid;
      return _step(PlanPoint(x.toDouble(), y.toDouble()) * (step * times));
    }
    final isImage = plan.tool == PlanTool.moveImage;
    if (!isImage && (plan.tool != PlanTool.select || plan.selection.isEmpty)) {
      plan.view.panBy(Offset(-x * 16.0 * times, y * 16.0 * times));
      return;
    }
    if (_press != null) return;
    if (_drag == null) {
      // Refused once, not for each repeat.
      if (isRepeat || !(isImage ? plan.canMoveImage() : plan.canMove())) return;
      _drag = isImage
          ? _MoveImage(plan.data.image!, const PlanPoint(0, 0))
          : _Move(
              PlanGhost.of(plan.scene, plan.selection.selected),
              grabbed: const PlanPoint(0, 0),
              reference: null,
            );
    }
    _arrows.add(key);
    final by = PlanPoint(x.toDouble(), y.toDouble()) * (plan.nudge * times);
    switch (_drag) {
      case final _Move drag:
        drag.shift = drag.shift + by;
      case final _MoveImage drag:
        drag.shift = drag.shift + by;
      case _Marquee() || _Turn() || _End() || null:
        break;
    }
    notifyListeners();
  }

  void arrowUp(LogicalKeyboardKey key) {
    if (_arrows.remove(key) && _arrows.isEmpty) settle();
  }

  /// Writes a move the arrow keys have under way, and drops a drag: something
  /// else is done now.
  void settle() {
    final drag = _drag;
    if (drag != null && _press != null) return suspend();
    if (drag is! _Move && drag is! _MoveImage) return;
    _drag = null;
    _arrows.clear();
    if (drag is _Move) plan.moveBy(drag.shift.x, drag.shift.y);
    if (drag is _MoveImage) plan.moveImage(drag.shift);
    notifyListeners();
  }

  /// The keyboard went elsewhere, so no key-up comes.
  void loseKeys() {
    if (_arrows.isNotEmpty) suspend();
  }

  // Moves the point a tool is at, which begins in the middle of the view.
  void _step(PlanPoint by) {
    final view = plan.view.viewport, grid = plan.data.units.grid;
    PlanPoint onGrid(PlanPoint point) =>
        PlanPoint((point.x / grid).roundToDouble() * grid, (point.y / grid).roundToDouble() * grid).normalized;
    final from = _raw ?? _candidate?.point ?? _anchor;
    final middle = view.toPlan(view.size.center(Offset.zero));
    final to = from != null ? (from + by).normalized : _measuresImage ? middle.normalized : onGrid(middle);
    if (isPointOutOfBounds(to)) return;
    // Kept in the view.
    final place = view.toScreen(to), area = (Offset.zero & view.size).deflate(math.min(24, view.size.shortestSide / 4));
    final inside = Offset(place.dx.clamp(area.left, area.right), place.dy.clamp(area.top, area.bottom));
    _pointer = null;
    if (inside != place) plan.view.panBy(inside - place);
    _pointAtPlan(to);
  }

  /// Points at [to] with the keyboard. It snaps only to what is almost there,
  /// so each step gets away from it.
  void _pointAtPlan(PlanPoint to) {
    final at = plan.view.viewport.toScreen(to);
    _raw = to;
    _aim = PlanAim.fine;
    switch (plan.tool) {
      case PlanTool.wall || PlanTool.measure || PlanTool.symbol || PlanTool.pin:
        final radius = math.min(plan.data.units.grid / 4 * plan.view.viewport.scale, PlanAim.fine.snap);
        final end = _snaps && _kinds.contains(PlanSnapKind.endpoint)
            ? _nearest(to, _only(plan.hits.wallsNear(at, radius)), radius, const {PlanSnapKind.endpoint})
            : null;
        _isRefused = false;
        _candidate = end != null && end.kind == PlanSnapKind.endpoint
            ? end
            : PlanSnap(to, _measuresImage ? PlanSnapKind.none : PlanSnapKind.grid);
      case PlanTool.door || PlanTool.window:
        _opening = _openingAt(at, PlanAim.fine);
      case PlanTool.room:
        _face = plan.scene.faceAt(to);
      case PlanTool.select || PlanTool.pan || PlanTool.zoom || PlanTool.moveImage:
        break;
    }
    notifyListeners();
  }

  /// Does what a click where the tool is would do. False when the tool has
  /// nothing to do.
  bool enter() {
    settle();
    switch (plan.tool) {
      case PlanTool.wall || PlanTool.measure:
        if (_anchor == null && _candidate == null) {
          _step(const PlanPoint(0, 0));
        } else if (_anchor != null && _candidate == null && _typed == null) {
          return true;
        } else {
          enterLine();
        }
      case PlanTool.door || PlanTool.window:
        placeOpening();
      case PlanTool.room:
        final face = _face;
        if (face == null) {
          if (plan.canDrawOn(PlanLayer.structure)) plan.refuse(refusalMessage(PlanRefusalReason.notClosed));
        } else {
          nameFace(face.labelPoint, picked: face);
        }
      case PlanTool.symbol:
        _candidate == null ? _step(const PlanPoint(0, 0)) : placeSymbol();
      case PlanTool.pin:
        _candidate == null ? _step(const PlanPoint(0, 0)) : placePin();
      case PlanTool.select:
        return plan.editSelection();
      case PlanTool.pan || PlanTool.zoom || PlanTool.moveImage:
        return false;
    }
    return true;
  }

  /// Goes to the next closed room, for the Room tool.
  bool nextFace({required bool isBack}) {
    final faces = plan.scene.faces;
    if (faces.isEmpty) return false;
    final at = _face == null ? -1 : faces.indexOf(_face!);
    final next = isBack ? (at < 0 ? faces.length : at) - 1 : at + 1;
    // Past the last one the keyboard goes on to the next control.
    if (next < 0 || next >= faces.length) {
      _face = null;
      notifyListeners();
      return false;
    }
    _face = faces[next];
    _pointer = null;
    plan.announce('Room, ${plan.metricsOf(_face!)}');
    notifyListeners();
    return true;
  }
}

/// What a point snapped to, in words.
String? snapName(PlanSnapKind kind) => switch (kind) {
  PlanSnapKind.endpoint => 'End of a wall',
  PlanSnapKind.midpoint => 'Middle of a wall',
  PlanSnapKind.perpendicular => 'Square to a wall',
  PlanSnapKind.wall => 'On a wall',
  PlanSnapKind.grid => 'Grid',
  PlanSnapKind.angle => '15° steps',
  PlanSnapKind.typed || PlanSnapKind.none => null,
};
