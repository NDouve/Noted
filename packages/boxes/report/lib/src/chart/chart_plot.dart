// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsProperties;
import 'package:flutter/services.dart';

import '../data/chart_query.dart';
import 'chart_card.dart';
import 'chart_data.dart';
import 'chart_format.dart';
import 'chart_labels.dart';
import 'chart_legend.dart';
import 'chart_look.dart';
import 'plot_layout.dart';

/// A chart that has marks, with its legend, its details and its keyboard.
class ChartPlot extends StatefulWidget {
  const ChartPlot(this.data, {super.key, this.offscreen = false});

  final ChartData data;

  /// Whether it is drawn for a picture, which has no pointer and no focus.
  final bool offscreen;

  @override
  State<ChartPlot> createState() => ChartPlotState();
}

/// The chart in one size.
typedef _Arrangement = ({ChartData data, ChartLook look, Size size, LegendPlan? legend, PlotLayout plot});

class ChartPlotState extends State<ChartPlot> {
  final ChartLabels _labels = ChartLabels();
  final FocusNode _focus = FocusNode(debugLabel: 'Chart');
  _Arrangement? _arrangement;

  /// The point under the pointer, and the one picked by a tap or the keyboard.
  int? _hovered;
  int? _picked;

  /// The point whose details are shown.
  final ValueNotifier<int?> shown = ValueNotifier(null);

  /// The drawing as it is, for the tests.
  @visibleForTesting
  PlotLayout get plot => _arrangement!.plot;

