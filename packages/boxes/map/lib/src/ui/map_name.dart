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

/// Keeps a field to what [savableName] gives. What an input method is composing
/// is left alone until it is done.
final class MapNameFormatter extends TextInputFormatter {
  const MapNameFormatter();

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    if (newValue.composing.isValid && !newValue.composing.isCollapsed) return newValue;
    const limit = MapDataLimits.nameLength;
    final text = newValue.text, selection = newValue.selection;
    // What is too long is cut from what came in before the caret, not from the
    // end of the name.
    final caret = selection.isValid ? selection.end : text.length;
    final hasTail = text.length - caret < limit;
    final tail = hasTail ? savableName(text.substring(caret)) : '';
    final head = savableName(hasTail ? text.substring(0, caret) : text, limit - tail.length);
    final name = '$head$tail';
    if (name == text) return newValue;
    // A mark added to the last letter of a full name would take the letter away.
    final old = oldValue.text;
    if (old.length <= limit && old.length > name.length && old.startsWith(head) && old.endsWith(tail)) return oldValue;
    return TextEditingValue(
      text: name,
      selection: selection.isValid
          ? selection.copyWith(
              baseOffset: math.min(selection.baseOffset, head.length),
              extentOffset: math.min(selection.extentOffset, head.length),
            )
          : selection,
    );
  }
}
