// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../model_model.dart';
import 'model_measure.dart';
import 'model_viewport.dart';

/// Turns pointer events into turns, pans and zooms. In Focus view a left drag
/// turns, the middle button or Shift pans, the wheel zooms, and two fingers pan
/// and pinch. On the page a drag only turns: the rest stays the canvas's.
final class ModelNavigation {
  ModelNavigation(this.view, {required this.measure, required this.onDoubleClick});

  final ModelViewport view;

  /// While it is on, a click places a point.
  final ModelMeasure measure;

  /// A double click or double tap at a place of the drawing.
  final void Function(Offset at) onDoubleClick;

  /// Set from the box: whether a drag turns, and whether all of Focus view's
  /// moves work.
  bool canTurn = false;
  bool isFocus = false;

  int? _pressed;
  Offset _start = Offset.zero;
  bool _isDragging = false;
  bool _isPan = false;
  final Map<int, Offset> _fingers = {};
  bool _twoFingers = false;
  double _scale = 1;
  (Duration, Offset)? _lastClick;

  /// The pen that is down, and the fingers that are a resting hand: down with
  /// it, so that they do nothing until they are lifted.
  int? _pen;
  final Set<int> _palms = {};

  void down(PointerDownEvent event) {
    if (event.kind == PointerDeviceKind.stylus || event.kind == PointerDeviceKind.invertedStylus) _takeOver(event);
    if (event.kind == PointerDeviceKind.touch) {
      if (_pen != null) {
        _palms.add(event.pointer);
        return;
      }
      _fingers[event.pointer] = event.localPosition;
      if (_fingers.length > 1) {
        _twoFingers = true;
        _pressed = null;
      }
      if (_twoFingers) return;
    }
    if (_pressed != null) return;
    if (event.buttons != kPrimaryButton && event.buttons & kMiddleMouseButton == 0) return;
    _pressed = event.pointer;
    _start = event.localPosition;
    _isDragging = false;
    _isPan = event.buttons & kMiddleMouseButton != 0 || HardwareKeyboard.instance.isShiftPressed;
    // A finger has no hover: what it would take shows as it touches.
    if (measure.isOn) unawaited(measure.hoverAt(event.localPosition, event.kind));
  }

  // The pen has the drawing: what the fingers were doing ends where it is.
  void _takeOver(PointerDownEvent event) {
    _pen = event.pointer;
    if (_fingers.isEmpty) return;
    if (_fingers.containsKey(_pressed)) _pressed = null;
    _palms.addAll(_fingers.keys);
    _fingers.clear();
    _twoFingers = false;
    view.settle();
  }

  void hover(PointerHoverEvent event) {
    if (measure.isOn) unawaited(measure.hoverAt(event.localPosition, event.kind));
  }

  void move(PointerMoveEvent event) {
    if (_fingers.containsKey(event.pointer)) {
      final before = _pair();
      _fingers[event.pointer] = event.localPosition;
      if (_twoFingers) {
        final after = _pair();
        if (!isFocus || before == null || after == null) return;
        view.panBy(after.$1 - before.$1, resting: false);
        if (before.$2 > 0 && after.$2 > 0) view.zoomBy(after.$2 / before.$2, after.$1, false);
        return;
      }
    }
    if (event.pointer != _pressed || !canTurn) return;
    var by = event.localDelta;
    if (!_isDragging) {
      final travelled = event.localPosition - _start;
      if (travelled.distance <= computeHitSlop(event.kind, null)) return;
      _isDragging = true;
      by = travelled;
    }
    if (!_isPan) {
      view.drag(by);
    } else if (isFocus) {
      view.panBy(by, resting: false);
    }
  }

  /// The end of a press: a [PointerUpEvent] or a [PointerCancelEvent].
  void up(PointerEvent event) {
    if (_palms.remove(event.pointer)) return;
    if (event.pointer == _pen) _pen = null;
    final hadTwo = _twoFingers;
    _fingers.remove(event.pointer);
    if (_fingers.isEmpty) _twoFingers = false;
    if (hadTwo) view.settle();
    if (event.pointer != _pressed) return;
    _pressed = null;
    if (_isDragging) return view.settle();
    if (event is! PointerUpEvent || event.buttons & kMiddleMouseButton != 0) return;
    if (measure.isOn) {
      _lastClick = null;
      unawaited(measure.place(event.localPosition, event.kind));
      return;
    }
    final last = _lastClick;
    if (last != null &&
        event.timeStamp - last.$1 <= kDoubleTapTimeout &&
        (event.localPosition - last.$2).distance <= kDoubleTapSlop) {
      _lastClick = null;
      onDoubleClick(event.localPosition);
    } else {
      _lastClick = (event.timeStamp, event.localPosition);
    }
  }

  (Offset, double)? _pair() {
    if (_fingers.length < 2) return null;
    final [a, b] = _fingers.values.take(2).toList();
    return ((a + b) / 2, (a - b).distance);
  }

