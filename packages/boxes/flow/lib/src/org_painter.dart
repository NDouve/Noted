// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:noted_core/noted_core.dart';

import 'org_layout.dart';
import 'timeline_painter.dart';
import 'tracker_chips.dart';

/// A card being dragged onto another to re-parent it.
@immutable
final class OrgDrag {
  const OrgDrag({required this.itemId, required this.at, this.target, this.refused = false});

  final String itemId;

  /// Where the dragged card's centre is, in content space.
  final Offset at;

  /// The card under the pointer, if any.
  final String? target;

  /// The target is the item or inside its subtree: the drop is refused.
  final bool refused;

  @override
  bool operator ==(Object other) =>
      other is OrgDrag && other.itemId == itemId && other.at == at && other.target == target && other.refused == refused;

  @override
  int get hashCode => Object.hash(itemId, at, target, refused);
}

/// Paints an org chart: tree edges, dotted `reports` lines, then the cards
/// with their status badges, "Loop" badges and collapse toggles.
///
/// Content point `p` is drawn at `origin + p * scale - scroll`.
class OrgChartPainter extends CustomPainter {
  OrgChartPainter({
    required this.layout,
    required this.data,
    required this.palette,
    required this.scroll,
    required this.scale,
    required this.origin,
    Set<String> selected = const {},
    this.matches = const {},
    this.filter,
    this.drag,
    this.showToggles = false,
  }) : selected = Set.unmodifiable(selected);

  final OrgLayout layout;
  final FlowData data;
  final FlowPalette palette;
  final Offset scroll;
  final double scale;
  final Offset origin;
  /// A snapshot: the view mutates its own set in place, so a painter that
  /// kept it could not see a selection-only change in `shouldRepaint`.
  final Set<String> selected;

  /// Items whose snapshot lines match Find on page.
  final Set<String> matches;

  /// The status id shown alone; other cards are dimmed (the tree stays).
  final String? filter;
  final OrgDrag? drag;

  /// Draw the collapse toggles (the box can be edited).
  final bool showToggles;

