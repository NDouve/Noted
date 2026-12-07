// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_fixtures.dart';

void main() {
  group('flowTree', () {
    test('a 2,000-item parent loop ends and lists every item once', () {
      const n = 2000;
      final items = [
        for (var i = 0; i < n; i++) item('i${i.toString().padLeft(4, '0')}', more: {'parent': 'i${((i + 1) % n).toString().padLeft(4, '0')}'}),
      ];
      final rows = flowTreeRows(flow(items: items));
      expect(rows, hasLength(n));
      expect(rows.map((r) => r.item.id).toSet(), hasLength(n));
      expect(rows.first.item.id, 'i0000');
      expect(rows.first.loop, isTrue);
      expect(rows.where((r) => r.loop), hasLength(1));
    });

    test('lanes by the root\'s group, children under their parent; a missing parent or group is absent', () {
      final d = flow(
        groups: [group('g', 'Build'), group('h', 'Empty', order: 'n')],
        items: [
          item('a', order: 'a', more: {'group': 'g'}),
          item('b', order: 'b', more: {'parent': 'a', 'group': 'h'}),
          item('c', order: 'c', more: {'parent': 'gone', 'group': 'gone'}),
          item('s', order: 'd', more: {'parent': 's'}),
        ],
      );
      final lanes = flowTree(d);
      expect(lanes.map((l) => l.group?.id), ['g', 'h', null]);
      expect(lanes[0].rows.map((r) => (r.item.id, r.depth)), [('a', 0), ('b', 1)]);
      expect(lanes[1].rows, isEmpty);
      expect(lanes[2].rows.map((r) => r.item.id), ['c', 's']);
      expect(d.itemsById['c']!.parent, 'gone', reason: 'the value stays stored');
    });
  });

  group('dates', () {
    test('ISO dates only, and real ones', () {
      expect(parseFlowDate('2026-02-30'), isNull);
      expect(parseFlowDate('2026-2-3'), isNull);
      expect(parseFlowDate('2026-13-01'), isNull);
      expect(parseFlowDate('2028-02-29'), isNotNull);
      expect(parseFlowDate('1970-01-01'), 0);
      expect(formatFlowDate(parseFlowDate('2026-12-06')!), '2026-12-06');
      expect(flowWeekday(parseFlowDate('2026-12-06')!), DateTime.sunday);
      expect(isFlowWeekend(parseFlowDate('2026-12-05')!), isTrue);
      expect(isFlowWeekend(parseFlowDate('2026-12-07')!), isFalse);
    });

    test('day numbers across the 2027-03-14 clock change are whole days', () {
      // Local times on either side of the US change (2 a.m. on 14 March 2027);
      // whatever this machine's zone, the calendar day is what counts.
      final before = flowDayOf(DateTime(2027, 3, 13, 23, 30));
      final after = flowDayOf(DateTime(2027, 3, 14, 3, 30));
      final later = flowDayOf(DateTime(2027, 3, 15, 0, 15));
      expect(after - before, 1);
      expect(later - after, 1);
      expect(formatFlowDate(after), '2027-03-14');
      // A bar dragged three days across the change keeps its length.
      final s = parseFlowDate('2027-03-12')!, e = parseFlowDate('2027-03-13')!;
      expect(formatFlowDate(s + 3), '2027-03-15');
      expect(formatFlowDate(e + 3), '2027-03-16');
    });

    test('the week start table and the region-less fallback', () {
      expect(flowWeekStart('en', 'US'), DateTime.sunday);
      expect(flowWeekStart('en', 'GB'), DateTime.monday);
      expect(flowWeekStart('de', 'DE'), DateTime.monday);
      expect(flowWeekStart('ar', 'EG'), DateTime.saturday);
      expect(flowWeekStart('dv', 'MV'), DateTime.friday);
      expect(flowWeekStart('pt', 'BR'), DateTime.sunday);
      expect(flowWeekStart('en', null), DateTime.sunday);
      expect(flowWeekStart('fr', null), DateTime.monday);
      expect(flowWeekStart('fr', ''), DateTime.monday);
    });
  });

  group('violation', () {
    FlowItem dated(String id, String? start, String? end) =>
        item(id, more: {if (start != null) 'start': start, if (end != null) 'end': end});

    test('bar to bar', () {
      final a = dated('a', '2026-12-01', '2026-12-05');
      expect(flowLinkViolated(a, dated('b', '2026-12-05', '2026-12-08')), isTrue);
      expect(flowLinkViolated(a, dated('b', '2026-12-06', '2026-12-08')), isFalse);
    });

    test('milestone to bar on the same day is not violated', () {
      final m = dated('m', '2026-12-05', null);
      expect(flowLinkViolated(m, dated('b', '2026-12-05', '2026-12-08')), isFalse);
      expect(flowLinkViolated(m, dated('b', '2026-12-04', '2026-12-08')), isTrue);
    });

    test('missing dates: no check', () {
      expect(flowLinkViolated(dated('a', null, null), dated('b', '2026-12-01', null)), isFalse);
      expect(flowLinkViolated(dated('a', '2026-12-09', '2026-12-10'), dated('b', null, null)), isFalse);
    });
  });
}
