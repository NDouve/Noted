// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'text.dart';

final RegExp _decimal = RegExp(r'^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$');

/// The number [text] spells in invariant decimal or exponent form, ASCII
/// spaces around it ignored; null for any other text. It may be infinite.
double? parseDecimal(String text) {
  final trimmed = trimSpaces(text);
  return _decimal.hasMatch(trimmed) ? double.parse(trimmed) : null;
}

/// The shortest decimal that reads back as [value], without a trailing `.0`.
String shortestDecimal(double value) {
  if (value == value.truncateToDouble() && value.abs() < 1e21) return value.toStringAsFixed(0);
  return value.toString();
}

/// How a rounding treats what it cuts off.
enum Rounding {
  /// Ties away from zero.
  half,

  /// Always away from zero.
  up,

  /// Always toward zero.
  down,
}

/// The shortest decimal of a number's size, rounded: `digits` × 10^`exponent`.
/// Rounding the decimal, not the binary value, gives 1.01 for 1.005.
({String digits, int exponent}) roundedDecimal(double value, int places, Rounding rounding) {
  final parts = value.abs().toString().toLowerCase().split('e');
  final point = parts[0].split('.');
  final fraction = point.length > 1 ? point[1] : '';
  final digits = '${point[0]}$fraction';
  final exponent = (parts.length > 1 ? int.parse(parts[1]) : 0) - fraction.length;
  final keep = digits.length + exponent + places;
  if (-exponent <= places) return (digits: digits, exponent: exponent);
  final cut = digits.substring(keep < 0 ? 0 : keep);
  final kept = keep <= 0 ? '0' : digits.substring(0, keep);
  final away = switch (rounding) {
    Rounding.half => keep >= 0 && cut.codeUnitAt(0) >= 0x35,
    Rounding.up => cut.codeUnits.any((unit) => unit != 0x30),
    Rounding.down => false,
  };
  return (digits: away ? (BigInt.parse(kept) + BigInt.one).toString() : kept, exponent: -places);
}

/// [value] rounded to [places] decimals (negative for tens, hundreds and so
/// on). It may be infinite.
double roundTo(double value, int places, Rounding rounding) {
  final rounded = roundedDecimal(value, places, rounding);
  final size = double.parse('${rounded.digits}e${rounded.exponent}');
  return value < 0 ? -size : size;
}

/// [value] × 10^[shift] with exactly [places] decimals, ties away from zero.
String fixedDecimal(double value, int places, {int shift = 0}) {
  final rounded = roundedDecimal(value, places + shift, Rounding.half);
  // The rounded digits end at or before the last wanted decimal.
  final digits = (rounded.digits + '0' * (rounded.exponent + shift + places)).replaceFirst(RegExp('^0+'), '');
  final padded = digits.padLeft(places + 1, '0');
  final whole = padded.substring(0, padded.length - places);
  final sign = value < 0 && digits.isNotEmpty ? '-' : '';
  return places == 0 ? '$sign$whole' : '$sign$whole.${padded.substring(padded.length - places)}';
}
