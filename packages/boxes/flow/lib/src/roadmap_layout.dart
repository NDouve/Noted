// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:noted_core/noted_core.dart';

import 'tracker_support.dart';

/// The width of a Roadmap column.
const double roadmapColumnWidth = 240;

/// The gap between columns and around the content.
const double roadmapGap = 12;

/// The height of a column header: title, "4 of 7 done", the status bar and
/// the state label.
const double roadmapHeaderHeight = 84;

/// The height of a step row and of the "+ Add step" row.
const double roadmapRowHeight = 28;

/// The indent per depth level, up to [roadmapMaxIndentLevels] levels.
const double roadmapIndent = 16;
const int roadmapMaxIndentLevels = 3;

/// The size of a status badge and of a collapse chevron.
const double roadmapBadge = 10;
const double roadmapChevron = 14;

/// The horizontal room a drop needs right of a row's text start to make the
/// dragged step that row's child.
const double roadmapDropIndent = 32;

/// One step row of a column.
final class RoadmapRow {
  const RoadmapRow({
    required this.item,
    required this.depth,
    required this.rect,
    required this.indent,
    required this.hasChildren,
    required this.collapsed,
    required this.lastChild,
  });

  final FlowItem item;

  /// 1 for a child of the phase.
  final int depth;

  /// The row, in content space.
  final Rect rect;

  /// Where the row's chevron or badge starts, from [rect]'s left.
  final double indent;

  final bool hasChildren;
  final bool collapsed;

  /// The id of the row's last child (in tree order), for a drop under it.
  final String? lastChild;

  /// The depth is written as a number: the indent stopped growing.
  bool get showsDepth => depth > roadmapMaxIndentLevels;

  Rect get chevron => Rect.fromLTWH(rect.left + indent, rect.top + (rect.height - roadmapChevron) / 2, roadmapChevron, roadmapChevron);

  Rect get badge => Rect.fromLTWH(
    rect.left + indent + roadmapChevron + 4,
    rect.top + (rect.height - roadmapBadge) / 2,
    roadmapBadge,
    roadmapBadge,
  );

  /// Where the title starts.
  double get textLeft => badge.right + 6;
}

/// One column: a phase with its header and rows.
final class RoadmapColumn {
  const RoadmapColumn({required this.phase, required this.index, required this.rect, required this.rows, required this.addRow});

  final FlowPhase phase;
  final int index;

  /// The whole column, header to the "+ Add step" row.
  final Rect rect;
  final List<RoadmapRow> rows;
  final Rect addRow;

  String get id => phase.item.id;

  Rect get header => Rect.fromLTWH(rect.left, rect.top, rect.width, roadmapHeaderHeight);

  /// The phase's status badge in the header.
  Rect get badge => Rect.fromLTWH(rect.left + 8, rect.top + 13, roadmapBadge, roadmapBadge);

  /// The phase title in the header (a tap opens the drill-down menu).
  Rect get title => Rect.fromLTWH(rect.left + 8 + roadmapBadge + 6, rect.top + 6, rect.width - 30 - roadmapBadge, 24);

  /// The bar split by status.
  Rect get bar => Rect.fromLTWH(rect.left + 8, rect.top + 52, rect.width - 16, 6);
}

/// Where a dragged step would land: `move{id, parent, after}`.
final class RoadmapDrop {
  const RoadmapDrop({required this.parent, required this.after, required this.marker});

  final String parent;

  /// The sibling it goes after, or null for first.
  final String? after;

  /// The line drawn at the drop place, in content space.
  final Rect marker;
}

/// The Roadmap laid out from [flowRollup].
final class RoadmapLayout {
  RoadmapLayout._(this.columns, this.addPhase, this.contentWidth, this.contentHeight);

  final List<RoadmapColumn> columns;

  /// The "+ Add phase" column on the right.
  final Rect addPhase;
  final double contentWidth;
  final double contentHeight;

  late final Map<String, RoadmapColumn> byPhase = {for (final c in columns) c.id: c};
  late final Map<String, (RoadmapColumn, RoadmapRow)> byRow = {
    for (final c in columns)
      for (final r in c.rows) r.item.id: (c, r),
  };

  RoadmapColumn? columnAt(Offset p) {
    for (final c in columns) {
      if (p.dx >= c.rect.left && p.dx < c.rect.right) return c;
    }
    return null;
  }

  /// The column whose header holds [p].
  RoadmapColumn? headerAt(Offset p) {
    final c = columnAt(p);
    return c != null && c.header.contains(p) ? c : null;
  }

  /// The row under [p].
  RoadmapRow? rowAt(Offset p) {
    final c = columnAt(p);
    if (c == null) return null;
    for (final r in c.rows) {
      if (r.rect.contains(p)) return r;
    }
    return null;
  }

  /// The item (row or phase) under [p].
  String? itemAt(Offset p) => rowAt(p)?.item.id ?? headerAt(p)?.id;

  /// The item whose status badge is under [p] (a little slack around it).
  String? badgeAt(Offset p) {
    final h = headerAt(p);
    if (h != null) return h.badge.inflate(4).contains(p) ? h.id : null;
    final r = rowAt(p);
    return r != null && r.badge.inflate(4).contains(p) ? r.item.id : null;
  }

  /// The row whose collapse chevron is under [p].
  String? chevronAt(Offset p) {
    final r = rowAt(p);
    return r != null && r.hasChildren && r.chevron.inflate(3).contains(p) ? r.item.id : null;
  }

