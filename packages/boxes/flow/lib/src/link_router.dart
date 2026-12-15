// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import 'package:noted_core/noted_core.dart' show FlowDirection;

// The Flowchart's link routing (task 9). Pure Dart, deterministic.
//
// Orthogonal routes by A* over a sparse grid made from the item boxes' edges
// inflated by [routeMargin]. A route may not enter the inflated box of an
// item that is not one of its two ends, bends cost, and the links on one
// side of a box leave it spread along that side, ordered by where they go.
// Links between the same two items (either direction, same kind, same
// violation state) share one route. Labels take the first free place along
// their route.
//
// Two boxes closer than twice the margin share their gap: each keeps half of
// it clear ([routeClearances]), so a route fits between them. The clear areas
// overlap only where the boxes themselves do.
//
// Guarantee, up to the grid cap ([routeMaxCells], about 250 scattered items):
// while no two boxes overlap, every link gets a route that passes behind no
// box that isn't one of its ends. Where boxes overlap (Manual) an end can be
// walled in. Then a second, limited search ([routeSoftExpansions]) takes the
// route through the fewest boxes, or the link is a [flowConnector] when it
// finds none. A flow whose grid would pass the cap draws every link with
// [flowConnector], which may pass behind boxes. A link is always drawn.

/// How far a route keeps from a box that isn't one of its ends: under half of
/// the gap between items. Less beside a box that is closer ([routeClearances]).
const double routeMargin = 12;

/// How far a route runs straight out of (or into) a box before it may turn, at
/// most: never past the clearance of that side.
const double routeStub = 12;

/// The most grid steps one search may expand. No search reaches it: a search
/// has four states per vertex ([routeMaxCells] at most), so this only stops a
/// search that has gone wrong.
const int routeMaxExpansions = routeMaxCells * 4;

/// The most grid steps the search that may pass through boxes may expand. It
/// runs only for an end that overlapping boxes wall in, and the estimate that
/// guides a search can't see the boxes in its way, so without a limit it
/// expands the whole grid for each such link.
const int routeSoftExpansions = 10000;

// The most vertices looked at to tell that an end is walled in.
const int _pocketMax = 2000;

/// The most grid vertices a search may use. A flow that needs more with the
/// middles of its channels drops them first; one that needs more with only
/// its box edges and stubs draws simple connectors ([flowConnector]) instead.
/// A search allocates 76 bytes per vertex: 46 MB at the cap.
const int routeMaxCells = 600000;

const double _bendCost = 40;
const double _crossCost = 3000;

enum RouteSide { top, right, bottom, left }

/// What routing did, for tests: how many times links were routed, how many
/// searches that took and how many grid steps they expanded.
final class RouteStats {
  int routings = 0, searches = 0, expansions = 0;
}

/// One link to route.
final class RouteLink {
  const RouteLink({required this.id, required this.from, required this.to, this.kind = 'depends', this.violated = false, this.label});

  final String id;
  final String from;
  final String to;
  final String kind;
  final bool violated;
  final String? label;
}

/// One route, shared by every link of its bundle.
final class RoutedEdge {
  const RoutedEdge({
    required this.leadId,
    required this.linkIds,
    required this.points,
    required this.arrowEnd,
    required this.arrowStart,
    required this.label,
    required this.labelRect,
  });

  /// The bundle's first link by id, whose direction the route has.
  final String leadId;
  final List<String> linkIds;

  /// From the first end's port to the second's.
  final List<Offset> points;

  /// A link of the bundle runs along the route, and a link runs against it.
  final bool arrowEnd;
  final bool arrowStart;

  /// The labels of the bundle joined with " · ", or null.
  final String? label;
  final Rect? labelRect;
}

/// The orthogonal connector from shape [a] to shape [b]: down or up between
/// their bottom and top middles when one is clear above the other, else
/// across between their sides, else around the right of both. The route a
/// link takes when the search finds none.
List<Offset> flowConnector(Rect a, Rect b) {
  const clear = 8.0;
  if (b.top >= a.bottom + clear) {
    final s = a.bottomCenter, e = b.topCenter;
    final y = (a.bottom + b.top) / 2;
    return [s, Offset(s.dx, y), Offset(e.dx, y), e];
  }
  if (b.bottom <= a.top - clear) {
    final s = a.topCenter, e = b.bottomCenter;
    final y = (a.top + b.bottom) / 2;
    return [s, Offset(s.dx, y), Offset(e.dx, y), e];
  }
  if (b.left >= a.right + clear) {
    final s = a.centerRight, e = b.centerLeft;
    final x = (a.right + b.left) / 2;
    return [s, Offset(x, s.dy), Offset(x, e.dy), e];
  }
  if (b.right <= a.left - clear) {
    final s = a.centerLeft, e = b.centerRight;
    final x = (a.left + b.right) / 2;
    return [s, Offset(x, s.dy), Offset(x, e.dy), e];
  }
  final s = a.centerRight, e = b.centerRight;
  final x = math.max(a.right, b.right) + 24;
  return [s, Offset(x, s.dy), Offset(x, e.dy), e];
}

