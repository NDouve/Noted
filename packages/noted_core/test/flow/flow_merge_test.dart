// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_fixtures.dart';

FlowData? merged(FlowData b, FlowData m, FlowData t) => switch (flowMerge(b, m, t)) {
  Merged(:final data) => data,
  Conflicted() => null,
};

FlowData edit(FlowData d, List<FlowOp> ops) => apply(d, ops).data;

/// [d] without its presentation values, for comparing swapped merges.
Map<String, Object?> content(FlowData d) {
  final json = d.toJson();
  json.removeWhere((k, _) => flowPresentationFields.contains(k));
  for (final k in FlowKind.values) {
    json[k.key] = [
      for (final r in (json[k.key]! as List).cast<Map<String, Object?>>())
        {...r}..removeWhere((key, _) => flowPresentationFields.contains(key)),
    ];
  }
  return json;
}

void main() {
  final base = flow(
    groups: [group('g', 'Build')],
    items: [
      item('a', more: {'start': '2026-12-01', 'end': '2026-12-05', 'owner': 'Sam'}),
      item('b', order: 'n'),
      item('x', order: 'p'),
    ],
    links: [link('l', 'a', 'b')],
  );

  group('fields', () {
    test('disjoint fields merge', () {
      final m = edit(base, [FlowWireOp.updateItem('a', {'title': 'Mine'})]);
      final t = edit(base, [FlowWireOp.updateItem('a', {'owner': 'Kim'})]);
      final r = merged(base, m, t)!;
      expect(r.itemsById['a']!.title, 'Mine');
      expect(r.itemsById['a']!.owner, 'Kim');
    });

    test('the same field with different values conflicts; the same value merges', () {
      final m = edit(base, [FlowWireOp.updateItem('a', {'title': 'Mine'})]);
      final t = edit(base, [FlowWireOp.updateItem('a', {'title': 'Theirs'})]);
      expect(merged(base, m, t), isNull);
      expect(merged(base, m, m)!.itemsById['a']!.title, 'Mine');
    });

    test('an unknown key changed on both sides conflicts', () {
      FlowData withX(FlowData d, int v) =>
          d.withRecords(FlowKind.item, [for (final i in d.items) i.id == 'b' ? i.withFields({'x-k': v}) : i]);
      expect(merged(base, withX(base, 1), withX(base, 2)), isNull);
      expect(merged(base, withX(base, 1), base)!.itemsById['b']!.fields['x-k'], 1);
    });

    test('start moved on one side and end on the other into start > end conflicts', () {
      final m = edit(base, [FlowWireOp.updateItem('a', {'start': '2026-12-04'})]);
      final t = edit(base, [FlowWireOp.setDates('a', start: '2026-12-01', end: '2026-12-02')]);
      expect(merged(base, m, t), isNull);
    });

    test('both change pos, or both change color: mine', () {
      final m = edit(base, [FlowWireOp.updateItem('a', {'pos': [1, 2], 'color': '#ff112233'})]);
      final t = edit(base, [FlowWireOp.updateItem('a', {'pos': [3, 4], 'color': '#ff445566'})]);
      final r = merged(base, m, t)!;
      expect(r.itemsById['a']!.pos, (1, 2));
      expect(r.itemsById['a']!.color, 0xff112233);
      expect(merged(base, t, m)!.itemsById['a']!.pos, (3, 4));
    });

    test('view and zoom never conflict', () {
      final r = merged(base, base.withTop({'view': 'org'}), base.withTop({'view': 'flow', 'zoom': 'day'}))!;
      expect(r.top['view'], 'org');
      expect(r.top['zoom'], 'day');
    });
  });

  group('objects', () {
    test('removed vs untouched: removed', () {
      final m = edit(base, [FlowWireOp.removeItem('x')]);
      expect(merged(base, m, base)!.itemsById.containsKey('x'), isFalse);
      expect(merged(base, base, m)!.itemsById.containsKey('x'), isFalse);
    });

    test('removed vs edited conflicts', () {
      final m = edit(base, [FlowWireOp.removeItem('x')]);
      final t = edit(base, [FlowWireOp.updateItem('x', {'title': 'Edited'})]);
      expect(merged(base, m, t), isNull);
      expect(merged(base, t, m), isNull);
    });

    test('remove X vs a new link to X conflicts', () {
      final m = edit(base, [FlowWireOp.removeItem('x')]);
      final t = edit(base, [FlowWireOp.addLink({'id': 'n', 'from': 'b', 'to': 'x', 'kind': 'depends'})]);
      expect(merged(base, m, t), isNull);
      expect(merged(base, t, m), isNull);
    });

    test('remove X vs a new child of X conflicts', () {
      final m = edit(base, [FlowWireOp.removeItem('x')]);
      final t = edit(base, [FlowWireOp.addItem({'id': 'kid', 'title': 'Kid', 'parent': 'x'})]);
      expect(merged(base, m, t), isNull);
    });

    test('remove group G vs an item moved into G conflicts', () {
      final m = edit(base, [FlowWireOp('removeGroup', {'id': 'g'})]);
      final t = edit(base, [FlowWireOp.move('b', {'group': 'g'})]);
      expect(merged(base, m, t), isNull);
    });

    test('remove status S vs an item set to S conflicts', () {
      final m = edit(base, [FlowWireOp('removeStatus', {'id': 'blocked', 'reassignTo': 'todo'})]);
      final t = edit(base, [FlowWireOp.setStatus(['b'], 'blocked')]);
      expect(merged(base, m, t), isNull);
    });

    test('a removal with a reference both sides already had in the base is not new', () {
      // Theirs edits only the title of the link's other end; mine removes b
      // (and its link). The link to b existed in the base, so nothing newly
      // refers to b.
      final m = edit(base, [FlowWireOp.removeItem('b')]);
      final t = edit(base, [FlowWireOp.updateItem('x', {'title': 'Other'})]);
      final r = merged(base, m, t)!;
      expect(r.itemsById.containsKey('b'), isFalse);
      expect(r.links, isEmpty);
    });

    test('the same id added on both sides: equal merges, different conflicts', () {
      final add = FlowWireOp.addItem({'id': 'n', 'title': 'New'});
      final m = edit(base, [add]);
      final t = edit(base, [add]);
      expect(merged(base, m, t)!.itemsById['n']!.title, 'New');
      final t2 = edit(base, [FlowWireOp.addItem({'id': 'n', 'title': 'Other'})]);
      expect(merged(base, m, t2), isNull);
    });

    test('adds on both sides: union', () {
      final m = edit(base, [FlowWireOp.addItem({'id': 'm1', 'title': 'M'})]);
      final t = edit(base, [FlowWireOp.addItem({'id': 't1', 'title': 'T'})]);
      final r = merged(base, m, t)!;
      expect(r.itemsById.keys, containsAll(['m1', 't1', 'a', 'b', 'x']));
    });

    test('concurrent status adds: a fixed order either way', () {
      final m = edit(base, [FlowWireOp('addStatus', {'id': 'review', 'label': 'Review'})]);
      final t = edit(base, [FlowWireOp('addStatus', {'id': 'qa', 'label': 'QA'})]);
      final r1 = merged(base, m, t)!;
      final r2 = merged(base, t, m)!;
      expect(r1.statuses.map((s) => s.id).toList(), r2.statuses.map((s) => s.id).toList());
      expect(r1.statuses.map((s) => s.id), containsAll(['review', 'qa']));
    });

    test('identical links added under two ids: one, the smallest id', () {
      final m = edit(base, [FlowWireOp.addLink({'id': 'k2', 'from': 'b', 'to': 'x', 'kind': 'depends'})]);
      final t = edit(base, [FlowWireOp.addLink({'id': 'k1', 'from': 'b', 'to': 'x', 'kind': 'depends'})]);
      final r = merged(base, m, t)!;
      expect(r.links.where((l) => l.from == 'b' && l.to == 'x').map((l) => l.id), ['k1']);
    });

    test('a merge-made parent loop merges, and every member appears in the snapshot and the list', () {
      final m = edit(base, [FlowWireOp.move('a', {'parent': 'b'})]);
      final t = edit(base, [FlowWireOp.move('b', {'parent': 'a'})]);
      final r = merged(base, m, t)!;
      final rows = flowTreeRows(r);
      expect(rows.map((row) => row.item.id).toSet(), {'a', 'b', 'x'});
      expect(rows, hasLength(3));
      expect(rows.where((row) => row.loop).single.item.id, 'a');
      final snap = flowSnapshot(r);
      expect(snap, contains('Item a'));
      expect(snap, contains('Item b'));
      expect(snap, contains('· loop'));
    });
  });

  group('checks on the result', () {
    test('1,990 items + 10 added on each side conflicts', () {
      final big = flow(items: [for (var i = 0; i < 1990; i++) item('i$i')]);
      final m = edit(big, [for (var i = 0; i < 10; i++) FlowWireOp.addItem({'id': 'm$i'})]);
      final t = edit(big, [for (var i = 0; i < 10; i++) FlowWireOp.addItem({'id': 't$i'})]);
      expect(m.items, hasLength(2000));
      expect(merged(big, m, t), isNull);
    });

    test('an untouched item stored with reversed dates doesn\'t block a merge', () {
      final rev = flow(items: [item('r', more: {'start': '2026-12-10', 'end': '2026-12-01'}), item('b')]);
      final m = edit(rev, [FlowWireOp.updateItem('b', {'title': 'Mine'})]);
      expect(merged(rev, m, rev), isNotNull);
    });
  });

  test('swap symmetry over generated cases: equal content either way', () {
    final r = Random(7);
    var mergedCount = 0;
    for (var seed = 0; seed < 60; seed++) {
      final b = generated(seed, items: 8);
      List<FlowOp> randomOps(FlowData d) {
        final ids = d.items.map((i) => i.id).toList();
        final out = <FlowOp>[];
        for (var n = 0; n < 3; n++) {
          final id = ids[r.nextInt(ids.length)];
          switch (r.nextInt(6)) {
            case 0:
              out.add(FlowWireOp.updateItem(id, {'title': 'T${r.nextInt(3)}'}));
            case 1:
              out.add(FlowWireOp.setStatus([id], ['todo', 'doing', 'done'][r.nextInt(3)]));
            case 2:
              out.add(FlowWireOp.updateItem(id, {'pos': [r.nextInt(5), r.nextInt(5)]}));
            case 3:
              out.add(FlowWireOp.addItem({'id': 'n$seed${r.nextInt(4)}', 'title': 'N'}));
            case 4:
              out.add(FlowWireOp.updateItem(id, {'owner': 'O${r.nextInt(2)}'}));
            case 5:
              out.add(FlowWireOp.removeItem(id));
          }
        }
        return out;
      }

      FlowData side() {
        var d = b;
        for (final op in randomOps(b)) {
          final res = applyFlowOps(d, [op]);
          if (res is FlowOpsApplied) d = res.data;
        }
        return d;
      }

      final m = side();
      final t = side();
      final one = merged(b, m, t);
      final two = merged(b, t, m);
      expect(one == null, two == null, reason: 'seed $seed');
      if (one != null) {
        mergedCount++;
        expect(content(one), content(two!), reason: 'seed $seed');
      }
    }
    expect(mergedCount, greaterThan(5));
  });
}
