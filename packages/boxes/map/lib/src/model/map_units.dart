// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

const double metersPerFoot = 0.3048;
const double metersPerMile = 1609.344;
const double squareMetersPerHectare = 10000;
const double squareMetersPerAcre = 4046.8564224;

/// A unit's name and its size in meters or square meters.
typedef _Unit = ({String name, double size});

/// The units a map writes its lengths and areas in: small ones, and large ones
/// from 1 of them up. The name is the value in the data.
enum MapUnits {
  metric(
    (name: 'm', size: 1),
    (name: 'km', size: 1000),
    (name: 'm²', size: 1),
    (name: 'ha', size: squareMetersPerHectare),
  ),
  imperial(
    (name: 'ft', size: metersPerFoot),
    (name: 'mi', size: metersPerMile),
    (name: 'ft²', size: metersPerFoot * metersPerFoot),
    (name: 'acres', size: squareMetersPerAcre),
  );

  const MapUnits(this._short, this._long, this._smallArea, this._largeArea);

  final _Unit _short, _long, _smallArea, _largeArea;

  static MapUnits? tryParse(Object? json) => values.where((units) => units.name == json).firstOrNull;

  /// `45.72 m`, `1.25 km`, `150.0 ft` or `1,204 mi`; `?` when it is no finite
  /// number.
  String length(double meters) => _label(meters, _short, _long);

  /// `850.0 m²`, `2.50 ha` or `12.40 acres`.
  String area(double squareMeters) => _label(squareMeters, _smallArea, _largeArea);

  /// The longest round length that is at most [maxPixels] wide where a pixel is
  /// [metersPerPixel]. Null when there is no such scale.
  MapScaleBar? scaleBar(double metersPerPixel, double maxPixels) {
    final longest = metersPerPixel * maxPixels;
    if (!(longest > 0 && longest.isFinite && metersPerPixel > 0)) return null;
    final unit = longest < _long.size ? _short : _long;
    final count = longest / unit.size;
    if (count < 1e-6) return null;

    final power = math.pow(10, (math.log(count) / math.ln10).floor()).toDouble();
    // A whole power a hair above the count is still that power.
    final step = const [5.0, 2.0, 1.0].firstWhere((step) => step * power <= count * (1 + 1e-9), orElse: () => 0.5);
    final round = step * power;
    final meters = round * unit.size;
    final decimals = round >= 1 ? 0 : (-math.log(round) / math.ln10 - 1e-9).ceil();
    return (meters: meters, pixels: meters / metersPerPixel, label: '${_number(round, decimals)} ${unit.name}');
  }
}

/// A scale bar's length on the earth and on the screen.
typedef MapScaleBar = ({double meters, double pixels, String label});

String _label(double value, _Unit small, _Unit large) {
  if (!value.isFinite) return '?';
  final count = value / small.size;
  final written = _sensible(count);
  // Also when it is rounded up to 1 of the large unit.
  if (written.rounded.abs() < large.size / small.size) return '${written.text} ${small.name}';
  return '${_sensible(value / large.size).text} ${large.name}';
}

/// Two decimals below 100, one below 1,000, then none.
({double rounded, String text}) _sensible(double value) {
  for (final (decimals, below) in const [(2, 100.0), (1, 1000.0)]) {
    final rounded = _round(value, decimals);
    if (rounded.abs() < below) return (rounded: rounded, text: _number(value, decimals));
  }
  return (rounded: _round(value, 0), text: _number(value, 0));
}

/// Half away from zero. A half that a double holds a hair short of still counts
/// as one.
double _round(double value, int decimals) {
  if (value.abs() >= 1e15) return value;
  final factor = math.pow(10, decimals).toDouble();
  final scaled = value.abs() * factor;
  final rounded = (scaled + 1e-9 * (1 + scaled * 1e-6)).roundToDouble() / factor;
  return value < 0 && rounded != 0 ? -rounded : rounded;
}

/// With a comma between the thousands, as the app's other counts.
String _number(double value, int decimals) {
  final text = _round(value, decimals).toStringAsFixed(decimals);
  // Written with an exponent.
  if (text.contains('e')) return text;
  final point = text.indexOf('.');
  final whole = point < 0 ? text : text.substring(0, point);
  final grouped = whole.replaceAllMapped(RegExp(r'\d(?=(?:\d{3})+$)'), (match) => '${match[0]},');
  return point < 0 ? grouped : '$grouped${text.substring(point)}';
}