/// Each box of [boxes] with the space a route keeps clear of it:
/// [routeMargin] on every side, or half the gap on the side that faces a
/// closer box. Two of the results overlap only where their boxes do.
/// [overlapping] is whether any two boxes overlap.
({List<Rect> areas, bool overlapping}) routeClearances(List<Rect> boxes) {
  final l = List.filled(boxes.length, routeMargin), t = List.of(l), r = List.of(l), b = List.of(l);
  var overlapping = false;
  for (var i = 0; i < boxes.length; i++) {
    final p = boxes[i];
    for (var j = i + 1; j < boxes.length; j++) {
      final q = boxes[j];
      final gx = math.max(q.left - p.right, p.left - q.right), gy = math.max(q.top - p.bottom, p.top - q.bottom);
      if (gx >= 2 * routeMargin || gy >= 2 * routeMargin) continue;
      if (gx < 0 && gy < 0) {
        overlapping = true;
        continue;
      }
      // Apart on both axes (diagonal): the wider gap keeps them apart.
      if (gx >= gy) {
        final (a, z) = p.left < q.left ? (i, j) : (j, i);
        r[a] = math.min(r[a], gx / 2);
        l[z] = math.min(l[z], gx / 2);
      } else {
        final (a, z) = p.top < q.top ? (i, j) : (j, i);
        b[a] = math.min(b[a], gy / 2);
        t[z] = math.min(t[z], gy / 2);
      }
    }
  }
  return (
    areas: [for (final (i, x) in boxes.indexed) Rect.fromLTRB(x.left - l[i], x.top - t[i], x.right + r[i], x.bottom + b[i])],
    overlapping: overlapping,
  );
}

(RouteSide, RouteSide) _sides(Rect a, Rect b, FlowDirection hint) {
  const clear = 8.0;
  final below = b.top >= a.bottom + clear, above = b.bottom <= a.top - clear;
  final right = b.left >= a.right + clear, left = b.right <= a.left - clear;
  final vertical = below || above, horizontal = right || left;
  if (vertical || horizontal) {
    final useVertical = vertical && horizontal
        ? switch (hint) {
            FlowDirection.tb => true,
            FlowDirection.lr => false,
            FlowDirection.auto => (b.center.dy - a.center.dy).abs() >= (b.center.dx - a.center.dx).abs(),
          }
        : vertical;
    if (useVertical) return below ? (RouteSide.bottom, RouteSide.top) : (RouteSide.top, RouteSide.bottom);
    return right ? (RouteSide.right, RouteSide.left) : (RouteSide.left, RouteSide.right);
  }
  return (RouteSide.right, RouteSide.right);
}

// Outward unit direction of a side, and the grid direction code (0 up, 1
// right, 2 down, 3 left).
int _dirOf(RouteSide s) => switch (s) {
  RouteSide.top => 0,
  RouteSide.right => 1,
  RouteSide.bottom => 2,
  RouteSide.left => 3,
};

const List<int> _dx = [0, 1, 0, -1];
const List<int> _dy = [-1, 0, 1, 0];

final class _Bundle {
  _Bundle(this.links);

  final List<RouteLink> links;
  RouteLink get lead => links.first;
  late RouteSide sideA, sideB;
  // The port is on the shape's outline, the edge point on its bounding
  // rectangle straight out from it, the stub [routeStub] beyond that.
  late Offset portA, portB, edgeA, edgeB, stubA, stubB;
}

/// The note shape's cut corner (the painter's fold).
const double _noteFold = 12;

