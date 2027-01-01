// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_fixtures.dart';

void main() {
  group('canonical encoding', () {
    test('a box this version wrote encodes to the same bytes after decode', () {
      for (var seed = 0; seed < 20; seed++) {
        final text = bytesOf(generated(seed));
        expect(bytesOf(FlowData.fromJson(jsonDecode(text))), text, reason: 'seed $seed');
      }
      final empty = bytesOf(FlowData.empty());
      expect(bytesOf(FlowData.fromJson(jsonDecode(empty))), empty);
    });

    test('known keys come in a fixed order, unknown keys after them in stored order', () {
      final d = FlowData.fromJson({
        'zz': 1,
        'items': [
          {'b-x': 1, 'order': 'a', 'title': 'T', 'id': 'i', 'a-x': 2, 'status': 'todo'},
        ],
        'zoom': 'day',
        'view': 'timeline',
      });
      final json = d.toJson();
      expect(json.keys.toList(), ['view', 'zoom', 'statuses', 'groups', 'items', 'links', 'zz']);
      final i = (json['items']! as List).single as Map<String, Object?>;
      expect(i.keys.toList(), ['id', 'title', 'status', 'order', 'b-x', 'a-x']);
    });

    test('items, groups and statuses sort by order then id; links by id', () {
      final d = flow(
        items: [item('b', order: 'a'), item('a', order: 'a'), item('c', order: '5')],
        links: [link('z', 'a', 'b'), link('k', 'b', 'c')],
      );
      expect(d.items.map((i) => i.id), ['c', 'a', 'b']);
      expect(d.links.map((l) => l.id), ['k', 'z']);
    });
  });

  group('decode', () {
    test('unknown keys and values at every level survive decode, edit and encode', () {
      final d = generated(3);
      final edited = apply(FlowData.fromJson(jsonDecode(bytesOf(d))), [
        FlowWireOp.updateItem('i0', {'title': 'Renamed'}),
      ]).data;
      final json = jsonDecode(bytesOf(edited)) as Map<String, Object?>;
      expect(json['x-top'], {'a': 1});
      final items = json['items']! as List;
      for (final i in items.cast<Map<String, Object?>>()) {
        expect(i['x-item'], isNotNull);
      }
      expect(items.cast<Map<String, Object?>>().firstWhere((i) => i['id'] == 'i0')['title'], 'Renamed');
      expect((json['links']! as List).cast<Map<String, Object?>>().every((l) => l.containsKey('x-link')), isTrue);
      expect((json['groups']! as List).cast<Map<String, Object?>>().every((g) => g.containsKey('x-g')), isTrue);
      expect((json['statuses']! as List).cast<Map<String, Object?>>().every((s) => s.containsKey('x-s')), isTrue);
    });

    test('unknown values are kept as written and drawn as the default', () {
      final d = FlowData.fromJson({
        'view': 'kanban',
        'zoom': 'decade',
        'statuses': FlowData.defaultStatuses().map((s) => s.toJson()).toList(),
        'items': [
          {'id': 'i', 'title': 'T', 'status': 'mystery', 'shape': 'star', 'order': 'a'},
        ],
        'links': [
          {'id': 'l', 'from': 'i', 'to': 'i', 'kind': 'odd'},
        ],
      });
      expect(d.view, FlowView.timeline);
      expect(d.zoom, FlowZoom.week);
      expect(d.statusOf(d.items.single)!.id, 'todo');
      expect(d.links.single.shownKind, FlowLinkKind.depends);
      final json = d.toJson();
      expect(json['view'], 'kanban');
      expect(((json['items']! as List).single as Map<String, Object?>)['status'], 'mystery');
      expect(flowSnapshot(d), contains('[mystery]'));
      expect(flowSnapshot(d), contains('(odd)'));
    });

    test('a box over a limit and one with reversed dates decode unchanged', () {
      final over = flow(items: [for (var i = 0; i < FlowLimits.items + 5; i++) item('i$i')]);
      final text = bytesOf(over);
      final back = FlowData.fromJson(jsonDecode(text));
      expect(back.items, hasLength(FlowLimits.items + 5));
      expect(bytesOf(back), text);

      final reversed = flow(items: [item('r', more: {'start': '2026-12-10', 'end': '2026-12-01'})]);
      final rText = bytesOf(reversed);
      final rBack = FlowData.fromJson(jsonDecode(rText));
      expect(rBack.items.single.datesReversed, isTrue);
      expect(bytesOf(rBack), rText);
      expect(flowSnapshot(rBack), contains('dates reversed'));
    });

    test('refuses what isn\'t a flow', () {
      expect(() => FlowData.fromJson('x'), throwsFormatException);
      expect(() => FlowData.fromJson({'items': 'x'}), throwsFormatException);
      expect(() => FlowData.fromJson({'items': [1]}), throwsFormatException);
      expect(() => FlowData.fromJson({'items': [{'title': 'no id'}]}), throwsFormatException);
      expect(
        () => FlowData.fromJson({
          'items': [
            {'id': 'a'},
            {'id': 'a'},
          ],
        }),
        throwsFormatException,
      );
    });
  });

  group('snapshot', () {
    test('the summary line counts statuses, done first', () {
      final d = flow(items: [
        item('a', status: 'done'),
        item('b', status: 'doing'),
        item('c', status: 'doing'),
        item('d', status: 'blocked'),
      ]);
      expect(flowSummaryLine(d), '4 items: 1 done, 2 in progress, 1 blocked');
      expect(flowSummaryLine(flow()), '0 items');
    });

    test('for each content field, two values give two different snapshots', () {
      final base = flow(
        groups: [lane('g', 'Build'), lane('h', 'Test', order: 'n')],
        items: [
          item('a', more: {'owner': 'Sam', 'start': '2026-12-01', 'end': '2026-12-05', 'progress': 10, 'group': 'g', 'notes': 'N'}),
          item('b'),
        ],
        links: [link('l', 'a', 'b', more: {'label': 'L'})],
      );
      final snap = flowSnapshot(base);
      FlowData withItem(Map<String, Object?> f) => base.withRecords(FlowKind.item, [
        base.itemsById['a']!.withFields(f),
        base.itemsById['b']!,
      ]);
      final variants = <String, FlowData>{
        'title': withItem({'title': 'Other'}),
        'notes': withItem({'notes': 'M'}),
        'status': withItem({'status': 'done'}),
        'owner': withItem({'owner': 'Kim'}),
        'start': withItem({'start': '2026-12-02'}),
        'end': withItem({'end': '2026-12-06'}),
        'progress': withItem({'progress': 20}),
        'group': withItem({'group': 'h'}),
        'parent': withItem({'parent': 'b'}),
        'dangling parent': withItem({'parent': 'gone'}),
        'unknown key': withItem({'x-new': 1}),
        'link kind': base.withRecords(FlowKind.link, [base.links.single.withFields({'kind': 'leads'})]),
        'link label': base.withRecords(FlowKind.link, [base.links.single.withFields({'label': 'M'})]),
        'link to': base.withRecords(FlowKind.link, [base.links.single.withFields({'to': 'gone'})]),
        'link unknown key': base.withRecords(FlowKind.link, [base.links.single.withFields({'x': 1})]),
        'status label': base.withRecords(FlowKind.status, [
          for (final s in base.statuses) s.id == 'todo' ? s.withFields({'label': 'Open'}) : s,
        ]),
        'status done': base.withRecords(FlowKind.status, [
          for (final s in base.statuses) s.id == 'doing' ? s.withFields({'done': true}) : s,
        ]),
        'lane name': base.withRecords(FlowKind.group, [lane('g', 'Ship'), base.groupsById['h']!]),
        'top unknown key': base.withTop({'x-top': 1}),
      };
      for (final e in variants.entries) {
        expect(flowSnapshot(e.value), isNot(snap), reason: e.key);
      }
      // Presentation fields are left out.
      expect(flowSnapshot(withItem({'pos': [3, 4], 'color': '#ff0000ff', 'shape': 'note'})), snap);
      expect(flowSnapshot(base.withTop({'view': 'org', 'zoom': 'day'})), snap);
    });

    test('items appear through the tree, by lane, with notes and unknown keys indented', () {
      final d = flow(
        groups: [lane('g', 'Build')],
        items: [
          item('a', title: 'Design review', status: 'doing', more: {
            'owner': 'Sam',
            'start': '2026-12-01',
            'end': '2026-12-05',
            'progress': 60,
            'group': 'g',
            'notes': 'one\ntwo',
            'x': [1],
          }),
          item('b', title: 'Child', order: 'n', more: {'parent': 'a', 'start': '2026-12-03'}),
        ],
        links: [link('l', 'a', 'b')],
      );
      final s = flowSnapshot(d);
      expect(s, contains('- [In progress] Design review · owner Sam · 2026-12-01 → 2026-12-05 · 60% · lane Build'));
      expect(s, contains('\n  one⏎two'));
      expect(s, contains('\n  x: [1]'));
      expect(s, contains('\n  - [Not started] Child'));
      expect(s, contains('Links:\n- Design review → Child (depends on) · violated'));
      expect(s.split('\n').every((l) => !l.contains('\r')), isTrue);
    });

    test('the snapshot at the limits is under 1.5 MiB', () {
      final long = 'x' * FlowLimits.title;
      final items = [
        for (var i = 0; i < FlowLimits.items; i++)
          item('i${i.toString().padLeft(4, '0')}', title: long, more: {
            'owner': 'o' * 60,
            'start': '2026-12-01',
            'end': '2026-12-05',
            'progress': 50,
          }),
      ];
      final links = [
        for (var i = 0; i < FlowLimits.links; i++)
          link('l$i', 'i${(i % FlowLimits.items).toString().padLeft(4, '0')}', 'i${((i + 1) % FlowLimits.items).toString().padLeft(4, '0')}'),
      ];
      // Titles as long as the data's 1 MiB allows, as in a box at the limit.
      final bare = flow(items: [for (final i in items) i.withFields({'title': ''}) as FlowItem], links: links);
      final titleLength = (FlowLimits.bytes - bare.encodedBytes) ~/ FlowLimits.items;
      expect(titleLength, greaterThan(100));
      final fitted = flow(
        items: [for (final i in items) i.withFields({'title': long.substring(0, titleLength)}) as FlowItem],
        links: links,
      );
      expect(fitted.encodedBytes, lessThanOrEqualTo(FlowLimits.bytes));
      expect(utf8.encode(flowSnapshot(fitted)).length, lessThan(1.5 * 1024 * 1024));
    });
  });

  group('AI text', () {
    test('links are sentences for AI only: the snapshot, which is saved and exported, keeps its arrows', () {
      final d = flow(
        items: [item('a', title: 'Strip out'), item('b', title: 'Rewiring', order: 'n')],
        links: [link('l', 'a', 'b')],
      );
      expect(
        flowSnapshot(d),
        '2 items: 2 not started\n'
        'Statuses: Not started, In progress, Blocked, Done (done)\n'
        '- [Not started] Strip out\n'
        '- [Not started] Rewiring\n'
        'Links:\n'
        '- Strip out → Rewiring (depends on)',
      );
      expect(flowAiText(d), contains('Links:\n- Rewiring depends on Strip out\n'));
    });
    test('the snapshot, then the canonical data in a fence longer than any backtick run', () {
      final d = flow(items: [item('a', title: 'Use ````code````')]);
      final text = flowAiText(d);
      expect(text, startsWith(flowSnapshot(d)));
      expect(text, contains('\n`````json\n'));
      expect(text, endsWith('\n`````'));
      expect(flowAiText(flow()), contains('\n```json\n'));
    });

    test('links in notes go through the link filter in both parts', () {
      final d = flow(items: [item('a', more: {'notes': 'See [Plan](noted:page/0123456789abcdef) and noted:page/fedcba9876543210'})]);
      final text = flowAiText(d, linkTarget: (_) => null);
      expect(text, isNot(contains('0123456789abcdef')));
      expect(text, isNot(contains('fedcba9876543210')));
      expect(text, contains('See Plan and'));
      expect(flowAiText(d), contains('0123456789abcdef'));
    });
  });
}
