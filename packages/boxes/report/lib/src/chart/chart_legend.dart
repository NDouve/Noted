// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show BoxScrollScope;

import '../data/chart_query.dart';
import 'chart_data.dart';
import 'chart_format.dart';
import 'chart_labels.dart';
import 'chart_look.dart';

/// Where the legend of a chart goes, and how much room it takes.
final class LegendPlan {
  const LegendPlan._(this.size, this.isBeside, this.columns, this.rows, this.rowHeight, {this.line});

  /// The space between the legend and the plot.
  static const double gap = 12;

  /// The least height that a legend of one line leaves between the axes, or a
  /// third of the chart where that is less.
  static const double leastPlot = 100;

  /// The names that are measured for the width of the columns: the first ones,
  /// which show before anything is scrolled.
  static const int _measured = 24;

  /// Null when the chart has no use for a legend, or no room.
  static LegendPlan? of(ChartData data, Size area, ChartLook look, ChartLabels labels) {
    if (!data.needsLegend) return null;
    final s = look.scale, count = legendLength(data), rowHeight = look.line + 4;
    final extra = (data.isRound ? 52 * s : 0) + swatchWidth + 6 + 14;
    var widest = 0.0;
    for (var i = 0; i < math.min(count, _measured); i++) {
      widest = math.max(widest, labels.of(legendName(data, i), look).width);
    }
    final cell = (widest + extra).ceilToDouble();
    final beside = math.min(cell, math.min(240 * s, area.width * 0.36));
    final plot = data.isRound ? 120.0 : 260.0;
    if (area.width - beside - gap >= plot * s &&
        beside >= 72 * s &&
        area.width > area.height * (data.isRound ? 1.15 : 1.6)) {
      final most = area.height ~/ rowHeight;
      if (most < 1) return null;
      return LegendPlan._(Size(beside, area.height), true, 1, math.min(most, count), rowHeight);
    }
    if (area.height < 150 * s || area.width < 140 * s) return _inLine(data, area, look, labels, rowHeight);
    final columns = math.max(1, area.width ~/ math.min(cell, math.min(220 * s, area.width)));
    final rows = (count / columns).ceil(), most = math.max(1, area.height * 0.3 ~/ rowHeight);
    // Half a row shows that there is more.
    final height = rows <= most ? rows * rowHeight : (most - 0.5) * rowHeight;
    return LegendPlan._(Size(area.width, height), false, columns, math.min(rows, most), rowHeight);
  }

  /// One line below, which scrolls sideways. A plot this low has no titles.
  static LegendPlan? _inLine(ChartData data, Size area, ChartLook look, ChartLabels labels, double rowHeight) {
    final axis = data.isRound ? 0 : 1.5 * look.line + 8, plot = area.height - rowHeight - gap - axis;
    if (plot < math.min(leastPlot, area.height / 3) || area.width < 72 * look.scale) return null;
    final count = legendLength(data), most = 160 * look.scale;
    final share = data.isRound ? 52 * look.scale : 0;
    // How many show before anything is scrolled, and whether that is all.
    final more = labels.of('+${groupDigits('$count')} more', look).width;
    var used = 0.0, shown = 0, fits = true;
    for (var i = 0; i < count; i++) {
      final cell = math.min(labels.of(legendName(data, i), look).width, most) + share + swatchWidth + 6 + 14;
      if (used + cell > area.width) {
        fits = false;
        break;
      }
      used += cell;
      if (used + more <= area.width) shown = i + 1;
    }
    return LegendPlan._(
      Size(area.width, rowHeight),
      false,
      count,
      1,
      rowHeight,
      line: (shown: fits ? count : shown, widest: most),
    );
  }

  final Size size;
  final bool isBeside;

  /// There when the names are in one line: how many a picture has room for, and
  /// how wide a name gets.
  final ({int shown, double widest})? line;
  final int columns;

  /// The whole rows there is room for.
  final int rows;
  final double rowHeight;
}

const double swatchWidth = 16;

int legendLength(ChartData data) => data.isRound ? data.categories.length : data.series.length;

String legendName(ChartData data, int index) => data.isRound ? data.categoryText(index) : data.series[index].name;

/// The names of the series with their colors and markers; in a pie, of the
/// slices with their shares.
class ChartLegend extends StatelessWidget {
  const ChartLegend(this.data, {super.key, required this.plan, required this.look, this.offscreen = false});

  final ChartData data;
  final LegendPlan plan;
  final ChartLook look;
  final bool offscreen;

