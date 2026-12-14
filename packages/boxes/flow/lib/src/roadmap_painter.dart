// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_core/noted_core.dart';

import 'roadmap_layout.dart';
import 'timeline_painter.dart';
import 'tracker_chips.dart';

/// The status counts of [phase] as text, done statuses first: "4 done · 2 in
/// progress · 1 not started". Statuses no counted item has are left out.
String roadmapStatusText(FlowData data, FlowPhase phase) {
  final ordered = [
    for (final s in data.statuses)
      if (s.done) s,
    for (final s in data.statuses)
      if (!s.done) s,
  ];
  return [
    for (final s in ordered)
      if ((phase.byStatus[s.id] ?? 0) > 0) '${phase.byStatus[s.id]} ${s.label.toLowerCase()}',
  ].join(' · ');
}

/// What a column header says about [phase] under its title: the "4 of 7
/// done" line (with the phase's own status when it has rows) and the state
/// label ("Done" or "Current"), left out when the line already says it, so
/// the status is shown once.
({String line, String? state}) roadmapHeaderText(FlowData data, FlowPhase phase) {
  final status = data.statusOf(phase.item)?.label ?? '';
  final line = '${phase.doneText}${phase.rows.isEmpty ? '' : ' · $status'}';
  final tracked = data.isTracker ? _trackerLabel(phase.item) : null;
  final label = tracked ?? (phase.state == FlowPhaseState.done ? 'Done' : (phase.current ? 'Current' : null));
  final repeated = label != null && phase.rows.isNotEmpty && status.toLowerCase() == label.toLowerCase();
  return (line: line, state: repeated ? null : label);
}

/// A step being dragged to another place, or a column header to another
/// slot.
@immutable
final class RoadmapDragShown {
  const RoadmapDragShown({required this.itemId, required this.at, this.marker});

  final String itemId;

  /// The pointer, in content space.
  final Offset at;

  /// The drop line, or null for no drop target.
  final Rect? marker;

  @override
  bool operator ==(Object other) =>
      other is RoadmapDragShown && other.itemId == itemId && other.at == at && other.marker == marker;

  @override
  int get hashCode => Object.hash(itemId, at, marker);
}

/// Paints the Roadmap: the column headers (title, status badge, "4 of 7
/// done", the bar split by status, the state label), the rows with their
/// chevrons and badges, the "+ Add step" rows and the "+ Add phase" column.
/// Content point `p` is drawn at `p - scroll`.
class RoadmapPainter extends CustomPainter {
  RoadmapPainter({
    required this.layout,
    required this.data,
    required this.palette,
    required this.scroll,
    Set<String> selected = const {},
    this.matches = const {},
    this.drag,
    this.editable = false,
    this.hidden = const {},
  }) : selected = Set.unmodifiable(selected);

  final RoadmapLayout layout;
  final FlowData data;
  final FlowPalette palette;
  final Offset scroll;
  /// A snapshot: the view mutates its own set in place, so a painter that
  /// kept it could not see a selection-only change in `shouldRepaint`.
  final Set<String> selected;

  /// Items whose snapshot lines match Find on page.
  final Set<String> matches;
  final RoadmapDragShown? drag;

  /// Draw the chevrons' hit state, the add rows and the add column.
  final bool editable;

  /// Items whose title is drawn by an open editor instead.
  final Set<String> hidden;

