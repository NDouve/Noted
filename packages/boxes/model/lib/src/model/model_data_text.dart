// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'model_data_limits.dart';

/// Characters that end a line or don't print.
final RegExp controlCharacters = RegExp('[\u0000-\u001f\u007f-\u009f\u2028\u2029]');

/// Characters that turn the direction of the text around them.
final RegExp directionCharacters = RegExp('[\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]');

/// Halves of a UTF-16 pair without the other half: text layout throws on one.
final RegExp _halfCharacters = RegExp(r'[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]');

/// A text from a file on one line, cut to [length]. Another program may have
/// written it.
String oneLine(String text, [int length = ModelDataLimits.titleLength]) => cutText(
  text,
  length,
).replaceAll(_halfCharacters, '\ufffd').replaceAll(directionCharacters, '').replaceAll(controlCharacters, ' ').trim();

/// [text] cut to [length] code units, without half a character at its end.
String cutText(String text, int length) {
  if (text.length <= length) return text;
  return text.substring(0, length > 0 && text.codeUnitAt(length - 1) & 0xfc00 == 0xd800 ? length - 1 : length);
}

/// `1,000`.
String groupedCount(int count) => count.toString().replaceAllMapped(RegExp(r'(?<=\d)(?=(\d{3})+$)'), (_) => ',');