/// The point on the outline of [r] drawn as [shape] where a link meets side
/// [side], at fraction [t] (0 to 1, exclusive) along the part of the side
/// that lies on the outline. Whole numbers. A decision's side is its two
/// slanted edges on that side of the centre.
Offset portOnShape(Rect r, String? shape, RouteSide side, double t) {
  final vertical = side == RouteSide.top || side == RouteSide.bottom;
  switch (shape) {
    case 'decision':
      if (vertical) {
        final x = (r.left + r.width * t).roundToDouble();
        final k = (x - r.center.dx).abs() / (r.width / 2);
        final dy = r.height / 2 * k;
        return Offset(x, side == RouteSide.top ? r.top + dy : r.bottom - dy).rounded;
      }
      final y = (r.top + r.height * t).roundToDouble();
      final k = (y - r.center.dy).abs() / (r.height / 2);
      final dx = r.width / 2 * k;
      return Offset(side == RouteSide.left ? r.left + dx : r.right - dx, y).rounded;
    case 'terminal':
      final rad = r.height / 2;
      if (vertical) {
        final x = (r.left + rad + (r.width - r.height) * t).roundToDouble();
        return Offset(x, side == RouteSide.top ? r.top : r.bottom);
      }
      final y = (r.top + r.height * t).roundToDouble();
      final dy = y - r.center.dy;
      final reach = r.width / 2 - rad + math.sqrt(math.max(0, rad * rad - dy * dy));
      return Offset(side == RouteSide.left ? r.center.dx - reach : r.center.dx + reach, y).rounded;
    case 'note':
      if (side == RouteSide.top) return Offset((r.left + (r.width - _noteFold) * t).roundToDouble(), r.top);
      if (side == RouteSide.right) return Offset(r.right, (r.top + _noteFold + (r.height - _noteFold) * t).roundToDouble());
  }
  return switch (side) {
    RouteSide.top => Offset((r.left + r.width * t).roundToDouble(), r.top),
    RouteSide.bottom => Offset((r.left + r.width * t).roundToDouble(), r.bottom),
    RouteSide.left => Offset(r.left, (r.top + r.height * t).roundToDouble()),
    RouteSide.right => Offset(r.right, (r.top + r.height * t).roundToDouble()),
  };
}


extension on Offset {
  Offset get rounded => Offset(dx.roundToDouble(), dy.roundToDouble());
}

final class _PortEnd {
  _PortEnd(this.bundle, this.isA, this.sortKey);

  final _Bundle bundle;
  final bool isA;
  final double sortKey;
}

/// The routes of the last few layouts, so an edit that changes nothing
/// routing depends on (a title that doesn't resize its box, a status) reuses
/// them. Routing depends on the boxes, the links (ends, kind, violation state,
/// label), the direction hint and the shapes, and on nothing else.
final class RouteCache {
  /// The routings kept: a drill-down and the whole box alternate.
  static const int keep = 4;

  final Map<String, List<RoutedEdge>> _entries = {};

  /// How often a routing was computed and how often it was reused.
  int computed = 0, reused = 0;

  /// What the searches did, over the routings computed.
  final RouteStats stats = RouteStats();
}

String _routeKey(Map<String, Rect> nodes, List<RouteLink> links, FlowDirection hint, Map<String, String> shapes, List<Rect> keepClear) {
  final b = StringBuffer()..write(hint.name);
  for (final r in keepClear) {
    b..write('|clear,')..write(r.left)..write(',')..write(r.top)..write(',')..write(r.width)..write(',')..write(r.height);
  }
  for (final id in nodes.keys.toList()..sort()) {
    final r = nodes[id]!;
    b..write('|')..write(id)..write(',')..write(r.left)..write(',')..write(r.top)..write(',')..write(r.width)..write(',')..write(r.height);
    final s = shapes[id];
    if (s != null) b..write(',')..write(s);
  }
  for (final l in links.toList()..sort((a, b) => a.id.compareTo(b.id))) {
    b..write('\n')..write(l.id)..write(',')..write(l.from)..write(',')..write(l.to)..write(',')..write(l.kind)..write(',')..write(l.violated)..write(',')..write(l.label ?? '');
  }
  return b.toString();
}

/// Routes [links] between the boxes [nodes]. [hint] is the layout's
/// direction, which decides the side a link leaves when two would do.
/// The result has one [RoutedEdge] per bundle, in order of the lead link's
/// id. A link with an end not in [nodes], or to itself, is left out. [shapes]
/// names the shape of an item that is not a plain box ("decision", "terminal"
/// or "note"): its links meet its outline, not its bounding rectangle.
/// [keepClear] are places no label goes (a group's title): a label is put
/// where it covers none of them when it can.
List<RoutedEdge> routeLinks(
  Map<String, Rect> nodes,
  List<RouteLink> links, {
  FlowDirection hint = FlowDirection.auto,
  int maxExpansions = routeMaxExpansions,
  Map<String, String> shapes = const {},
  List<Rect> keepClear = const [],
  RouteStats? stats,
  RouteCache? cache,
}) {
  if (cache == null) return _routeLinks(nodes, links, hint: hint, maxExpansions: maxExpansions, shapes: shapes, keepClear: keepClear, stats: stats);
  final key = _routeKey(nodes, links, hint, shapes, keepClear) + (maxExpansions == routeMaxExpansions ? '' : '#$maxExpansions');
  final known = cache._entries.remove(key);
  if (known != null) {
    cache._entries[key] = known;
    cache.reused++;
    return known;
  }
  cache.computed++;
  final made = _routeLinks(nodes, links, hint: hint, maxExpansions: maxExpansions, shapes: shapes, keepClear: keepClear, stats: stats ?? cache.stats);
  cache._entries[key] = made;
  while (cache._entries.length > RouteCache.keep) {
    cache._entries.remove(cache._entries.keys.first);
  }
  return made;
}

