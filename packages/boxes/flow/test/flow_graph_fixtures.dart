// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Fixture graphs for the Flowchart's automatic layout and link routing, and
// the geometry checks the tests share.

import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

FlowItem fitem(String id, {String? group, Map<String, Object?> more = const {}}) => FlowItem({
  'id': id,
  'title': 'Item $id',
  'status': 'todo',
  'order': 'm',
  'group': ?group,
  ...more,
});

FlowLink flink(String id, String from, String to, {String kind = 'leads', String? label}) =>
    FlowLink({'id': id, 'from': from, 'to': to, 'kind': kind, 'label': ?label});

FlowData fflow(
  List<FlowItem> items,
  List<FlowLink> links, {
  List<FlowGroup> groups = const [],
  Map<String, Object?> top = const {'view': 'flow', 'layout': 'auto'},
}) => FlowData(top: top, statuses: FlowData.defaultStatuses(), groups: groups, items: items, links: links);

/// A chain of [n] items.
FlowData chain(int n) => fflow([for (var i = 0; i < n; i++) fitem('c${i.toString().padLeft(2, '0')}')], [
  for (var i = 0; i + 1 < n; i++) flink('l$i', 'c${i.toString().padLeft(2, '0')}', 'c${(i + 1).toString().padLeft(2, '0')}'),
]);

/// A lattice of [layers] layers of [width] items, each joined to the same
/// column and the next one in the next layer.
FlowData diamondLattice({int layers = 5, int width = 3}) {
  String id(int l, int c) => 'n$l$c';
  return fflow(
    [for (var l = 0; l < layers; l++) for (var c = 0; c < width; c++) fitem(id(l, c))],
    [
      for (var l = 0; l + 1 < layers; l++)
        for (var c = 0; c < width; c++) ...[
          flink('a$l$c', id(l, c), id(l + 1, c)),
          if (c + 1 < width) flink('b$l$c', id(l, c), id(l + 1, c + 1)),
        ],
    ],
  );
}

/// A random DAG of [n] items and [links] links (a fixed seed), links from
/// lower to higher index.
FlowData randomDag({int n = 60, int links = 90, int seed = 7}) {
  final r = math.Random(seed);
  String id(int i) => 'r${i.toString().padLeft(2, '0')}';
  final made = <String>{};
  final out = <FlowLink>[];
  while (out.length < links) {
    final a = r.nextInt(n - 1);
    final b = a + 1 + r.nextInt(math.min(8, n - 1 - a));
    if (made.add('$a-$b')) out.add(flink('k${out.length.toString().padLeft(2, '0')}', id(a), id(b)));
  }
  return fflow([for (var i = 0; i < n; i++) fitem(id(i))], out);
}

/// A graph with two cycles, one inside the other's reach.
FlowData cyclic() => fflow(
  [for (final i in 'abcdefg'.split('')) fitem(i)],
  [
    flink('l1', 'a', 'b'),
    flink('l2', 'b', 'c'),
    flink('l3', 'c', 'a'),
    flink('l4', 'c', 'd'),
    flink('l5', 'd', 'e'),
    flink('l6', 'e', 'd'),
    flink('l7', 'e', 'f'),
    flink('l8', 'f', 'g'),
    flink('l9', 'g', 'c'),
  ],
);

/// Three clusters of four items, joined in a line by one link each way.
FlowData grouped() {
  final groups = [for (final g in ['g1', 'g2', 'g3']) FlowGroup({'id': g, 'name': 'Group $g', 'order': g})];
  final items = [
    for (final g in ['g1', 'g2', 'g3'])
      for (var i = 0; i < 4; i++) fitem('$g-$i', group: g),
  ];
  final links = <FlowLink>[
    for (final g in ['g1', 'g2', 'g3']) ...[
      flink('$g-a', '$g-0', '$g-1'),
      flink('$g-b', '$g-0', '$g-2'),
      flink('$g-c', '$g-1', '$g-3'),
      flink('$g-d', '$g-2', '$g-3'),
    ],
    flink('x1', 'g1-3', 'g2-0'),
    flink('x2', 'g2-3', 'g3-0'),
    flink('x3', 'g1-1', 'g3-2'),
  ];
  return fflow(items, links, groups: groups);
}

