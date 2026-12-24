// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../../plan_model.dart';
import '../model/plan_geometry.dart' show normalizeAngle;
import '../model/plan_units.dart' show fixed;
import 'plan_preview.dart' show degreesOf;

/// A number of an item that can be typed.
enum PlanNumber {
  angle,

  /// Of a symbol its center, of a wall its start.
  x(isPlace: true),
  y(isPlace: true),

  /// From the start of its wall to a door or a window.
  offset(isPlace: true),
  width,
  height;

  const PlanNumber({this.isPlace = false});

  /// It may be 0 or less, unlike a length.
  final bool isPlace;
}

/// A change to everything that is selected.
enum PlanChange { right, up, turn }

/// The [number] of [item], in meters or degrees; null when it has none.
double? numberOf(PlanItem? item, PlanNumber number) => switch ((item, number)) {
  (PlanWall(:final a, :final b), PlanNumber.angle) => normalizeAngle(degreesOf(a, b)),
  (PlanWall(:final a), PlanNumber.x) => a.x,
  (PlanWall(:final a), PlanNumber.y) => a.y,
  (PlanOpening(:final offset), PlanNumber.offset) => offset,
  (PlanOpening(:final width), PlanNumber.width) => width,
  (PlanSymbol(:final angle), PlanNumber.angle) => angle,
  (PlanSymbol(:final at) || PlanRoom(:final at) || PlanPin(:final at), PlanNumber.x) => at.x,
  (PlanSymbol(:final at) || PlanRoom(:final at) || PlanPin(:final at), PlanNumber.y) => at.y,
  (PlanSymbol(:final width), PlanNumber.width) => width,
  (PlanSymbol(:final height), PlanNumber.height) => height,
  _ => null,
};

/// A number of the tracing image that can be typed.
enum PlanImageNumber { x, y, angle, opacity }

/// An opacity from 0 to 1 as a label: `35 %`.
String opacityLabel(double opacity) => '${fixed(opacity * 100, 1).replaceFirst(RegExp(r'\.0$'), '')} %';

/// A typed percentage as an opacity; null when it isn't one.
double? parseOpacity(String text) {
  final percent = double.tryParse(text.trim().replaceFirst(RegExp(r'\s*%$'), ''));
  return percent == null || !percent.isFinite ? null : percent / 100;
}

/// [meters], which may be below 0, as a field shows it.
String editablePlace(double meters, PlanLabels labels) {
  final size = labels.editableLength(meters.abs());
  return meters < 0 && size != labels.editableLength(0) ? '-$size' : size;
}

/// Why a number with a comma wasn't taken: it may be a decimal or a thousands
/// separator.
const String commaMessage = 'Use a point for decimals, such as 9.5.';

/// Why a typed place wasn't taken.
const String placeMessage = 'Type a distance, such as 2.5 m, 0 or -1.2 m.';

final RegExp _zero = RegExp(
  '^(?:0+(?:\\.0*)?|\\.0+)\\s*(?:mm|cm|m|ft|in|\'|")?(?:\\s*0+(?:\\.0*)?\\s*(?:in|"))?\$',
  caseSensitive: false,
);

/// A typed distance in meters, which may be 0 or negative; null when it isn't
/// one.
double? parsePlace(String text, PlanUnits units) {
  var typed = text.trim();
  final isNegative = typed.startsWith('-') || typed.startsWith('\u2212');
  if (isNegative || typed.startsWith('+')) typed = typed.substring(1).trimLeft();
  if (_zero.hasMatch(typed)) return 0;
  final meters = parseLength(typed, units);
  return meters == null || !isNegative ? meters : -meters;
}