  /// The phase whose header title is under [p].
  String? titleAt(Offset p) {
    final h = headerAt(p);
    return h != null && h.title.contains(p) ? h.id : null;
  }

  /// The phase whose "+ Add step" row is under [p].
  String? addRowAt(Offset p) {
    final c = columnAt(p);
    return c != null && c.addRow.contains(p) ? c.id : null;
  }

  bool addPhaseAt(Offset p) => addPhase.contains(p);

  /// Where step [id] dropped at [p] would go, or null for no drop target
  /// (outside the columns, onto itself, or into its own subtree).
  ///
  /// Over a row: below it, as the phase's step after the row's top-level
  /// step; far enough right ([roadmapDropIndent]), as the row's last child.
  /// Over the header: the phase's first step. Below the rows: its last.
  RoadmapDrop? dropAt(FlowData data, String id, Offset p) {
    final c = columnAt(p);
    if (c == null) return null;
    final inside = flowScopeOf(data, id);
    final left = c.rect.left + 4;
    final w = c.rect.width - 8;
    RoadmapDrop? drop(String parent, String? after, double y) {
      if (inside.contains(parent) || after == id) return null;
      return RoadmapDrop(parent: parent, after: after, marker: Rect.fromLTWH(left, y - 1, w, 2));
    }

    if (p.dy < c.header.bottom) return drop(c.id, null, c.header.bottom);
    final rows = c.rows;
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      if (p.dy < r.rect.top || p.dy >= r.rect.bottom) continue;
      if (p.dx >= r.textLeft + roadmapDropIndent) return drop(r.item.id, r.lastChild, r.rect.bottom);
      // After the top-level step at or above this row, below its subtree.
      var t = i;
      while (t > 0 && rows[t].depth > 1) {
        t--;
      }
      final top = rows[t];
      if (top.item.id == id) return null;
      var k = t + 1;
      while (k < rows.length && rows[k].depth > 1) {
        k++;
      }
      return drop(c.id, top.item.id, rows[k - 1].rect.bottom);
    }
    String? last;
    for (final r in rows) {
      if (r.depth == 1) last = r.item.id;
    }
    if (last == id) return null;
    return drop(c.id, last, rows.isEmpty ? c.header.bottom : rows.last.rect.bottom);
  }
}

/// Lays out [data]'s Roadmap: one column per phase of [flowRollup], 240 px
/// wide, left to right; each column's descendants as rows indented by depth
/// (up to [roadmapMaxIndentLevels]); the children of an item in [collapsed]
/// are not shown. A tracker's Done phase is folded to its header unless it is in
/// [expandedDone] or [foldDone] is false (a view with no way to open it).
RoadmapLayout layoutRoadmap(
  FlowData data, {
  Set<String> collapsed = const {},
  Set<String>? only,
  FlowTrackerSort sort = FlowTrackerSort.stored,
  Set<String> expandedDone = const {},
  bool foldDone = true,
}) {
  data = flowViewData(data, only: only, sort: sort);
  var phases = flowRollup(data);
  if (data.isTracker) phases = flowTrackerColumns(data, phases);
  final columns = <RoadmapColumn>[];
  var x = roadmapGap;
  var bottom = 0.0;
  for (final (i, p) in phases.indexed) {
    final rows = <RoadmapRow>[];
    var y = roadmapGap + roadmapHeaderHeight;
    int? hideBelow;
    // A tracker's Done phase is collapsed to its header unless expanded.
    final folded = foldDone && data.isTracker && flowIsDonePhase(p.item) && !expandedDone.contains(p.item.id);
    for (var k = 0; k < p.rows.length && !folded; k++) {
      final r = p.rows[k];
      if (hideBelow != null) {
        if (r.depth > hideBelow) continue;
        hideBelow = null;
      }
      final hasChildren = k + 1 < p.rows.length && p.rows[k + 1].depth > r.depth;
      String? lastChild;
      if (hasChildren) {
        for (var j = k + 1; j < p.rows.length && p.rows[j].depth > r.depth; j++) {
          if (p.rows[j].depth == r.depth + 1) lastChild = p.rows[j].item.id;
        }
      }
      final isCollapsed = hasChildren && collapsed.contains(r.item.id);
      final level = math.min(r.depth, roadmapMaxIndentLevels) - 1;
      rows.add(
        RoadmapRow(
          item: r.item,
          depth: r.depth,
          rect: Rect.fromLTWH(x, y, roadmapColumnWidth, roadmapRowHeight),
          indent: 4 + level * roadmapIndent,
          hasChildren: hasChildren,
          collapsed: isCollapsed,
          lastChild: lastChild,
        ),
      );
      y += roadmapRowHeight;
      if (isCollapsed) hideBelow = r.depth;
    }
    final addRow = folded ? Rect.fromLTWH(x, y, 0, 0) : Rect.fromLTWH(x, y, roadmapColumnWidth, roadmapRowHeight);
    if (!folded) y += roadmapRowHeight;
    columns.add(
      RoadmapColumn(
        phase: p,
        index: i,
        rect: Rect.fromLTRB(x, roadmapGap, x + roadmapColumnWidth, y),
        rows: rows,
        addRow: addRow,
      ),
    );
    bottom = math.max(bottom, y);
    x += roadmapColumnWidth + roadmapGap;
  }
  final addPhase = Rect.fromLTWH(x, roadmapGap, roadmapColumnWidth, roadmapHeaderHeight);
  bottom = math.max(bottom, addPhase.bottom);
  return RoadmapLayout._(columns, addPhase, addPhase.right + roadmapGap, bottom + roadmapGap);
}
