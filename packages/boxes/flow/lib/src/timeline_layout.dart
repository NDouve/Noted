// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:noted_core/noted_core.dart';

import 'tracker_support.dart';

/// The height of one row of the list and the timeline.
const double flowRowHeight = 28;

/// The height of the time axis above the timeline (and the list's column
/// headings).
const double flowAxisHeight = 32;

/// The width of the list column beside the timeline.
const double flowListWidth = 400;

/// How far the link handle sits right of a bar's end, and its radius.
const double flowLinkHandleGap = 8;
const double flowLinkHandleRadius = 4;

/// How close to a bar's edge a press resizes instead of moving.
const double flowEdgeGrip = 6;

/// The width of one day at [zoom].
double flowDayWidth(FlowZoom zoom) => switch (zoom) {
  FlowZoom.day => 32,
  FlowZoom.week => 14,
  FlowZoom.month => 4,
  FlowZoom.quarter => 1.5,
};

/// One row of the list and the timeline: a lane heading or an item.
final class TimelineRow {
  const TimelineRow.lane(this.lane, this.top) : item = null, depth = 0, loop = false;

  const TimelineRow.item(FlowItem this.item, this.top, {required this.depth, required this.loop}) : lane = null;

  /// The lane a heading row names (null: "No lane"); null on an item row.
  final FlowGroup? lane;

  /// The item of an item row.
  final FlowItem? item;

  /// From the top of the rows (below the axis).
  final double top;

  /// Indent level in the tree.
  final int depth;

  /// The item is a root because its parent chain loops ("Loop" badge).
  final bool loop;

  bool get isLane => item == null;

  @override
  bool operator ==(Object other) =>
      other is TimelineRow &&
      other.lane?.id == lane?.id &&
      other.item?.id == item?.id &&
      other.top == top &&
      other.depth == depth &&
      other.loop == loop;

  @override
  int get hashCode => Object.hash(lane?.id, item?.id, top, depth, loop);
}

/// Where everything of a timeline goes, computed from the data alone, so
/// the same data always gives the same layout. Coordinates are in content
/// space: x from [firstDay], y from the top of the rows.
final class TimelineLayout {
  TimelineLayout._({
    required this.rows,
    required this.firstDay,
    required this.lastDay,
    required this.dayWidth,
    required this.bars,
    required this.milestones,
  });

  final List<TimelineRow> rows;

  /// The first and last day shown.
  final int firstDay;
  final int lastDay;

  final double dayWidth;

  /// Each item with both dates: its bar.
  final Map<String, Rect> bars;

  /// Each item with one date: the milestone's centre.
  final Map<String, Offset> milestones;

  double get contentWidth => (lastDay - firstDay + 1) * dayWidth;
  double get contentHeight => rows.length * flowRowHeight;

  double xOfDay(int day) => (day - firstDay) * dayWidth;

  /// The day under content x [x].
  int dayAt(double x) => firstDay + (x / dayWidth).floor();

  /// The row at content y [y], or null.
  TimelineRow? rowAt(double y) {
    if (y < 0) return null;
    final i = (y / flowRowHeight).floor();
    return i < rows.length ? rows[i] : null;
  }

  /// The index of the row of item [id], or -1.
  int rowOf(String id) => rows.indexWhere((r) => r.item?.id == id);

  /// The item whose bar or milestone is at content point [p], if any.
  String? itemAt(Offset p) {
    for (final e in bars.entries) {
      if (e.value.inflate(2).contains(p)) return e.key;
    }
    for (final e in milestones.entries) {
      if ((e.value - p).distance <= 8) return e.key;
    }
    return null;
  }

  /// The right end of item [id]'s mark, where its links start; null when it
  /// has no dates.
  Offset? endOf(String id) {
    final b = bars[id];
    if (b != null) return b.centerRight;
    final m = milestones[id];
    return m == null ? null : m + const Offset(6, 0);
  }

  /// The left end of item [id]'s mark, where links to it arrive.
  Offset? startOf(String id) {
    final b = bars[id];
    if (b != null) return b.centerLeft;
    final m = milestones[id];
    return m == null ? null : m - const Offset(6, 0);
  }

  /// The link handle of item [id]: right of its end.
  Offset? handleOf(String id) {
    final e = endOf(id);
    return e == null ? null : e + const Offset(flowLinkHandleGap, 0);
  }
}

/// Lays out [data]'s timeline at [zoom]. Rows come from [flowTree]: a lane
/// heading for each lane when there are groups, then its items indented by
/// depth. With [statusFilter] only items of that status are listed (their
/// depth is kept). The days shown run from a week before the earliest date
/// (or [today]) to two weeks after the latest. With [only] (a drill-down)
/// just those items and the links between them are laid out.
TimelineLayout layoutTimeline(
  FlowData data, {
  required FlowZoom zoom,
  required int today,
  String? statusFilter,
  Set<String>? only,
  FlowTrackerSort sort = FlowTrackerSort.stored,
}) {
  data = flowViewData(data, only: only, sort: sort);
  final lanes = flowTree(data);
  final rows = <TimelineRow>[];
  final showLanes = data.groups.isNotEmpty;
  for (final lane in lanes) {
    if (showLanes) rows.add(TimelineRow.lane(lane.group, rows.length * flowRowHeight));
    for (final r in lane.rows) {
      if (statusFilter != null && data.statusOf(r.item)?.id != statusFilter) continue;
      rows.add(TimelineRow.item(r.item, rows.length * flowRowHeight, depth: r.depth, loop: r.loop));
    }
  }

  var lo = today, hi = today;
  for (final i in data.items) {
    for (final d in [i.startDay, i.endDay]) {
      if (d == null) continue;
      lo = math.min(lo, d);
      hi = math.max(hi, d);
    }
  }
  final firstDay = lo - 7;
  final lastDay = math.max(hi + 14, firstDay + 35);
  final dw = flowDayWidth(zoom);

  final bars = <String, Rect>{};
  final milestones = <String, Offset>{};
  for (var i = 0; i < rows.length; i++) {
    final item = rows[i].item;
    if (item == null) continue;
    final s = item.startDay, e = item.endDay;
    final top = rows[i].top;
    if (s != null && e != null) {
      final a = math.min(s, e), b = math.max(s, e);
      bars[item.id] = Rect.fromLTWH((a - firstDay) * dw, top + 6, (b - a + 1) * dw, flowRowHeight - 12);
    } else if (s != null || e != null) {
      final d = (s ?? e)!;
      milestones[item.id] = Offset((d - firstDay) * dw + dw / 2, top + flowRowHeight / 2);
    }
  }
  return TimelineLayout._(
    rows: rows,
    firstDay: firstDay,
    lastDay: lastDay,
    dayWidth: dw,
    bars: bars,
    milestones: milestones,
  );
}