List<RoutedEdge> _routeLinks(
  Map<String, Rect> nodes,
  List<RouteLink> links, {
  FlowDirection hint = FlowDirection.auto,
  int maxExpansions = routeMaxExpansions,
  Map<String, String> shapes = const {},
  List<Rect> keepClear = const [],
  RouteStats? stats,
}) {
  // Bundles.
  final byKey = <String, List<RouteLink>>{};
  final sortedLinks = [
    for (final l in links)
      if (l.from != l.to && nodes.containsKey(l.from) && nodes.containsKey(l.to)) l,
  ]..sort((a, b) => a.id.compareTo(b.id));
  for (final l in sortedLinks) {
    final (lo, hi) = l.from.compareTo(l.to) <= 0 ? (l.from, l.to) : (l.to, l.from);
    (byKey['$lo\u0000$hi\u0000${l.kind}\u0000${l.violated}'] ??= []).add(l);
  }
  final bundles = [for (final b in byKey.values) _Bundle(b)]..sort((a, b) => a.lead.id.compareTo(b.lead.id));
  if (bundles.isEmpty) return const [];

  // The space kept clear of each box.
  final ids = nodes.keys.toList()..sort();
  final boxes = [for (final id in ids) nodes[id]!];
  final clear = routeClearances(boxes);
  final indexOf = {for (final (i, id) in ids.indexed) id: i};

  // Sides and ports.
  final ends = <String, List<_PortEnd>>{};
  for (final b in bundles) {
    final ra = nodes[b.lead.from]!, rb = nodes[b.lead.to]!;
    final (sa, sb) = _sides(ra, rb, hint);
    b.sideA = sa;
    b.sideB = sb;
    double along(RouteSide s, Rect other) => (s == RouteSide.top || s == RouteSide.bottom) ? other.center.dx : other.center.dy;
    (ends['${b.lead.from}|${sa.index}'] ??= []).add(_PortEnd(b, true, along(sa, rb)));
    (ends['${b.lead.to}|${sb.index}'] ??= []).add(_PortEnd(b, false, along(sb, ra)));
  }
  for (final e in ends.entries) {
    final bar = e.key.lastIndexOf('|');
    final r = nodes[e.key.substring(0, bar)]!;
    final side = RouteSide.values[int.parse(e.key.substring(bar + 1))];
    final area = clear.areas[indexOf[e.key.substring(0, bar)]!];
    final out = math.min(routeStub, switch (side) {
      RouteSide.top => r.top - area.top,
      RouteSide.right => area.right - r.right,
      RouteSide.bottom => area.bottom - r.bottom,
      RouteSide.left => r.left - area.left,
    });
    final list = e.value
      ..sort((x, y) {
        final c = x.sortKey.compareTo(y.sortKey);
        return c != 0 ? c : x.bundle.lead.id.compareTo(y.bundle.lead.id);
      });
    for (final (k, p) in list.indexed) {
      final t = (k + 1) / (list.length + 1);
      final id = e.key.substring(0, bar);
      final port = portOnShape(r, shapes[id], side, t);
      // The stub and the grid's line are outside the bounding rectangle,
      // straight out from the port.
      final edge = switch (side) {
        RouteSide.top => Offset(port.dx, r.top),
        RouteSide.bottom => Offset(port.dx, r.bottom),
        RouteSide.left => Offset(r.left, port.dy),
        RouteSide.right => Offset(r.right, port.dy),
      };
      final d = _dirOf(side);
      final stub = edge + Offset(_dx[d] * out, _dy[d] * out);
      if (p.isA) {
        p.bundle.portA = port;
        p.bundle.edgeA = edge;
        p.bundle.stubA = stub;
      } else {
        p.bundle.portB = port;
        p.bundle.edgeB = edge;
        p.bundle.stubB = stub;
      }
    }
  }

  final grid = _Grid(boxes, clear.areas, bundles);
  final routes = <List<Offset>>[];
  for (final b in bundles) {
    final ra = nodes[b.lead.from]!, rb = nodes[b.lead.to]!;
    final ia = indexOf[b.lead.from]!, ib = indexOf[b.lead.to]!;
    if (grid.tooBig) {
      routes.add(flowConnector(ra, rb));
      continue;
    }
    List<Offset>? route;
    // Only overlapping boxes can wall an end in. The search spreads from the
    // first end, so a walled-in second one is looked for before it.
    final walled = clear.overlapping && grid.walledIn(b.stubB, ia, ib, ra, rb);
    for (final soft in [if (!walled) false, true]) {
      final path = grid.search(b.stubA, _dirOf(b.sideA), b.stubB, (_dirOf(b.sideB) + 2) % 4, ia, ib, ra, rb, soft: soft, maxExpansions: soft ? math.min(maxExpansions, routeSoftExpansions) : maxExpansions);
      if (path != null) {
        // Two ends on one place can share their port: that is no line.
        final tidy = _tidy([b.portA, ...path, b.portB]);
        if (tidy.any((p) => p != tidy.first)) route = tidy;
        break;
      }
    }
    routes.add(route ?? flowConnector(ra, rb));
  }
  if (stats != null) {
    stats.routings++;
    stats.searches += grid.searches;
    stats.expansions += grid.expansions;
  }

  // Labels, in order of the lead link's id.
  final placed = <Rect>[];
  final out = <RoutedEdge>[];
  for (final (i, b) in bundles.indexed) {
    final pts = routes[i];
    final labels = <String>[];
    for (final l in b.links) {
      final t = l.label;
      if (t != null && t.isNotEmpty && !labels.contains(t)) labels.add(t);
    }
    final text = labels.isEmpty ? null : labels.join(' · ');
    Rect? rect;
    if (text != null) {
      rect = _placeLabel(pts, text, [...nodes.values, ...keepClear], placed);
      placed.add(rect);
    }
    final lead = b.lead;
    out.add(
      RoutedEdge(
        leadId: lead.id,
        linkIds: [for (final l in b.links) l.id],
        points: pts,
        arrowEnd: b.links.any((l) => l.from == lead.from),
        arrowStart: b.links.any((l) => l.from != lead.from),
        label: text,
        labelRect: rect,
      ),
    );
  }
  return out;
}

