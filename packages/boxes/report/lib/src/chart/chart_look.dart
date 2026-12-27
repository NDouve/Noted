// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

enum MarkerShape { circle, square, triangle, diamond, cross }

/// How the colors that come round again differ from the first ones.
enum SeriesPattern { solid, rising, falling, level, upright }

/// How a series is told apart: by color, by the shape of its markers and,
/// after five, by a dash or a hatch.
@immutable
final class SeriesStyle {
  const SeriesStyle(this.index);

  static const int colors = 5;

  final int index;

  int get color => index % colors;

  MarkerShape get marker => MarkerShape.values[(index + index ~/ colors) % MarkerShape.values.length];

  SeriesPattern get pattern => SeriesPattern.values[index ~/ colors % SeriesPattern.values.length];

  /// The lengths of dashes and the gaps between them; empty for a whole line.
  List<double> get dashes => switch (pattern) {
    SeriesPattern.solid => const [],
    SeriesPattern.rising => const [7, 4],
    SeriesPattern.falling => const [2, 4],
    SeriesPattern.level => const [10, 4, 2, 4],
    SeriesPattern.upright => const [16, 5],
  };
}

/// The colors and text styles of a chart, from the theme's tokens.
@immutable
final class ChartLook {
  const ChartLook({
    required this.surface,
    required this.text,
    required this.muted,
    required this.grid,
    required this.accent,
    required this.series,
    required this.small,
    required this.scaler,
  });

  factory ChartLook.of(BuildContext context) =>
      ChartLook.from(Theme.of(context), scaler: MediaQuery.textScalerOf(context));

  factory ChartLook.from(ThemeData theme, {TextScaler scaler = TextScaler.noScaling}) {
    final scheme = theme.colorScheme;
    final colors = theme.extension<NotedColors>() ?? NotedColors.forBrightness(theme.brightness);
    final typography = theme.extension<NotedTypography>() ?? NotedTypography.withColor(scheme.onSurface);
    return ChartLook(
      surface: scheme.surface,
      text: scheme.onSurface,
      muted: scheme.onSurfaceVariant,
      grid: scheme.outline,
      accent: scheme.primary,
      series: SeriesColors(
        colors.binderBlue,
        colors.binderOrange,
        colors.binderGreen,
        colors.binderPurple,
        colors.binderTeal,
      ),
      small: typography.small.copyWith(
        color: scheme.onSurfaceVariant,
        // What Material's text themes would add otherwise.
        letterSpacing: 0,
        decoration: TextDecoration.none,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
      scaler: scaler,
    );
  }

  final Color surface;
  final Color text;
  final Color muted;
  final Color grid;
  final Color accent;
  final SeriesColors series;

  /// Labels of axes and legends.
  final TextStyle small;
  final TextScaler scaler;

  /// How much larger than drawn the text is.
  double get scale => scaler.scale(12) / 12;

  /// The height of a line of [small].
  double get line => (16 * scale).ceilToDouble();

  Color colorOf(SeriesStyle style) => series[style.color];

  (Color, Color, Color, Color, Color, SeriesColors, TextStyle, TextScaler) get _all =>
      (surface, text, muted, grid, accent, series, small, scaler);

  @override
  bool operator ==(Object other) => other is ChartLook && other._all == _all;

  @override
  int get hashCode => _all.hashCode;
}

@immutable
final class SeriesColors {
  const SeriesColors(this._first, this._second, this._third, this._fourth, this._fifth);

  final Color _first;
  final Color _second;
  final Color _third;
  final Color _fourth;
  final Color _fifth;

  (Color, Color, Color, Color, Color) get _all => (_first, _second, _third, _fourth, _fifth);

  Color operator [](int index) => switch (index) {
    0 => _first,
    1 => _second,
    2 => _third,
    3 => _fourth,
    _ => _fifth,
  };

  @override
  bool operator ==(Object other) => other is SeriesColors && other._all == _all;

  @override
  int get hashCode => _all.hashCode;
}

/// Fills [path], which lies in [bounds], in the color and hatch of [style].
void paintFill(Canvas canvas, Path path, Rect bounds, SeriesStyle style, ChartLook look) {
  canvas.drawPath(path, Paint()..color = look.colorOf(style));
  if (style.pattern == SeriesPattern.solid || bounds.isEmpty) return;
  const gap = 6.0;
  final lines = Path();
  switch (style.pattern) {
    case SeriesPattern.solid:
      break;
    case SeriesPattern.rising || SeriesPattern.falling:
      final height = bounds.height, isRising = style.pattern == SeriesPattern.rising;
      for (var x = bounds.left - height; x < bounds.right; x += gap * math.sqrt2) {
        lines
          ..moveTo(x, isRising ? bounds.bottom : bounds.top)
          ..lineTo(x + height, isRising ? bounds.top : bounds.bottom);
      }
    case SeriesPattern.level:
      for (var y = bounds.top + gap / 2; y < bounds.bottom; y += gap) {
        lines
          ..moveTo(bounds.left, y)
          ..lineTo(bounds.right, y);
      }
    case SeriesPattern.upright:
      for (var x = bounds.left + gap / 2; x < bounds.right; x += gap) {
        lines
          ..moveTo(x, bounds.top)
          ..lineTo(x, bounds.bottom);
      }
  }
  canvas
    ..save()
    ..clipPath(path)
    ..drawPath(
      lines,
      Paint()
        ..color = look.surface
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    )
    ..restore();
}

/// The outline of a marker, about as large as a circle of [radius].
Path markerPath(MarkerShape shape, Offset center, double radius) {
  final path = Path();
  switch (shape) {
    case MarkerShape.circle:
      path.addOval(Rect.fromCircle(center: center, radius: radius));
    case MarkerShape.square:
      path.addRect(Rect.fromCircle(center: center, radius: radius * 0.9));
    case MarkerShape.triangle:
      final r = radius * 1.2;
      path.addPolygon([center + Offset(0, -r), center + Offset(r, r * 0.8), center + Offset(-r, r * 0.8)], true);
    case MarkerShape.diamond:
      final r = radius * 1.3;
      path.addPolygon([
        center + Offset(0, -r),
        center + Offset(r, 0),
        center + Offset(0, r),
        center + Offset(-r, 0),
      ], true);
    case MarkerShape.cross:
      final r = radius * 1.2, w = radius * 0.45;
      path
        ..addRect(Rect.fromCenter(center: center, width: 2 * r, height: 2 * w))
        ..addRect(Rect.fromCenter(center: center, width: 2 * w, height: 2 * r));
  }
  return path;
}

/// Strokes the lines through [runs] in the color and dashes of [style].
void paintLines(Canvas canvas, Iterable<List<Offset>> runs, SeriesStyle style, ChartLook look, {double width = 2}) {
  var path = Path();
  for (final run in runs) {
    path.addPolygon(run, false);
  }
  final dashes = style.dashes;
  if (dashes.isNotEmpty) path = _dashed(path, dashes);
  canvas.drawPath(
    path,
    Paint()
      ..color = look.colorOf(style)
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = dashes.isEmpty ? StrokeCap.round : StrokeCap.butt,
  );
}

Path _dashed(Path path, List<double> dashes) {
  final dashed = Path();
  for (final metric in path.computeMetrics()) {
    var at = 0.0;
    for (var i = 0; at < metric.length; i++) {
      final next = at + dashes[i % dashes.length];
      if (i.isEven) dashed.addPath(metric.extractPath(at, next), Offset.zero);
      at = next;
    }
  }
  return dashed;
}
