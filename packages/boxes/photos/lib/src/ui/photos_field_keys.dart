// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'photos_controls.dart' show PhotosOneLine;

/// A key pressed after a field opened and before it has the keyboard, which it
/// gets a frame later. The key does what it does in the field.
final class PhotosFieldKey {
  PhotosFieldKey(KeyEvent event) : this._(event, HardwareKeyboard.instance);

  PhotosFieldKey._(KeyEvent event, HardwareKeyboard keys)
    : key = event.logicalKey,
      isRepeat = event is KeyRepeatEvent,
      isShift = keys.isShiftPressed,
      _isCommand = _isApple ? keys.isMetaPressed : keys.isControlPressed,
      _typed = _characterOf(event, keys);

  final LogicalKeyboardKey key;
  final bool isRepeat;
  final bool isShift;
  final bool _isCommand;
  final String? _typed;

  bool get isEnter => key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter;
  bool get isPaste => _isCommand && key == LogicalKeyboardKey.keyV;

  /// Whether the field uses it. Another one is the app's, and none of the
  /// photo's.
  bool get isForField =>
      isEnter ||
      key == LogicalKeyboardKey.escape ||
      key == LogicalKeyboardKey.tab ||
      _typed != null ||
      _editing.contains(key) ||
      (_isCommand && _commands.contains(key));

  static final Set<LogicalKeyboardKey> _editing = {
    LogicalKeyboardKey.backspace,
    LogicalKeyboardKey.delete,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.home,
    LogicalKeyboardKey.end,
    LogicalKeyboardKey.pageUp,
    LogicalKeyboardKey.pageDown,
  };

  // Of a text, and of the photo.
  static final Set<LogicalKeyboardKey> _commands = {
    LogicalKeyboardKey.keyA,
    LogicalKeyboardKey.keyC,
    LogicalKeyboardKey.keyV,
    LogicalKeyboardKey.keyX,
    LogicalKeyboardKey.keyY,
    LogicalKeyboardKey.keyZ,
  };

  static bool get _isApple =>
      defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS;

  // The character [event] types, if it types one.
  static String? _characterOf(KeyEvent event, HardwareKeyboard keys) {
    final typed = event.character;
    // AltGr is Ctrl and Alt on Windows.
    final plain = keys.isControlPressed == keys.isAltPressed || (_isApple && !keys.isControlPressed);
    if (typed == null || typed.isEmpty || !plain || keys.isMetaPressed || typed.codeUnitAt(0) < 32 || typed == '\x7f') {
      return null;
    }
    return typed;
  }

  /// Puts the clipboard's text in [field] if it [isOpen] still when that is
  /// there.
  Future<void> paste(TextEditingController field, int most, {required bool Function() isOpen}) =>
      Clipboard.getData(Clipboard.kTextPlain).then((data) {
        if (data?.text case final text? when isOpen()) _replace(field, most, text);
      });

  /// Types it in [field], whose text is at most [most] long, or moves the caret
  /// there. A paste and what ends the field are for the caller.
  void edit(TextEditingController field, int most) {
    if (_typed case final typed?) return _replace(field, most, typed);
    final text = field.text, selection = _selectionOf(field);
    final at = selection.extentOffset;
    void moveTo(int to) =>
        field.selection = TextSelection(baseOffset: isShift ? selection.baseOffset : to, extentOffset: to);
    int before() => at == 0 ? 0 : at - text.substring(0, at).characters.last.length;
    int after() => at == text.length ? at : at + text.substring(at).characters.first.length;
    switch (key) {
      case LogicalKeyboardKey.backspace:
        _replace(field, most, '', selection.isCollapsed ? before() : selection.start, selection.end);
      case LogicalKeyboardKey.delete:
        _replace(field, most, '', selection.start, selection.isCollapsed ? after() : selection.end);
      case LogicalKeyboardKey.arrowLeft:
        moveTo(isShift || selection.isCollapsed ? before() : selection.start);
      case LogicalKeyboardKey.arrowRight:
        moveTo(isShift || selection.isCollapsed ? after() : selection.end);
      case LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.home:
        moveTo(0);
      case LogicalKeyboardKey.arrowDown || LogicalKeyboardKey.end:
        moveTo(text.length);
      case LogicalKeyboardKey.keyA when _isCommand:
        field.selection = TextSelection(baseOffset: 0, extentOffset: text.length);
      default:
        break;
    }
  }

  static TextSelection _selectionOf(TextEditingController field) =>
      field.selection.isValid ? field.selection : TextSelection.collapsed(offset: field.text.length);

  static void _replace(TextEditingController field, int most, String by, [int? start, int? end]) {
    final selection = _selectionOf(field);
    final from = start ?? selection.start;
    field.value = PhotosOneLine(most).formatEditUpdate(
      field.value,
      TextEditingValue(
        text: field.text.replaceRange(from, end ?? selection.end, by),
        selection: TextSelection.collapsed(offset: from + by.length),
      ),
    );
  }
}

/// A field that is opening: the keys pressed for it are done in it in their
/// order, as soon as there is something to do them with.
final class PhotosFieldOpening {
  final List<PhotosFieldKey> _keys = [];
  FutureOr<void> Function(PhotosFieldKey key)? _write;
  bool _hasKeyboard = false, _isWaiting = false, _isClosed = false;

  /// Whether its field has taken it up. One that no field takes isn't coming.
  bool isTaken = false;

  /// Whether a key is for this field: until it has the keyboard, and as long as
  /// a paste holds back the keys after it.
  bool get claims => !_isClosed && (!_hasKeyboard || _isWaiting);

  void press(PhotosFieldKey key) {
    if (_isClosed) return;
    _keys.add(key);
    _run();
  }

  /// [write] does each key, also those pressed before.
  void writeWith(FutureOr<void> Function(PhotosFieldKey key) write) {
    _write = write;
    _run();
  }

  /// The field has the keyboard.
  void arrived() => _hasKeyboard = true;

  /// No more keys are for it.
  void close() {
    _isClosed = true;
    _keys.clear();
  }

  void _run() {
    final write = _write;
    while (write != null && !_isWaiting && _keys.isNotEmpty) {
      final done = write(_keys.removeAt(0));
      if (done is Future<void>) {
        _isWaiting = true;
        done.whenComplete(() {
          _isWaiting = false;
          _run();
        });
      }
    }
  }
}
