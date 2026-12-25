// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui';

import '../../plan_model.dart';

/// The lines of a symbol, in a square from -0.5 to 0.5 with y up. The outline
/// is drawn in the pattern of the symbol's layer, the details are solid.
final class SymbolShapeLines {
  const SymbolShapeLines(this.outline, this.details);

  final List<List<Offset>> outline;
  final List<List<Offset>> details;
}

SymbolShapeLines symbolLines(SymbolKind kind) => _lines[kind]!;

/// A pin of [height] with its point at [tip], on the screen.
(Path, {Offset head, double radius}) pinOutline(Offset tip, double height) {
  final radius = height * 0.34, head = tip - Offset(0, height - radius);
  // From where the sides touch the head, over its top.
  final path = Path()
    ..moveTo(tip.dx, tip.dy)
    ..arcTo(Rect.fromCircle(center: head, radius: radius), math.pi * 0.86, math.pi * 1.28, false)
    ..close();
  return (path, head: head, radius: radius);
}

final Map<SymbolKind, SymbolShapeLines> _lines = {
  // A round plate with two slots.
  SymbolKind.outlet: SymbolShapeLines(
    [_ellipse(0, 0, 0.5, 0.5)],
    [
      [const Offset(-0.16, -0.18), const Offset(-0.16, 0.18)],
      [const Offset(0.16, -0.18), const Offset(0.16, 0.18)],
    ],
  ),
  // A square plate with a lever on its pivot.
  SymbolKind.lightSwitch: SymbolShapeLines(
    [_box(-0.5, -0.5, 0.5, 0.5, 0.12)],
    [
      _ellipse(-0.14, -0.18, 0.1, 0.1),
      [const Offset(-0.07, -0.1), const Offset(0.28, 0.3)],
    ],
  ),
  // A lamp with rays.
  SymbolKind.light: SymbolShapeLines(
    [_ellipse(0, 0, 0.3, 0.3)],
    [
      for (var i = 0; i < 8; i++)
        [Offset.fromDirection(i * math.pi / 4, 0.38), Offset.fromDirection(i * math.pi / 4, 0.5)],
    ],
  ),
  // A basin with a drain, and a tap at its back.
  SymbolKind.sink: SymbolShapeLines(
    [_box(-0.5, -0.5, 0.5, 0.5, 0.1)],
    [
      _ellipse(0, -0.08, 0.36, 0.3),
      _ellipse(0, -0.08, 0.05, 0.05),
      [const Offset(0, 0.42), const Offset(0, 0.12)],
    ],
  ),
  // A cistern and a bowl.
  SymbolKind.toilet: SymbolShapeLines(
    [_box(-0.5, 0.24, 0.5, 0.5, 0.04), _ellipse(0, -0.14, 0.4, 0.36)],
    [_ellipse(0, -0.16, 0.24, 0.22)],
  ),
  // A top with its four legs.
  SymbolKind.table: SymbolShapeLines(
    [_box(-0.5, -0.5, 0.5, 0.5, 0.06)],
    [
      for (final x in const [-0.38, 0.38])
        for (final y in const [-0.38, 0.38]) _box(x - 0.04, y - 0.05, x + 0.04, y + 0.05, 0),
    ],
  ),
  // A seat and a back.
  SymbolKind.chair: SymbolShapeLines([_box(-0.4, -0.5, 0.4, 0.28, 0.1)], [_box(-0.5, 0.34, 0.5, 0.5, 0.06)]),
  // Two pillows and a turned blanket.
  SymbolKind.bed: SymbolShapeLines(
    [_box(-0.5, -0.5, 0.5, 0.5, 0.03)],
    [
      _box(-0.42, 0.28, -0.04, 0.44, 0.05),
      _box(0.04, 0.28, 0.42, 0.44, 0.05),
      [const Offset(-0.5, 0.18), const Offset(0.5, 0.18)],
      [const Offset(0.5, 0), const Offset(0.2, 0.18)],
    ],
  ),
  SymbolKind.rectangle: SymbolShapeLines([_box(-0.5, -0.5, 0.5, 0.5, 0)], const []),
};

List<Offset> _ellipse(double x, double y, double across, double up) => [
  for (var i = 0; i <= 24; i++) Offset(x + across * math.cos(i * math.pi / 12), y + up * math.sin(i * math.pi / 12)),
];

/// A closed rectangle whose corners are cut round by [corner].
List<Offset> _box(double left, double bottom, double right, double top, double corner) {
  if (corner == 0) {
    return [Offset(left, bottom), Offset(right, bottom), Offset(right, top), Offset(left, top), Offset(left, bottom)];
  }
  final points = [
    for (final (x, y, from) in [
      (right - corner, top - corner, 0),
      (left + corner, top - corner, 3),
      (left + corner, bottom + corner, 6),
      (right - corner, bottom + corner, 9),
    ])
      for (var i = from; i <= from + 3; i++)
        Offset(x + corner * math.cos(i * math.pi / 6), y + corner * math.sin(i * math.pi / 6)),
  ];
  return [...points, points.first];
}
