// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'chart_data.dart';
import 'chart_format.dart';
import 'chart_legend.dart';
import 'chart_look.dart';

/// Shows the card of what [details] gives beside [anchor], over everything
/// else: a small chart has no room for it. It takes no input.
class ChartCardHost<T extends Object> extends StatefulWidget {
  const ChartCardHost({
    super.key,
    required this.shown,
    required this.details,
    required this.anchor,
    this.isLine = false,
    required this.child,
  });

  /// What the details are of, or null for none.
  final ValueNotifier<T?> shown;
  final ChartDetails? Function(T of) details;

  /// Where that is, in the coordinates of [child].
  final Rect Function(T of) anchor;

  /// Whether the series are lines.
  final bool isLine;
  final Widget child;

  @override
  State<ChartCardHost<T>> createState() => _ChartCardHostState<T>();
}

class _ChartCardHostState<T extends Object> extends State<ChartCardHost<T>> {
  final OverlayPortalController _portal = OverlayPortalController();

  @override
  void initState() {
    super.initState();
    widget.shown.addListener(_changed);
  }

  @override
  void didUpdateWidget(ChartCardHost<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.shown, widget.shown)) return;
    oldWidget.shown.removeListener(_changed);
    widget.shown.addListener(_changed);
  }

  @override
  void dispose() {
    widget.shown.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted || (widget.shown.value != null) == _portal.isShowing) return;
    // While a frame is built the portal can't be changed. It is empty then.
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) return;
    widget.shown.value == null ? _portal.hide() : _portal.show();
  }

  @override
  Widget build(BuildContext context) => OverlayPortal.overlayChildLayoutBuilder(
    controller: _portal,
    overlayChildBuilder: (context, info) => ValueListenableBuilder(
      valueListenable: widget.shown,
      builder: (context, of, _) {
        final details = of == null ? null : widget.details(of);
        if (details == null) return const SizedBox();
        return IgnorePointer(
          child: ExcludeSemantics(
            child: CustomSingleChildLayout(
              delegate: _BesideAnchor(MatrixUtils.transformRect(info.childPaintTransform, widget.anchor(of!))),
              child: ChartCard(details, isLine: widget.isLine),
            ),
          ),
        );
      },
    ),
    child: widget.child,
  );
}

/// Above the anchor, or below it when there is no room, and inside the overlay.
final class _BesideAnchor extends SingleChildLayoutDelegate {
  const _BesideAnchor(this.anchor);

  static const double _margin = 8;

  final Rect anchor;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => BoxConstraints.loose(
    Size(math.max(0, constraints.maxWidth - 2 * _margin), math.max(0, constraints.maxHeight - 2 * _margin)),
  );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    double within(double at, double child, double room) => at.clamp(_margin, math.max(_margin, room - child - _margin));
    final above = anchor.top - childSize.height - _margin;
    final y = above >= _margin ? above : anchor.bottom + _margin;
    return Offset(
      within(anchor.center.dx - childSize.width / 2, childSize.width, size.width),
      within(y, childSize.height, size.height),
    );
  }

  @override
  bool shouldRelayout(_BesideAnchor oldDelegate) => oldDelegate.anchor != anchor;
}

/// The category, the series and the value, all in full.
class ChartCard extends StatelessWidget {
  const ChartCard(this.details, {super.key, this.isLine = false});

  final ChartDetails details;
  final bool isLine;

  @override
  Widget build(BuildContext context) {
    final look = ChartLook.of(context), metrics = NotedMetrics.of(context);
    final type = NotedTypography.of(context), scheme = Theme.of(context).colorScheme;
    final style = details.style;
    Widget words(String text, TextStyle style, [TextAlign align = TextAlign.left]) {
      final cut = shortened(text);
      return Text(cut, style: style, textAlign: align, textDirection: directionOf(cut));
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: look.surface,
        border: Border.all(color: scheme.outline),
        borderRadius: metrics.borderMd,
        boxShadow: metrics.shadowPopover,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 280 * math.max(1, look.scale)),
        // A name of a thousand letters is cut off by the window at last.
        child: SingleChildScrollView(
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.symmetric(horizontal: metrics.space3, vertical: metrics.space2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (details.title.isNotEmpty) words(details.title, type.small.copyWith(fontWeight: FontWeight.w600)),
              for (final (i, line) in details.lines.indexed)
                Padding(
                  padding: EdgeInsets.only(top: i > 0 || details.title.isNotEmpty ? 2 : 0),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    textDirection: TextDirection.ltr,
                    children: [
                      if (i == 0 && style != null) ...[
                        SeriesSwatch(style, look: look, isLine: isLine),
                        const SizedBox(width: 6),
                      ],
                      if (line.name.isNotEmpty) ...[
                        Flexible(child: words(line.name, type.small.copyWith(color: look.muted))),
                        const SizedBox(width: 12),
                      ],
                      Flexible(child: words(line.value, type.numeric.copyWith(fontWeight: FontWeight.w600))),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
