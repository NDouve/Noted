// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'map_viewport.dart';

/// Turns pointer events into pans and zooms of [view], and clicks: a press
/// that stays put is a click and moves nothing, one that travels is a pan, or a
/// drag of what [grab] took, and two fingers are a pinch.
final class MapNavigation {
  MapNavigation(this.view, {required this.onClick, this.grab, this.drag, this.release});

  final MapViewController view;

  /// Whether a press at a place takes something that a travelling press drags.
  final bool Function(Offset at, PointerDeviceKind kind)? grab;

  /// How far the press is now from where it began.
  final void Function(Offset by)? drag;

  /// What was taken is let go: dropped where it is, or left where it was.
  final void Function({required bool drop})? release;

  /// How far a press on what was taken travels before it drags it.
  static const double _dragSlop = 6;

  bool _hasGrabbed = false;
  bool _isDragging = false;

  /// A click, a tap or a pen's tap at a place of the view.
  final void Function(Offset at, PointerDeviceKind kind) onClick;

  int? _pressed;
  Offset _start = Offset.zero;
  bool _isPanning = false;
  final Map<int, Offset> _fingers = {};

  /// Two fingers were down, and one still is.
  bool _twoFingers = false;

  Offset _trackpadPan = Offset.zero;
  double _trackpadZoom = 0;

  void down(PointerDownEvent event) {
    if (event.kind == PointerDeviceKind.touch) {
      _fingers[event.pointer] = event.localPosition;
      if (_fingers.length > 1) {
        _twoFingers = true;
        _pressed = null;
        _letGo(drop: false);
      }
      if (_twoFingers) return;
    }
    if (_pressed != null) return;
    if (event.buttons != kPrimaryButton && event.buttons & kMiddleMouseButton == 0) return;
    _pressed = event.pointer;
    _start = event.localPosition;
    // The middle button only pans.
    _isPanning = event.buttons & kMiddleMouseButton != 0;
    _hasGrabbed = !_isPanning && (grab?.call(event.localPosition, event.kind) ?? false);
  }

  void _letGo({required bool drop}) {
    if (!_hasGrabbed) return;
    _hasGrabbed = false;
    _isDragging = false;
    release?.call(drop: drop);
  }

  void move(PointerMoveEvent event) {
    if (_fingers.containsKey(event.pointer)) {
      final before = _pair();
      _fingers[event.pointer] = event.localPosition;
      if (_twoFingers) {
        final after = _pair();
        if (before == null || after == null) return;
        view.panBy(after.$1 - before.$1);
        if (before.$2 > 0 && after.$2 > 0) view.zoomBy(after.$2 / before.$2, after.$1);
        return;
      }
    }
    if (event.pointer != _pressed) return;
    if (_hasGrabbed) {
      final by = event.localPosition - _start;
      // A click that shakes must not move what was taken.
      _isDragging |= by.distance > math.max(_dragSlop, computeHitSlop(event.kind, null));
      if (_isDragging) drag?.call(by);
    } else if (_isPanning) {
      view.panBy(event.localDelta);
    } else if ((event.localPosition - _start).distance > computeHitSlop(event.kind, null)) {
      _isPanning = true;
      view.panBy(event.localPosition - _start);
    }
  }

  /// The end of a press: a [PointerUpEvent] or a [PointerCancelEvent].
  void up(PointerEvent event) {
    if (event.pointer == _pressed) {
      _pressed = null;
      final isClick = !_isPanning && !_isDragging && event is PointerUpEvent;
      final wasGrabbed = _hasGrabbed;
      _letGo(drop: _isDragging && event is PointerUpEvent);
      // On what was taken, though it was let go beside it.
      if (isClick) onClick(wasGrabbed ? _start : event.localPosition, event.kind);
    }
    _fingers.remove(event.pointer);
    if (_fingers.isEmpty) _twoFingers = false;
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
    _trackpadZoom = view.camera.zoom;
  }

  void trackpadUpdate(PointerPanZoomUpdateEvent event) {
    _trackpadPan += event.localPanDelta;
    view.panBy(event.localPanDelta);
    // The gesture's scale is since its start, so it never drifts.
    if (event.scale != 1 || view.camera.zoom != _trackpadZoom) {
      view.zoomTo(_trackpadZoom + math.log(event.scale) / math.ln2, event.localPosition + _trackpadPan);
    }
  }

  /// Forgets every pointer: the view goes away under them.
  void reset() {
    _letGo(drop: false);
    _pressed = null;
    _fingers.clear();
    _twoFingers = false;
  }
}