/// The size a label of [text] takes (an estimate: the painter draws it in one
/// line, cut at 160 px).
Offset estimateLabelSize(String text) => Offset(math.min(168.0, text.length * 6.2 + 8), 20);

Rect _placeLabel(List<Offset> pts, String text, Iterable<Rect> boxes, List<Rect> placed) {
  final size = estimateLabelSize(text);
  final segments = <(Offset, Offset)>[
    for (var i = 0; i + 1 < pts.length; i++)
      if (pts[i] != pts[i + 1]) (pts[i], pts[i + 1]),
  ];
  final order = [for (var i = 0; i < segments.length; i++) i]
    ..sort((a, b) {
      final c = (segments[b].$2 - segments[b].$1).distance.compareTo((segments[a].$2 - segments[a].$1).distance);
      return c != 0 ? c : a.compareTo(b);
    });
  final candidates = <Offset>[
    for (final i in order) (segments[i].$1 + segments[i].$2) / 2,
    for (final f in const [1 / 3, 2 / 3])
      for (final i in order) segments[i].$1 + (segments[i].$2 - segments[i].$1) * f,
  ];
  if (candidates.isEmpty) candidates.add(pts.first);
  Rect at(Offset c) => Rect.fromCenter(center: c, width: size.dx, height: size.dy);
  double covered(Rect r) {
    var a = 0.0;
    for (final b in [...boxes, ...placed]) {
      final i = r.intersect(b);
      if (i.width > 0 && i.height > 0) a += i.width * i.height;
    }
    return a;
  }

  Rect? least;
  var leastArea = double.infinity;
  for (final c in candidates) {
    final r = at(c);
    final a = covered(r);
    if (a == 0) return r;
    if (a < leastArea) {
      leastArea = a;
      least = r;
    }
  }
  return least!;
}

// [pts] without repeated points and without the middle of three on a line.
List<Offset> _tidy(List<Offset> pts) {
  final out = <Offset>[];
  for (final p in pts) {
    if (out.isNotEmpty && out.last == p) continue;
    while (out.length >= 2) {
      final a = out[out.length - 2], b = out.last;
      if ((a.dx == b.dx && b.dx == p.dx) || (a.dy == b.dy && b.dy == p.dy)) {
        out.removeLast();
      } else {
        break;
      }
    }
    out.add(p);
  }
  return out;
}