  void _text(Canvas canvas, String text, Offset at, {required Color color, double size = 12, FontWeight? weight, double? maxWidth}) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: TextStyle(color: color, fontSize: size, fontWeight: weight)),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth ?? double.infinity);
    tp.paint(canvas, at - Offset(0, tp.height / 2));
  }

  void _badge(Canvas canvas, Rect r, FlowItem item) {
    final c = palette.statusColor(data, data.statusOf(item));
    canvas.drawCircle(r.center, r.width / 2, Paint()..color = c);
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, Paint()..color = palette.background);
    canvas.translate(-scroll.dx, -scroll.dy);
    final view = (scroll & size).inflate(roadmapRowHeight);
    for (final c in layout.columns) {
      if (!view.overlaps(c.rect)) continue;
      _column(canvas, c);
    }
    if (editable && view.overlaps(layout.addPhase)) {
      final r = layout.addPhase;
      canvas.drawRRect(
        RRect.fromRectAndRadius(r, const Radius.circular(8)),
        Paint()
          ..style = PaintingStyle.stroke
          ..color = palette.grid,
      );
      _text(canvas, '+ Add phase', Offset(r.left + 12, r.top + 18), color: palette.mutedText);
    }
    final d = drag;
    if (d != null) {
      final m = d.marker;
      if (m != null) canvas.drawRect(m, Paint()..color = palette.accent);
      final item = data.itemsById[d.itemId];
      if (item != null) {
        final r = Rect.fromLTWH(d.at.dx - 20, d.at.dy - roadmapRowHeight / 2, roadmapColumnWidth - 40, roadmapRowHeight);
        canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(4)), Paint()..color = palette.lane.withValues(alpha: 0.9));
        _text(canvas, item.title, Offset(r.left + 8, r.center.dy), color: palette.text, maxWidth: r.width - 16);
      }
    }
    canvas.restore();
  }

  void _column(Canvas canvas, RoadmapColumn c) {
    final phase = c.phase;
    final current = phase.current;
    final rr = RRect.fromRectAndRadius(c.rect, const Radius.circular(8));
    canvas.drawRRect(rr, Paint()..color = palette.lane.withValues(alpha: 0.5));
    canvas.drawRRect(
      rr,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = current || selected.contains(c.id) ? 2 : 1
        ..color = current || selected.contains(c.id) ? palette.accent : palette.grid,
    );
    // The header.
    final found = matches.contains(c.id);
    _badge(canvas, c.badge, phase.item);
    if (!hidden.contains(c.id)) {
      _text(
        canvas,
        flowOneLine(phase.item.title),
        Offset(c.title.left, c.badge.center.dy),
        color: found ? palette.today : palette.text,
        weight: FontWeight.w600,
        maxWidth: c.title.width,
      );
    }
    final header = roadmapHeaderText(data, phase);
    _text(
      canvas,
      header.line,
      Offset(c.rect.left + 8, c.rect.top + 38),
      color: palette.mutedText,
      size: 11,
      maxWidth: c.rect.width - 16,
    );
    // The bar split by status, in status order; the text above names the
    // counts, so status never relies on colour alone.
    final bar = c.bar;
    canvas.drawRRect(RRect.fromRectAndRadius(bar, const Radius.circular(3)), Paint()..color = palette.grid);
    var x = bar.left;
    if (phase.leaves > 0) {
      for (final s in data.statuses) {
        final n = phase.byStatus[s.id] ?? 0;
        if (n == 0) continue;
        final w = bar.width * n / phase.leaves;
        canvas.drawRect(Rect.fromLTWH(x, bar.top, w, bar.height), Paint()..color = palette.statusColor(data, s));
        x += w;
      }
    }
    final label = header.state;
    if (label != null) {
      _text(
        canvas,
        label,
        Offset(c.rect.left + 8, c.rect.top + 70),
        color: current ? palette.accent : palette.mutedText,
        size: 11,
        weight: FontWeight.w600,
      );
    }
    canvas.drawLine(
      Offset(c.rect.left, c.header.bottom),
      Offset(c.rect.right, c.header.bottom),
      Paint()..color = palette.grid,
    );
    // The rows.
    for (final r in c.rows) {
      final id = r.item.id;
      final dragged = drag?.itemId == id;
      if (selected.contains(id)) {
        canvas.drawRect(r.rect.deflate(1), Paint()..color = palette.accent.withValues(alpha: 0.14));
      }
      if (r.hasChildren) {
        final ch = r.chevron;
        final p = Path();
        if (r.collapsed) {
          p
            ..moveTo(ch.left + 4, ch.top + 3)
            ..lineTo(ch.right - 4, ch.center.dy)
            ..lineTo(ch.left + 4, ch.bottom - 3);
        } else {
          p
            ..moveTo(ch.left + 3, ch.top + 4)
            ..lineTo(ch.center.dx, ch.bottom - 4)
            ..lineTo(ch.right - 3, ch.top + 4);
        }
        canvas.drawPath(
          p,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4
            ..color = palette.mutedText,
        );
      }
      _badge(canvas, r.badge, r.item);
      var left = r.textLeft;
      if (r.showsDepth) {
        _text(canvas, '${r.depth}', Offset(left, r.rect.center.dy), color: palette.mutedText, size: 10);
        left += 14;
      }
      if (!hidden.contains(id)) {
        final chips = paintFlowChips(canvas, data, r.item, palette, right: r.rect.right - 6, centreY: r.rect.center.dy, alpha: dragged ? 0.4 : 1);
        _text(
          canvas,
          flowOneLine(r.item.title),
          Offset(left, r.rect.center.dy),
          color: (matches.contains(id) ? palette.today : palette.text).withValues(alpha: dragged ? 0.4 : 1),
          maxWidth: r.rect.right - left - 6 - chips,
        );
      }
    }
    if (editable && c.addRow.height > 0 && !hidden.contains('+${c.id}')) {
      _text(canvas, '+ Add step', Offset(c.addRow.left + 12, c.addRow.center.dy), color: palette.mutedText, size: 11);
    }
  }

  @override
  bool shouldRepaint(RoadmapPainter oldDelegate) =>
      !identical(oldDelegate.layout, layout) ||
      !identical(oldDelegate.data, data) ||
      oldDelegate.palette != palette ||
      oldDelegate.scroll != scroll ||
      oldDelegate.drag != drag ||
      oldDelegate.editable != editable ||
      !_sameSet(oldDelegate.selected, selected) ||
      !_sameSet(oldDelegate.matches, matches) ||
      !_sameSet(oldDelegate.hidden, hidden);
}

bool _sameSet(Set<String> a, Set<String> b) => a.length == b.length && a.containsAll(b);

// A tracker's column says what it is: Inbox, Triage, or the phase's state.
String? _trackerLabel(FlowItem i) => switch (i.trackerKind) {
  FlowItemKind.inbox => 'Inbox',
  FlowItemKind.triage => 'Triage',
  FlowItemKind.phase => switch (i.trackerState) {
    FlowPhaseStateValue.active => 'Active',
    FlowPhaseStateValue.later => 'Later',
    FlowPhaseStateValue.done => 'Done',
    _ => null,
  },
  _ => null,
};
