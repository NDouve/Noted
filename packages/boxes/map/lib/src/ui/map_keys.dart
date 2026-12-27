// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'map_active.dart';
import 'map_viewport.dart';

/// How far an arrow moves the map, in logical pixels; [mapArrowStepLarge] with
/// Shift.
const double mapArrowStep = 40;
const double mapArrowStepLarge = 200;

/// How far an arrow moves a pin, in logical pixels, with Alt; with Shift too,
/// [mapNudgeStepLarge].
const double mapNudgeStep = 1;
const double mapNudgeStepLarge = 10;

/// The letters that pick a tool.
final Map<LogicalKeyboardKey, MapTool> mapToolKeys = {
  LogicalKeyboardKey.keyV: MapTool.select,
  LogicalKeyboardKey.keyP: MapTool.pin,
  LogicalKeyboardKey.keyM: MapTool.distance,
  LogicalKeyboardKey.keyA: MapTool.area,
};

final Map<LogicalKeyboardKey, Offset> _arrows = {
  LogicalKeyboardKey.arrowUp: const Offset(0, 1),
  LogicalKeyboardKey.arrowDown: const Offset(0, -1),
  LogicalKeyboardKey.arrowLeft: const Offset(1, 0),
  LogicalKeyboardKey.arrowRight: const Offset(-1, 0),
};

/// A key of the drawing, while it has the keyboard. [map] is null where the map
/// is only looked at. What it doesn't use goes to the canvas.
KeyEventResult mapKey(MapViewController view, ActiveMap? map, KeyEvent event) {
  if (event is KeyUpEvent) return KeyEventResult.ignored;
  final key = event.logicalKey, keys = HardwareKeyboard.instance, shift = keys.isShiftPressed;
  final isRepeat = event is KeyRepeatEvent;
  final isMac = defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS;
  if (isMac ? keys.isMetaPressed : keys.isControlPressed) {
    if (map == null) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.keyZ) {
      shift ? map.redo() : map.undo();
    } else if (key == LogicalKeyboardKey.keyY && !shift) {
      map.redo();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }
  if (keys.isControlPressed || keys.isMetaPressed) return KeyEventResult.ignored;
  if (keys.isAltPressed) {
    // With Alt an arrow moves the selected pin: alone it pans.
    final direction = _arrows[key];
    if (direction == null || map == null || map.selectedPin == null || map.isReadOnly) return KeyEventResult.ignored;
    map.nudgePin(-direction * (shift ? mapNudgeStepLarge : mapNudgeStep));
    return KeyEventResult.handled;
  }

  if (_arrows[key] case final direction?) {
    view.panBy(direction * (shift ? mapArrowStepLarge : mapArrowStep));
    map?.crosshair.value = true;
    return KeyEventResult.handled;
  }
  switch (event.character) {
    case '+' || '=':
      view.zoomStep(1);
      map?.crosshair.value = true;
      return KeyEventResult.handled;
    case '-':
      view.zoomStep(-1);
      map?.crosshair.value = true;
      return KeyEventResult.handled;
    case '0':
      view.fitAll();
      return KeyEventResult.handled;
  }
  if (key == LogicalKeyboardKey.home) {
    view.fitAll();
    return KeyEventResult.handled;
  }
  if (map == null) return KeyEventResult.ignored;
  final camera = view.camera, middle = Offset(camera.width / 2, camera.height / 2);
  switch (key) {
    case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
      if (isRepeat) return KeyEventResult.handled;
      // With Shift it ends a measurement; alone it takes the middle.
      if (shift) {
        map.finishMeasure();
      } else {
        map.crosshair.value = true;
        map.click(middle);
      }
    case LogicalKeyboardKey.escape:
      return isRepeat || map.escape() ? KeyEventResult.handled : KeyEventResult.ignored;
    case LogicalKeyboardKey.delete || LogicalKeyboardKey.backspace:
      // With nothing to step back too: the canvas would delete the box.
      if (map.tool != MapTool.select) {
        map.stepBack();
      } else if (!isRepeat) {
        map.deleteSelectedPin();
      }
    case LogicalKeyboardKey.keyN:
      map.cycle(back: shift);
    case LogicalKeyboardKey.keyZ:
      map.zoomToSelection();
    default:
      final tool = mapToolKeys[key];
      if (tool == null || shift) return KeyEventResult.ignored;
      if (!isRepeat) map.setTool(tool);
  }
  return KeyEventResult.handled;
}
