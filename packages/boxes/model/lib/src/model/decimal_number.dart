// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

/// The longest number that is read, in characters. The largest double takes 309
/// digits before its point.
const int _longest = 400;

/// 10 to the powers a double holds exactly.
final Float64List _tens = Float64List.fromList([for (var i = 0; i <= 22; i++) double.parse('1e$i')]);

/// The number written in [bytes] from [from] and before [to]: digits with an
/// optional sign, point and exponent. Null for anything else, and for a number
/// no double can hold. The result is the double nearest to what is written.
double? parseDecimal(Uint8List bytes, int from, int to) {
  if (to - from > _longest) return null;
  var i = from;
  var negative = false;
  if (i < to && (bytes[i] == 0x2B || bytes[i] == 0x2D)) negative = bytes[i++] == 0x2D;
  // The digits as one whole number, as long as it is sure to be exact.
  var digits = 0, whole = 0, power = 0;
  var exact = true;
  var point = false;
  for (; i < to; i++) {
    final c = bytes[i];
    if (c == 0x2E) {
      if (point) return null;
      point = true;
      continue;
    }
    if (c < 0x30 || c > 0x39) break;
    digits++;
    if (whole >= 100000000000000) {
      exact = false;
    } else {
      whole = whole * 10 + c - 0x30;
      if (point) power--;
    }
  }
  if (digits == 0) return null;
  if (i < to) {
    if (bytes[i] | 0x20 != 0x65) return null;
    i++;
    var below = false;
    if (i < to && (bytes[i] == 0x2B || bytes[i] == 0x2D)) below = bytes[i++] == 0x2D;
    if (i == to) return null;
    var exponent = 0;
    for (; i < to; i++) {
      final c = bytes[i];
      if (c < 0x30 || c > 0x39) return null;
      if (exponent < 100000) exponent = exponent * 10 + c - 0x30;
    }
    power += below ? -exponent : exponent;
  }
  // Two exact doubles and one operation give the nearest double.
  if (exact && power >= -22 && power <= 22) {
    final value = power < 0 ? whole / _tens[-power] : whole * _tens[power];
    return negative ? -value : value;
  }
  final value = double.tryParse(String.fromCharCodes(bytes, from, to));
  return value != null && value.isFinite ? value : null;
}

/// As [parseDecimal], for the value of an XML attribute, which may have white
/// space around it.
double? parseDecimalText(String text) {
  if (text.length > _longest) return null;
  final trimmed = _edge(text, 0) || _edge(text, text.length - 1) ? trimXmlSpace(text) : text;
  // Besides decimal numbers, `double` reads only NaN, Infinity and white space
  // around them.
  if (_edge(trimmed, 0) || _edge(trimmed, trimmed.length - 1)) return null;
  final value = double.tryParse(trimmed);
  return value != null && value.isFinite ? value : null;
}

/// Whether the character at [index] can't begin or end a number.
bool _edge(String text, int index) {
  if (index < 0 || index >= text.length) return true;
  final c = text.codeUnitAt(index);
  return c < 0x2B || c > 0x39;
}

/// A whole number of digits only, at most [most]; null for anything else.
int? parseWhole(String? text, int most) {
  if (text == null || text.length > _longest) return null;
  var value = 0, digits = 0;
  for (final c in trimXmlSpace(text).codeUnits) {
    if (c < 0x30 || c > 0x39) return null;
    value = value * 10 + c - 0x30;
    if (value > most) return null;
    digits++;
  }
  return digits == 0 ? null : value;
}

/// [text] without the four white space characters of XML around it.
String trimXmlSpace(String text) {
  var from = 0, to = text.length;
  while (from < to && isXmlSpace(text.codeUnitAt(from))) {
    from++;
  }
  while (to > from && isXmlSpace(text.codeUnitAt(to - 1))) {
    to--;
  }
  return from == 0 && to == text.length ? text : text.substring(from, to);
}

bool isXmlSpace(int c) => c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D;