// The sparse grid: the lines are the edges of the boxes' clear areas, the ports' and
// stubs' lines, an outer ring and the middle of each wide channel.
final class _Grid {
  _Grid(List<Rect> boxes, List<Rect> areas, List<_Bundle> bundles) {
    final xset = <double>{}, yset = <double>{};
    for (final r in areas) {
      xset..add(r.left)..add(r.right);
      yset..add(r.top)..add(r.bottom);
    }
    for (final b in bundles) {
      for (final p in [b.stubA, b.stubB, b.edgeA, b.edgeB]) {
        xset.add(p.dx);
        yset.add(p.dy);
      }
    }
    var minX = double.infinity, maxX = -double.infinity, minY = double.infinity, maxY = -double.infinity;
    for (final r in boxes) {
      minX = math.min(minX, r.left);
      maxX = math.max(maxX, r.right);
      minY = math.min(minY, r.top);
      maxY = math.max(maxY, r.bottom);
    }
    xset..add(minX - 3 * routeMargin)..add(maxX + 3 * routeMargin);
    yset..add(minY - 3 * routeMargin)..add(maxY + 3 * routeMargin);
    final sx = xset.toList()..sort(), sy = yset.toList()..sort();
    // Coarsening: the channel middles are the first lines to go; a flow whose
    // box edges and stubs alone fill more than [routeMaxCells] is not routed.
    xs = _withMiddles(sx);
    ys = _withMiddles(sy);
    if (xs.length * ys.length > routeMaxCells) {
      xs = sx;
      ys = sy;
      coarse = true;
    }
    w = xs.length;
    h = ys.length;
    tooBig = w * h > routeMaxCells;
    if (tooBig) {
      first = hFirst = vFirst = Int32List(0);
      cost = Float64List(0);
      parent = stamp = Int32List(0);
      return;
    }
    first = Int32List(w * h)..fillRange(0, w * h, -1);
    hFirst = Int32List(w * h)..fillRange(0, w * h, -1);
    vFirst = Int32List(w * h)..fillRange(0, w * h, -1);
    for (var k = 0; k < areas.length; k++) {
      final r = areas[k];
      final il = _find(xs, r.left), ir = _find(xs, r.right), jt = _find(ys, r.top), jb = _find(ys, r.bottom);
      for (var j = jt + 1; j < jb; j++) {
        for (var i = il + 1; i < ir; i++) {
          _mark(first, extra, 0, j * w + i, k);
        }
        for (var i = il; i < ir; i++) {
          _mark(hFirst, extra, 1, j * w + i, k);
        }
      }
      for (var i = il + 1; i < ir; i++) {
        for (var j = jt; j < jb; j++) {
          _mark(vFirst, extra, 2, j * w + i, k);
        }
      }
    }
    final n = w * h * 4;
    cost = Float64List(n);
    parent = Int32List(n);
    stamp = Int32List(n);
  }

  late List<double> xs, ys;
  var coarse = false;
  late final int w, h;
  late final bool tooBig;
  late final Int32List first, hFirst, vFirst;
  // The second and later boxes covering a vertex or an edge: kind * (w*h) + index.
  final Map<int, List<int>> extra = {};
  late final Float64List cost;
  late final Int32List parent, stamp;
  var _generation = 0;
  var searches = 0, expansions = 0;
  final _heap = _Heap();

  static List<double> _withMiddles(List<double> v) {
    final out = <double>[];
    for (var i = 0; i < v.length; i++) {
      out.add(v[i]);
      if (i + 1 < v.length && v[i + 1] - v[i] >= 20) out.add(((v[i] + v[i + 1]) / 2).roundToDouble());
    }
    return out;
  }

