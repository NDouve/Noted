// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, debugPrint, defaultTargetPlatform;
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
      _isCommand =
          !keys.isAltPressed &&
          (_isApple
              ? keys.isMetaPressed && !keys.isControlPressed
              : keys.isControlPressed && !keys.isMetaPressed),
      _isByWord = _isApple ? keys.isAltPressed : keys.isControlPressed,
      _isToEnd = _isApple ? keys.isMetaPressed : keys.isAltPressed,
      _typed = _characterOf(event, keys);

  final LogicalKeyboardKey key;
  final bool isRepeat;
  final bool isShift;
  final bool _isCommand;
  // How far an arrow, Backspace and Delete go.
  final bool _isByWord, _isToEnd;
  final String? _typed;

  bool get isEnter => key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter;

  // Shift changes what a command is, so one with it is another's, but for Redo.
  bool _isFor(LogicalKeyboardKey letter) => _isCommand && !isShift && key == letter;
  bool get _isAll => _isFor(LogicalKeyboardKey.keyA);
  bool get _isCopy => _isFor(LogicalKeyboardKey.keyC);
  bool get _isPaste => _isFor(LogicalKeyboardKey.keyV);
  bool get _isCut =>
      _isFor(LogicalKeyboardKey.keyX) || (!_isApple && isShift && !_isByWord && key == LogicalKeyboardKey.delete);
  bool get _isUndo => _isFor(LogicalKeyboardKey.keyZ);
  bool get _isRedo => _isCommand && isShift && key == LogicalKeyboardKey.keyZ;

  /// Whether the field uses it. Another one is the app's, and none of the
  /// photo's.
  bool get isForField =>
      isEnter ||
      key == LogicalKeyboardKey.escape ||
      key == LogicalKeyboardKey.tab ||
      _typed != null ||
      _editing.contains(key) ||
      _isAll ||
      _isCopy ||
      _isPaste ||
      _isCut ||
      _isUndo ||
      _isRedo;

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

  // Types it in [field], whose text is at most [most] long, or moves the caret
  // there.
  void _edit(TextEditingController field, int most) {
    if (_typed case final typed?) return _replace(field, most, typed);
    final text = field.text, selection = _selectionOf(field);
    final at = selection.extentOffset;
    void moveTo(int to) =>
        field.selection = TextSelection(baseOffset: isShift ? selection.baseOffset : to, extentOffset: to);
    int before() {
      if (at == 0 || _isToEnd) return 0;
      if (_isByWord) return _words(text, (words) => words.getLeadingTextBoundaryAt(at - 1)) ?? 0;
      return at - text.substring(0, at).characters.last.length;
    }

    int after() {
      if (at == text.length || _isToEnd) return text.length;
      if (_isByWord) return _words(text, (words) => words.getTrailingTextBoundaryAt(at)) ?? text.length;
      return at + text.substring(at).characters.first.length;
    }

    // By word or to the end, a selection is left from its caret.
    final isFromCaret = isShift || selection.isCollapsed || _isByWord || _isToEnd;
    switch (key) {
      case LogicalKeyboardKey.backspace:
        _replace(field, most, '', selection.isCollapsed ? before() : selection.start, selection.end);
      case LogicalKeyboardKey.delete:
        _replace(field, most, '', selection.start, selection.isCollapsed ? after() : selection.end);
      case LogicalKeyboardKey.arrowLeft:
        moveTo(isFromCaret ? before() : selection.start);
      case LogicalKeyboardKey.arrowRight:
        moveTo(isFromCaret ? after() : selection.end);
      case LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.home || LogicalKeyboardKey.pageUp:
        moveTo(0);
      case LogicalKeyboardKey.arrowDown || LogicalKeyboardKey.end || LogicalKeyboardKey.pageDown:
        moveTo(text.length);
      case _ when _isAll:
        field.selection = TextSelection(baseOffset: 0, extentOffset: text.length);
      default:
        break;
    }
  }

  // The field's own boundaries of words.
  static int? _words(String text, int? Function(TextBoundary words) find) {
    final painter = TextPainter(text: TextSpan(text: text), textDirection: TextDirection.ltr)..layout();
    final found = find(painter.wordBoundaries.moveByWordBoundary);
    painter.dispose();
    return found;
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
  // What Undo and Redo go back to. What is typed in one go is one step, as in a
  // field.
  final List<TextEditingValue> _undo = [], _redo = [];
  bool _isTyping = false;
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

  /// Does [key] in [field], whose text is at most [most] long, and says when
  /// that [changed] its text. What it asks the clipboard for is done only if
  /// the field [isOpen] still, and is [refuse]d if the clipboard fails. What
  /// ends the field is for the caller.
  FutureOr<void> edit(
    PhotosFieldKey key,
    TextEditingController field,
    int most, {
    required bool Function() isOpen,
    VoidCallback? changed,
    required void Function(String why) refuse,
  }) {
    void step(VoidCallback edit, {bool isTyping = false}) {
      final before = field.value;
      edit();
      if (field.text == before.text) return;
      if (!isTyping || !_isTyping) _undo.add(before);
      _isTyping = isTyping;
      _redo.clear();
      changed?.call();
    }

    // The keys after it are done all the same.
    void failed(Object e, String done) {
      debugPrint('Noted: the clipboard failed: ${e.runtimeType}');
      if (isOpen()) refuse('The text couldn\'t be $done.');
    }

    if (key._isPaste) {
      return Clipboard.getData(Clipboard.kTextPlain).then((data) {
        if (data?.text case final text? when isOpen()) step(() => PhotosFieldKey._replace(field, most, text));
      }).catchError((Object e) => failed(e, 'pasted'));
    } else if (key._isCopy || key._isCut) {
      return _copy(field, () {
        if (key._isCut && isOpen()) step(() => PhotosFieldKey._replace(field, most, ''));
      })?.catchError((Object e) => failed(e, key._isCut ? 'cut' : 'copied'));
    } else if (key._isUndo) {
      _goBack(field, _undo, _redo, changed);
    } else if (key._isRedo) {
      _goBack(field, _redo, _undo, changed);
    } else {
      step(() => key._edit(field, most), isTyping: true);
    }
    return null;
  }

  // Puts what is selected in [field] on the clipboard, and then does [then] if
  // it is selected still.
  Future<void>? _copy(TextEditingController field, VoidCallback then) {
    final text = field.text, selection = PhotosFieldKey._selectionOf(field);
    if (selection.isCollapsed) return null;
    return Clipboard.setData(ClipboardData(text: selection.textInside(text))).then((_) {
      if (field.text == text && PhotosFieldKey._selectionOf(field) == selection) then();
    });
  }

  // Takes the last step of [from], and puts what it changes in [to].
  void _goBack(
    TextEditingController field,
    List<TextEditingValue> from,
    List<TextEditingValue> to,
    VoidCallback? changed,
  ) {
    if (from.isEmpty) return;
    to.add(field.value);
    field.value = from.removeLast();
    _isTyping = false;
    changed?.call();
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
