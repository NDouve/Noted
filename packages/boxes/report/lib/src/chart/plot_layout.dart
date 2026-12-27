// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/painting.dart';

import '../data/chart_query.dart';
import 'axis_plot.dart';
import 'chart_data.dart';
import 'chart_format.dart';
import 'chart_labels.dart';
import 'chart_look.dart';

/// The drawing of a chart in one size, without its legend: where its values
/// and labels are.
abstract class PlotLayout {
  PlotLayout(this.data, this.size, this.look);

  factory PlotLayout.of(ChartData data, Size size, ChartLook look, ChartLabels labels) =>
      data.isRound ? RoundPlot(data, size, look, labels) : AxisPlot(data, size, look, labels);

  final ChartData data;
  final Size size;
  final ChartLook look;

  /// The labels as they are painted.
  final List<PlacedLabel> labels = [];

  void paint(Canvas canvas);

  /// The point at [at], or the nearest one where the pointer needn't be exact.
  int? hit(Offset at);

  /// What the details of a point are placed beside.
  Rect anchorOf(int point);

  /// The outline of a point that has the focus.
  Path ringOf(int point);

  /// The area of a category, for assistive technology.
  Rect areaOf(int category);

  /// What the outline of the focus goes round, clear of the labels.
  Rect get frame => (Offset.zero & size).deflate(1);

  void paintLabels(Canvas canvas) {
    for (final label in labels) {
      label.paint(canvas);
    }
  }
}

/// A label, level or turned: then it rises to its end at [at].
final class PlacedLabel {
  const PlacedLabel(this.painter, this.at, {this.isTurned = false});

  /// How much a turned label rises.
  static const double angle = math.pi / 4;

  final TextPainter painter;

  /// The top left corner, or the middle of the end of a turned label.
  final Offset at;
  final bool isTurned;

  Rect get rect => at & painter.size;

  void paint(Canvas canvas) {
    if (!isTurned) return painter.paint(canvas, at);
    canvas
      ..save()
      ..translate(at.dx, at.dy)
      ..rotate(-angle);
    painter.paint(canvas, Offset(-painter.width, -painter.height / 2));
    canvas.restore();
  }
}

/// A pie, or a donut with the sum in the middle.
final class RoundPlot extends PlotLayout {
  RoundPlot(super.data, super.size, super.look, ChartLabels texts) {
    final shares = [for (final point in data.points) data.shareOf(point)];
    _drawn = shares.where((share) => share > 0).length;
    final beside = 38 * look.scale;
    var radius = math.min(size.width / 2 - beside, size.height / 2 - look.line - 6);
    final hasShares = radius >= 44;
    if (!hasShares) radius = size.shortestSide / 2 - 4;
    _radius = radius = math.max(2, radius);
    center = size.center(Offset.zero);
    _hole = data.kind == ChartKind.donut ? radius * 0.62 : 0;

    var angle = -math.pi / 2;
    for (final share in shares) {
      _starts.add(angle);
      angle += share * 2 * math.pi;
      _sweeps.add(share * 2 * math.pi);
    }
    if (hasShares) {
      for (final (i, share) in shares.indexed) {
        if (share < 0.02) continue;
        final painter = texts.of(shareText(share), look), out = _direction(i);
        final middle = center + out * (radius + 6) + Offset(out.dx * painter.width / 2, out.dy * painter.height / 2);
        final label = PlacedLabel(painter, middle - Offset(painter.width / 2, painter.height / 2));
        if (labels.any((other) => other.rect.inflate(2).overlaps(label.rect))) continue;
        labels.add(label);
      }
    }
    if (_hole >= 28 && data.wholeText != null) {
      final room = _hole * 1.6;
      final sum = texts.of(
        data.wholeText!,
        look,
        style: look.small.copyWith(fontSize: _hole >= 44 ? 18 : 13, fontWeight: FontWeight.w600, color: look.text),
      );
      // Half a number is worse than none.
      final word = texts.of(data.wholeName, look);
      if (data.ofText case final ofText?) {
        // Without its name it would be taken for the total.
        final all = [word, sum, texts.of(ofText, look)];
        final lines = _fitsHole(all) ? all : all.sublist(0, 2);
        if (_fitsHole(lines)) {
          var top = center.dy - lines.fold(0.0, (sum, line) => sum + line.height) / 2;
          for (final line in lines) {
            labels.add(PlacedLabel(line, Offset(center.dx - line.width / 2, top)));
            top += line.height;
          }
        }
      } else if (sum.width <= room && sum.height <= _hole) {
        final hasWord = sum.height + word.height <= _hole * 1.2 && word.width <= room;
        final top = center.dy - (sum.height + (hasWord ? word.height : 0)) / 2;
        labels.add(PlacedLabel(sum, Offset(center.dx - sum.width / 2, top)));
        if (hasWord) labels.add(PlacedLabel(word, Offset(center.dx - word.width / 2, top + sum.height)));
      }
    }
  }

