// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';

import '../../model_model.dart';

/// How near a corner is taken instead of the point under the pointer, in
/// logical pixels.
double modelSnapWithin(PointerDeviceKind kind) => switch (kind) {
  PointerDeviceKind.touch || PointerDeviceKind.stylus || PointerDeviceKind.invertedStylus => 24,
  _ => 12,
};

/// The measuring tool of one box: a first click, then a second. Nothing here is
/// saved.
final class ModelMeasure extends ChangeNotifier {
  ModelMeasure({required this.pick, required this.file, required this.add, required this.onToggled});

  /// What is at a place of the view, a corner within [within] before it.
  final Future<ModelHit?> Function(Offset at, double within) pick;

  /// The content hash of the file that is shown.
  final String? Function() file;

  /// A measurement between two points of [file].
  final void Function(ModelPoint a, ModelPoint b, String file) add;

  /// The tool was taken up or put away.
  final VoidCallback onToggled;

  bool isOn = false;

  /// The first point, once it is placed.
  ModelPoint? first;

  /// What a click would take, where the pointer is.
  ModelHit? hover;

  String? _file;
  Future<void> _placing = Future.value();
  bool _isPicking = false;
  (Offset, double)? _next;
  bool _isDisposed = false;

  void toggle() => isOn ? stop() : _start();

  void _start() {
    isOn = true;
    notifyListeners();
    onToggled();
  }

  void stop() {
    if (!isOn) return;
    isOn = false;
    first = null;
    hover = null;
    _next = null;
    notifyListeners();
    onToggled();
  }

  /// Drops the first point, or else the tool; false when there is neither.
  bool escape() {
    if (!isOn) return false;
    if (first == null) {
      stop();
    } else {
      first = null;
      notifyListeners();
    }
    return true;
  }

  /// Another file is shown: a point of the old one means nothing on it.
  void fileChanged() {
    if (first == null && hover == null || file() == _file) return;
    first = null;
    hover = null;
    notifyListeners();
  }

  /// Shows what a click at [at] would take. One is looked for at a time, and of
  /// those asked meanwhile only the last.
  Future<void> hoverAt(Offset at, PointerDeviceKind kind) async {
    if (!isOn) return;
    _next = (at, modelSnapWithin(kind));
    if (_isPicking) return;
    _isPicking = true;
    while (_next != null && !_isDisposed) {
      final (place, within) = _next!;
      _next = null;
      final of = file();
      final hit = await pick(place, within);
      if (_isDisposed || !isOn || of != file()) continue;
      _file = of;
      hover = hit;
      notifyListeners();
    }
    _isPicking = false;
  }

  /// A click at [at]. Clicks are taken in the order they are made.
  Future<void> place(Offset at, PointerDeviceKind kind) => _placing = _placing.then((_) async {
    final of = file();
    if (!isOn || of == null || _isDisposed) return;
    final hit = await pick(at, modelSnapWithin(kind));
    if (hit == null || _isDisposed || !isOn || of != file()) return;
    final from = _file == of ? first : null;
    _file = of;
    if (from == null) {
      first = hit.point;
    } else if (from != hit.point) {
      first = null;
      add(from, hit.point, of);
    }
    notifyListeners();
  });

  @override
  void dispose() {
    _isDisposed = true;
    super.dispose();
  }
}
