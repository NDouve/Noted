// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_fixtures.dart';

void main() {
  group('flowRollup', () {
    test('counts leaves only; a childless phase counts itself', () {
      final d = flow(
        items: [
          item('p1', order: 'a', status: 'done'),
          item('s1', order: 'a', status: 'done', more: {'parent': 'p1'}),
          item('s2', order: 'b', more: {'parent': 'p1'}),
          item('s2a', order: 'a', status: 'done', more: {'parent': 's2'}),
          item('s2b', order: 'b', more: {'parent': 's2'}),
          item('p2', order: 'b'),
        ],
      );
      final phases = flowRollup(d);
      expect(phases.map((p) => p.item.id), ['p1', 'p2']);
      final p1 = phases.first;
      expect(p1.rows.map((r) => (r.item.id, r.depth)), [('s1', 1), ('s2', 1), ('s2a', 2), ('s2b', 2)]);
      expect(p1.leaves, 3, reason: 's1, s2a and s2b; s2 has children, p1 its own done status is not counted');
      expect(p1.done, 2);
      expect(p1.doneText, '2 of 3 done');
      expect(p1.byStatus['done'], 2);
      expect(p1.byStatus['todo'], 1);
      expect(phases[1].leaves, 1);
      expect(phases[1].done, 0);
    });

    test('an unknown status is not done', () {
      final d = flow(items: [item('p', status: 'mystery')]);
      final p = flowRollup(d).single;
      expect(p.done, 0);
      expect(p.state, FlowPhaseState.unfinished);
      expect(p.byStatus['todo'], 1, reason: 'shown with the first status');
    });

    test('current is the first open column; a later done column shows done; all done means none current', () {
      final d = flow(
        items: [
          item('a', order: 'a', status: 'done'),
          item('b', order: 'b'),
          item('c', order: 'c', status: 'done'),
          item('d', order: 'd'),
        ],
      );
      final phases = flowRollup(d);
      expect(phases.map((p) => p.state), [FlowPhaseState.done, FlowPhaseState.unfinished, FlowPhaseState.done, FlowPhaseState.unfinished]);
      expect(phases.map((p) => p.current), [false, true, false, false]);
      final all = flow(items: [item('a', order: 'a', status: 'done'), item('b', order: 'b', status: 'done')]);
      expect(flowRollup(all).any((p) => p.current), isFalse);
    });

    test('columns are ordered by order, then id, across lanes', () {
      final d = flow(
        groups: [lane('g1', 'One', order: 'a'), lane('g2', 'Two', order: 'b')],
        items: [
          item('x', order: 'c', more: {'group': 'g1'}),
          item('y', order: 'a', more: {'group': 'g2'}),
          item('z', order: 'b'),
          item('w', order: 'b'),
        ],
      );
      expect(flowRollup(d).map((p) => p.item.id), ['y', 'w', 'z', 'x']);
    });

    test('a loop root is a column', () {
      final d = flow(
        items: [
          item('a', order: 'a', more: {'parent': 'b'}),
          item('b', order: 'b', more: {'parent': 'a'}),
          item('r', order: 'c'),
        ],
      );
      final phases = flowRollup(d);
      final loop = phases.firstWhere((p) => p.item.id == 'a');
      expect(loop.loop, isTrue);
      expect(loop.rows.map((r) => r.item.id), ['b']);
      expect(phases.map((p) => p.item.id).toSet(), {'a', 'r'});
    });

    test('a 2,000-item parent cycle terminates', () {
      final items = [
        for (var i = 0; i < 2000; i++) item('i$i', order: 'm', more: {'parent': 'i${(i + 1) % 2000}'}),
      ];
      final phases = flowRollup(flow(items: items));
      expect(phases, hasLength(1));
      expect(phases.single.rows, hasLength(1999));
      expect(phases.single.leaves, 1);
    });
  });

  group('snapshot', () {
    test('Roadmap lines only when a root has children', () {
      final flat = flow(items: [item('a', order: 'a'), item('b', order: 'b')]);
      expect(flowSnapshot(flat), isNot(contains('Roadmap:')));
      final d = flow(
        items: [
          item('core', title: 'Core model', order: 'a', status: 'done'),
          item('c1', order: 'a', status: 'done', more: {'parent': 'core'}),
          item('stw', title: 'Steward\nlane', order: 'b'),
          item('s1', order: 'a', status: 'done', more: {'parent': 'stw'}),
          item('s2', order: 'b', more: {'parent': 'stw'}),
          item('fl', title: 'Flow box', order: 'c'),
        ],
      );
      final lines = flowSnapshot(d).split('\n');
      final at = lines.indexOf('Roadmap:');
      expect(at, 1, reason: 'right after the summary line');
      expect(lines.sublist(at + 1, at + 4), [
        '- Core model: 1 of 1 done · done',
        '- Steward⏎lane: 1 of 2 done · current',
        '- Flow box: 0 of 1 done',
      ]);
      expect(flowAiText(d), contains('Roadmap:'));
    });

    test('settings are left out of the snapshot and the AI text', () {
      final d = flow(
        items: [item('a')],
        top: {
          'view': 'roadmap',
          'settings': {
            'v': 1,
            'owner': {'kind': 'steward', 'code': 'c0de'},
          },
        },
      );
      expect(flowSnapshot(d), isNot(contains('settings')));
      expect(flowAiText(d), isNot(contains('settings')));
      expect(flowAiText(d), isNot(contains('c0de')));
    });
  });

  group('settings in merge and undo', () {
    Map<String, Object?> settings({List<String> revoked = const []}) => {
      'v': 1,
      'owner': {'kind': 'steward', 'code': 'c1'},
      'access': {'revoked': revoked},
    };

    test('settings changed on both sides merge by rule and never conflict over a revoke', () {
      final base = flow(items: [item('a')], top: {'view': 'timeline', 'settings': settings()});
      final mine = base.withTop({'settings': settings(revoked: ['x'])});
      final theirs = apply(base.withTop({'settings': settings(revoked: ['y'])}), [
        FlowWireOp.updateItem('a', {'title': 'Theirs'}),
      ]).data;
      final r = flowMerge(base, mine, theirs);
      expect(r, isA<Merged<FlowData>>());
      final m = (r as Merged<FlowData>).data;
      expect(m.itemsById['a']!.title, 'Theirs');
      final revoked = BoxSettings.read(m.top['settings'])!.access!.revoked;
      expect(revoked, {'x', 'y'});
      final swapped = flowMerge(base, theirs, mine) as Merged<FlowData>;
      expect(BoxSettings.read(swapped.data.top['settings'])!.access!.revoked, {'x', 'y'});
    });

    test('an unknown settings version changed on both sides conflicts', () {
      final base = flow(items: [item('a')], top: {'settings': {'v': 2, 'a': 1}});
      final mine = base.withTop({'settings': {'v': 2, 'a': 2}});
      final theirs = base.withTop({'settings': {'v': 2, 'a': 3}});
      expect(flowMerge(base, mine, theirs), isA<Conflicted<FlowData>>());
    });

    test('an undo whose inverse restores the top keeps the current settings', () {
      final before = flow(items: [item('a')], top: {'view': 'timeline', 'settings': settings()});
      // An edit that changes the top (the view) and an item, so its inverse
      // holds a FlowRestoreTopOp.
      final edited = apply(before.withTop({'view': 'flow'}), [FlowWireOp.updateItem('a', {'title': 'B'})]).data;
      final inverse = flowInverse(before, edited);
      expect(inverse.whereType<FlowRestoreTopOp>(), hasLength(1));
      // The grant is revoked after the edit.
      final revoked = edited.withTop({'settings': settings(revoked: ['c1'])});
      final undone = apply(revoked, inverse).data;
      expect(undone.view, FlowView.timeline);
      expect(undone.itemsById['a']!.title, 'Item a');
      expect(BoxSettings.read(undone.top['settings'])!.access!.revoked, {'c1'});
      expect(inverse.whereType<FlowRestoreTopOp>().single.top.containsKey('settings'), isFalse);
    });

    test('a settings-only change makes no inverse', () {
      final a = flow(items: [item('a')], top: {'settings': settings()});
      final b = a.withTop({'settings': settings(revoked: ['c1'])});
      expect(flowInverse(a, b), isEmpty);
    });
  });

  test('FlowView reads roadmap; an unknown view reads as the timeline and stays stored', () {
    expect(flow(top: {'view': 'roadmap'}).view, FlowView.roadmap);
    final future = flow(top: {'view': 'kanban'});
    expect(future.view, FlowView.timeline);
    expect(future.toJson()['view'], 'kanban');
  });
}
