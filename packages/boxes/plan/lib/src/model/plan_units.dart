// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'plan_geometry.dart';
import 'plan_limits.dart';

enum PlanUnits {
  metric,
  imperial;

  static PlanUnits? tryParse(Object? json) => values.where((units) => units.name == json).firstOrNull;

  /// One cell of the snapping grid, in meters: 10 cm or 6 in.
  double get grid => this == metric ? 0.1 : 6 * metersPerInch;
}

const double metersPerFoot = 0.3048;
const double metersPerInch = 0.0254;

const String _quantity = r'(\d+\s+\d+/\d+|\d+/\d+|\d+(?:\.\d*)?|\.\d+)';
final RegExp _oneUnit = RegExp('^$_quantity\\s*(mm|cm|m|ft|in|\'|")?\$', caseSensitive: false);
final RegExp _feetAndInches = RegExp('^(\\d+)\\s*(?:ft|\')\\s*$_quantity\\s*(?:in|")\$', caseSensitive: false);

/// A typed length in meters, or null when it isn't one above 0. Without a unit
/// it is in m or ft, by [units].
double? parseLength(String text, PlanUnits units) {
  // Tablet keyboards turn the quotes.
  final typed = text.trim().replaceAll(RegExp('[\u2019\u2032]'), '\'').replaceAll(RegExp('[\u201d\u2033]'), '"');
  if (typed.length > 60) return null;
  double? meters;
  if (_oneUnit.firstMatch(typed) case final match?) {
    final amount = _amount(match[1]!);
    if (amount == null) return null;
    meters = switch (match[2]?.toLowerCase()) {
      'm' => amount,
      'cm' => amount / 100,
      'mm' => amount / 1000,
      'ft' || '\'' => amount * metersPerFoot,
      'in' || '"' => amount * metersPerInch,
      _ => units == PlanUnits.metric ? amount : amount * metersPerFoot,
    };
  } else if (_feetAndInches.firstMatch(typed) case final match?) {
    final inches = _amount(match[2]!);
    if (inches == null) return null;
    meters = double.parse(match[1]!) * metersPerFoot + inches * metersPerInch;
  }
  return meters != null && meters.isFinite && meters > 0 ? meters : null;
}

/// `2`, `2.5`, `1/2` or `2 1/2`.
double? _amount(String text) {
  final parts = text.split(RegExp(r'\s+'));
  final fraction = parts.last.split('/');
  if (fraction.length == 1) return double.parse(text);
  final below = double.parse(fraction[1]);
  if (below == 0) return null;
  return (parts.length == 2 ? double.parse(parts[0]) : 0) + double.parse(fraction[0]) / below;
}

/// A typed angle in degrees, or null when it isn't a finite number.
double? parseAngle(String text) {
  final typed = text.trim();
  if (typed.length > 60) return null;
  final match = RegExp(r'^([+-]?(?:\d+(?:\.\d*)?|\.\d+))\s*°?$').firstMatch(typed);
  final degrees = match == null ? null : double.parse(match[1]!);
  return degrees != null && degrees.isFinite ? degrees : null;
}

/// How a plan writes its lengths and areas.
final class PlanLabels {
  const PlanLabels({this.units = PlanUnits.metric, this.decimals = 2, this.feetInches = false, this.scaled = true});

  final PlanUnits units;

  final int decimals;

  /// Lengths in feet and inches, to the nearest 1/16 in, on an imperial plan.
  final bool feetInches;

  /// Without a scale a number has no unit.
  final bool scaled;

  /// `4.00 m`, `13.12 ft`, `13' 1 1/2"`, or `4.00` without a scale.
  String length(double meters) {
    if (units == PlanUnits.metric) return _number(meters, 'm');
    if (_isFeetInches) return _feetInches(meters, 16);
    return _number(meters / metersPerFoot, 'ft');
  }

  /// [length] for a field, where it can be typed again, so a typed length never
  /// shows as another: feet and inches to the nearest 1/64 in, and more than the
  /// chosen decimals, up to [PlanLimits.decimals], until they say the length.
  String editableLength(double meters) {
    if (_isFeetInches) return _feetInches(meters, 64);
    final (unit, name) = units == PlanUnits.metric ? (1.0, 'm') : (metersPerFoot, 'ft');
    // A file can hold a length that is no finite number of feet.
    if (!(meters / unit).isFinite) return length(meters);
    var places = decimals;
    // Rounded ends make a slanted wall a hair longer or shorter than it was
    // typed: nearer than touching is the same length.
    while (places < PlanLimits.decimals &&
        !((double.parse(fixed(meters / unit, places)) * unit - meters).abs() <= touchDistance)) {
      places++;
    }
    return _number(meters / unit, name, places);
  }

  bool get _isFeetInches => units == PlanUnits.imperial && feetInches && scaled;

  /// `12.00 m²`.
  String area(double squareMeters) => units == PlanUnits.metric
      ? _number(squareMeters, 'm²')
      : _number(squareMeters / (metersPerFoot * metersPerFoot), 'ft²');

  String _number(double value, String unit, [int? places]) {
    final number = fixed(value, places ?? decimals);
    return scaled ? '$number $unit' : number;
  }

  /// To the nearest of [parts] in an inch, in the fewest that say it.
  static String _feetInches(double meters, int parts) {
    final count = _roundHalfUp(meters / metersPerInch * parts);
    // A file can hold any length, and past this a double holds no inches.
    if (!(count.abs() < 1e15)) return '${fixed(meters / metersPerFoot, 0)}\'';
    final whole = count ~/ parts, rest = (count % parts).toInt();
    final feet = whole ~/ 12, inches = whole % 12;
    if (rest == 0) return '$feet\' $inches"';
    final common = rest.gcd(parts);
    final fraction = '${rest ~/ common}/${parts ~/ common}';
    return inches == 0 ? '$feet\' $fraction"' : '$feet\' $inches $fraction"';
  }
}

/// `30.0°`.
String angleLabel(double degrees) => '${fixed(degrees, 1)}°';

/// [value] with [decimals], half away from zero; `?` when it is no finite
/// number.
String fixed(double value, int decimals) {
  if (!value.isFinite) return '?';
  // Written with an exponent, and too large to round.
  if (value.abs() >= 1e21) return value.toStringAsFixed(decimals);
  final factor = math.pow(10, decimals).toDouble();
  final rounded = _roundHalfUp(value.abs() * factor) / factor;
  return (value < 0 && rounded != 0 ? -rounded : rounded).toStringAsFixed(decimals);
}

/// Rounds a number of 0 or more. A half that a double holds a hair short of
/// still counts as one.
double _roundHalfUp(double value) => (value + 1e-9 * (1 + value * 1e-6)).roundToDouble();