  late final Offset center;
  late final double _radius;
  late final double _hole;
  late final int _drawn;
  final List<double> _starts = [];
  final List<double> _sweeps = [];

  /// How many slices have an arc.
  int get drawnSlices => _drawn;

  /// Whether [lines], one under the other, have room in the middle.
  bool _fitsHole(List<TextPainter> lines) {
    final width = lines.fold(0.0, (most, line) => math.max(most, line.width));
    final height = lines.fold(0.0, (sum, line) => sum + line.height);
    return width * width + height * height <= 4 * _hole * _hole;
  }

  Offset _direction(int slice) => Offset.fromDirection(_starts[slice] + _sweeps[slice] / 2);

  Path _slice(int slice, [double grow = 0]) {
    final outer = Rect.fromCircle(center: center, radius: _radius + grow);
    final inner = Rect.fromCircle(center: center, radius: math.max(0, _hole - grow));
    final start = _starts[slice], sweep = _sweeps[slice];
    // An arc can't go all the way round.
    if (sweep > 2 * math.pi - 1e-4) {
      return Path()
        ..fillType = PathFillType.evenOdd
        ..addOval(outer)
        ..addOval(inner);
    }
    return Path()
      ..arcTo(outer, start, sweep, true)
      ..arcTo(inner, start + sweep, -sweep, false)
      ..close();
  }

  @override
  void paint(Canvas canvas) {
    final bounds = Rect.fromCircle(center: center, radius: _radius);
    for (var i = 0; i < _sweeps.length; i++) {
      if (_sweeps[i] <= 0) continue;
      paintFill(canvas, _slice(i), bounds, data.styleOf(data.points[i]), look);
    }
    if (_drawn > 1) {
      final gap = Paint()
        ..color = look.surface
        ..strokeWidth = 1.5;
      for (var i = 0; i < _sweeps.length; i++) {
        // A gap at each side would cover a thin slice.
        if (_sweeps[i] * _radius < 3) continue;
        final out = Offset.fromDirection(_starts[i]);
        canvas.drawLine(center + out * _hole, center + out * (_radius + 1), gap);
      }
    }
    paintLabels(canvas);
  }

  @override
  int? hit(Offset at) {
    final from = at - center;
    if (from.distance > _radius + 4 || from.distance < _hole - 4) return null;
    final angle = (from.direction + math.pi / 2) % (2 * math.pi) - math.pi / 2;
    for (var i = 0; i < _sweeps.length; i++) {
      if (_sweeps[i] > 0 && angle >= _starts[i] && angle <= _starts[i] + _sweeps[i]) return i;
    }
    return null;
  }

  @override
  Rect anchorOf(int point) => Rect.fromCircle(center: center + _direction(point) * ((_radius + _hole) / 2), radius: 4);

  @override
  Path ringOf(int point) => _sweeps[point] > 0
      ? _slice(point, 3)
      : (Path()..addOval(Rect.fromCircle(center: center + _direction(point) * _radius, radius: 5)));

  @override
  Rect areaOf(int category) => anchorOf(category).inflate(4);
}
