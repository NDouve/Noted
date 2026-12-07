// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ui' show Offset;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/src/org_layout.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';

FlowItem _item(String id, {String? parent, String order = 'a'}) => FlowItem({
  'id': id,
  'title': id,
  'status': 'todo',
  'parent': ?parent,
  'order': order,
});

/// A chart of three levels: r with children m1 and m2, m1 with l1 and l2,
/// m2 with l3; and a second root s.
FlowData _org({Iterable<FlowLink> links = const []}) => FlowData(
  statuses: FlowData.defaultStatuses(),
  items: [
    _item('r', order: 'a'),
    _item('m1', parent: 'r', order: 'a'),
    _item('m2', parent: 'r', order: 'b'),
    _item('l1', parent: 'm1', order: 'a'),
    _item('l2', parent: 'm1', order: 'b'),
    _item('l3', parent: 'm2', order: 'a'),
    _item('s', order: 'b'),
  ],
  links: links,
);

void main() {
  test('the same data gives the same layout, whatever order it was given in', () {
    final a = layoutOrgChart(_org());
    final b = layoutOrgChart(_org());
    expect(a, b);
    final reversed = FlowData(statuses: FlowData.defaultStatuses(), items: _org().items.reversed);
    expect(layoutOrgChart(reversed), a);
    expect(a.order, ['r', 'm1', 'l1', 'l2', 'm2', 'l3', 's']);
  });

  test('a tidy top-down tree: levels by depth, parents centred, no overlaps', () {
    final l = layoutOrgChart(_org());
    final c = l.cards;
    expect(c['m1']!.top, c['r']!.bottom + orgGapY);
    expect(c['l1']!.top, c['m1']!.bottom + orgGapY);
    expect(c['m1']!.center.dx, (c['l1']!.center.dx + c['l2']!.center.dx) / 2);
    expect(c['r']!.center.dx, (c['m1']!.center.dx + c['m2']!.center.dx) / 2);
    final ids = l.order;
    for (var i = 0; i < ids.length; i++) {
      for (var j = i + 1; j < ids.length; j++) {
        expect(c[ids[i]]!.overlaps(c[ids[j]]!), isFalse, reason: '${ids[i]} and ${ids[j]}');
      }
    }
    expect(l.edges, contains((parent: 'm1', child: 'l2')));
    expect(l.edges, hasLength(5));
    expect(l.withChildren, {'r', 'm1', 'm2'});
    for (final r in c.values) {
      expect(r.right, lessThanOrEqualTo(l.contentWidth));
      expect(r.bottom, lessThanOrEqualTo(l.contentHeight));
    }
  });

  test('a 2,000-item parent loop lays out, every item once, broken at the smallest id', () {
    String id(int i) => 'i${i.toString().padLeft(4, '0')}';
    final items = [
      for (var i = 0; i < 2000; i++) _item(id(i), parent: id((i + 1) % 2000), order: id(i)),
    ];
    final data = FlowData(statuses: FlowData.defaultStatuses(), items: items);
    final l = layoutOrgChart(data);
    expect(l.order, hasLength(2000));
    expect(l.order.toSet(), hasLength(2000));
    expect(l.cards.keys.toSet(), {for (final i in items) i.id});
    expect(l.loops, {'i0000'});
    expect(l.order.first, 'i0000');
    expect(l.cards['i0000']!.top, orgPadding);
    expect(l.edges, hasLength(1999));
    expect(layoutOrgChart(data), l, reason: 'deterministic on a loop too');
  });

  test('a small loop beside a normal tree', () {
    final data = FlowData(
      statuses: FlowData.defaultStatuses(),
      items: [_item('x', parent: 'y'), _item('y', parent: 'x'), _item('z'), _item('w', parent: 'z')],
    );
    final l = layoutOrgChart(data);
    expect(l.loops, {'x'});
    expect(l.order.toSet(), {'w', 'x', 'y', 'z'});
    expect(l.edges, containsAll([(parent: 'x', child: 'y'), (parent: 'z', child: 'w')]));
  });

  test('reports links are dotted lines and never change the tree', () {
    final plain = layoutOrgChart(_org());
    final reports = [
      // Upwards, sideways, across trees, and against the tree.
      FlowLink(const {'id': 'k1', 'from': 'l1', 'to': 'm2', 'kind': 'reports'}),
      FlowLink(const {'id': 'k2', 'from': 'l3', 'to': 's', 'kind': 'reports'}),
      FlowLink(const {'id': 'k3', 'from': 'r', 'to': 'l2', 'kind': 'reports'}),
      FlowLink(const {'id': 'k4', 'from': 'm1', 'to': 'm2', 'kind': 'depends'}),
    ];
    final withReports = layoutOrgChart(_org(links: reports));
    expect(withReports.order, plain.order);
    expect(withReports.cards, plain.cards);
    expect(withReports.edges, plain.edges);
    expect(withReports.contentWidth, plain.contentWidth);
    expect(withReports.contentHeight, plain.contentHeight);
    expect(withReports.reports.map((r) => r.linkId), ['k1', 'k2', 'k3'], reason: 'only reports links are drawn');
    expect(plain.reports, isEmpty);
  });

  test('a collapsed item hides its subtree; reports lines move to it', () {
    final data = _org(links: [FlowLink(const {'id': 'k', 'from': 'l1', 'to': 's', 'kind': 'reports'})]);
    final l = layoutOrgChart(data, collapsed: {'m1'});
    expect(l.order, ['r', 'm1', 'm2', 'l3', 's']);
    expect(l.hidden, {'m1': 2});
    expect(l.withChildren, contains('m1'), reason: 'the toggle stays to expand it');
    expect(l.reports, [(linkId: 'k', from: 'm1', to: 's')]);
    // A leaf can't be collapsed.
    expect(layoutOrgChart(data, collapsed: {'l1'}), layoutOrgChart(data));
  });

  test('hit-testing: card, status badge and collapse toggle', () {
    final l = layoutOrgChart(sampleFlow());
    final b = l.cards['b']!;
    expect(l.itemAt(b.topLeft + const Offset(4, 4)), 'b');
    expect(l.badgeAt(l.badgeOf('b')!.center), 'b');
    expect(l.toggleAt(l.toggleOf('b')!), 'b');
    expect(l.toggleOf('a'), isNull, reason: 'a has no children');
    expect(l.itemAt(const Offset(1, 1)), isNull);
  });
}