  /// The wheel zooms at the pointer; where a trackpad sends wheel events
  /// (browsers) they pan.
  void signal(PointerSignalEvent event) {
    if (!isFocus || (event is! PointerScrollEvent && event is! PointerScaleEvent)) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (event) {
      if (event is PointerScaleEvent) {
        view.zoomBy(event.scale, event.localPosition);
      } else if (event is PointerScrollEvent) {
        if (event.kind == PointerDeviceKind.trackpad && !HardwareKeyboard.instance.isControlPressed) {
          view.panBy(-event.scrollDelta);
        } else {
          final delta = event.scrollDelta.dy != 0 ? event.scrollDelta.dy : event.scrollDelta.dx;
          view.zoomBy(math.exp(-delta / 300), event.localPosition);
        }
      }
    });
  }

  void trackpadStart(PointerPanZoomStartEvent event) {
    if (!isFocus) return;
    // The canvas would pan too.
    TrackpadClaims.claim(event.pointer);
    _scale = 1;
  }

  void trackpadUpdate(PointerPanZoomUpdateEvent event) {
    if (!isFocus) return;
    view.panBy(event.localPanDelta);
    if (event.scale > 0 && event.scale != _scale) {
      view.zoomBy(event.scale / _scale, event.localPosition + event.localPan);
      _scale = event.scale;
    }
  }

  /// Forgets every pointer: the view goes away under them.
  void reset() {
    _pressed = null;
    _lastClick = null;
    _fingers.clear();
    _twoFingers = false;
    _pen = null;
    _palms.clear();
    view.settle();
  }
}

/// The sides a model is looked at from, with their number keys.
final List<(String, String, ModelTurn)> modelSides = [
  ('front', 'Front', ModelTurn.front),
  ('back', 'Back', ModelTurn.back),
  ('left', 'Left', ModelTurn.left),
  ('right', 'Right', ModelTurn.right),
  ('top', 'Top', ModelTurn.top),
  ('bottom', 'Bottom', ModelTurn.bottom),
  ('corner', 'Corner', ModelTurn.corner),
];

/// How far an arrow turns, in radians, and pans with Shift, in logical pixels.
const double modelArrowTurn = math.pi / 12;
const double modelArrowPan = 40;

final Map<LogicalKeyboardKey, Offset> _arrows = {
  LogicalKeyboardKey.arrowUp: const Offset(0, -1),
  LogicalKeyboardKey.arrowDown: const Offset(0, 1),
  LogicalKeyboardKey.arrowLeft: const Offset(-1, 0),
  LogicalKeyboardKey.arrowRight: const Offset(1, 0),
};

/// A key of the drawing while it has the keyboard, in Focus view. What it
/// doesn't use, Tab and Escape among it, goes on.
KeyEventResult modelKey(
  ModelViewport view,
  ModelMeasure measure,
  KeyEvent event, {
  required VoidCallback undo,
  required VoidCallback redo,
  required VoidCallback? onMeasure,
}) {
  if (event is KeyUpEvent) return KeyEventResult.ignored;
  final key = event.logicalKey, keys = HardwareKeyboard.instance, shift = keys.isShiftPressed;
  final isMac = defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS;
  if (isMac ? keys.isMetaPressed : keys.isControlPressed) {
    if (key == LogicalKeyboardKey.keyZ) {
      shift ? redo() : undo();
    } else if (key == LogicalKeyboardKey.keyY && !shift) {
      redo();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }
  if (keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) return KeyEventResult.ignored;
  if (key == LogicalKeyboardKey.keyM && onMeasure != null) {
    onMeasure();
    return KeyEventResult.handled;
  }
  if (key == LogicalKeyboardKey.escape) return measure.escape() ? KeyEventResult.handled : KeyEventResult.ignored;
  // Measuring by keyboard: the middle of the view is the place.
  final camera = view.camera;
  Offset middle(ModelCamera camera) => Offset(camera.width / 2, camera.height / 2);
  if ((key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) && measure.isOn && camera != null) {
    unawaited(measure.place(middle(camera), PointerDeviceKind.mouse));
    return KeyEventResult.handled;
  }
  if (_arrows[key] case final direction?) {
    if (shift) {
      view.panBy(direction * modelArrowPan);
    } else {
      view.turnBy(direction.dx * modelArrowTurn, direction.dy * modelArrowTurn);
    }
  }
  final side = int.tryParse(event.character ?? '');
  if (_arrows.containsKey(key)) {
  } else if (side != null && side >= 1 && side <= modelSides.length) {
    view.fit(modelSides[side - 1].$3);
  } else if (event.character == '+' || event.character == '=') {
    view.zoomBy(1.25);
  } else if (event.character == '-') {
    view.zoomBy(0.8);
  } else if (key == LogicalKeyboardKey.home || event.character == '0') {
    view.fit();
  } else {
    // Delete among them: in Focus view the canvas keeps the box.
    return KeyEventResult.ignored;
  }
  if (measure.isOn && view.camera != null) unawaited(measure.hoverAt(middle(view.camera!), PointerDeviceKind.mouse));
  return KeyEventResult.handled;
}