  @override
  void didUpdateWidget(ChartPlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.data, widget.data)) return;
    // A number of the result before mustn't stay.
    _hovered = _picked = null;
    shown.value = null;
  }

  @override
  void dispose() {
    _labels.dispose();
    _focus.dispose();
    shown.dispose();
    super.dispose();
  }

  void _show({int? hovered, int? picked}) {
    _hovered = hovered;
    _picked = picked;
    shown.value = hovered ?? picked;
  }

  _Arrangement _arrange(Size size, ChartLook look) {
    final before = _arrangement, data = widget.data;
    if (before != null && identical(before.data, data) && before.size == size && before.look == look) return before;
    _labels.begin();
    final legend = LegendPlan.of(data, size, look, _labels);
    final area = legend == null
        ? size
        : legend.isBeside
        ? Size(size.width - legend.size.width - LegendPlan.gap, size.height)
        : Size(size.width, size.height - legend.size.height - LegendPlan.gap);
    final plot = PlotLayout.of(data, area, look, _labels);
    _labels.end();
    return _arrangement = (data: data, look: look, size: size, legend: legend, plot: plot);
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (shown.value == null) return KeyEventResult.ignored;
      _show();
      return KeyEventResult.handled;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed || keys.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final isBar = widget.data.kind == ChartKind.bar;
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => isBar ? ChartStep.previousSeries : ChartStep.previousCategory,
      LogicalKeyboardKey.arrowRight => isBar ? ChartStep.nextSeries : ChartStep.nextCategory,
      LogicalKeyboardKey.arrowUp => isBar ? ChartStep.previousCategory : ChartStep.previousSeries,
      LogicalKeyboardKey.arrowDown => isBar ? ChartStep.nextCategory : ChartStep.nextSeries,
      LogicalKeyboardKey.home => ChartStep.first,
      LogicalKeyboardKey.end => ChartStep.last,
      _ => null,
    };
    if (step == null || widget.data.points.isEmpty) return KeyEventResult.ignored;
    _show(picked: widget.data.step(shown.value, step));
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final look = ChartLook.of(context);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final size = constraints.biggest;
                if (size.isEmpty) return const SizedBox();
                final (:data, look: _, size: _, :legend, :plot) = _arrange(size, look);
                final drawing = SizedBox.fromSize(size: plot.size, child: _drawing(plot, look));
                if (legend == null) return drawing;
                final names = ChartLegend(data, plan: legend, look: look, offscreen: widget.offscreen);
                return legend.isBeside
                    ? Row(
                        children: [
                          drawing,
                          const SizedBox(width: LegendPlan.gap),
                          names,
                        ],
                      )
                    : Column(
                        children: [
                          drawing,
                          const SizedBox(height: LegendPlan.gap),
                          names,
                        ],
                      );
              },
            ),
          ),
          if (widget.data.cutLine case final line?) CutLine(line),
        ],
      ),
    );
  }

  Widget _drawing(PlotLayout plot, ChartLook look) {
    final picture = RepaintBoundary(
      child: CustomPaint(size: plot.size, painter: PlotPainter(plot)),
    );
    if (widget.offscreen) return Semantics(container: true, label: plot.data.summary, child: picture);
    return ChartCardHost<int>(
      shown: shown,
      details: plot.data.detailsOf,
      anchor: plot.anchorOf,
      isLine: plot.data.kind == ChartKind.line || plot.data.kind == ChartKind.area,
      child: Focus(
        focusNode: _focus,
        includeSemantics: false,
        onKeyEvent: _key,
        onFocusChange: (hasFocus) {
          if (!hasFocus) _show(hovered: _hovered);
        },
        child: TapRegion(
          onTapOutside: (_) => _show(hovered: _hovered),
          child: MouseRegion(
            onHover: (event) => _show(hovered: plot.hit(event.localPosition), picked: _picked),
            onExit: (_) => _show(picked: _picked),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTapUp: (details) {
                _focus.requestFocus();
                _show(picked: plot.hit(details.localPosition));
              },
              child: ListenableBuilder(
                listenable: Listenable.merge([shown, _focus]),
                builder: (context, child) => Semantics(
                  container: true,
                  explicitChildNodes: true,
                  focusable: true,
                  focused: _focus.hasFocus,
                  onFocus: _focus.requestFocus,
                  label: plot.data.summary,
                  value: shown.value == null ? null : plot.data.detailsOf(shown.value!).spoken,
                  liveRegion: shown.value != null,
                  child: child,
                ),
                child: CustomPaint(
                  size: plot.size,
                  foregroundPainter: _MarkPainter(plot, shown, _focus),
                  child: picture,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// How much of a result is shown. It is never cut off itself.
class CutLine extends StatelessWidget {
  const CutLine(this.text, {super.key});

  final String text;

  static double heightOf(ChartLook look) => look.line + 4;

  @override
  Widget build(BuildContext context) {
    final look = ChartLook.of(context);
    return SizedBox(
      height: heightOf(look),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.bottomLeft,
        child: Text(text, style: look.small, maxLines: 1, softWrap: false),
      ),
    );
  }
}

final class PlotPainter extends CustomPainter {
  const PlotPainter(this.plot);

  /// How many times a chart was painted, for the tests that count.
  static int paints = 0;

  /// The categories that assistive technology reads one by one; all others are
  /// reached with the keyboard.
  static const int mostRows = 200;

  final PlotLayout plot;

  @override
  void paint(Canvas canvas, Size size) {
    paints++;
    plot.paint(canvas);
  }

  @override
  bool shouldRepaint(PlotPainter oldDelegate) => !identical(oldDelegate.plot, plot);

  @override
  bool shouldRebuildSemantics(PlotPainter oldDelegate) => !identical(oldDelegate.plot, plot);

  @override
  SemanticsBuilderCallback get semanticsBuilder => (size) {
    final data = plot.data, count = data.categoryCount, area = Offset.zero & size;
    CustomPainterSemantics row(int key, String label, Rect rect) {
      final shown = rect.intersect(area);
      return CustomPainterSemantics(
        key: ValueKey(key),
        rect: shown.width > 0 && shown.height > 0 ? shown : area,
        properties: SemanticsProperties(label: label, textDirection: TextDirection.ltr),
      );
    }

    return [
      for (var i = 0; i < math.min(count, mostRows); i++) row(i, data.spokenRow(i), plot.areaOf(i)),
      if (count > mostRows)
        row(mostRows, '${groupDigits('${count - mostRows}')} more. The arrow keys go through all.', area),
    ];
  };
}

/// What moves over the drawing: the ring of the point whose details are shown,
/// and the outline of the focus.
final class _MarkPainter extends CustomPainter {
  _MarkPainter(this.plot, this.shown, this.focus) : super(repaint: Listenable.merge([shown, focus]));

  final PlotLayout plot;
  final ValueNotifier<int?> shown;
  final FocusNode focus;

  @override
  void paint(Canvas canvas, Size size) {
    Paint line(Color color, double width) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    if (shown.value case final point?) {
      final ring = plot.ringOf(point);
      // A gap keeps the accent off a mark that is nearly as blue.
      canvas
        ..drawPath(ring, line(plot.look.surface, 5))
        ..drawPath(ring, line(plot.look.accent, 2));
    }
    if (focus.hasFocus) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(plot.frame, const Radius.circular(4)),
        line(plot.look.accent, 2),
      );
    }
  }

  @override
  bool shouldRepaint(_MarkPainter oldDelegate) => !identical(oldDelegate.plot, plot);

  @override
  bool? hitTest(Offset position) => null;
}
