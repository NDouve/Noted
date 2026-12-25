// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../../model_model.dart';
import '../render/model_renderer.dart';

/// Where the user looks from.
/// [fitted] while nothing has zoomed or panned since everything was last fitted.
typedef ModelPlace = ({ModelTurn turn, ModelPoint center, double span, bool fitted});

/// How far the pointer travels for half a turn, in logical pixels.
const double _halfTurnDrag = 360;

/// How long after the last move the model is drawn in full.
const Duration modelRestAfter = Duration(milliseconds: 150);

/// The view of one box: where it is looked at from, and the frame drawn for
/// that. Nothing here is saved.
final class ModelViewport extends ChangeNotifier {
  ModelViewport({this.onMoved, this.onFailed});

  /// The user moved the view; null when it follows the box again.
  final void Function(ModelPlace? place)? onMoved;

  /// The renderer failed while it drew.
  final void Function(ModelRenderer renderer)? onFailed;

  /// Where the user left the view; null to show what the box keeps.
  ModelPlace? place;

  /// The last frame, and the camera it shows.
  ui.Image? image;

  /// The camera that is shown now; null without a model.
  ModelCamera? camera;

  /// The camera of [image].
  ModelCamera? shown;

  bool isIncomplete = false;
  bool isMoving = false;

  /// Frames asked for, for the tests.
  int draws = 0;

  ModelRenderer? _renderer;
  ModelDescription? _description;
  Set<String> _hidden = const {};
  bool _hasView = false;
  (ModelRenderer, ModelCamera, double, bool, String)? _asked;
  Timer? _rest;
  (Size, double)? _sized;
  int _lost = 0;
  bool _isDisposed = false;

  /// Takes what is to be seen now, at [size], and asks for a frame if it isn't
  /// the one that was asked for last. Without a renderer the frame is let go of.
  /// Nothing is drawn for a box that isn't [visible].
  void show(
    ModelRenderer? renderer,
    ModelDescription? description,
    ModelData data,
    Size size,
    double pixelRatio, {
    required bool visible,
  }) {
    if (_isDisposed) return;
    if (!identical(renderer, _renderer)) {
      _renderer = renderer;
      _asked = null;
      _sized = null;
      if (renderer == null) _clear();
    }
    _description = description;
    _hidden = data.hidden;
    _hasView = data.view != null;
    if (renderer == null || description == null || size.isEmpty) {
      camera = null;
      return;
    }
    camera = _cameraFor(description, data, size);
    if (!visible) return;
    // A newer request drops an unfinished view at rest, so sizes that may keep
    // coming are a move, drawn in full when they stop.
    if (_sized != null && _sized != (size, pixelRatio) && (!isMoving || (_rest?.isActive ?? false))) {
      isMoving = true;
      _rest?.cancel();
      _rest = Timer(modelRestAfter, settle);
    }
    _sized = (size, pixelRatio);
    final asked = (renderer, camera!, pixelRatio, isMoving, (data.hidden.toList()..sort()).join(' '));
    if (asked == _asked) return;
    _asked = asked;
    unawaited(
      _draw(renderer, ModelDrawRequest(camera: camera!, pixelRatio: pixelRatio, moving: isMoving, hidden: data.hidden)),
    );
  }

  ModelCamera _cameraFor(ModelDescription description, ModelData data, Size size) {
    if (place case final place?) {
      return ModelCamera(
        turn: place.turn,
        center: place.center,
        span: place.span,
        width: size.width,
        height: size.height,
      );
    }
    return modelCamera(description, data, size);
  }

  Future<void> _draw(ModelRenderer renderer, ModelDrawRequest request) async {
    draws++;
    try {
      final asked = _asked;
      final frame = await renderer.draw(request);
      if (_isDisposed || !identical(renderer, _renderer)) return;
      if (frame == null) {
        // Dropped for another's request, as a picture's: asked for again.
        if (asked == _asked && ++_lost <= 8) {
          _asked = null;
          notifyListeners();
        }
        return;
      }
      _lost = 0;
      final done = Completer<ui.Image>();
      ui.decodeImageFromPixels(frame.rgba, frame.width, frame.height, ui.PixelFormat.rgba8888, done.complete);
      final next = await done.future;
      if (_isDisposed || !identical(renderer, _renderer)) return next.dispose();
      image?.dispose();
      image = next;
      shown = frame.camera;
      // Said of a frame at rest only.
      isIncomplete = !frame.moving && !frame.isComplete;
      notifyListeners();
    } on ModelStopped catch (e) {
      if (e.hasFailed) onFailed?.call(renderer);
    } on Object catch (e) {
      debugPrint('Noted: drawing a model failed: ${e.runtimeType}');
      onFailed?.call(renderer);
    }
  }

