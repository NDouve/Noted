// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:noted_core/noted_core.dart';

import 'flowchart_layout.dart';
import 'timeline_painter.dart' show FlowPalette;
import 'tracker_chips.dart';

/// Paints a flowchart: connectors with arrows under the items' shapes, each
/// shape with its title and status badge. Coordinates come from [layout];
/// [scroll] is the world point at the view's top-left corner.
class FlowchartPainter extends CustomPainter {
  FlowchartPainter({
    required this.layout,
    required this.data,
    required this.palette,
    required this.scroll,
    Set<String> selected = const {},
    this.matches = const {},
    this.filter,
    this.linkFrom,
    this.linkTo,
    this.showHandles = false,
  }) : selected = Set.unmodifiable(selected),
       violated = flowViolatedLinks(data);

  final FlowchartLayout layout;
  final FlowData data;
  final FlowPalette palette;
  final Offset scroll;
  /// A snapshot: the view mutates its own set in place, so a painter that
  /// kept it could not see a selection-only change in `shouldRepaint`.
  final Set<String> selected;

  /// Items whose snapshot lines match Find on page.
  final Set<String> matches;

  /// The status shown alone; other items are drawn faint.
  final String? filter;

  /// A link being dragged: from this world point to that one.
  final Offset? linkFrom;
  final Offset? linkTo;

  /// Draw the edge handles of selected items (the box can be edited).
  final bool showHandles;

  /// The ids of violated depends links.
  final Set<String> violated;

