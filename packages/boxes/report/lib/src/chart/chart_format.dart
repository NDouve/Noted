// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show TextDirection;

import '../data/data_field.dart';
import '../data/data_value.dart';

/// The text of a value of [field], without its unit. The field is null for a
/// number of rows. It is never called with null.
typedef ValueFormat = String Function(Object? value, DataField? field);

/// The most characters of one text that the details show and assistive
/// technology reads.
const int longestText = 1000;

/// The default [ValueFormat]: `1,234.5` for numbers, else [valueText].
String chartValueText(Object? value, DataField? field) => value is double ? numberText(value) : valueText(value);

/// `1,234.5`, or `1.5e18` where the digits would say nothing.
String numberText(double value) {
  final size = value.abs();
  if (size == 0) return '0';
  if (size >= 1e15 || size < 1e-6) return _exponential(value, 4);
  final decimals = size >= 100 ? 2 : (size >= 1 ? 4 : 5 - _magnitude(size));
  return groupDigits(_trimmed(value.toStringAsFixed(decimals)));
}

/// The text of a tick of an axis that goes in steps of [step] up to [largest]:
/// `1.5M`, and as many decimals as the step needs. One that [isName] of a group,
/// such as a year, has all its digits and no commas.
String tickText(double value, double step, double largest, {bool isName = false}) {
  if (value == 0) return '0';
  if (largest >= 1e15 || step < 1e-6) {
    return _exponential(value, (_magnitude(value.abs()) - _magnitude(step) + 1).clamp(0, 15));
  }
  if (isName) return value.toStringAsFixed(_decimalsOf(step));
  for (final (size, sign) in const [(1e12, 'T'), (1e9, 'B'), (1e6, 'M'), (1e3, 'K')]) {
    if (largest < size || largest < 10000) continue;
    final decimals = _decimalsOf(step / size);
    if (decimals > 2) break;
    return '${_trimmed((value / size).toStringAsFixed(decimals))}$sign';
  }
  return groupDigits(value.toStringAsFixed(_decimalsOf(step)));
}

/// A part of a whole: `42%`, `4.2%`, `<0.1%`.
String shareText(double share) {
  final percent = share * 100;
  if (percent == 0) return '0%';
  if (percent < 0.1) return '<0.1%';
  if (percent < 9.95) return '${_trimmed(percent.toStringAsFixed(1))}%';
  return percent < 100 && percent >= 99.5 ? '>99%' : '${percent.round()}%';
}

String withUnit(String text, String? unit) => unit == null || unit.isEmpty
    ? text
    : unit == '%'
    ? '$text%'
    : '$text $unit';

/// [text] on one line, and no longer than [longestText].
String shortened(String text) {
  final cut = text.length <= longestText ? text : '${prefixOf(text, longestText)}…';
  return cut.replaceAll(_breaks, ' ');
}

/// The first [length] code units of [text], without half a character at the end.
String prefixOf(String text, int length) {
  if (text.length <= length) return text;
  final last = text.codeUnitAt(length - 1);
  return text.substring(0, last >= 0xD800 && last < 0xDC00 ? length - 1 : length);
}

/// The direction of the first letter that has one.
TextDirection directionOf(String text) {
  for (final rune in text.runes.take(200)) {
    if ((rune >= 0x590 && rune < 0x900) || (rune >= 0xFB1D && rune < 0xFE00) || (rune >= 0xFE70 && rune < 0xFEFF)) {
      return TextDirection.rtl;
    }
    if ((rune | 0x20) >= 0x61 && (rune | 0x20) <= 0x7A || rune >= 0xC0) return TextDirection.ltr;
  }
  return TextDirection.ltr;
}

/// Puts commas in the whole part of a number.
String groupDigits(String number) {
  final point = number.indexOf('.');
  final whole = point < 0 ? number : number.substring(0, point);
  return whole.replaceAllMapped(_thousands, (_) => ',') + (point < 0 ? '' : number.substring(point));
}

final RegExp _breaks = RegExp(r'[\r\n\t\u2028\u2029]+');
final RegExp _thousands = RegExp(r'\B(?=(\d{3})+$)');

/// The power of ten of the first digit.
int _magnitude(double size) => (math.log(size) / math.ln10 + 1e-12).floor();

String _exponential(double value, int digits) {
  final text = value.toStringAsExponential(digits), at = text.indexOf('e');
  return '${_trimmed(text.substring(0, at))}e${text.substring(at + 1).replaceFirst('+', '')}';
}

String _trimmed(String number) => number.contains('.') ? number.replaceFirst(RegExp(r'\.?0+$'), '') : number;

/// The decimals that write [step] exactly, 12 at most.
int _decimalsOf(double step) {
  var scaled = step;
  for (var decimals = 0; decimals < 12; decimals++) {
    if ((scaled - scaled.roundToDouble()).abs() < 1e-6 * scaled) return decimals;
    scaled *= 10;
  }
  return 12;
}