  void _clear() {
    image?.dispose();
    image = null;
    camera = null;
    shown = null;
    isIncomplete = false;
    _rest?.cancel();
    isMoving = false;
  }

  /// Follows the box again.
  void forget() {
    if (place == null) return;
    place = null;
    onMoved?.call(null);
    notifyListeners();
  }

  // Moves --------------------------------------------------------------------

  /// Whether a turn may widen the view to keep everything in it.
  bool get _isFitted => place?.fitted ?? !_hasView;

  /// The span a view is kept with, so that all of what a drawing of [width] by
  /// [height] shows at [span] is in a drawing of any other shape, as the page's
  /// picture can be: the length across its longer side, which every shape has
  /// across both.
  static double spanToKeep(double span, double width, double height) =>
      width > 0 && height > 0 ? span * (math.max(width, height) / math.min(width, height)) : span;

  /// Whether what the box keeps as its view is what is seen. A view that was
  /// saved without its picture, as an edit that waited is, is not: keeping it
  /// again makes one.
  bool isKept(ModelData data) {
    final view = data.view;
    if (view == null || data.picture == null) return false;
    final at = place;
    if (at == null) return true;
    final a = at.turn, b = view.turn, near = view.span * 1e-6;
    return (a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w).abs() > 1 - 1e-9 &&
        (at.center.x - view.center.x).abs() <= near &&
        (at.center.y - view.center.y).abs() <= near &&
        (at.center.z - view.center.z).abs() <= near &&
        // As it was before it was kept, or as it is kept.
        ((at.span - view.span).abs() <= near ||
            (camera != null && (spanToKeep(at.span, camera!.width, camera!.height) - view.span).abs() <= near));
  }

  void _move(ModelTurn turn, ModelPoint center, double span, {required bool resting, required bool fitted}) {
    place = (turn: turn, center: center, span: span, fitted: fitted);
    onMoved?.call(place);
    final now = camera!;
    camera = ModelCamera(turn: turn, center: center, span: span, width: now.width, height: now.height);
    isMoving = true;
    _rest?.cancel();
    if (resting) _rest = Timer(modelRestAfter, settle);
    notifyListeners();
  }

  /// The move is over: the model is drawn in full.
  void settle() {
    _rest?.cancel();
    if (!isMoving || _isDisposed) return;
    isMoving = false;
    notifyListeners();
  }

  /// Turns it around the model's up axis by [right] and tips it by [down], in
  /// radians. The up axis stays upright on the screen.
  void turnBy(double right, double down, {bool resting = true}) {
    final now = camera;
    if (now == null) return;
    final turn = turnedBy(now.turn, right, down);
    final fitted = _isFitted, description = _description;
    var center = now.center, span = now.span;
    if (fitted && description != null) {
      final all = ModelCamera.fit(
        description.boundsWithout(_hidden) ?? description.bounds,
        turn: turn,
        width: now.width,
        height: now.height,
      );
      // Wider when something would leave the view, never narrower.
      center = all.center;
      span = math.max(span, all.span);
    }
    _move(turn, center, span, resting: resting, fitted: fitted);
  }

  /// A drag of [by] logical pixels that turns.
  void drag(Offset by) => turnBy(by.dx * math.pi / _halfTurnDrag, by.dy * math.pi / _halfTurnDrag, resting: false);

  void panBy(Offset by, {bool resting = true}) {
    final now = camera;
    if (now == null) return;
    final right = now.turn.toRight, up = now.turn.toTop;
    final x = -by.dx / now.scale, y = by.dy / now.scale, center = now.center;
    _move(
      now.turn,
      (
        x: center.x + right.x * x + up.x * y,
        y: center.y + right.y * x + up.y * y,
        z: center.z + right.z * x + up.z * y,
      ),
      now.span,
      resting: resting,
      fitted: false,
    );
  }

