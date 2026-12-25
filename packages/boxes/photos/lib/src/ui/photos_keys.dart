// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'active_photos.dart';
import 'photos_machine.dart';

/// The letters that pick a tool.
final Map<LogicalKeyboardKey, PhotosTool> photosToolKeys = {
  LogicalKeyboardKey.keyV: PhotosTool.select,
  LogicalKeyboardKey.keyP: PhotosTool.pin,
  LogicalKeyboardKey.keyA: PhotosTool.arrow,
  LogicalKeyboardKey.keyL: PhotosTool.line,
  LogicalKeyboardKey.keyO: PhotosTool.outline,
  LogicalKeyboardKey.keyT: PhotosTool.text,
  LogicalKeyboardKey.keyS: PhotosTool.setScale,
  LogicalKeyboardKey.keyH: PhotosTool.pan,
};

final Map<LogicalKeyboardKey, (double, double)> _arrows = {
  LogicalKeyboardKey.arrowUp: (0, -1),
  LogicalKeyboardKey.arrowDown: (0, 1),
  LogicalKeyboardKey.arrowLeft: (-1, 0),
  LogicalKeyboardKey.arrowRight: (1, 0),
};

/// A key of the photo, while it has the keyboard. What it doesn't use goes to
/// the canvas.
KeyEventResult photosKey(ActivePhotos box, KeyEvent event) {
  final key = event.logicalKey, input = box.input;
  if (event is KeyUpEvent) {
    if (!_arrows.containsKey(key)) return KeyEventResult.ignored;
    input.arrowUp(key);
    return KeyEventResult.handled;
  }
  final keys = HardwareKeyboard.instance, shift = keys.isShiftPressed;
  if (_hasCommandKey(keys)) return _command(box, key, shift: shift);
  if (keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) return KeyEventResult.ignored;
  if (_arrows[key] case (final x, final y)) {
    input.arrow(key, x, y, isLarge: shift);
    return KeyEventResult.handled;
  }
  final isRepeat = event is KeyRepeatEvent;
  final isDone = switch (key) {
    LogicalKeyboardKey.escape => isRepeat || box.escape(),
    LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter => isRepeat || input.enter(),
    LogicalKeyboardKey.tab => box.tool == PhotosTool.select && box.selectNext(isBack: shift),
    _ => switch (event.character) {
      '+' || '=' => _do(() => box.zoomBy(ActivePhotos.zoomStep)),
      '-' => _do(() => box.zoomBy(1 / ActivePhotos.zoomStep)),
      '0' => _do(box.fit),
      _ => _shared(box, key, shift: shift, isRepeat: isRepeat),
    },
  };
  return isDone ? KeyEventResult.handled : KeyEventResult.ignored;
}

/// A key while a control beside the photo has the keyboard: a button of the
/// details panel, the strip, or the notice, but no text field. It does what it
/// does on the photo, which [toPhoto] gives the keyboard to for a tool; the
/// canvas does nothing for it while a box is edited. Escape goes back to the
/// photo from the panel ([isInPanel]), and is the canvas's elsewhere.
KeyEventResult photosKeyBeside(
  ActivePhotos box,
  KeyEvent event, {
  required bool isInPanel,
  required VoidCallback toPhoto,
}) {
  if (event is KeyUpEvent) return KeyEventResult.ignored;
  final key = event.logicalKey, isRepeat = event is KeyRepeatEvent;
  final keys = HardwareKeyboard.instance, shift = keys.isShiftPressed;
  if (_hasCommandKey(keys)) return _command(box, key, shift: shift);
  if (keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) return KeyEventResult.ignored;
  if (key == LogicalKeyboardKey.escape && isInPanel) {
    if (!isRepeat) toPhoto();
    return KeyEventResult.handled;
  }
  if (!_shared(box, key, shift: shift, isRepeat: isRepeat)) return KeyEventResult.ignored;
  // Something refused in a field has the keyboard then.
  if (photosToolKeys.containsKey(key) && box.text == null) toPhoto();
  return KeyEventResult.handled;
}

bool _do(VoidCallback run) {
  run();
  return true;
}

// The keys that do the same on the photo and beside it.
bool _shared(ActivePhotos box, LogicalKeyboardKey key, {required bool shift, required bool isRepeat}) {
  switch (key) {
    case LogicalKeyboardKey.delete || LogicalKeyboardKey.backspace:
      // With nothing selected too: the canvas would delete the box.
      if (!isRepeat) box.deleteSelection();
    case LogicalKeyboardKey.pageUp when !shift:
      box.stepPhoto(-1);
    case LogicalKeyboardKey.pageDown when !shift:
      box.stepPhoto(1);
    default:
      final tool = photosToolKeys[key];
      if (tool == null || shift) return false;
      if (!isRepeat) box.setTool(tool);
  }
  return true;
}

bool _hasCommandKey(HardwareKeyboard keys) =>
    defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS
    ? keys.isMetaPressed
    : keys.isControlPressed;

KeyEventResult _command(ActivePhotos box, LogicalKeyboardKey key, {required bool shift}) {
  final VoidCallback? run = switch (key) {
    LogicalKeyboardKey.keyZ => shift ? box.redo : box.undo,
    LogicalKeyboardKey.keyY when !shift => box.redo,
    LogicalKeyboardKey.keyA when !shift => box.selectAll,
    _ => null,
  };
  if (run == null) return KeyEventResult.ignored;
  run();
  return KeyEventResult.handled;
}
