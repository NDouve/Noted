// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:noted_core/noted_core.dart';

import 'tracker_support.dart';

/// The size of one card of the org chart.
const double orgCardWidth = 176;
const double orgCardHeight = 64;

/// The space between two cards side by side, and between two levels.
const double orgGapX = 24;
const double orgGapY = 48;

/// The space around the chart.
const double orgPadding = 24;

/// The radius of the collapse toggle under a card with children.
const double orgToggleRadius = 8;

/// One tree edge: [parent] above [child].
typedef OrgEdge = ({String parent, String child});

/// One `reports` link drawn as a dotted line between two shown cards. When an
/// end is inside a collapsed subtree, the line goes to the collapsed card.
typedef OrgReportsLine = ({String linkId, String from, String to});

/// Where everything of an org chart goes, computed from the data and the
/// collapsed items alone, so the same inputs always give the same layout.
///
/// The tree is [flowTree]'s: hierarchy is `parent` only, each loop broken at
/// its smallest id. `reports` links are drawn but never change the tree.
/// Coordinates are in content space at zoom 1.
final class OrgLayout {
  OrgLayout._({
    required this.order,
    required this.cards,
    required this.edges,
    required this.reports,
    required this.loops,
    required this.withChildren,
    required this.hidden,
    required this.contentWidth,
    required this.contentHeight,
  });

  /// The shown items, in tree order (lane after lane, pre-order).
  final List<String> order;

  /// Each shown item's card.
  final Map<String, Rect> cards;

  /// The tree edges between shown cards, in tree order.
  final List<OrgEdge> edges;

  /// The dotted `reports` lines, by link id.
  final List<OrgReportsLine> reports;

  /// The items that are roots only because their `parent` chain loops
  /// ("Loop" badge).
  final Set<String> loops;

  /// The shown items that have children in the tree (shown or collapsed).
  final Set<String> withChildren;

  /// For each collapsed item shown, how many items its collapse hides.
  final Map<String, int> hidden;

  final double contentWidth;
  final double contentHeight;

  /// The shown item whose card holds [p], or null.
  String? itemAt(Offset p) {
    for (final id in order) {
      if (cards[id]!.contains(p)) return id;
    }
    return null;
  }

  /// The status badge of item [id]'s card.
  Rect? badgeOf(String id) {
    final c = cards[id];
    return c == null ? null : orgBadgeRect(c);
  }

  /// The item whose status badge holds [p], or null.
  String? badgeAt(Offset p) {
    for (final id in order) {
      if (orgBadgeRect(cards[id]!).contains(p)) return id;
    }
    return null;
  }

  /// The centre of item [id]'s collapse toggle, or null when it has no
  /// children.
  Offset? toggleOf(String id) {
    final c = cards[id];
    if (c == null || !withChildren.contains(id)) return null;
    return orgToggleCentre(c);
  }

  /// The item whose collapse toggle holds [p], or null.
  String? toggleAt(Offset p) {
    for (final id in withChildren) {
      final t = toggleOf(id);
      if (t != null && (t - p).distance <= orgToggleRadius + 3) return id;
    }
    return null;
  }

  @override
  bool operator ==(Object other) {
    if (other is! OrgLayout ||
        other.contentWidth != contentWidth ||
        other.contentHeight != contentHeight ||
        other.order.length != order.length ||
        other.edges.length != edges.length ||
        other.reports.length != reports.length) {
      return false;
    }
    for (var i = 0; i < order.length; i++) {
      if (other.order[i] != order[i] || other.cards[order[i]] != cards[order[i]]) return false;
    }
    for (var i = 0; i < edges.length; i++) {
      if (other.edges[i] != edges[i]) return false;
    }
    for (var i = 0; i < reports.length; i++) {
      if (other.reports[i] != reports[i]) return false;
    }
    return _sameSet(other.loops, loops) && _sameSet(other.withChildren, withChildren) && _sameMap(other.hidden, hidden);
  }

  @override
  int get hashCode => Object.hash(order.length, contentWidth, contentHeight);
}

bool _sameSet(Set<String> a, Set<String> b) => a.length == b.length && a.containsAll(b);

bool _sameMap(Map<String, int> a, Map<String, int> b) =>
    a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

/// The status badge inside [card]: bottom left.
Rect orgBadgeRect(Rect card) => Rect.fromLTWH(card.left + 8, card.bottom - 22, 104, 16);

/// The collapse toggle's centre under [card].
Offset orgToggleCentre(Rect card) => Offset(card.center.dx, card.bottom + orgToggleRadius + 4);

