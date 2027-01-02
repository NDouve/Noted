// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'timeline_layout.dart';

const List<String> _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// The colours a flow box draws with, resolved for one theme.
@immutable
final class FlowPalette {
  const FlowPalette({
    required this.brightness,
    required this.background,
    required this.axis,
    required this.grid,
    required this.weekend,
    required this.lane,
    required this.text,
    required this.mutedText,
    required this.accent,
    required this.today,
    required this.warning,
    required this.defaults,
  });

  /// The palette of [context]'s theme.
  factory FlowPalette.of(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final noted = NotedColors.of(context);
    // A swatch ink as the box shows it: in dark, lifted to be seen on surface.
    Color ink(Color swatch) => displayInkColor(swatch.toARGB32(), theme.brightness, ground: scheme.surface);
    return FlowPalette(
      brightness: theme.brightness,
      background: scheme.surface,
      axis: scheme.surfaceContainerHighest,
      grid: scheme.outlineVariant,
      weekend: scheme.onSurface.withValues(alpha: 0.05),
      lane: scheme.surfaceContainerHigh,
      text: scheme.onSurface,
      mutedText: scheme.onSurfaceVariant,
      accent: scheme.primary,
      today: ink(noted.inkOrange),
      warning: noted.conflict,
      defaults: {
        'todo': scheme.onSurfaceVariant,
        'doing': ink(noted.inkBlue),
        'blocked': noted.conflict,
        'done': noted.success,
      },
    );
  }

  final Brightness brightness;
  final Color background;
  final Color axis;
  final Color grid;
  final Color weekend;
  final Color lane;
  final Color text;
  final Color mutedText;
  final Color accent;
  final Color today;

  /// Violated links and their warning badges.
  final Color warning;

  /// The default colours of the default statuses, by id.
  final Map<String, Color> defaults;

  /// The colour of [status]: its stored colour (lifted for dark mode like
  /// ink, to be seen on [background]), else the default for its id, else one of
  /// the ink colours by its place. Status is never shown by colour alone: the list names it.
  Color statusColor(FlowData data, FlowStatus? status) {
    if (status == null) return mutedText;
    final c = status.color;
    if (c != null) return displayInkColor(c, brightness, ground: background);
    final d = defaults[status.id];
    if (d != null) return d;
    final inks = [defaults['doing']!, defaults['done']!, today, mutedText];
    return inks[math.max(0, data.statuses.indexOf(status)) % inks.length];
  }

  /// The colour of [item]'s bar: its own colour when set, else its status's.
  Color itemColor(FlowData data, FlowItem item) {
    final c = item.color;
    return c != null ? displayInkColor(c, brightness, ground: background) : statusColor(data, data.statusOf(item));
  }

  @override
  bool operator ==(Object other) =>
      other is FlowPalette &&
      other.brightness == brightness &&
      other.background == background &&
      other.text == text &&
      other.accent == accent;

  @override
  int get hashCode => Object.hash(brightness, background, text, accent);
}

/// A bar being dragged: its start and end moved by whole days.
@immutable
final class BarPreview {
  const BarPreview(this.itemId, this.startDelta, this.endDelta);

  final String itemId;
  final int startDelta;
  final int endDelta;
}

/// Paints the time axis, the grid, the bars and milestones and the links of
/// a timeline. Coordinates come from [layout]; [scroll] is the view's offset
/// into the content.
class TimelinePainter extends CustomPainter {
  TimelinePainter({
    required this.layout,
    required this.data,
    required this.palette,
    required this.scroll,
    required this.today,
    required this.weekStart,
    required this.zoom,
    Set<String> selected = const {},
    this.matches = const {},
    this.preview,
    this.linkFrom,
    this.linkTo,
    this.showHandles = false,
  }) : selected = Set.unmodifiable(selected),
       violated = flowViolatedLinks(data);

  final TimelineLayout layout;
  final FlowData data;
  final FlowPalette palette;
  final Offset scroll;
  final int today;

  /// 1 (Monday) to 7 (Sunday).
  final int weekStart;
  final FlowZoom zoom;
  /// A snapshot: the view mutates its own set in place, so a painter that
  /// kept it could not see a selection-only change in `shouldRepaint`.
  final Set<String> selected;

  /// Items whose snapshot lines match Find on page.
  final Set<String> matches;
  final BarPreview? preview;

  /// A link being dragged: from this content point to that one.
  final Offset? linkFrom;
  final Offset? linkTo;

  /// The ids of violated depends links.
  final Set<String> violated;

  /// Draw the link handle of selected bars (the box can be edited).
  final bool showHandles;

  Offset _toScreen(Offset content) => Offset(content.dx - scroll.dx, content.dy - scroll.dy + flowAxisHeight);

