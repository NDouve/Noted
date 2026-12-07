// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_fixtures.dart';

String refused(FlowData d, List<FlowOp> ops) {
  final r = applyFlowOps(d, ops);
  expect(r, isA<FlowOpError>());
  return (r as FlowOpError).message;
}

void main() {
  final base = flow(
    groups: [group('g', 'Build')],
    items: [
      item('a', order: 'a'),
      item('b', order: 'b', more: {'parent': 'a'}),
      item('c', order: 'c', more: {'parent': 'b'}),
    ],
    links: [link('l', 'a', 'c')],
  );

  group('wire ops', () {
    test('addItem with defaults, a supplied id and a place', () {
      final d = apply(base, [
        FlowWireOp.addItem({'id': 'n', 'title': 'New', 'after': 'a'}),
        FlowWireOp.addItem({'title': 'Generated'}),
      ]).data;
      final n = d.itemsById['n']!;
      expect(n.status, 'todo');
      final g = d.items.firstWhere((i) => i.title == 'Generated');
      expect(flowTreeRows(d).map((r) => r.item.id), ['a', 'b', 'c', 'n', g.id], reason: 'roots in order');
      final first = apply(d, [FlowWireOp.addItem({'id': 'f', 'after': null})]).data;
      expect(flowTreeRows(first).first.item.id, 'f');
      expect(g.id, matches(RegExp(r'^[0-9a-f]{16}$')));
      expect(g.order.compareTo(n.order), greaterThan(0));
    });

    test('updateItem sets and clears fields', () {
      final d = apply(base, [
        FlowWireOp.updateItem('a', {'owner': 'Sam', 'progress': 40, 'notes': 'n'}),
      ]).data;
      expect(d.itemsById['a']!.owner, 'Sam');
      final cleared = apply(d, [
        FlowWireOp.updateItem('a', {'owner': null, 'notes': null}),
      ]).data;
      expect(cleared.itemsById['a']!.fields.containsKey('owner'), isFalse);
      expect(cleared.itemsById['a']!.progress, 40);
    });

    test('removeItem removes its links and moves its children to its parent', () {
      final d = apply(base, [FlowWireOp.removeItem('b')]).data;
      expect(d.itemsById.containsKey('b'), isFalse);
      expect(d.itemsById['c']!.parent, 'a');
      final d2 = apply(base, [FlowWireOp.removeItem('a')]).data;
      expect(d2.itemsById['b']!.fields.containsKey('parent'), isFalse);
      expect(d2.links, isEmpty);
    });

    test('setStatus and setDates', () {
      final d = apply(base, [
        FlowWireOp.setStatus(['a', 'b'], 'done'),
        FlowWireOp.setDates('c', start: '2026-12-01', end: '2026-12-03'),
      ]).data;
      expect(d.itemsById['a']!.status, 'done');
      expect(d.itemsById['b']!.status, 'done');
      expect(d.itemsById['c']!.startDay, parseFlowDate('2026-12-01'));
    });

    test('move changes parent, group and place; into its own subtree is refused', () {
      final d = apply(base, [
        FlowWireOp.move('c', {'parent': null, 'group': 'g', 'after': null}),
      ]).data;
      expect(d.itemsById['c']!.fields.containsKey('parent'), isFalse);
      expect(d.itemsById['c']!.group, 'g');
      expect(d.items.first.id, 'c');
      final msg = refused(base, [FlowWireOp.move('a', {'parent': 'c'})]);
      expect(msg, contains('"c"'));
      expect(msg, contains('"a"'));
      expect(refused(base, [FlowWireOp.move('a', {'parent': 'a'})]), contains('"a"'));
    });

    test('links, statuses and groups', () {
      final d = apply(base, [
        FlowWireOp.addLink({'id': 'k', 'from': 'b', 'to': 'c', 'kind': 'leads', 'label': 'go'}),
        FlowWireOp('updateLink', {'id': 'k', 'fields': {'label': null, 'kind': 'label'}}),
        FlowWireOp('addStatus', {'id': 'review', 'label': 'Review', 'after': 'doing', 'color': '#ff123456'}),
        FlowWireOp('updateStatus', {'id': 'review', 'fields': {'done': true}}),
        FlowWireOp('addGroup', {'id': 'h', 'name': 'Test'}),
        FlowWireOp('updateGroup', {'id': 'h', 'fields': {'name': 'QA'}}),
        FlowWireOp.move('a', {'group': 'h'}),
        FlowWireOp.setStatus(['b'], 'review'),
      ]).data;
      expect(d.linksById['k']!.linkKind, 'label');
      expect(d.linksById['k']!.label, isNull);
      expect(d.statuses.map((s) => s.id).toList().indexOf('review'), 2);
      expect(d.statusesById['review']!.done, isTrue);
      expect(d.groupsById['h']!.name, 'QA');

      final r = apply(d, [
        FlowWireOp('removeStatus', {'id': 'review', 'reassignTo': 'doing'}),
        FlowWireOp('removeGroup', {'id': 'h'}),
        FlowWireOp.removeLink('k'),
      ]).data;
      expect(r.itemsById['b']!.status, 'doing');
      expect(r.itemsById['a']!.fields.containsKey('group'), isFalse);
      expect(r.linksById.containsKey('k'), isFalse);
    });
  });

  group('refusals', () {
    test('name the bad id or field', () {
      expect(refused(base, [FlowWireOp.updateItem('zz', {'title': 'x'})]), contains('"zz"'));
      expect(refused(base, [FlowWireOp.updateItem('a', {'bogus': 1})]), contains('"bogus"'));
      expect(refused(base, [FlowWireOp('explode', {})]), contains('"explode"'));
      expect(refused(base, [FlowWireOp.setStatus(['a'], 'nope')]), contains('"nope"'));
      expect(refused(base, [FlowWireOp.updateItem('a', {'start': '2026-02-30'})]), contains('"start"'));
      expect(refused(base, [FlowWireOp.setDates('a', start: '2026-12-05', end: '2026-12-01')]), contains('after'));
      expect(refused(base, [FlowWireOp.updateItem('a', {'progress': 101})]), contains('progress'));
      expect(refused(base, [FlowWireOp.addLink({'from': 'a', 'to': 'q', 'kind': 'depends'})]), contains('"q"'));
      expect(refused(base, [FlowWireOp('removeStatus', {'id': 'todo', 'reassignTo': 'todo'})]), contains('"todo"'));
    });

    test('an invalid or used supplied id is refused', () {
      expect(refused(base, [FlowWireOp.addItem({'id': 'a'})]), contains('"a" is in use'));
      expect(refused(base, [FlowWireOp.addItem({'id': 'bad id!'})]), contains('not a valid id'));
      expect(refused(base, [FlowWireOp.addItem({'id': 'x' * 65})]), contains('not a valid id'));
    });

    test('all or nothing', () {
      final r = applyFlowOps(base, [
        FlowWireOp.updateItem('a', {'title': 'Changed'}),
        FlowWireOp.updateItem('missing', {'title': 'x'}),
      ]);
      expect(r, isA<FlowOpError>());
      expect(base.itemsById['a']!.title, 'Item a');
    });

    test('the wire reader refuses unknown ops and fields, and never makes a restore op', () {
      expect(() => parseFlowOps([{'op': 'restoreItem', 'raw': {}}]), throwsA(isA<FlowOpError>()));
      expect(() => parseFlowOps([{'op': 'setStatus', 'ids': ['a'], 'status': 'done', 'x': 1}]), throwsA(isA<FlowOpError>()));
      final ops = parseFlowOps([{'op': 'setStatus', 'ids': ['a'], 'status': 'done'}]);
      expect(apply(base, ops).data.itemsById['a']!.status, 'done');
    });

    test('limits: adding past one is refused; edits to a box already over one still work', () {
      final full = flow(items: [for (var i = 0; i < FlowLimits.items; i++) item('i$i')]);
      expect(refused(full, [FlowWireOp.addItem({'title': 'one more'})]), contains('2000'));
      final over = flow(items: [for (var i = 0; i < FlowLimits.items + 3; i++) item('i$i')]);
      expect(apply(over, [FlowWireOp.updateItem('i0', {'title': 'ok'})]).data.items, hasLength(FlowLimits.items + 3));
      expect(refused(base, [FlowWireOp.updateItem('a', {'title': 'x' * (FlowLimits.title + 1)})]), contains('500'));
    });
  });

  test('inverse property: an op then its inverse gives equal encoded bytes', () {
    final r = Random(11);
    var checked = 0;
    for (var seed = 0; seed < 40; seed++) {
      final d = generated(seed);
      final ids = d.items.map((i) => i.id).toList();
      String any() => ids[r.nextInt(ids.length)];
      final candidates = <FlowOp>[
        FlowWireOp.removeItem(any()),
        FlowWireOp.updateItem(any(), {'title': 'X', 'owner': null, 'parent': null}),
        FlowWireOp.setStatus([any(), any()], 'done'),
        FlowWireOp.move(any(), {'group': 'g1', 'after': null}),
        FlowWireOp('removeStatus', {'id': 'doing', 'reassignTo': 'todo'}),
        FlowWireOp('removeGroup', {'id': 'g0'}),
        FlowWireOp.addItem({'title': 'New', 'parent': any()}),
        FlowWireOp.removeLink('l0'),
      ];
      for (final op in candidates) {
        final res = applyFlowOps(d, [op]);
        if (res is! FlowOpsApplied) continue;
        final back = applyFlowOps(res.data, res.inverse);
        expect(back, isA<FlowOpsApplied>());
        expect(bytesOf((back as FlowOpsApplied).data), bytesOf(d), reason: 'seed $seed ${(op as FlowWireOp).op}');
        // And the inverse of the inverse redoes it.
        final again = applyFlowOps(back.data, back.inverse) as FlowOpsApplied;
        expect(bytesOf(again.data), bytesOf(res.data));
        checked++;
      }
    }
    expect(checked, greaterThan(200));
  });

  group('order keys', () {
    test('a key between two keys sorts between them', () {
      expect(flowOrderBetween(null, null), 'i');
      for (final (a, b) in [('a', 'b'), ('a', 'a1'), (null, 'a'), ('z', null), ('a5', 'a6'), ('', 'k')]) {
        final k = flowOrderBetween(a, b);
        if (a != null) expect(k.compareTo(a), greaterThan(0), reason: '$a $b $k');
        if (b != null) expect(k.compareTo(b), lessThan(0), reason: '$a $b $k');
        expect(k.endsWith('0'), isFalse);
      }
    });

    test('foreign keys still give a key after the first', () {
      expect(flowOrderBetween('A!', null).compareTo('A!'), greaterThan(0));
      expect(flowOrderBetween('b', 'a').compareTo('b'), greaterThan(0));
    });
  });
}