/// Lays out [data] as a top-down tree.
///
/// Every root of [flowTree], lane after lane, starts a tree; the trees sit
/// side by side. Each shown leaf takes the next slot from the left, and each
/// parent is centred over its first and last shown child, so no two cards
/// overlap. The children of an item in [collapsed] are not shown. With
/// [only] (a drill-down) just those items and the links between them are
/// laid out.
OrgLayout layoutOrgChart(FlowData data, {Set<String> collapsed = const {}, Set<String>? only, FlowTrackerSort sort = FlowTrackerSort.stored}) {
  data = flowViewData(data, only: only, sort: sort);
  final rows = flowTreeRows(data);
  final n = rows.length;

  // The tree parent of each row (an index into rows), from the pre-order
  // depths: the last row one level up.
  final parentOf = List<int>.filled(n, -1);
  final stack = <int>[];
  final hasKids = List<bool>.filled(n, false);
  for (var i = 0; i < n; i++) {
    final d = rows[i].depth;
    while (stack.length > d) {
      stack.removeLast();
    }
    if (stack.isNotEmpty) {
      parentOf[i] = stack.last;
      hasKids[stack.last] = true;
    }
    stack.add(i);
  }

  // Which rows are shown: none below a collapsed item.
  final shown = List<bool>.filled(n, false);
  final hidden = <String, int>{};
  int? hideBelow; // the depth of the collapsed item whose subtree is skipped
  int? hiddenBy; // that item's row
  for (var i = 0; i < n; i++) {
    final row = rows[i];
    if (hideBelow != null && row.depth > hideBelow) {
      final id = rows[hiddenBy!].item.id;
      hidden[id] = (hidden[id] ?? 0) + 1;
      continue;
    }
    hideBelow = null;
    hiddenBy = null;
    shown[i] = true;
    if (hasKids[i] && collapsed.contains(row.item.id)) {
      hideBelow = row.depth;
      hiddenBy = i;
    }
  }

  // Leaves take slots left to right; parents are centred over their shown
  // children. Pre-order puts children after their parent, so a reverse pass
  // sees every child before its parent.
  final x = List<double>.filled(n, 0);
  final firstKid = List<int>.filled(n, -1);
  final lastKid = List<int>.filled(n, -1);
  for (var i = 0; i < n; i++) {
    if (!shown[i]) continue;
    final p = parentOf[i];
    if (p >= 0) {
      if (firstKid[p] < 0) firstKid[p] = i;
      lastKid[p] = i;
    }
  }
  var slots = 0;
  for (var i = 0; i < n; i++) {
    if (shown[i] && firstKid[i] < 0) x[i] = (slots++).toDouble();
  }
  for (var i = n - 1; i >= 0; i--) {
    if (shown[i] && firstKid[i] >= 0) x[i] = (x[firstKid[i]] + x[lastKid[i]]) / 2;
  }

  final order = <String>[];
  final cards = <String, Rect>{};
  final edges = <OrgEdge>[];
  final loops = <String>{};
  final withChildren = <String>{};
  var maxDepth = 0;
  for (var i = 0; i < n; i++) {
    if (!shown[i]) continue;
    final row = rows[i];
    final id = row.item.id;
    order.add(id);
    cards[id] = Rect.fromLTWH(
      orgPadding + x[i] * (orgCardWidth + orgGapX),
      orgPadding + row.depth * (orgCardHeight + orgGapY),
      orgCardWidth,
      orgCardHeight,
    );
    maxDepth = math.max(maxDepth, row.depth);
    if (row.loop) loops.add(id);
    if (hasKids[i]) withChildren.add(id);
    final p = parentOf[i];
    if (p >= 0) edges.add((parent: rows[p].item.id, child: id));
  }

  // Reports lines, each end moved up to its nearest shown card.
  final rowOf = <String, int>{for (var i = 0; i < n; i++) rows[i].item.id: i};
  String? shownCard(String? id) {
    final start = rowOf[id];
    if (start == null) return null;
    var i = start;
    while (!shown[i]) {
      i = parentOf[i];
      if (i < 0) return null;
    }
    return rows[i].item.id;
  }

  final reports = <OrgReportsLine>[];
  for (final l in data.links) {
    if (l.shownKind != FlowLinkKind.reports) continue;
    final f = shownCard(l.from), t = shownCard(l.to);
    if (f == null || t == null || f == t) continue;
    reports.add((linkId: l.id, from: f, to: t));
  }

  return OrgLayout._(
    order: order,
    cards: cards,
    edges: edges,
    reports: reports,
    loops: loops,
    withChildren: withChildren,
    hidden: hidden,
    contentWidth: slots == 0 ? orgPadding * 2 : orgPadding * 2 + slots * (orgCardWidth + orgGapX) - orgGapX,
    contentHeight: n == 0
        ? orgPadding * 2
        : orgPadding * 2 + (maxDepth + 1) * (orgCardHeight + orgGapY) - orgGapY + orgToggleRadius * 2 + 4,
  );
}
