// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Holds the keyboard for a box in Focus view: the canvas around it has none
/// then, because its Delete removes the box.
final class CanvasFocusHold {
  CanvasFocusHold({required this.root, required this.isShown, required this.onLanded});

  /// Around all of the box.
  final FocusNode root;

  /// Whether the box is the one in Focus view.
  final bool Function() isShown;

  /// The focus came to the canvas, or to nothing of the page.
  final VoidCallback onLanded;

  FocusNode? _canvas;
  bool _wasSkipped = false;

  /// The canvas's focus node.
  FocusNode? get around => root.ancestors.where((node) => node.canRequestFocus && node is! FocusScopeNode).firstOrNull;

  /// From now on Tab goes past the canvas, a focus that lands on it goes to
  /// [onLanded], and Delete does nothing in what the app puts beside the box.
  void hold() {
    if (_canvas != null) return;
    final canvas = _canvas = around;
    if (canvas == null) return;
    _wasSkipped = canvas.skipTraversal;
    canvas.skipTraversal = true;
    FocusManager.instance
      ..addListener(_moved)
      ..addEarlyKeyEventHandler(_keyBeside);
  }

  void letGo() {
    final canvas = _canvas;
    if (canvas == null) return;
    _canvas = null;
    canvas.skipTraversal = _wasSkipped;
    FocusManager.instance
      ..removeListener(_moved)
      ..removeEarlyKeyEventHandler(_keyBeside);
  }

  void _moved() {
    final now = FocusManager.instance.primaryFocus;
    if (now == null || !isShown()) return;
    for (final node in root.ancestors) {
      if (identical(node, now)) return onLanded();
      if (node is FocusScopeNode) return;
    }
  }

  KeyEventResult _keyBeside(KeyEvent event) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.delete && key != LogicalKeyboardKey.backspace) return KeyEventResult.ignored;
    final canvas = _canvas;
    if (canvas == null || !isShown() || !canvas.hasFocus || root.hasFocus) return KeyEventResult.ignored;
    return isInText(FocusManager.instance.primaryFocus?.context) ? KeyEventResult.ignored : KeyEventResult.handled;
  }

  /// Whether [at] is a text field, or in one.
  static bool isInText(BuildContext? at) =>
      at?.widget is EditableText || at?.findAncestorWidgetOfExactType<EditableText>() != null;
}

/// Runs [run] after the next frame.
void afterFrame(VoidCallback run) => SchedulerBinding.instance
  ..addPostFrameCallback((_) => run())
  ..scheduleFrame();
