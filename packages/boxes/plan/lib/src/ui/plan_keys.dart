// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'active_plan.dart';
import 'plan_machine.dart';

/// The letters that pick a tool.
final Map<LogicalKeyboardKey, PlanTool> planToolKeys = {
  LogicalKeyboardKey.keyV: PlanTool.select,
  LogicalKeyboardKey.keyW: PlanTool.wall,
  LogicalKeyboardKey.keyD: PlanTool.door,
  LogicalKeyboardKey.keyN: PlanTool.window,
  LogicalKeyboardKey.keyR: PlanTool.room,
  LogicalKeyboardKey.keyS: PlanTool.symbol,
  LogicalKeyboardKey.keyM: PlanTool.measure,
  LogicalKeyboardKey.keyI: PlanTool.pin,
  LogicalKeyboardKey.keyH: PlanTool.pan,
  LogicalKeyboardKey.keyZ: PlanTool.zoom,
};

final Map<LogicalKeyboardKey, (int, int)> _arrows = {
  LogicalKeyboardKey.arrowUp: (0, 1),
  LogicalKeyboardKey.arrowDown: (0, -1),
  LogicalKeyboardKey.arrowLeft: (-1, 0),
  LogicalKeyboardKey.arrowRight: (1, 0),
};

/// A key of the drawing, while it has the keyboard. What it doesn't use goes to
/// the canvas.
KeyEventResult planKey(ActivePlan plan, KeyEvent event) {
  final key = event.logicalKey, input = plan.input;
  if (key == LogicalKeyboardKey.altLeft || key == LogicalKeyboardKey.altRight) {
    // Snapping is off while it is held.
    if (event is! KeyRepeatEvent) input.refresh();
    return KeyEventResult.ignored;
  }
  if (event is KeyUpEvent) {
    if (!_arrows.containsKey(key)) return KeyEventResult.ignored;
    input.arrowUp(key);
    return KeyEventResult.handled;
  }
  final keys = HardwareKeyboard.instance, shift = keys.isShiftPressed;
  if (_hasCommandKey(keys)) return _command(plan, key, shift: shift, isRepeat: event is KeyRepeatEvent);
  if (keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) return KeyEventResult.ignored;
  return _plain(plan, event, shift: shift) ? KeyEventResult.handled : KeyEventResult.ignored;
}

/// A key while a control beside the drawing has the keyboard: a button of the
/// details panel, the list, or the notice, but no text field. It does what it
/// does on the drawing, which [toDrawing] gives the keyboard to for a tool; the
/// canvas does nothing for it while a box is edited. Escape goes back to the
/// drawing from the panel ([isInPanel]), and is the canvas's elsewhere.
KeyEventResult planKeyBeside(
  ActivePlan plan,
  KeyEvent event, {
  required bool isInPanel,
  required VoidCallback toDrawing,
}) {
  if (event is KeyUpEvent) return KeyEventResult.ignored;
  final key = event.logicalKey, isRepeat = event is KeyRepeatEvent;
  final keys = HardwareKeyboard.instance, shift = keys.isShiftPressed;
  if (_hasCommandKey(keys)) return _command(plan, key, shift: shift, isRepeat: isRepeat);
  if (keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) return KeyEventResult.ignored;
  switch (key) {
    case LogicalKeyboardKey.delete || LogicalKeyboardKey.backspace:
      if (!isRepeat) plan.deleteSelection();
    case LogicalKeyboardKey.escape when isInPanel:
      if (!isRepeat) toDrawing();
    default:
      final tool = planToolKeys[key];
      if (tool == null || shift || !plan.offers(tool)) return KeyEventResult.ignored;
      if (!isRepeat) plan.setTool(tool);
      // Something refused in a field has the keyboard then.
      if (plan.text == null) toDrawing();
  }
  return KeyEventResult.handled;
}

bool _hasCommandKey(HardwareKeyboard keys) =>
    defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS
    ? keys.isMetaPressed
    : keys.isControlPressed;

KeyEventResult _command(ActivePlan plan, LogicalKeyboardKey key, {required bool shift, required bool isRepeat}) {
  final VoidCallback? run = switch (key) {
    LogicalKeyboardKey.keyZ => shift ? plan.redo : plan.undo,
    LogicalKeyboardKey.keyY when !shift => plan.redo,
    // While a number is typed, it is that number's "select all".
    LogicalKeyboardKey.keyA when !shift => plan.input.isTyping ? plan.input.markTyped : plan.selectAll,
    LogicalKeyboardKey.keyD when !shift => isRepeat ? () {} : plan.duplicate,
    _ => null,
  };
  if (run == null) return KeyEventResult.ignored;
  run();
  return KeyEventResult.handled;
}

bool _plain(ActivePlan plan, KeyEvent event, {required bool shift}) {
  final key = event.logicalKey, input = plan.input, isRepeat = event is KeyRepeatEvent;
  if (_arrows[key] case (final x, final y)) {
    input.arrow(key, x, y, isLarge: shift, isRepeat: isRepeat);
    return true;
  }
  switch (key) {
    case LogicalKeyboardKey.escape:
      return isRepeat || plan.escape();
    case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
      return isRepeat || input.enter();
    case LogicalKeyboardKey.backspace when input.isTyping:
      return input.eraseTyped();
    case LogicalKeyboardKey.delete || LogicalKeyboardKey.backspace:
      // With nothing selected too: the canvas would delete the box.
      if (!isRepeat) plan.deleteSelection();
      return true;
    case LogicalKeyboardKey.tab:
      if (input.turnTyped()) return true;
      return switch (plan.tool) {
        PlanTool.room => input.nextFace(isBack: shift),
        PlanTool.select => plan.selectNext(isBack: shift),
        _ => false,
      };
  }
  final character = event.character ?? '';
  // Also the letters of a unit, and a space, once a number is begun.
  if (input.type(character)) return true;
  if (plan.tool == PlanTool.zoom) {
    switch (character) {
      case '+' || '=':
        plan.zoomIn();
        return true;
      case '-':
        plan.zoomOut();
        return true;
      case '0':
        plan.fit();
        return true;
    }
  }
  final tool = planToolKeys[key];
  if (tool == null || shift || !plan.offers(tool)) return false;
  if (!isRepeat) plan.setTool(tool);
  return true;
}
