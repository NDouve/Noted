// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'photo_viewport.dart';

/// Turns pointer events into pans and zooms of [view].
///
/// It is given every pointer event of the photo before anything else is. A
/// method that returns true took the event: it is no work of a tool. A press
/// that isn't a pan may become one, when a second finger comes down; what it
/// began is over then.
final class PhotoNavigation {
  PhotoNavigation(this.view, {required this.dragPans});

  /// The view under the pointers. It is another one only while there is none.
  PhotoViewController view;

  /// Whether a press pans that no modifier or button makes a pan.
  final bool Function(PointerDownEvent event) dragPans;

  int? _panning;
  final Map<int, Offset> _fingers = {};

  bool _isPinch = false;

  /// Whether something moves the view now.
  bool get isBusy => _panning != null || _fingers.isNotEmpty;

  /// Whether two fingers were down, and one still is.
  bool get isPinch => _isPinch;

  Offset _trackpadPan = Offset.zero;
  double _trackpadScale = 1;

  bool down(PointerDownEvent event) {
    if (event.kind == PointerDeviceKind.touch) {
      _fingers[event.pointer] = event.localPosition;
      if (_fingers.length > 1) {
        _isPinch = true;
        _panning = null;
      }
      if (_isPinch) return true;
    }
    if (_panning != null) return true;
    final isSpaceHeld = HardwareKeyboard.instance.isLogicalKeyPressed(LogicalKeyboardKey.space);
    final pans =
        event.buttons & kMiddleMouseButton != 0 || event.buttons == kPrimaryButton && (isSpaceHeld || dragPans(event));
    if (pans) _panning = event.pointer;
    return pans;
  }

  bool move(PointerMoveEvent event) {
    if (!_fingers.containsKey(event.pointer)) return _panBy(event);
    final before = _pair();
    _fingers[event.pointer] = event.localPosition;
    if (!_isPinch) return _panBy(event);
    final after = _pair();
    if (before == null || after == null) return true;
    view.panBy(after.$1 - before.$1);
    if (before.$2 > 0 && after.$2 > 0) view.zoomBy(after.$2 / before.$2, after.$1);
    return true;
  }

  bool _panBy(PointerMoveEvent event) {
    if (event.pointer != _panning) return false;
    view.panBy(event.localDelta);
    return true;
  }

  /// Has the press of [event] pan from now on: it is on nothing else.
  void take(PointerEvent event) => _panning = event.pointer;

  /// The end of a press: a [PointerUpEvent] or a [PointerCancelEvent].
  bool up(PointerEvent event) {
    final took = event.pointer == _panning || (_isPinch && _fingers.containsKey(event.pointer));
    if (event.pointer == _panning) _panning = null;
    _fingers.remove(event.pointer);
    if (_fingers.isEmpty) _isPinch = false;
    return took;
  }

  // The middle of the first two fingers, and how far apart they are.
  (Offset, double)? _pair() {
    if (_fingers.length < 2) return null;
    final [a, b] = _fingers.values.take(2).toList();
    return ((a + b) / 2, (a - b).distance);
  }

  /// The wheel zooms at the pointer; where a trackpad sends wheel events
  /// (browsers) they pan.
  void signal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent && event is! PointerScaleEvent) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (event) {
      if (event is PointerScaleEvent) {
        view.zoomBy(event.scale, event.localPosition);
      } else if (event is PointerScrollEvent) {
        if (event.kind == PointerDeviceKind.trackpad && !HardwareKeyboard.instance.isControlPressed) {
          view.panBy(-event.scrollDelta);
        } else {
          // Shift turns the wheel sideways on some systems.
          final delta = event.scrollDelta.dy != 0 ? event.scrollDelta.dy : event.scrollDelta.dx;
          view.zoomBy(math.exp(-delta / 300), event.localPosition);
        }
      }
    });
  }

  void trackpadStart(PointerPanZoomStartEvent event) {
    // The canvas would pan too.
    TrackpadClaims.claim(event.pointer);
    _trackpadPan = Offset.zero;
    _trackpadScale = view.viewport.scale;
  }

  void trackpadUpdate(PointerPanZoomUpdateEvent event) {
    _trackpadPan += event.localPanDelta;
    view.panBy(event.localPanDelta);
    // The gesture's scale is since its start, so it never drifts.
    if (event.scale != 1) view.scaleTo(_trackpadScale * event.scale, event.localPosition + _trackpadPan);
  }

  /// Forgets every pointer: the view goes away under them.
  void reset() {
    _panning = null;
    _fingers.clear();
    _isPinch = false;
  }
}
