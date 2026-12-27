// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import '../engine/value.dart';
import 'json_value.dart';

/// Whether [result] is what the imported file showed for a formula: a
/// [CellValue], or the code of an error Noted doesn't have.
///
/// [dateOffset] is how many days the file's serial numbers are behind the 1900
/// system's.
bool isShownResult(CellValue result, Object shown, {int dateOffset = 0}) => switch ((result, shown)) {
  // A date has whole seconds, a serial number in a file doesn't.
  (DateValue(:final serial), DateValue(serial: final other)) => _sameSecond(serial, other),
  (NumberValue(:final value), DateValue(:final serial)) => _sameSecond(value, serial),
  (DateValue(:final serial), NumberValue(:final value)) => _sameSecond(serial, value + dateOffset),
  (NumberValue(:final value), NumberValue(value: final other)) => _sameNumber(value, other),
  _ => result == shown,
};

bool _sameSecond(double a, double b) => (a - b).abs() * 86400 < 0.51;

/// How far from 0 a result may be when the other one is 0. Excel makes 0 of a
/// sum whose parts cancel but for the last bits (`0.1+0.2-0.3`); the engine
/// keeps the rest, and relative to 0 no rest is small.
const double _nearZero = 1e-11;

/// Whether two numbers are the same to the 15 significant digits Excel has:
/// they differ by at most half of the last one.
bool _sameNumber(double a, double b) {
  if (a == b) return true;
  final difference = (a - b).abs();
  if (a == 0 || b == 0) return difference <= _nearZero;
  final exponent = math.max(a.abs(), b.abs()).toStringAsExponential().split('e').last;
  return difference <= double.parse('5e${int.parse(exponent) - 15}');
}

/// The most characters of a text in [shownText].
const int _shownLength = 30;

/// What the file showed, for a line of the report: a text in quotes, on one
/// line and cut, and a number with Excel's 15 digits.
String shownText(Object shown) => switch (shown) {
  TextValue(:final value) => '"${_oneLine(value)}"',
  NumberValue(:final value) => NumberValue(double.parse(value.toStringAsPrecision(15))).text,
  CellValue(:final text) => text,
  _ => _oneLine('$shown'),
};

String _oneLine(String text) {
  final cut = cutText(text, _shownLength);
  return '${cut.replaceAll(RegExp(r'\s+'), ' ')}${cut.length < text.length ? '…' : ''}';
}