  static int _find(List<double> v, double x) {
    var lo = 0, hi = v.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (v[mid] < x - 1e-9) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  void _mark(Int32List list, Map<int, List<int>> extra, int kind, int idx, int k) {
    if (list[idx] == -1) {
      list[idx] = k;
    } else {
      (extra[kind * w * h + idx] ??= []).add(k);
    }
  }

  // Whether the cell [idx] of [list] is covered by a box other than [ea] and [eb].
  bool _covered(Int32List list, int kind, int idx, int ea, int eb) {
    final f = list[idx];
    if (f == -1) return false;
    if (f != ea && f != eb) return true;
    final more = extra[kind * w * h + idx];
    return more != null && more.any((k) => k != ea && k != eb);
  }

  static bool _inside(Rect r, double x1, double y1, double x2, double y2) {
    // The open segment (x1,y1)-(x2,y2), axis-parallel, meets r's interior.
    if (y1 == y2) return y1 > r.top && y1 < r.bottom && math.max(x1, x2) > r.left && math.min(x1, x2) < r.right;
    return x1 > r.left && x1 < r.right && math.max(y1, y2) > r.top && math.min(y1, y2) < r.bottom;
  }

  /// Whether boxes other than the two ends close [from] (a stub point) in, so
  /// no route leaves it: every vertex it reaches is seen within [_pocketMax].
  bool walledIn(Offset from, int ea, int eb, Rect ra, Rect rb) {
    final s = _find(ys, from.dy) * w + _find(xs, from.dx);
    if (_vertexBlocked(s, ea, eb, ra, rb)) return true;
    final seen = <int>{s}, todo = <int>[s];
    while (todo.isNotEmpty) {
      final v = todo.removeLast();
      final i = v % w, j = v ~/ w;
      for (var d = 0; d < 4; d++) {
        final ni = i + _dx[d], nj = j + _dy[d];
        // The grid's outer ring is outside every box: not walled in.
        if (ni < 0 || nj < 0 || ni >= w || nj >= h) return false;
        final nv = nj * w + ni;
        if (seen.contains(nv)) continue;
        final horizontal = d == 1 || d == 3;
        if (_segmentOwnBlocked(ra, rb, xs[i], ys[j], xs[ni], ys[nj])) continue;
        if (_covered(horizontal ? hFirst : vFirst, horizontal ? 1 : 2, d == 1 || d == 2 ? v : nv, ea, eb)) continue;
        if (_vertexBlocked(nv, ea, eb, ra, rb)) continue;
        seen.add(nv);
        todo.add(nv);
        expansions++;
        if (seen.length > _pocketMax) return false;
      }
    }
    return true;
  }

  /// The grid vertices from [start] to [goal] (both stub points), as points;
  /// null when none. The route leaves in direction [startDir] and ends going
  /// [goalDir].
  List<Offset>? search(
    Offset start,
    int startDir,
    Offset goal,
    int goalDir,
    int ea,
    int eb,
    Rect ra,
    Rect rb, {
    required bool soft,
    required int maxExpansions,
  }) {
    final si = _find(xs, start.dx), sj = _find(ys, start.dy);
    final gi = _find(xs, goal.dx), gj = _find(ys, goal.dy);
    final startV = sj * w + si, goalV = gj * w + gi;
    if (startV == goalV) return [start];
    if (!soft && _vertexBlocked(startV, ea, eb, ra, rb)) return null;
    if (!soft && _vertexBlocked(goalV, ea, eb, ra, rb)) return null;
    if (_ownBlocked(ra, rb, xs[si], ys[sj]) || _ownBlocked(ra, rb, xs[gi], ys[gj])) return null;
    final gen = ++_generation;
    searches++;
    final heap = _heap..clear();
    final s0 = startV * 4 + startDir;
    stamp[s0] = gen;
    cost[s0] = 0;
    parent[s0] = -1;
    heap.push(_h(si, sj, gi, gj, startDir), 0, s0);
    var expanded = 0;
    final goalState = goalV * 4 + goalDir;
    while (heap.isNotEmpty) {
      final state = heap.pop();
      final g0 = cost[state];
      if (state == goalState) {
        final pts = <Offset>[];
        for (var s = state; s != -1; s = parent[s]) {
          final v = s >> 2;
          final p = Offset(xs[v % w], ys[v ~/ w]);
          if (pts.isEmpty || pts.last != p) pts.add(p);
        }
        return pts.reversed.toList();
      }
      expansions++;
      if (++expanded > maxExpansions) return null;
      final v = state >> 2, d = state & 3;
      final i = v % w, j = v ~/ w;
      for (var nd = 0; nd < 4; nd++) {
        if (nd == (d + 2) % 4) continue;
        final ni = i + _dx[nd], nj = j + _dy[nd];
        if (ni < 0 || nj < 0 || ni >= w || nj >= h) continue;
        final nv = nj * w + ni;
        // The edge, then the vertex it arrives at.
        final edgeIdx = nd == 1 ? v : (nd == 3 ? nv : (nd == 2 ? v : nv));
        final horizontal = nd == 1 || nd == 3;
        var step = (horizontal ? (xs[ni] - xs[i]).abs() : (ys[nj] - ys[j]).abs());
        if (_segmentOwnBlocked(ra, rb, xs[i], ys[j], xs[ni], ys[nj])) continue;
        final blockedEdge = _covered(horizontal ? hFirst : vFirst, horizontal ? 1 : 2, edgeIdx, ea, eb);
        final blockedVertex = _vertexBlocked(nv, ea, eb, ra, rb);
        if (blockedEdge || blockedVertex) {
          if (!soft) continue;
          step += _crossCost;
        }
        var ndir = nd;
        var add = step + (nd != d ? _bendCost : 0);
        if (nv == goalV) {
          // Arriving: the last turn into the box counts as a bend.
          if (nd != goalDir) add += _bendCost;
          ndir = goalDir;
        }
        final ns = nv * 4 + ndir;
        final c = g0 + add;
        if (stamp[ns] == gen && cost[ns] <= c) continue;
        stamp[ns] = gen;
        cost[ns] = c;
        parent[ns] = state;
        final hn = _h(ni, nj, gi, gj, ndir);
        heap.push(c + hn, hn, ns);
      }
    }
    return null;
  }

  // The least the rest of a route can cost from vertex (i, j) heading [d]: the
  // distance to the goal plus the bends it needs (a turn cannot reverse, so
  // heading away takes two). Never more than the true cost, so the search
  // still finds the cheapest route, with far fewer steps.
  double _h(int i, int j, int gi, int gj, int d) {
    final ddx = xs[gi] - xs[i], ddy = ys[gj] - ys[j];
    final dist = ddx.abs() + ddy.abs();
    if (dist == 0) return 0;
    final towardX = ddx > 0 ? 1 : 3, towardY = ddy > 0 ? 2 : 0;
    int bends;
    if (ddx == 0) {
      bends = d == towardY ? 0 : (d == (towardY + 2) % 4 ? 2 : 1);
    } else if (ddy == 0) {
      bends = d == towardX ? 0 : (d == (towardX + 2) % 4 ? 2 : 1);
    } else {
      bends = (d == towardX || d == towardY) ? 1 : 2;
    }
    return dist + bends * _bendCost;
  }

  bool _vertexBlocked(int v, int ea, int eb, Rect ra, Rect rb) => _covered(first, 0, v, ea, eb);

  // A point strictly inside either end box.
  bool _ownBlocked(Rect ra, Rect rb, double x, double y) =>
      (x > ra.left && x < ra.right && y > ra.top && y < ra.bottom) || (x > rb.left && x < rb.right && y > rb.top && y < rb.bottom);

  bool _segmentOwnBlocked(Rect ra, Rect rb, double x1, double y1, double x2, double y2) =>
      _inside(ra, x1, y1, x2, y2) || _inside(rb, x1, y1, x2, y2);
}

// A binary min-heap of (priority, tie, state): the smallest priority first,
// then the smallest tie (the estimate still to go, so among equal totals the
// deepest state), then the earliest pushed. Typed arrays, reused by
// [clear] between searches.
final class _Heap {
  Float64List _p = Float64List(1024), _t = Float64List(1024);
  Int32List _s = Int32List(1024), _n = Int32List(1024);
  int _len = 0, _count = 0;

