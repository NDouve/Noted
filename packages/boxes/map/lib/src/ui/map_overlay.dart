// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What is over the drawing: the measurement, the mark in the middle, the
/// scale bar.
library;

import 'package:flutter/material.dart';

import '../../map_model.dart';
import 'map_active.dart';
import 'map_painting.dart';

/// Paints the measurement of [map] and the keyboard's mark in the middle.
class MapOverlayPainter extends CustomPainter {
  MapOverlayPainter(this.map, this.camera, this.look)
    : measure = map.measure,
      super(repaint: Listenable.merge([map.pointer, map.crosshair]));

  final ActiveMap map;
  final MapCamera camera;
  final MapLook look;
  final Object? measure;

  @override
  void paint(Canvas canvas, Size size) {
    final halo = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = look.halo;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = look.text;
    canvas
      ..save()
      ..clipRect(Offset.zero & size);
    _paintMeasure(canvas, halo, line);
    if (map.crosshair.value) {
      final middle = size.center(Offset.zero);
      for (final paint in [halo, line]) {
        canvas
          ..drawLine(middle - const Offset(12, 0), middle + const Offset(12, 0), paint)
          ..drawLine(middle - const Offset(0, 12), middle + const Offset(0, 12), paint);
      }
    }
    canvas.restore();
  }

  void _paintMeasure(Canvas canvas, Paint halo, Paint line) {
    final measure = map.measure;
    if (measure == null || measure.points.isEmpty) return;
    final points = [
      for (final point in measure.points)
        switch (camera.toScreen(point.longitude, point.latitude)) {
          (:final x, :final y) => Offset(x, y),
        },
    ];
    final next = measure.isFinished ? null : map.pointer.value;
    final path = Path()..addPolygon([...points, ?next], measure.isArea);
    if (measure.isArea) canvas.drawPath(path, Paint()..color = look.selection.withValues(alpha: 0.2));
    canvas
      ..drawPath(path, halo)
      ..drawPath(path, line);
    for (final point in points) {
      canvas
        ..drawCircle(point, 4, halo)
        ..drawCircle(point, 4, line);
    }
  }

  @override
  bool shouldRepaint(MapOverlayPainter oldDelegate) =>
      !identical(oldDelegate.map, map) ||
      oldDelegate.camera != camera ||
      oldDelegate.look != look ||
      !identical(oldDelegate.measure, measure);
}

/// The scale bar, in the map's units.
class MapScaleBarView extends StatelessWidget {
  const MapScaleBarView({super.key, required this.bar, required this.look, required this.style});

  final MapScaleBar bar;
  final MapLook look;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Scale bar: ${bar.label}',
    excludeSemantics: true,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          bar.label,
          style: style.copyWith(color: look.text, shadows: mapHalo(look)),
        ),
        Container(
          width: bar.pixels,
          height: 6,
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(color: look.text, width: 2),
              right: BorderSide(color: look.text, width: 2),
              bottom: BorderSide(color: look.text, width: 2),
            ),
            boxShadow: [BoxShadow(color: look.halo.withValues(alpha: 0.4), blurRadius: 2)],
          ),
        ),
      ],
    ),
  );
}

/// The edge that keeps words readable over lines and pictures.
List<Shadow> mapHalo(MapLook look) => [
  for (final offset in const [Offset(1, 1), Offset(-1, -1), Offset(1, -1), Offset(-1, 1)])
    Shadow(color: look.halo, offset: offset, blurRadius: 2),
];