  void _text(Canvas canvas, String text, Offset centre, {required Color color, double size = 12, FontWeight? weight, double maxWidth = 140, int maxLines = 1}) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: TextStyle(color: color, fontSize: size, fontWeight: weight)),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
      maxLines: maxLines,
      ellipsis: '…',
    )..layout(maxWidth: math.max(1.0, maxWidth));
    tp.paint(canvas, centre - Offset(tp.width / 2, tp.height / 2));
  }

  /// The outline of [item]'s shape in [r].
  static Path shapePath(FlowItem item, Rect r) {
    switch (item.shape) {
      case 'decision':
        return Path()
          ..moveTo(r.center.dx, r.top)
          ..lineTo(r.right, r.center.dy)
          ..lineTo(r.center.dx, r.bottom)
          ..lineTo(r.left, r.center.dy)
          ..close();
      case 'terminal':
        return Path()..addRRect(RRect.fromRectAndRadius(r, Radius.circular(r.height / 2)));
      case 'note':
        const fold = 12.0;
        return Path()
          ..moveTo(r.left, r.top)
          ..lineTo(r.right - fold, r.top)
          ..lineTo(r.right, r.top + fold)
          ..lineTo(r.right, r.bottom)
          ..lineTo(r.left, r.bottom)
          ..close();
      default:
        return Path()..addRRect(RRect.fromRectAndRadius(r, const Radius.circular(6)));
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, Paint()..color = palette.background);
    canvas.translate(-scroll.dx, -scroll.dy);
    final visible = (scroll & size).inflate(40);

    bool faint(String? id) {
      if (filter == null || id == null) return false;
      final i = data.itemsById[id];
      return i == null || data.statusOf(i)?.id != filter;
    }

    // Group frames, under everything (their names go over the links, below).
    for (final f in layout.frames) {
      if (!f.rect.overlaps(visible)) continue;
      final frame = RRect.fromRectAndRadius(f.rect, const Radius.circular(8));
      canvas.drawRRect(frame, Paint()..color = palette.mutedText.withValues(alpha: 0.06));
      canvas.drawRRect(
        frame,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = palette.mutedText.withValues(alpha: 0.35),
      );
    }

    // Connectors under the shapes.
    for (final e in layout.edges) {
      if (!e.lead) continue;
      final pts = e.points;
      final kind = e.link.shownKind;
      final bad = violated.contains(e.link.id);
      var color = bad ? palette.warning : palette.mutedText;
      if (faint(e.link.from) || faint(e.link.to)) color = color.withValues(alpha: 0.25);
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = bad ? 2 : 1.3
        ..color = color;
      if (kind == FlowLinkKind.reports) {
        // A secondary, dotted line.
        for (var i = 0; i + 1 < pts.length; i++) {
          _dotted(canvas, pts[i], pts[i + 1], paint);
        }
      } else {
        final path = Path()..moveTo(pts.first.dx, pts.first.dy);
        for (final p in pts.skip(1)) {
          path.lineTo(p.dx, p.dy);
        }
        canvas.drawPath(path, paint);
      }
      if (e.arrowEnd) _arrow(canvas, pts[pts.length - 2], pts.last, color);
      if (e.arrowStart) _arrow(canvas, pts[1], pts.first, color);
      final label = e.label;
      if (label != null && label.isNotEmpty) {
        final at = e.labelAt;
        final tp = TextPainter(
          text: TextSpan(text: label, style: TextStyle(color: palette.text, fontSize: 11)),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '…',
        )..layout(maxWidth: 160);
        final box = Rect.fromCenter(center: at, width: tp.width + 8, height: tp.height + 4);
        canvas.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(3)), Paint()..color = palette.background);
        tp.paint(canvas, box.topLeft + const Offset(4, 2));
      }
    }

    // Group names over the links, each on the background so a line behind it
    // doesn't strike through the letters.
    for (final f in layout.frames) {
      if (!f.rect.overlaps(visible)) continue;
      final name = data.groupsById[f.group]?.name ?? '';
      if (name.isEmpty) continue;
      final tp = TextPainter(
        text: TextSpan(text: name, style: flowFrameTitleStyle.copyWith(color: palette.mutedText)),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: math.max(1.0, f.rect.width - 16));
      final pill = flowFrameTitleRect(f.rect, name);
      // The frame's own tint over the background, so the name sits flat on it.
      canvas.drawRRect(RRect.fromRectAndRadius(pill, const Radius.circular(3)), Paint()..color = Color.alphaBlend(palette.mutedText.withValues(alpha: 0.06), palette.background));
      tp.paint(canvas, pill.topLeft + const Offset(2, 2));
    }

    // Shapes, in drawing order.
    for (final id in layout.order) {
      final r = layout.nodes[id]!;
      if (!r.overlaps(visible)) continue;
      final item = data.itemsById[id]!;
      final dim = faint(id);
      var color = palette.itemColor(data, item);
      if (dim) color = color.withValues(alpha: 0.3);
      final path = shapePath(item, r);
      canvas.drawPath(path, Paint()..color = palette.background);
      canvas.drawPath(path, Paint()..color = color.withValues(alpha: dim ? 0.06 : 0.16));
      final lit = selected.contains(id);
      final found = matches.contains(id);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = lit || found ? 2 : 1.2
          ..color = lit ? palette.accent : (found ? palette.today : color),
      );
      final textColor = dim ? palette.text.withValues(alpha: 0.35) : palette.text;
      final inner = item.shape == 'decision' ? r.width * 0.55 : r.width - 16;
      _text(canvas, item.title.isEmpty ? 'Untitled' : item.title, Offset(r.center.dx, r.center.dy - 8),
          color: item.title.isEmpty ? palette.mutedText : textColor, maxWidth: inner, weight: FontWeight.w500);
      final badge = layout.badgeOf(id)!;
      final status = data.statusOf(item);
      final sColor = palette.statusColor(data, status);
      final label = data.statusesById[item.status]?.label ?? item.status ?? status?.label ?? '';
      canvas.drawCircle(Offset(badge.left + 6, badge.center.dy), 3.5, Paint()..color = dim ? sColor.withValues(alpha: 0.3) : sColor);
      final chips = paintFlowChips(canvas, data, item, palette, right: r.right - 6, centreY: badge.center.dy, size: 9, alpha: dim ? 0.4 : 1);
      _text(canvas, label, Offset(badge.center.dx + 5, badge.center.dy), color: dim ? palette.mutedText.withValues(alpha: 0.4) : palette.mutedText, size: 10, maxWidth: badge.width - 12 - chips);
      if (item.pinned) {
        // The user pinned it: a pin at the top right corner.
        final c = Offset(r.right - 10, r.top + 10);
        canvas.drawCircle(c, 4, Paint()..color = palette.accent);
        canvas.drawLine(
          c,
          c + const Offset(-5, 5),
          Paint()
            ..strokeWidth = 1.5
            ..color = palette.accent,
        );
      }
      if (lit && showHandles) {
        for (final h in layout.handlesOf(id)) {
          canvas.drawCircle(h, flowNodeHandleRadius, Paint()..color = palette.background);
          canvas.drawCircle(
            h,
            flowNodeHandleRadius,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.5
              ..color = palette.accent,
          );
        }
      }
    }

    // The link being dragged.
    if (linkFrom != null && linkTo != null) {
      canvas.drawLine(
        linkFrom!,
        linkTo!,
        Paint()
          ..color = palette.accent
          ..strokeWidth = 1.5,
      );
      _arrow(canvas, linkFrom!, linkTo!, palette.accent);
    }
    canvas.restore();
  }

  void _arrow(Canvas canvas, Offset from, Offset to, Color color) {
    final d = to - from;
    if (d.distance == 0) return;
    final u = d / d.distance;
    final n = Offset(-u.dy, u.dx);
    final base = to - u * 8;
    final head = Path()
      ..moveTo(to.dx, to.dy)
      ..lineTo(base.dx + n.dx * 4, base.dy + n.dy * 4)
      ..lineTo(base.dx - n.dx * 4, base.dy - n.dy * 4)
      ..close();
    canvas.drawPath(head, Paint()..color = color);
  }

  void _dotted(Canvas canvas, Offset a, Offset b, Paint paint) {
    final d = b - a;
    final len = d.distance;
    if (len == 0) return;
    final u = d / len;
    for (var t = 0.0; t < len; t += 6) {
      canvas.drawLine(a + u * t, a + u * math.min(len, t + 2.5), paint);
    }
  }

  @override
  bool shouldRepaint(FlowchartPainter old) =>
      !identical(old.layout, layout) ||
      !identical(old.data, data) ||
      old.palette != palette ||
      old.scroll != scroll ||
      old.filter != filter ||
      !_sameSet(old.selected, selected) ||
      !_sameSet(old.matches, matches) ||
      old.linkFrom != linkFrom ||
      old.linkTo != linkTo ||
      old.showHandles != showHandles;
}

bool _sameSet(Set<String> a, Set<String> b) => a.length == b.length && a.containsAll(b);
