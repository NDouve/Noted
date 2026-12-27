// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A field asked to take the keyboard gets it a frame later, when it may not even
// be built. Until then the box's grid or records have it, and do with a key what
// the field would.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The character [event] types, if it types one.
String? characterOf(KeyEvent event, HardwareKeyboard keys) {
  final typed = event.character;
  // AltGr is Ctrl and Alt on Windows.
  final plain = keys.isControlPressed == keys.isAltPressed || (_isApple && !keys.isControlPressed);
  if (typed == null || typed.isEmpty || !plain || keys.isMetaPressed || typed.codeUnitAt(0) < 32 || typed == '\x7f') {
    return null;
  }
  return typed;
}

/// Does in [field] what [event] would do there. False when it isn't a key of a
/// text field.
bool editEarly(TextEditingController field, KeyEvent event, HardwareKeyboard keys) {
  final value = field.value, selection = value.selection, text = value.text;
  final at = selection.extentOffset, shift = keys.isShiftPressed;
  final command = _isApple ? keys.isMetaPressed : keys.isControlPressed;
  void replace(int start, int end, String by) => field.value = TextEditingValue(
    text: text.replaceRange(start, end, by),
    selection: TextSelection.collapsed(offset: start + by.length),
  );
  void moveTo(int to) => field.selection = TextSelection(baseOffset: shift ? selection.baseOffset : to, extentOffset: to);
  int before() => at == 0 ? 0 : at - text.substring(0, at).characters.last.length;
  int after() => at == text.length ? at : at + text.substring(at).characters.first.length;
  if (characterOf(event, keys) case final typed?) {
    replace(selection.start, selection.end, typed);
    return true;
  }
  switch (event.logicalKey) {
    case LogicalKeyboardKey.backspace:
      replace(selection.isCollapsed ? before() : selection.start, selection.end, '');
    case LogicalKeyboardKey.delete:
      replace(selection.start, selection.isCollapsed ? after() : selection.end, '');
    case LogicalKeyboardKey.arrowLeft:
      moveTo(shift || selection.isCollapsed ? before() : selection.start);
    case LogicalKeyboardKey.arrowRight:
      moveTo(shift || selection.isCollapsed ? after() : selection.end);
    case LogicalKeyboardKey.arrowUp:
      moveTo(0);
    case LogicalKeyboardKey.arrowDown:
      moveTo(text.length);
    case LogicalKeyboardKey.home:
      moveTo(at == 0 ? 0 : text.lastIndexOf('\n', at - 1) + 1);
    case LogicalKeyboardKey.end:
      final end = text.indexOf('\n', at);
      moveTo(end < 0 ? text.length : end);
    case LogicalKeyboardKey.keyA when command:
      field.selection = TextSelection(baseOffset: 0, extentOffset: text.length);
    // Not for the cells, the records or the page while a text is typed.
    case LogicalKeyboardKey.keyC ||
            LogicalKeyboardKey.keyX ||
            LogicalKeyboardKey.keyV ||
            LogicalKeyboardKey.keyZ ||
            LogicalKeyboardKey.keyY
        when command:
    case LogicalKeyboardKey.pageUp || LogicalKeyboardKey.pageDown:
      break;
    default:
      return false;
  }
  return true;
}

bool get _isApple => defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS;
