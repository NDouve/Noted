// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';

import '../../model_model.dart';

/// What the lines are drawn with, readable on a light and on a dark drawing.
typedef ModelInk = ({Color line, Color around, Color words, TextStyle text});

/// The length of [measurement] in the box's units.
String modelLength(ModelData data, ModelPoint a, ModelPoint b) => switch (data.fileUnit) {
  final unit? => data.units.length(modelDistance(a, b), unit),
  null => '?',
};

/// The measurements of [data] as [camera] sees them, over whatever covers them,
/// with the point that waits for its second and the one a click would take.
void paintModelMeasurements(
  Canvas canvas,
  ModelCamera camera,
  ModelData data,
  ModelInk ink, {
  ModelPoint? first,
  ModelHit? hover,
}) {
  Offset at(ModelPoint point) {
    final on = camera.toScreen(point);
    return Offset(on.x, on.y);
  }

  final around = Paint()
    ..color = ink.around
    ..strokeWidth = 5
    ..style = PaintingStyle.stroke;
  final line = Paint()
    ..color = ink.line
    ..strokeWidth = 2
    ..style = PaintingStyle.stroke;
  void end(Offset place) {
    canvas
      ..drawCircle(place, 5, Paint()..color = ink.around)
      ..drawCircle(place, 3, Paint()..color = ink.line);
  }

  void stroke(Offset a, Offset b) {
    canvas
      ..drawLine(a, b, around)
      ..drawLine(a, b, line);
  }

  for (final measurement in data.shownMeasurements) {
    final a = at(measurement.a), b = at(measurement.b);
    stroke(a, b);
    end(a);
    end(b);
    final words = TextPainter(
      text: TextSpan(
        text: modelLength(data, measurement.a, measurement.b),
        style: ink.text.copyWith(color: ink.words),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final middle = (a + b) / 2;
    final card = Rect.fromCenter(center: middle, width: words.width + 8, height: words.height + 4);
    canvas.drawRRect(RRect.fromRectAndRadius(card, const Radius.circular(4)), Paint()..color = ink.around);
    words
      ..paint(canvas, card.topLeft + const Offset(4, 2))
      ..dispose();
  }
  if (first != null) {
    if (hover != null) stroke(at(first), at(hover.point));
    end(at(first));
  }
  if (hover != null) {
    // A square at a corner, a ring anywhere else.
    final place = at(hover.point);
    for (final paint in [around, line]) {
      if (hover.vertex != null) {
        canvas.drawRect(Rect.fromCircle(center: place, radius: 6), paint);
      } else {
        canvas.drawCircle(place, 6, paint);
      }
    }
  }
}