/// A stand-in for a home network map (neutral names, no real data): a router,
/// a switch, about twenty hosts and services in groups, and thirty links, some
/// with labels.
FlowData homeNetwork() {
  final groups = [
    for (final (i, g) in ['Core', 'Wired', 'Wireless', 'Services'].indexed) FlowGroup({'id': g.toLowerCase(), 'name': g, 'order': 'g$i'}),
  ];
  final items = <FlowItem>[
    fitem('modem', group: 'core', more: {'title': 'Modem', 'shape': 'terminal'}),
    fitem('router', group: 'core', more: {'title': 'Router'}),
    fitem('switch', group: 'core', more: {'title': 'Switch'}),
    fitem('ap1', group: 'wireless', more: {'title': 'Access point 1'}),
    fitem('ap2', group: 'wireless', more: {'title': 'Access point 2'}),
    for (final n in ['desk-pc', 'laptop', 'printer', 'tv', 'console'])
      fitem(n, group: 'wired', more: {'title': n}),
    for (final n in ['phone-a', 'phone-b', 'tablet', 'speaker', 'camera', 'thermostat'])
      fitem(n, group: 'wireless', more: {'title': n}),
    for (final n in ['dns', 'files', 'backup', 'media', 'home-hub', 'vpn'])
      fitem(n, group: 'services', more: {'title': n, 'shape': 'note'}),
  ];
  var k = 0;
  FlowLink l(String a, String b, {String kind = 'leads', String? label}) => flink('e${(k++).toString().padLeft(2, '0')}', a, b, kind: kind, label: label);
  final links = <FlowLink>[
    l('modem', 'router', label: 'WAN'),
    l('router', 'switch', label: 'LAN'),
    l('router', 'ap1'),
    l('switch', 'ap2'),
    for (final n in ['desk-pc', 'printer', 'tv', 'console']) l('switch', n),
    l('switch', 'laptop', label: 'dock'),
    l('ap1', 'phone-a'),
    l('ap1', 'phone-b'),
    l('ap1', 'tablet'),
    l('ap2', 'speaker'),
    l('ap2', 'camera'),
    l('ap2', 'thermostat'),
    l('router', 'dns', kind: 'depends'),
    l('switch', 'files', kind: 'depends'),
    l('files', 'backup', kind: 'depends', label: 'nightly'),
    l('files', 'media', kind: 'depends'),
    l('media', 'tv', kind: 'reports', label: 'streams'),
    l('home-hub', 'camera', kind: 'depends'),
    l('home-hub', 'thermostat', kind: 'depends'),
    l('home-hub', 'speaker', kind: 'depends'),
    l('router', 'vpn', kind: 'depends'),
    l('vpn', 'home-hub', kind: 'depends'),
    l('desk-pc', 'files', kind: 'reports'),
    l('laptop', 'files', kind: 'reports', label: 'sync'),
    l('printer', 'desk-pc', kind: 'reports'),
    l('dns', 'router', kind: 'reports'),
  ];
  return fflow(items, links, groups: groups);
}

/// Every fixture by name.
Map<String, FlowData> fixtures() => {
  'chain': chain(12),
  'diamond lattice': diamondLattice(),
  'random DAG of 60': randomDag(),
  'cycles': cyclic(),
  'grouped clusters': grouped(),
  'home network': homeNetwork(),
};

bool _segmentsCross(Offset a1, Offset a2, Offset b1, Offset b2) {
  // Axis-parallel segments crossing at a point inside both (not at a joint
  // or along each other).
  final aH = a1.dy == a2.dy, bH = b1.dy == b2.dy;
  if (aH == bH) return false;
  final (h1, h2, v1, v2) = aH ? (a1, a2, b1, b2) : (b1, b2, a1, a2);
  final x = v1.dx, y = h1.dy;
  return x > math.min(h1.dx, h2.dx) &&
      x < math.max(h1.dx, h2.dx) &&
      y > math.min(v1.dy, v2.dy) &&
      y < math.max(v1.dy, v2.dy);
}