  bool get isNotEmpty => _len > 0;

  void clear() {
    _len = 0;
    _count = 0;
  }

  bool _lessThan(double p, double t, int n, int j) => p != _p[j] ? p < _p[j] : (t != _t[j] ? t < _t[j] : n < _n[j]);

  void _grow() {
    final cap = _p.length * 2;
    _p = Float64List(cap)..setRange(0, _len, _p);
    _t = Float64List(cap)..setRange(0, _len, _t);
    _s = Int32List(cap)..setRange(0, _len, _s);
    _n = Int32List(cap)..setRange(0, _len, _n);
  }

  void push(double priority, double tie, int state) {
    if (_len == _p.length) _grow();
    final n = _count++;
    var i = _len++;
    while (i > 0) {
      final up = (i - 1) >> 1;
      if (!_lessThan(priority, tie, n, up)) break;
      _p[i] = _p[up];
      _t[i] = _t[up];
      _s[i] = _s[up];
      _n[i] = _n[up];
      i = up;
    }
    _p[i] = priority;
    _t[i] = tie;
    _s[i] = state;
    _n[i] = n;
  }

  int pop() {
    final top = _s[0];
    final last = --_len;
    if (last == 0) return top;
    final p = _p[last], t = _t[last], s = _s[last], n = _n[last];
    var i = 0;
    while (true) {
      final l = 2 * i + 1;
      if (l >= last) break;
      var m = l;
      final r = l + 1;
      if (r < last && _lessThan(_p[r], _t[r], _n[r], l)) m = r;
      if (_lessThan(p, t, n, m)) break;
      _p[i] = _p[m];
      _t[i] = _t[m];
      _s[i] = _s[m];
      _n[i] = _n[m];
      i = m;
    }
    _p[i] = p;
    _t[i] = t;
    _s[i] = s;
    _n[i] = n;
    return top;
  }
}