  /// Zooms by [factor] so that what is at [at] stays there; without it, the
  /// middle does.
  void zoomBy(double factor, [Offset? at, bool resting = true]) {
    final now = camera, description = _description;
    if (now == null || description == null || !(factor > 0 && factor.isFinite)) return;
    final size = description.bounds.diagonal > 0 ? description.bounds.diagonal : 1.0;
    final span = (now.span / factor).clamp(size * 1e-4, size * 20);
    final point = now.toModel(at?.dx ?? now.width / 2, at?.dy ?? now.height / 2), center = now.center;
    final share = span / now.span;
    _move(
      now.turn,
      (
        x: point.x - (point.x - center.x) * share,
        y: point.y - (point.y - center.y) * share,
        z: point.z - (point.z - center.z) * share,
      ),
      span,
      resting: resting,
      fitted: false,
    );
  }

  /// Everything shown, from [turn] or as it is turned now.
  void fit([ModelTurn? turn]) {
    final now = camera, description = _description;
    if (now == null || description == null) return;
    final all = ModelCamera.fit(
      description.boundsWithout(_hidden) ?? description.bounds,
      turn: turn ?? now.turn,
      width: now.width,
      height: now.height,
    );
    _move(all.turn, all.center, all.span, resting: false, fitted: true);
    settle();
  }

  /// What is at [at] of the view, a corner within [snapWithin] before it; null
  /// for nothing.
  Future<ModelHit?> pickAt(Offset at, {double? snapWithin}) async {
    final now = camera, renderer = _renderer;
    if (now == null || renderer == null) return null;
    try {
      final hit = await renderer.pick(
        ModelPickRequest(camera: now, x: at.dx, y: at.dy, snapWithin: snapWithin, hidden: _hidden),
      );
      return _isDisposed || !identical(renderer, _renderer) ? null : hit;
    } on ModelStopped catch (e) {
      if (e.hasFailed) onFailed?.call(renderer);
      return null;
    }
  }

  /// Puts what is at [at] in the middle.
  Future<void> centerOn(Offset at) async {
    final hit = await pickAt(at);
    if (hit == null || camera == null) return;
    _move(camera!.turn, hit.point, camera!.span, resting: false, fitted: false);
    settle();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _rest?.cancel();
    image?.dispose();
    image = null;
    super.dispose();
  }
}

/// What a box of [size] shows of a model: the view it keeps, or else
/// everything, fitted.
ModelCamera modelCamera(ModelDescription description, ModelData data, Size size) {
  if (data.view case final view?) {
    final t = view.turn;
    final turn = ModelTurn.of(t.x, t.y, t.z, t.w);
    if (turn != null) {
      return ModelCamera(turn: turn, center: view.center, span: view.span, width: size.width, height: size.height);
    }
  }
  return ModelCamera.fit(
    description.boundsWithout(data.hidden) ?? description.bounds,
    width: size.width,
    height: size.height,
  );
}

/// [turn] after the model is turned by [right] about its own up axis and then
/// tipped by [down] about the view's horizontal.
ModelTurn turnedBy(ModelTurn turn, double right, double down) {
  (double, double, double, double) times((double, double, double, double) a, (double, double, double, double) b) => (
    a.$4 * b.$1 + a.$1 * b.$4 + a.$2 * b.$3 - a.$3 * b.$2,
    a.$4 * b.$2 - a.$1 * b.$3 + a.$2 * b.$4 + a.$3 * b.$1,
    a.$4 * b.$3 + a.$1 * b.$2 - a.$2 * b.$1 + a.$3 * b.$4,
    a.$4 * b.$4 - a.$1 * b.$1 - a.$2 * b.$2 - a.$3 * b.$3,
  );
  final spun = times((turn.x, turn.y, turn.z, turn.w), (0, 0, math.sin(right / 2), math.cos(right / 2)));
  final tipped = times((math.sin(down / 2), 0, 0, math.cos(down / 2)), spun);
  return ModelTurn.of(tipped.$1, tipped.$2, tipped.$3, tipped.$4) ?? turn;
}