  @override
  Widget build(BuildContext context) {
    if (plan.line case final line?) return _inLine(context, line.shown, line.widest);
    final count = legendLength(data), rows = (count / plan.columns).ceil();
    final fits = rows * plan.rowHeight <= plan.size.height + 0.5;
    final shownRows = offscreen ? math.min(rows, math.max(1, plan.size.height ~/ plan.rowHeight)) : rows;
    // What a picture has no room for is counted in the last place.
    final left = shownRows < rows ? count - (shownRows * plan.columns - 1) : 0;
    final list = ListView.builder(
      padding: EdgeInsets.zero,
      itemExtent: plan.rowHeight,
      itemCount: shownRows,
      physics: offscreen || fits ? const NeverScrollableScrollPhysics() : null,
      itemBuilder: (context, row) => Row(
        children: [
          for (var column = 0; column < plan.columns; column++)
            Expanded(child: _entry(row * plan.columns + column, count, count - left)),
        ],
      ),
    );
    return ExcludeSemantics(
      child: SizedBox.fromSize(
        size: plan.size,
        child: Align(
          alignment: plan.isBeside ? Alignment.centerLeft : Alignment.topLeft,
          child: SizedBox(
            height: math.min(plan.size.height, shownRows * plan.rowHeight),
            child: BoxScrollScope(child: list),
          ),
        ),
      ),
    );
  }

  Widget _inLine(BuildContext context, int shown, double widest) {
    final count = legendLength(data), fits = shown == count;
    final list = ListView.builder(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.zero,
      itemCount: offscreen && !fits ? shown + 1 : count,
      physics: offscreen || fits ? const NeverScrollableScrollPhysics() : null,
      itemBuilder: (context, index) => Center(
        child: ConstrainedBox(
          // A name is cut, not its share.
          constraints: BoxConstraints(maxWidth: widest + (data.isRound ? 52 * look.scale : 0) + swatchWidth + 6 + 14),
          child: _entry(index, count, offscreen ? shown : count),
        ),
      ),
    );
    return ExcludeSemantics(
      child: SizedBox.fromSize(
        size: plan.size,
        child: BoxScrollScope(
          child: Builder(
            builder: (context) => ScrollConfiguration(
              // A mouse has no wheel that goes sideways.
              behavior: ScrollConfiguration.of(
                context,
              ).copyWith(dragDevices: PointerDeviceKind.values.toSet(), scrollbars: false),
              child: list,
            ),
          ),
        ),
      ),
    );
  }

  Widget _entry(int index, int count, int shown) {
    if (index >= count || index > shown) return const SizedBox();
    if (index == shown) {
      return Text('+${groupDigits('${count - shown}')} more', style: look.small, maxLines: 1, softWrap: false);
    }
    final name = shortened(legendName(data, index));
    final point = data.isRound ? data.points[index] : null;
    return Padding(
      padding: const EdgeInsets.only(right: 14),
      child: Row(
        mainAxisSize: plan.line == null ? MainAxisSize.max : MainAxisSize.min,
        children: [
          SeriesSwatch(
            data.isRound ? data.styleOf(point!) : data.series[index].style,
            look: look,
            isLine: data.kind == ChartKind.line || data.kind == ChartKind.area,
            isPoint: data.kind == ChartKind.scatter,
          ),
          const SizedBox(width: 6),
          Flexible(
            fit: data.isRound && plan.isBeside ? FlexFit.tight : FlexFit.loose,
            child: Text(
              name,
              style: look.small.copyWith(color: look.text),
              textDirection: directionOf(name),
              textAlign: TextAlign.left,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (point != null) ...[
            const SizedBox(width: 6),
            Text(point.value == null ? '—' : shareText(data.shareOf(point)), style: look.small, maxLines: 1),
          ],
        ],
      ),
    );
  }
}

/// The sign of a series: a filled square, a line with its marker, or a marker.
class SeriesSwatch extends StatelessWidget {
  const SeriesSwatch(this.style, {super.key, required this.look, this.isLine = false, this.isPoint = false});

  final SeriesStyle style;
  final ChartLook look;
  final bool isLine;
  final bool isPoint;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: const Size(swatchWidth, 12), painter: _SwatchPainter(style, look, isLine, isPoint));
}

final class _SwatchPainter extends CustomPainter {
  const _SwatchPainter(this.style, this.look, this.isLine, this.isPoint);

  final SeriesStyle style;
  final ChartLook look;
  final bool isLine;
  final bool isPoint;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    if (isLine) {
      paintLines(
        canvas,
        [
          [Offset(0, center.dy), Offset(size.width, center.dy)],
        ],
        style,
        look,
      );
    }
    if (isLine || isPoint) {
      final path = markerPath(style.marker, center, isLine ? 3.5 : 4.5);
      if (isLine) {
        canvas.drawPath(
          path,
          Paint()
            ..color = look.surface
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }
      canvas.drawPath(path, Paint()..color = look.colorOf(style));
      return;
    }
    final box = Rect.fromLTWH(2, 0, 12, 12).intersect(Offset.zero & size);
    paintFill(canvas, Path()..addRRect(RRect.fromRectAndRadius(box, const Radius.circular(2))), box, style, look);
  }

  @override
  bool shouldRepaint(_SwatchPainter oldDelegate) =>
      oldDelegate.style.index != style.index || oldDelegate.look != look || oldDelegate.isLine != isLine;
}