  /// Item [id]'s bar as drawn, with a drag preview applied.
  Rect? barOf(String id) {
    final b = layout.bars[id];
    if (b == null) return null;
    final p = preview;
    if (p == null || p.itemId != id) return b;
    final dw = layout.dayWidth;
    return Rect.fromLTRB(b.left + p.startDelta * dw, b.top, math.max(b.left + p.startDelta * dw + dw, b.right + p.endDelta * dw), b.bottom);
  }

  /// The items marked with a warning badge: the targets of violated links.
  Set<String> get warned => {
    for (final id in violated)
      if (data.linksById[id]?.to case final String to) to,
  };

  void _text(Canvas canvas, String text, Offset at, {Color? color, double size = 11, FontWeight? weight, double? maxWidth}) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: TextStyle(color: color ?? palette.text, fontSize: size, fontWeight: weight)),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth ?? double.infinity);
    tp.paint(canvas, at - Offset(0, tp.height / 2));
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, Paint()..color = palette.background);
    final dw = layout.dayWidth;
    final firstVisible = layout.dayAt(math.max(0.0, scroll.dx));
    final lastVisible = math.min(layout.lastDay, layout.dayAt(scroll.dx + size.width) + 1);
    final gridPaint = Paint()
      ..color = palette.grid
      ..strokeWidth = 1;

    // Weekends and lane rows behind everything.
    if (zoom == FlowZoom.day || zoom == FlowZoom.week) {
      final shade = Paint()..color = palette.weekend;
      for (var d = firstVisible; d <= lastVisible; d++) {
        if (!isFlowWeekend(d)) continue;
        final x = layout.xOfDay(d) - scroll.dx;
        canvas.drawRect(Rect.fromLTWH(x, flowAxisHeight, dw, size.height), shade);
      }
    }
    final firstRow = math.max(0, (scroll.dy / flowRowHeight).floor());
    final lastRow = math.min(layout.rows.length - 1, ((scroll.dy + size.height) / flowRowHeight).ceil());
    for (var i = firstRow; i <= lastRow; i++) {
      final row = layout.rows[i];
      final y = row.top - scroll.dy + flowAxisHeight;
      if (row.isLane) canvas.drawRect(Rect.fromLTWH(0, y, size.width, flowRowHeight), Paint()..color = palette.lane);
      canvas.drawLine(Offset(0, y + flowRowHeight), Offset(size.width, y + flowRowHeight), gridPaint..color = palette.grid.withValues(alpha: 0.4));
    }

    // Links under the marks.
    final warned = this.warned;
    for (final l in data.links) {
      if (l.shownKind != FlowLinkKind.depends && l.shownKind != FlowLinkKind.leads) continue;
      final f = l.from, t = l.to;
      if (f == null || t == null) continue;
      final from = _barEnd(f);
      final to = _barStart(t);
      if (from == null || to == null) continue;
      final bad = violated.contains(l.id);
      final a = _toScreen(from), b = _toScreen(to);
      final midX = math.max(a.dx + 6, b.dx - 6);
      final path = Path()
        ..moveTo(a.dx, a.dy)
        ..lineTo(midX, a.dy)
        ..lineTo(midX, b.dy)
        ..lineTo(b.dx, b.dy);
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = bad ? 2 : 1.2
        ..color = bad ? palette.warning : palette.mutedText;
      canvas.drawPath(path, paint);
      final head = Path()
        ..moveTo(b.dx, b.dy)
        ..lineTo(b.dx - 5, b.dy - 3.5)
        ..lineTo(b.dx - 5, b.dy + 3.5)
        ..close();
      canvas.drawPath(head, Paint()..color = paint.color);
    }

    // Bars and milestones.
    for (var i = firstRow; i <= lastRow; i++) {
      final item = layout.rows[i].item;
      if (item == null) continue;
      final color = palette.itemColor(data, item);
      final lit = selected.contains(item.id);
      final found = matches.contains(item.id);
      final bar = barOf(item.id);
      Offset? labelAt;
      if (bar != null) {
        final r = RRect.fromRectAndRadius(bar.shift(Offset(-scroll.dx, flowAxisHeight - scroll.dy)), const Radius.circular(4));
        canvas.drawRRect(r, Paint()..color = color.withValues(alpha: 0.28));
        final p = item.progress;
        if (p != null && p > 0) {
          final w = r.width * (p.clamp(0, 100) / 100);
          canvas.save();
          canvas.clipRRect(r);
          canvas.drawRect(Rect.fromLTWH(r.left, r.top, w, r.height), Paint()..color = color.withValues(alpha: 0.7));
          canvas.restore();
        }
        canvas.drawRRect(
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = lit || found ? 2 : 1
            ..color = lit ? palette.accent : (found ? palette.today : color),
        );
        if (lit && showHandles) {
          final h = _toScreen(bar.centerRight + const Offset(flowLinkHandleGap, 0));
          canvas.drawCircle(h, flowLinkHandleRadius, Paint()..color = palette.accent);
        }
        labelAt = Offset(r.right + (lit ? 16 : 6), r.center.dy);
        if (item.datesReversed) {
          _text(canvas, '⇄ Dates reversed', labelAt, color: palette.warning, size: 10);
          labelAt += const Offset(96, 0);
        }
      } else {
        final m = layout.milestones[item.id];
        if (m != null) {
          final c = _toScreen(m);
          final diamond = Path()
            ..moveTo(c.dx, c.dy - 7)
            ..lineTo(c.dx + 7, c.dy)
            ..lineTo(c.dx, c.dy + 7)
            ..lineTo(c.dx - 7, c.dy)
            ..close();
          canvas.drawPath(diamond, Paint()..color = color);
          if (lit || found) {
            canvas.drawPath(
              diamond,
              Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 2
                ..color = lit ? palette.accent : palette.today,
            );
          }
          labelAt = c + const Offset(12, 0);
        }
      }
      if (labelAt != null) {
        if (warned.contains(item.id)) {
          _text(canvas, '⚠', labelAt, color: palette.warning, weight: FontWeight.w600);
          labelAt += const Offset(14, 0);
        }
        _text(canvas, item.title, labelAt, color: palette.text, maxWidth: 240);
      }
    }

    // The link being dragged.
    if (linkFrom != null && linkTo != null) {
      canvas.drawLine(
        _toScreen(linkFrom!),
        _toScreen(linkTo!),
        Paint()
          ..color = palette.accent
          ..strokeWidth = 1.5,
      );
    }

    // Today, then the axis on top.
    final tx = layout.xOfDay(today) + dw / 2 - scroll.dx;
    canvas.drawLine(Offset(tx, flowAxisHeight), Offset(tx, size.height), Paint()
      ..color = palette.today
      ..strokeWidth = 1.5);
    _paintAxis(canvas, size, firstVisible, lastVisible);
    canvas.restore();
  }

  Offset? _barEnd(String id) {
    final b = barOf(id);
    return b?.centerRight ?? layout.endOf(id);
  }

  Offset? _barStart(String id) {
    final b = barOf(id);
    return b?.centerLeft ?? layout.startOf(id);
  }

  void _paintAxis(Canvas canvas, Size size, int first, int last) {
    final dw = layout.dayWidth;
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, flowAxisHeight), Paint()..color = palette.axis);
    final tick = Paint()
      ..color = palette.grid
      ..strokeWidth = 1;
    for (var d = first; d <= last; d++) {
      final date = flowDateOf(d);
      final x = layout.xOfDay(d) - scroll.dx;
      String? label;
      var major = false;
      switch (zoom) {
        case FlowZoom.day:
          label = '${date.day}';
          major = date.day == 1 || d == first;
          if (major) _text(canvas, '${_months[date.month - 1]} ${date.year}', Offset(x + 2, 8), color: palette.mutedText, size: 10);
        case FlowZoom.week:
          if (flowWeekday(d) == weekStart) label = '${date.day} ${_months[date.month - 1]}';
        case FlowZoom.month:
          if (date.day == 1) {
            label = '${_months[date.month - 1]} ${date.year}';
            major = true;
          }
        case FlowZoom.quarter:
          if (date.day == 1 && (date.month - 1) % 3 == 0) {
            label = 'Q${(date.month - 1) ~/ 3 + 1} ${date.year}';
            major = true;
          }
      }
      if (label == null) continue;
      canvas.drawLine(Offset(x, major ? 0 : flowAxisHeight / 2), Offset(x, flowAxisHeight), tick);
      canvas.drawLine(Offset(x, flowAxisHeight), Offset(x, size.height), tick..color = palette.grid.withValues(alpha: major ? 0.6 : 0.25));
      tick.color = palette.grid;
      _text(canvas, label, Offset(x + 3, zoom == FlowZoom.day ? 23 : flowAxisHeight / 2), color: palette.mutedText, size: 10, maxWidth: zoom == FlowZoom.day ? dw : null);
    }
    canvas.drawLine(Offset(0, flowAxisHeight), Offset(size.width, flowAxisHeight), tick);
  }

  @override
  bool shouldRepaint(TimelinePainter old) =>
      !identical(old.layout, layout) ||
      !identical(old.data, data) ||
      old.palette != palette ||
      old.scroll != scroll ||
      old.today != today ||
      old.weekStart != weekStart ||
      old.zoom != zoom ||
      !_sameSet(old.selected, selected) ||
      !_sameSet(old.matches, matches) ||
      old.preview?.itemId != preview?.itemId ||
      old.preview?.startDelta != preview?.startDelta ||
      old.preview?.endDelta != preview?.endDelta ||
      old.linkFrom != linkFrom ||
      old.linkTo != linkTo ||
      old.showHandles != showHandles;
}

bool _sameSet(Set<String> a, Set<String> b) => a.length == b.length && a.containsAll(b);