  void _text(Canvas canvas, String text, Offset at, {required Color color, double size = 12, FontWeight? weight, double? maxWidth}) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: TextStyle(color: color, fontSize: size, fontWeight: weight)),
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
    canvas.translate(origin.dx - scroll.dx, origin.dy - scroll.dy);
    canvas.scale(scale);
    // The visible part of the content, a little wider for edges.
    final view = Rect.fromLTWH(
      (scroll.dx - origin.dx) / scale,
      (scroll.dy - origin.dy) / scale,
      size.width / scale,
      size.height / scale,
    ).inflate(orgGapY);

    // Tree edges: down from the parent, across, down to the child.
    final edge = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = palette.mutedText;
    for (final e in layout.edges) {
      final p = layout.cards[e.parent]!, c = layout.cards[e.child]!;
      if (!view.overlaps(p.expandToInclude(c))) continue;
      final midY = p.bottom + orgGapY / 2;
      canvas.drawPath(
        Path()
          ..moveTo(p.center.dx, p.bottom)
          ..lineTo(p.center.dx, midY)
          ..lineTo(c.center.dx, midY)
          ..lineTo(c.center.dx, c.top),
        edge,
      );
    }

    // Reports lines: dotted, from the subordinate to the manager.
    final dot = Paint()..color = palette.accent.withValues(alpha: 0.8);
    for (final r in layout.reports) {
      final a = layout.cards[r.from]!, b = layout.cards[r.to]!;
      if (!view.overlaps(a.expandToInclude(b))) continue;
      _dotted(canvas, _edgePoint(a, b.center), _edgePoint(b, a.center), dot);
    }

    // Cards.
    for (final id in layout.order) {
      final r = layout.cards[id]!;
      if (!view.overlaps(r)) continue;
      final item = data.itemsById[id]!;
      final dim = filter != null && data.statusOf(item)?.id != filter;
      final dragged = drag?.itemId == id;
      _card(canvas, r, item, alpha: dim || dragged ? 0.35 : 1);
    }

    // The drag: the target's outline, then the card under the pointer.
    final d = drag;
    if (d != null) {
      final t = d.target == null ? null : layout.cards[d.target];
      if (t != null) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(t.inflate(3), const Radius.circular(9)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5
            ..color = d.refused ? palette.warning : palette.accent,
        );
      }
      final item = data.itemsById[d.itemId];
      if (item != null) {
        _card(canvas, Rect.fromCenter(center: d.at, width: orgCardWidth, height: orgCardHeight), item, alpha: 0.85);
      }
    }
    canvas.restore();
  }

  void _card(Canvas canvas, Rect r, FlowItem item, {required double alpha}) {
    final id = item.id;
    final lit = selected.contains(id);
    final found = matches.contains(id);
    final color = palette.itemColor(data, item);
    final rr = RRect.fromRectAndRadius(r, const Radius.circular(6));
    canvas.drawRRect(rr, Paint()..color = palette.lane.withValues(alpha: alpha));
    canvas.save();
    canvas.clipRRect(rr);
    canvas.drawRect(Rect.fromLTWH(r.left, r.top, 4, r.height), Paint()..color = color.withValues(alpha: alpha));
    canvas.restore();
    canvas.drawRRect(
      rr,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = lit || found ? 2 : 1
        ..color = (lit ? palette.accent : (found ? palette.today : palette.grid)).withValues(alpha: alpha),
    );
    final textColor = palette.text.withValues(alpha: alpha);
    final muted = palette.mutedText.withValues(alpha: alpha);
    var titleWidth = r.width - 20;
    if (layout.loops.contains(id)) {
      final badge = Rect.fromLTWH(r.right - 40, r.top + 6, 34, 14);
      canvas.drawRRect(
        RRect.fromRectAndRadius(badge, const Radius.circular(7)),
        Paint()..color = palette.warning.withValues(alpha: 0.18 * alpha),
      );
      _text(canvas, 'Loop', Offset(badge.left + 6, badge.center.dy), color: palette.warning.withValues(alpha: alpha), size: 10);
      titleWidth -= 40;
    }
    _text(canvas, item.title, Offset(r.left + 10, r.top + 13), color: textColor, weight: FontWeight.w600, maxWidth: titleWidth);
    final chips = paintFlowChips(canvas, data, item, palette, right: r.right - 8, centreY: r.top + 29, alpha: alpha);
    final owner = item.owner;
    if (owner != null && owner.isNotEmpty) {
      _text(canvas, owner, Offset(r.left + 10, r.top + 29), color: muted, size: 11, maxWidth: r.width - 20 - chips);
    }

    // The status badge names the status, so it is never shown by colour
    // alone.
    final status = data.statusOf(item);
    final b = orgBadgeRect(r);
    canvas.drawRRect(
      RRect.fromRectAndRadius(b, const Radius.circular(8)),
      Paint()..color = palette.statusColor(data, status).withValues(alpha: 0.16 * alpha),
    );
    canvas.drawCircle(Offset(b.left + 8, b.center.dy), 3.5, Paint()..color = palette.statusColor(data, status).withValues(alpha: alpha));
    _text(canvas, status?.label ?? '', Offset(b.left + 15, b.center.dy), color: textColor, size: 10, maxWidth: b.width - 19);

    if (showToggles && layout.withChildren.contains(id) && drag?.itemId != id) {
      final hidden = layout.hidden[id];
      final c = orgToggleCentre(r);
      canvas.drawCircle(c, orgToggleRadius, Paint()..color = palette.background);
      canvas.drawCircle(
        c,
        orgToggleRadius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = palette.mutedText,
      );
      final label = hidden == null ? '−' : '+';
      final tp = TextPainter(
        text: TextSpan(text: label, style: TextStyle(color: palette.text, fontSize: 11, height: 1)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
      if (hidden != null) {
        _text(canvas, '$hidden', c + const Offset(orgToggleRadius + 4, 0), color: palette.mutedText, size: 10);
      }
    }
  }

  /// Where the line from [r]'s centre towards [to] leaves [r].
  static Offset _edgePoint(Rect r, Offset to) {
    final c = r.center;
    final d = to - c;
    if (d == Offset.zero) return c;
    final sx = d.dx == 0 ? double.infinity : (r.width / 2) / d.dx.abs();
    final sy = d.dy == 0 ? double.infinity : (r.height / 2) / d.dy.abs();
    return c + d * math.min(1.0, math.min(sx, sy));
  }

  static void _dotted(Canvas canvas, Offset a, Offset b, Paint paint) {
    final len = (b - a).distance;
    if (len == 0) return;
    const step = 6.0;
    final n = (len / step).floor();
    for (var i = 0; i <= n; i++) {
      canvas.drawCircle(Offset.lerp(a, b, i * step / len)!, 1.4, paint);
    }
  }

  @override
  bool shouldRepaint(OrgChartPainter oldDelegate) =>
      !identical(oldDelegate.layout, layout) ||
      !identical(oldDelegate.data, data) ||
      oldDelegate.palette != palette ||
      oldDelegate.scroll != scroll ||
      oldDelegate.scale != scale ||
      oldDelegate.origin != origin ||
      oldDelegate.filter != filter ||
      oldDelegate.drag != drag ||
      oldDelegate.showToggles != showToggles ||
      !_sameSet(oldDelegate.selected, selected) ||
      !_sameSet(oldDelegate.matches, matches);
}

bool _sameSet(Set<String> a, Set<String> b) => a.length == b.length && a.containsAll(b);
