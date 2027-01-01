// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../../plan_model.dart' show PlanLayer;

/// How a line is broken, in logical pixels: on, off, on, off.
enum PlanPattern {
  solid([]),
  dashed([6, 4]),
  dashDot([9, 3, 1.5, 3]),
  dotted([1.5, 3]),

  /// Something that needs repair.
  problem([8, 5]);

  const PlanPattern(this.lengths);

  final List<double> lengths;

  /// How often a closed line has to hold the pattern for it to be made out.
  static const int least = 5;

  double get period => lengths.fold(0, (sum, length) => sum + length);

  /// Whether the pattern can be made out on a line of [length].
  bool readsOn(double length) => length >= least * period;

  /// A layer is told by its pattern, not by a color.
  static PlanPattern of(PlanLayer layer) => switch (layer) {
    PlanLayer.structure => solid,
    PlanLayer.electrical => dashed,
    PlanLayer.plumbing => dashDot,
    PlanLayer.furniture => dotted,
  };
}

@immutable
final class PlanPen {
  const PlanPen(this.color, this.width, [this.pattern = PlanPattern.solid, this.casing = 1.5]);

  final Color color;
  final double width;
  final PlanPattern pattern;

  /// How far its casing goes on each side, where lines have one.
  final double casing;
}

/// Collects the lines of a drawing and paints the ones of a color and width in
/// one go. Only what is in [view] is broken into dashes, so a line of any
/// length costs no more than the view is wide.
final class PlanStrokes {
  /// With a [casing] each line has one of that color under it, which has no
  /// pattern: over an image a line is told from what is behind it.
  PlanStrokes(Rect view, {this._casing}) : _view = view.inflate(24);

  /// The most dashes of one drawing. The lines after them are solid.
  static const int mostDashes = 100000;

  final Rect _view;
  final Map<(Color, double), List<double>> _lines = {};
  final Map<(Color, double), List<double>> _dots = {};
  int _dashes = 0;

  final Color? _casing;
  final Map<(Color, double), List<double>> _casedLines = {};
  final Map<(Color, double), List<double>> _casedDots = {};

  /// How many straight pieces were collected.
  int get pieces => _lines.values.fold(0, (sum, line) => sum + line.length ~/ 4);

  void line(Offset a, Offset b, PlanPen pen) => _line(a, b, pen, 0);

  /// A line through [points]; the pattern goes on round the corners.
  void path(List<Offset> points, PlanPen pen) {
    var run = 0.0;
    for (var i = 1; i < points.length; i++) {
      _line(points[i - 1], points[i], pen, run);
      run += (points[i] - points[i - 1]).distance;
    }
  }

  /// A round dot as wide as [pen].
  void dot(Offset at, PlanPen pen) {
    if (!_view.contains(at)) return;
    (_dots[(pen.color, pen.width)] ??= []).addAll([at.dx, at.dy]);
    if (_casing case final casing?) {
      (_casedDots[(casing, pen.width + 2 * pen.casing)] ??= []).addAll([at.dx, at.dy]);
    }
  }

  void _line(Offset a, Offset b, PlanPen pen, double run) {
    final part = clipSegment(a, b, _view);
    if (part == null) return;
    final line = _lines[(pen.color, pen.width)] ??= [];
    void add(double from, double to) {
      final start = Offset.lerp(a, b, from)!, end = Offset.lerp(a, b, to)!;
      line.addAll([start.dx, start.dy, end.dx, end.dy]);
    }

    final length = (b - a).distance;
    if (_casing case final casing? when length > 0) {
      // Round its ends too.
      final past = (b - a) * (pen.casing / length);
      final start = Offset.lerp(a, b, part.$1)! - past, end = Offset.lerp(a, b, part.$2)! + past;
      (_casedLines[(casing, pen.width + 2 * pen.casing)] ??= []).addAll([start.dx, start.dy, end.dx, end.dy]);
    }
    final lengths = pen.pattern.lengths;
    if (lengths.isEmpty || length == 0 || _dashes >= mostDashes) return add(part.$1, part.$2);
    final from = part.$1 * length, to = part.$2 * length;
    final period = lengths.reduce((a, b) => a + b);
    // The start of the period that is under way where the line comes into view.
    var at = ((run + from) / period).floorToDouble() * period - run;
    // The coordinates are finite, but a step can be lost in a large one.
    while (at < to && at + period > at) {
      var next = at;
      for (var i = 0; i < lengths.length; i++) {
        final end = next + lengths[i];
        if (i.isEven && end > from && next < to) {
          add(math.max(next, from) / length, math.min(end, to) / length);
          _dashes++;
        }
        next = end;
      }
      at = next;
    }
  }

  /// The casings of all the lines, which go under every line.
  void paintCasings(Canvas canvas) => _paint(canvas, _casedLines, _casedDots);

  void paint(Canvas canvas) => _paint(canvas, _lines, _dots);

  static void _paint(
    Canvas canvas,
    Map<(Color, double), List<double>> lines,
    Map<(Color, double), List<double>> dots,
  ) {
    void draw(PointMode mode, Map<(Color, double), List<double>> all, StrokeCap cap) {
      all.forEach((pen, points) {
        canvas.drawRawPoints(
          mode,
          Float32List.fromList(points),
          Paint()
            ..color = pen.$1
            ..strokeWidth = pen.$2
            ..strokeCap = cap,
        );
      });
    }

    draw(PointMode.lines, lines, StrokeCap.butt);
    draw(PointMode.points, dots, StrokeCap.round);
  }
}

/// The part of the segment from [a] to [b] inside [area], as shares of its
/// length, or null when it is outside.
(double, double)? clipSegment(Offset a, Offset b, Rect area) {
  var from = 0.0, to = 1.0;
  final along = b - a;
  for (final (step, room) in [
    (-along.dx, a.dx - area.left),
    (along.dx, area.right - a.dx),
    (-along.dy, a.dy - area.top),
    (along.dy, area.bottom - a.dy),
  ]) {
    if (step == 0) {
      if (room < 0) return null;
      continue;
    }
    final at = room / step;
    if (step < 0) {
      from = math.max(from, at);
    } else {
      to = math.min(to, at);
    }
    if (from > to) return null;
  }
  return (from, to);
}
