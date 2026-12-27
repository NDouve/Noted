// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

/// Characters that end a line or don't print.
final RegExp controlCharacters = RegExp('[\u0000-\u001f\u007f-\u009f\u2028\u2029]');

/// Halves of a UTF-16 pair without the other half: text layout throws on one.
final RegExp _halfCharacters = RegExp(r'[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]');

/// Characters that turn the direction of the text after them. The marks real
/// text needs (U+200E, U+200F, U+061C) aren't among them.
final RegExp _directionTurns = RegExp('[\u202a-\u202e\u2066-\u2069]');

/// A stored text on one line and cut to [most] characters. Another program may
/// have written it: nothing in it reorders the text around it.
String oneLine(String text, int most) => cutText(
  text,
  most,
).replaceAll(_directionTurns, '').replaceAll(_halfCharacters, '\ufffd').replaceAll(controlCharacters, ' ').trim();

/// [text] cut to [length] code units, without half a character at its end.
String cutText(String text, int length) {
  if (text.length <= length) return text;
  return text.substring(0, length > 0 && text.codeUnitAt(length - 1) & 0xfc00 == 0xd800 ? length - 1 : length);
}

/// `1,000`.
String groupedCount(int count) => count.toString().replaceAllMapped(RegExp(r'(?<=\d)(?=(\d{3})+$)'), (_) => ',');

/// `1 mark`, `1,000 marks`.
String counted(int count, String one, [String? many]) =>
    '${groupedCount(count)} ${count == 1 ? one : many ?? '${one}s'}';

/// [value] with [decimals], half away from zero; `?` when it is no finite
/// number.
String fixed(double value, int decimals) {
  if (!value.isFinite) return '?';
  // Written with an exponent, and too large to round.
  if (value.abs() >= 1e21) return value.toStringAsFixed(decimals);
  final factor = math.pow(10, decimals).toDouble();
  // A half that a double holds a hair short of still counts as one.
  final scaled = value.abs() * factor;
  final rounded = (scaled + 1e-9 * (1 + scaled * 1e-6)).roundToDouble() / factor;
  return (value < 0 && rounded != 0 ? -rounded : rounded).toStringAsFixed(decimals);
}