/// How many times the drawn routes of [layout] cross each other.
int routeCrossings(FlowchartLayout layout) {
  final routes = [for (final e in layout.edges) if (e.lead) e.points];
  var c = 0;
  for (var i = 0; i < routes.length; i++) {
    for (var j = i + 1; j < routes.length; j++) {
      for (var a = 0; a + 1 < routes[i].length; a++) {
        for (var b = 0; b + 1 < routes[j].length; b++) {
          if (_segmentsCross(routes[i][a], routes[i][a + 1], routes[j][b], routes[j][b + 1])) c++;
        }
      }
    }
  }
  return c;
}

/// The routes of [layout] with a segment that meets the interior of a box
/// that isn't one of the link's two ends, the box inflated by [by].
List<String> routesBehindBoxes(FlowchartLayout layout, {double by = 1}) {
  final bad = <String>[];
  for (final e in layout.edges) {
    if (!e.lead) continue;
    for (final n in layout.nodes.entries) {
      if (n.key == e.link.from || n.key == e.link.to) continue;
      final r = n.value.inflate(by);
      for (var i = 0; i + 1 < e.points.length; i++) {
        final a = e.points[i], b = e.points[i + 1];
        final seg = Rect.fromPoints(a, b);
        if (seg.right > r.left && seg.left < r.right && seg.bottom > r.top && seg.top < r.bottom) {
          bad.add('${e.link.id} behind ${n.key}');
          break;
        }
      }
    }
  }
  return bad;
}

/// Whether any two item boxes overlap.
bool nodesOverlap(FlowchartLayout layout) {
  final r = layout.nodes.values.toList();
  for (var i = 0; i < r.length; i++) {
    for (var j = i + 1; j < r.length; j++) {
      if (r[i].overlaps(r[j])) return true;
    }
  }
  return false;
}

/// [n] items scattered over a wide canvas with no two near each other (a
/// jittered grid, 400 by 300 px cells), each linked to the item two cells
/// along its row, so most links pass a box. Manual (`pos` on every item).
FlowData scatteredFlow(int n, {List<FlowLink> extra = const []}) {
  var w = 1;
  while (w * w < n) {
    w++;
  }
  String id(int i) => 'i${i.toString().padLeft(4, '0')}';
  return fflow(
    [for (var i = 0; i < n; i++) fitem(id(i), more: {'pos': [(i % w) * 400 + (i * 37) % 150, (i ~/ w) * 300 + (i * 53) % 100]})],
    [for (var i = 0; i + 2 < n; i++) if (i % w < w - 2) flink('l${id(i)}', id(i), id(i + 2)), ...extra],
    top: {'view': 'flow', 'layout': 'manual'},
  );
}

/// [n] items on a jittered grid (as [scatteredFlow]) and [links] links between
/// random pairs far apart: at least three columns or rows between the ends, so
/// most routes cross the whole chart. Manual. A fixed [seed] gives the same
/// graph every time.
FlowData longLinkFlow(int n, int links, {int seed = 11}) {
  var w = 1;
  while (w * w < n) {
    w++;
  }
  String id(int i) => 'i${i.toString().padLeft(4, '0')}';
  final r = math.Random(seed);
  final made = <String>{};
  final out = <FlowLink>[];
  var guard = 0;
  while (out.length < links && guard++ < links * 200) {
    final a = r.nextInt(n), b = r.nextInt(n);
    if (a == b || ((a % w) - (b % w)).abs() + ((a ~/ w) - (b ~/ w)).abs() < 3) continue;
    if (!made.add('${math.min(a, b)}-${math.max(a, b)}')) continue;
    out.add(flink('l${out.length.toString().padLeft(3, '0')}', id(a), id(b)));
  }
  return fflow(
    [for (var i = 0; i < n; i++) fitem(id(i), more: {'pos': [(i % w) * 400 + (i * 37) % 150, (i ~/ w) * 300 + (i * 53) % 100]})],
    out,
    top: {'view': 'flow', 'layout': 'manual'},
  );
}
