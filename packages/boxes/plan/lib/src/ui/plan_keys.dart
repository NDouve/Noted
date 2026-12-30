// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'active_plan.dart';
import 'plan_controls.dart';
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

/// A key pressed after a field opened and before it has the keyboard, which it
/// gets a frame later. The key does what it does in the field.
final class PlanFieldKey {
  PlanFieldKey(KeyEvent event) : this._(event, HardwareKeyboard.instance);

  /// The Enter of an input method.
  PlanFieldKey.enter()
    : this(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.enter,
          logicalKey: LogicalKeyboardKey.enter,
          timeStamp: Duration.zero,
        ),
      );

  PlanFieldKey._(this._event, HardwareKeyboard keys)
    : key = _event.logicalKey,
      isRepeat = _event is KeyRepeatEvent,
      isShift = keys.isShiftPressed,
      _isCommand = _hasCommandKey(keys),
      _isPlain = !keys.isControlPressed && !keys.isMetaPressed && !keys.isAltPressed,
      _typed = _characterOf(_event, keys);

  final KeyEvent _event;
  final LogicalKeyboardKey key;
  final bool isRepeat;
  final bool isShift;
  final bool _isCommand;
  final bool _isPlain;
  final String? _typed;

  bool get isEnter => key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter;

  bool get _isCut => _isCommand && key == LogicalKeyboardKey.keyX && _typed == null && !isShift;

  /// Whether the field uses it. Another one is the app's, and none of the
  /// drawing's.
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

  // Of a text, and of the drawing.
  static final Set<LogicalKeyboardKey> _commands = {
    LogicalKeyboardKey.keyA,
    LogicalKeyboardKey.keyC,
    LogicalKeyboardKey.keyD,
    LogicalKeyboardKey.keyV,
    LogicalKeyboardKey.keyX,
    LogicalKeyboardKey.keyY,
    LogicalKeyboardKey.keyZ,
  };

  // The character [event] types, if it types one.
  static String? _characterOf(KeyEvent event, HardwareKeyboard keys) {
    final typed = event.character;
    final isApple = defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS;
    // AltGr is Ctrl and Alt on Windows.
    final plain = keys.isControlPressed == keys.isAltPressed || (isApple && !keys.isControlPressed);
    if (typed == null || typed.isEmpty || !plain || keys.isMetaPressed || typed.codeUnitAt(0) < 32 || typed == '\x7f') {
      return null;
    }
    return typed;
  }

  /// Does it on the drawing, after the field it waited for is gone.
  void press(ActivePlan plan) {
    if (_isCommand) {
      _command(plan, key, shift: isShift, isRepeat: isRepeat);
    } else if (_isPlain) {
      _plain(plan, _event, shift: isShift);
      // Its release came before.
      if (_arrows.containsKey(key) && !HardwareKeyboard.instance.isLogicalKeyPressed(key)) plan.input.arrowUp(key);
    }
  }

  /// Types it in [field], which began with the text [start], moves the caret
  /// there, or does the field's command. What ends the field is for the caller.
  /// A paste or a cut is done with the future, unless the field isn't [isOpen]
  /// by then. A cut takes the text only once the clipboard has it, and only if
  /// the text is still the same.
  ///
  /// In a [PlanKeyQueue] the keys after it wait for that, and so does an input
  /// method's Enter, also once the field has the keyboard. What an input method
  /// types meanwhile isn't held back: behind a cut it goes in after the keys that
  /// wait ([PlanTypedInTurn]), behind a paste before them. A field that is
  /// written meanwhile is written with what waits behind a cut
  /// ([PlanKeyQueue.textIn]), and without what waits behind a paste.
  Future<void>? edit(TextEditingController field, {required String start, required bool Function() isOpen}) {
    if (_isCommand && key == LogicalKeyboardKey.keyV && !isShift) {
      return _pasted().then((pasted) {
        if (pasted.isNotEmpty && isOpen()) _replace(field, _selectionOf(field), pasted);
      });
    }
    if (_isCut || (_isCommand && _typed == null && !isShift && key == LogicalKeyboardKey.keyC)) {
      final text = field.text, selection = _selectionOf(field);
      if (selection.isCollapsed) return null;
      final copied = _copied(selection.textInside(text), isCut: _isCut);
      if (!_isCut) return null;
      return copied.then((hasIt) {
        if (hasIt && isOpen() && field.text == text) _replace(field, selection, '');
      });
    }
    _edit(field, start);
    return null;
  }

  // Whether the clipboard took [text]: not while another program holds it.
  // Flutter's macOS handler says a write is done that wasn't, so a cut reads it
  // back there.
  static Future<bool> _copied(String text, {required bool isCut}) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (!isCut || defaultTargetPlatform != TargetPlatform.macOS) return true;
      return (await Clipboard.getData(Clipboard.kTextPlain))?.text == text;
    } on Exception {
      return false;
    }
  }

  static Future<String> _pasted() async {
    try {
      return (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    } on Exception {
      // Another program holds it: as in a field, nothing is pasted.
      return '';
    }
  }

  static TextSelection _selectionOf(TextEditingController field) =>
      field.selection.isValid ? field.selection : TextSelection.collapsed(offset: field.text.length);

  static void _replace(TextEditingController field, TextRange range, String by) =>
      field.value = const PlanOneLine().formatEditUpdate(
        field.value,
        TextEditingValue(
          text: field.text.replaceRange(range.start, range.end, by),
          selection: TextSelection.collapsed(offset: range.start + by.length),
        ),
      );

  void _edit(TextEditingController field, String began) {
    final text = field.text, selection = _selectionOf(field);
    final at = selection.extentOffset;
    void replace(int start, int end, String by) => _replace(field, TextRange(start: start, end: end), by);
    void moveTo(int to) =>
        field.selection = TextSelection(baseOffset: isShift ? selection.baseOffset : to, extentOffset: to);
    int before() => at == 0 ? 0 : at - text.substring(0, at).characters.last.length;
    int after() => at == text.length ? at : at + text.substring(at).characters.first.length;
    if (_typed case final typed?) return replace(selection.start, selection.end, typed);
    switch (key) {
      case LogicalKeyboardKey.backspace:
        replace(selection.isCollapsed ? before() : selection.start, selection.end, '');
      case LogicalKeyboardKey.delete:
        replace(selection.start, selection.isCollapsed ? after() : selection.end, '');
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
      // All that was typed is one step, and there is none to redo after it.
      case LogicalKeyboardKey.keyZ when _isCommand && !isShift && text != began:
        field.value = TextEditingValue(
          text: began,
          selection: TextSelection(baseOffset: 0, extentOffset: began.length),
        );
      default:
        break;
    }
  }
}

