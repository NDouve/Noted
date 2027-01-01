// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What is typed for a title or a name, made into one that can be saved.
library;

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show CharacterRange;

import '../model/map_data_limits.dart';
import '../model/map_text.dart';

/// [text] with a space for each control character, cut to [length] UTF-16 code
/// units between two characters as they are seen.
String savableName(String text, [int length = MapDataLimits.nameLength]) {
  final plain = text.replaceAll(controlCharacters, ' ');
  if (plain.length <= length) return plain;
  final cut = CharacterRange.at(plain, length).stringBeforeLength;
  // One character can be longer than a name.
  return cut > 0 ? plain.substring(0, cut) : cutText(plain, length);
}

/// Keeps one field to what can be saved. Only what an edit inserts is cut, to
/// the room there is, and with no room the edit is refused: what the user didn't
/// select stays. What an input method is composing is left alone until it is
/// done.
final class MapNameFormatter extends TextInputFormatter {
  /// The field before what is composed now, or before the last edit.
  TextEditingValue _before = TextEditingValue.empty;

  /// What the last edit left. The field can differ from it: an undo sets its
  /// text, and a keyboard marks another word to compose, without an edit.
  TextEditingValue _last = TextEditingValue.empty;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    if (!_isOfLast(oldValue)) {
      _before = oldValue.copyWith(composing: TextRange.empty);
    } else if (!_isComposing(oldValue) ||
        oldValue.composing.start >= _last.composing.end ||
        oldValue.composing.end <= _last.composing.start) {
      // That composition was done without an edit. What it has too much goes
      // first, in place of this edit.
      final done = _fitted(_before, oldValue);
      if (done.text.length < oldValue.text.length) return _last = done;
      _before = oldValue.copyWith(composing: TextRange.empty);
    }
    return _last = _isComposing(newValue) ? newValue : _fitted(_before, newValue);
  }

  /// [value] as it is when its composition ends now, for a name that is saved in
  /// the middle of one. The field before it is known, so what was composed is
  /// cut, not the name's end.
  TextEditingValue ended(TextEditingValue value) => _isOfLast(value) ? _fitted(_before, value) : value;

  /// Whether [value] has the text of a composition that the last edit left open.
  bool _isOfLast(TextEditingValue value) => _isComposing(_last) && value.text == _last.text;

  static bool _isComposing(TextEditingValue value) => value.composing.isValid && !value.composing.isCollapsed;

  static TextEditingValue _fitted(TextEditingValue before, TextEditingValue value) {
    final text = value.text.replaceAll(controlCharacters, ' ');
    // A name can have been saved longer than this version saves one.
    final most = math.max(MapDataLimits.nameLength, before.text.length);
    if (text.length <= most) return text == value.text ? value : _with(value, text, (offset) => offset);

    final (head, tail) = _kept(before, text, value.selection);
    final end = text.length - tail, room = most - head - tail;
    final inserted = text.substring(head, end);
    var cut = CharacterRange.at(inserted, room).stringBeforeLength;
    // One character can be longer than a name, with nothing else in it.
    if (cut == 0 && head + tail == 0) cut = cutText(inserted, room).length;
    if (cut == 0) return before;
    final stop = head + cut;
    return _with(
      value,
      text.replaceRange(stop, end, ''),
      (offset) => offset <= stop ? offset : math.max(stop, offset - (end - stop)),
    );
  }

  static TextEditingValue _with(TextEditingValue value, String text, int Function(int offset) moved) {
    final selection = value.selection;
    return TextEditingValue(
      text: text,
      selection: selection.isValid
          ? selection.copyWith(
              baseOffset: moved(selection.baseOffset),
              extentOffset: moved(selection.extentOffset),
            )
          : selection,
    );
  }

  /// How much of [before] is still at the start and at the end of [text]; what
  /// is between them was inserted.
  static (int, int) _kept(TextEditingValue before, String text, TextSelection selection) {
    final old = before.text.replaceAll(controlCharacters, ' '), was = before.selection;
    // Typing and pasting put something for the selection.
    if (was.isValid &&
        was.end <= old.length &&
        was.start + old.length - was.end <= text.length &&
        text.startsWith(old.substring(0, was.start)) &&
        text.endsWith(old.substring(was.end))) {
      return (was.start, old.length - was.end);
    }
    // A correction can be anywhere. Where letters repeat it can be read in two
    // ways: what is inserted mostly ends at the caret, if that explains as much.
    (int, int) endingBy(int end) {
      var tail = 0, head = 0;
      final mostTail = math.min(old.length, text.length - end);
      while (tail < mostTail && old.codeUnitAt(old.length - 1 - tail) == text.codeUnitAt(text.length - 1 - tail)) {
        tail++;
      }
      final mostHead = math.min(old.length, text.length) - tail;
      while (head < mostHead && old.codeUnitAt(head) == text.codeUnitAt(head)) {
        head++;
      }
      // Two characters can share a half.
      return (
        CharacterRange.at(old, head).stringBeforeLength,
        CharacterRange.at(old, old.length - tail).stringAfterLength,
      );
    }

    final anywhere = endingBy(0);
    if (!selection.isValid) return anywhere;
    final atCaret = endingBy(math.min(selection.end, text.length));
    return atCaret.$1 + atCaret.$2 >= anywhere.$1 + anywhere.$2 ? atCaret : anywhere;
  }
}
