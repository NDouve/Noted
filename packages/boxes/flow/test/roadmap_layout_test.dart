// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

/// Two phases: Core (s1 done, s2 with s2a, s2b) and Steward (s3), plus an
/// empty phase.
FlowData roadmapFlow() => FlowData(
  top: const {'view': 'roadmap'},
  statuses: FlowData.defaultStatuses(),
  items: [
    FlowItem(const {'id': 'p1', 'title': 'Core', 'status': 'todo', 'order': 'a'}),
    FlowItem(const {'id': 's1', 'title': 'Ops', 'status': 'done', 'parent': 'p1', 'order': 'a'}),
    FlowItem(const {'id': 's2', 'title': 'Merge', 'status': 'todo', 'parent': 'p1', 'order': 'b'}),
    FlowItem(const {'id': 's2a', 'title': 'Fields', 'status': 'done', 'parent': 's2', 'order': 'a'}),
    FlowItem(const {'id': 's2b', 'title': 'Links', 'status': 'doing', 'parent': 's2', 'order': 'b'}),
    FlowItem(const {'id': 'p2', 'title': 'Steward', 'status': 'todo', 'order': 'b'}),
    FlowItem(const {'id': 's3', 'title': 'Writes', 'status': 'todo', 'parent': 'p2', 'order': 'a'}),
    FlowItem(const {'id': 'p3', 'title': 'Later', 'status': 'done', 'order': 'c'}),
  ],
);

void main() {
  test('columns left to right in order, 240 px wide; header text and state', () {
    final d = roadmapFlow();
    final l = layoutRoadmap(d);
    expect(l.columns.map((c) => c.id), ['p1', 'p2', 'p3']);
    expect(l.columns.map((c) => c.rect.width).toSet(), {roadmapColumnWidth});
    expect(l.columns[0].rect.right, lessThan(l.columns[1].rect.left));
    expect(l.columns.map((c) => c.phase.doneText), ['2 of 3 done', '0 of 1 done', '1 of 1 done']);
    expect(l.columns.map((c) => c.phase.current), [true, false, false]);
    expect(l.columns[2].phase.state, FlowPhaseState.done);
    expect(roadmapStatusText(d, l.columns[0].phase), '2 done · 1 in progress');
    expect(l.addPhase.left, greaterThan(l.columns.last.rect.right));
  });

  test('a column header says the status once: no separate Done label under "2 of 2 done · Done"', () {
    final d = FlowData(
      statuses: FlowData.defaultStatuses(),
      items: [
        FlowItem(const {'id': 'p', 'title': 'P', 'status': 'done', 'order': 'a'}),
        FlowItem(const {'id': 'x', 'title': 'X', 'status': 'done', 'parent': 'p', 'order': 'a'}),
        FlowItem(const {'id': 'q', 'title': 'Q', 'status': 'doing', 'order': 'b'}),
        FlowItem(const {'id': 'y', 'title': 'Y', 'status': 'done', 'parent': 'q', 'order': 'a'}),
      ],
    );
    final cols = layoutRoadmap(d).columns;
    final done = roadmapHeaderText(d, cols[0].phase);
    expect(done.line, '1 of 1 done · Done');
    expect(done.state, isNull);
    // A phase whose state the line doesn't say still gets its label.
    final other = roadmapHeaderText(d, cols[1].phase);
    expect(other.line, '1 of 1 done · In progress');
    expect(other.state, 'Done');
  });

  test('rows are indented by depth, grandchildren shown with a chevron on their parent', () {
    final l = layoutRoadmap(roadmapFlow());
    final rows = l.columns[0].rows;
    expect(rows.map((r) => (r.item.id, r.depth)), [('s1', 1), ('s2', 1), ('s2a', 2), ('s2b', 2)]);
    expect(rows[2].indent - rows[1].indent, roadmapIndent);
    expect(rows[1].hasChildren, isTrue);
    expect(rows[1].lastChild, 's2b');
    expect(rows[0].hasChildren, isFalse);
  });

  test('the indent stops after three levels and deeper rows show their depth', () {
    final items = [
      FlowItem(const {'id': 'p', 'title': 'P', 'status': 'todo', 'order': 'a'}),
      for (var i = 1; i <= 5; i++)
        FlowItem({'id': 'd$i', 'title': 'D$i', 'status': 'todo', 'parent': i == 1 ? 'p' : 'd${i - 1}', 'order': 'a'}),
    ];
    final rows = layoutRoadmap(FlowData(statuses: FlowData.defaultStatuses(), items: items)).columns.single.rows;
    expect(rows.map((r) => r.depth), [1, 2, 3, 4, 5]);
    expect(rows[3].indent, rows[2].indent);
    expect(rows[4].indent, rows[2].indent);
    expect(rows.map((r) => r.showsDepth), [false, false, false, true, true]);
  });

  test('collapse hides the children only', () {
    final l = layoutRoadmap(roadmapFlow(), collapsed: {'s2'});
    expect(l.columns[0].rows.map((r) => r.item.id), ['s1', 's2']);
    expect(l.columns[0].rows[1].collapsed, isTrue);
    expect(l.columns[0].phase.leaves, 3, reason: 'the roll-up counts every leaf');
  });

  test('hit tests: badge, chevron, title, rows, add rows', () {
    final l = layoutRoadmap(roadmapFlow());
    final c = l.columns[0];
    final s2 = c.rows[1];
    expect(l.badgeAt(s2.badge.center), 's2');
    expect(l.badgeAt(c.badge.center), 'p1');
    expect(l.chevronAt(s2.chevron.center), 's2');
    expect(l.chevronAt(c.rows[0].chevron.center), isNull, reason: 'no children');
    expect(l.titleAt(c.title.center), 'p1');
    expect(l.itemAt(Offset(s2.textLeft + 20, s2.rect.center.dy)), 's2');
    expect(l.addRowAt(c.addRow.center), 'p1');
    expect(l.addPhaseAt(l.addPhase.center), isTrue);
  });

  test('drop targets: another column, under a row, indented as a child, never into the own subtree', () {
    final d = roadmapFlow();
    final l = layoutRoadmap(d);
    final c2 = l.columns[1];
    final under = l.dropAt(d, 's1', Offset(c2.rows[0].rect.left + 10, c2.rows[0].rect.center.dy))!;
    expect((under.parent, under.after), ('p2', 's3'));
    final asChild = l.dropAt(d, 's1', Offset(c2.rows[0].textLeft + roadmapDropIndent + 4, c2.rows[0].rect.center.dy))!;
    expect((asChild.parent, asChild.after), ('s3', null));
    final first = l.dropAt(d, 's3', l.columns[0].header.center)!;
    expect((first.parent, first.after), ('p1', null));
    final c1 = l.columns[0];
    final s2a = c1.rows[2];
    expect(l.dropAt(d, 's2', Offset(s2a.textLeft + roadmapDropIndent + 4, s2a.rect.center.dy)), isNull, reason: 'its own child');
    expect(l.dropAt(d, 's2', Offset(s2a.rect.left + 6, s2a.rect.center.dy)), isNull, reason: 'onto itself');
    expect(l.dropAt(d, 's1', Offset(l.addPhase.center.dx, 200)), isNull, reason: 'outside the columns');
  });
}