/// Does keys one after another: those after one that takes time wait for it.
final class PlanKeyQueue {
  PlanKeyQueue(this._run);

  final Future<void>? Function(PlanFieldKey key) _run;
  final List<PlanFieldKey> _keys = [];
  Future<void>? _wait;
  bool _waitsForCut = false, _isStopped = false;

  bool get isWaiting => _wait != null;

  void add(PlanFieldKey key) => addAll([key]);

  void addAll(List<PlanFieldKey> keys) {
    _keys.addAll(keys);
    _next();
  }

  /// Does [done], what an input method's Enter does, or that key in its turn.
  void submit(VoidCallback done) => isWaiting ? add(PlanFieldKey.enter()) : done();

  /// Does no more keys. [textIn] still has those that wait.
  void stop() => _isStopped = true;

  /// The text of [entry], the field the keys are for, as the keys behind a cut
  /// leave it, up to one that ends the field; null when no cut is waited for.
  /// The cut itself isn't done in a name, which would lose it if the clipboard
  /// refuses. A number that was cut isn't submitted.
  String? textIn(PlanTextEntry entry) => _after(entry.controller.value, entry)?.text;

  TextEditingValue? _after(TextEditingValue value, PlanTextEntry entry) {
    if (!isWaiting || !_waitsForCut) return null;
    final field = TextEditingController.fromValue(value);
    void cut() {
      if (entry.isNumber) PlanFieldKey._replace(field, PlanFieldKey._selectionOf(field), '');
    }

    cut();
    for (final key in _keys) {
      if (key._isCut) {
        cut();
      } else if (key.key == LogicalKeyboardKey.escape) {
        if (key.isRepeat) continue;
        field.value = TextEditingValue(
          text: entry.start,
          selection: TextSelection(baseOffset: 0, extentOffset: entry.start.length),
        );
        // In the panel it takes the text back, and the field stays.
        if (!entry.isInPanel) break;
      } else if (key.isEnter || key.key == LogicalKeyboardKey.tab) {
        if (!key.isRepeat) break;
      } else {
        key._edit(field, entry.start);
      }
    }
    final after = field.value;
    field.dispose();
    return after;
  }

  /// Drops the keys that wait.
  void clear() {
    _keys.clear();
    _wait = null;
  }

  void _next() {
    while (_wait == null && _keys.isNotEmpty) {
      final key = _keys.removeAt(0), wait = _wait = _run(key);
      _waitsForCut = key._isCut;
      wait?.then((_) {
        if (!identical(wait, _wait) || _isStopped) return;
        _wait = null;
        _next();
      });
    }
  }
}

/// Puts what an input method types in a field after the keys that wait behind a
/// cut there: they were pressed first.
final class PlanTypedInTurn extends TextInputFormatter {
  const PlanTypedInTurn(this._entry);

  final PlanTextEntry? Function() _entry;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final entry = _entry(), queue = entry?.waiting, at = oldValue.selection;
    if (entry == null || queue == null || queue._keys.isEmpty || !at.isValid || newValue.text == oldValue.text) {
      return newValue;
    }
    final before = queue._after(oldValue, entry);
    if (before == null) return newValue;
    final end = newValue.text.length - (oldValue.text.length - at.end);
    final typed = end > at.start ? newValue.text.substring(at.start, end) : '';
    final field = TextEditingController.fromValue(before), selection = PlanFieldKey._selectionOf(field);
    // It took a character away.
    final erased = typed.isEmpty && selection.isCollapsed
        ? field.text.substring(0, selection.start).characters.lastOrNull?.length ?? 0
        : 0;
    PlanFieldKey._replace(field, TextRange(start: selection.start - erased, end: selection.end), typed);
    final after = field.value;
    field.dispose();
    queue._keys.clear();
    return after;
  }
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
