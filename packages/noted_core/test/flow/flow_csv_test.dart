// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_fixtures.dart';

/// A small RFC 4180 reader for the tests (the app parses with `csvSheet`).
List<List<String>> readCsv(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (quoted) {
      if (c == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        cell.write(c);
      }
    } else if (c == '"') {
      quoted = true;
    } else if (c == ',') {
      row.add(cell.toString());
      cell.clear();
    } else if (c == '\r') {
      continue;
    } else if (c == '\n') {
      row.add(cell.toString());
      cell.clear();
      rows.add(row);
      row = <String>[];
    } else {
      cell.write(c);
    }
  }
  if (cell.isNotEmpty || row.isNotEmpty) rows.add([...row, cell.toString()]);
  return rows;
}

/// What CSV carries of [d], item by item, in id order.
List<Map<String, Object?>> csvModel(FlowData d) {
  final out = <Map<String, Object?>>[];
  for (final i in [...d.items]..sort((a, b) => a.id.compareTo(b.id))) {
    out.add({
      'id': i.id,
      'title': i.title,
      'status': d.statusesById[i.status]?.label ?? i.status,
      'owner': i.owner,
      'start': i.start,
      'end': i.end,
      'progress': i.progress,
      'group': d.groupsById[i.group]?.name,
      'parent': i.parent,
      'depends_on': {
        for (final l in d.links)
          if (l.shownKind == FlowLinkKind.depends && l.to == i.id) l.from,
      },
    });
  }
  return out;
}

void main() {
  group('guard', () {
    test('export guards formula starts and a leading apostrophe; import strips only that guard', () {
      for (final s in ['=SUM(A1)', '+1', '-2', '@x', '\tx', "'twas"]) {
        expect(flowCsvGuard(s), "'$s");
        expect(flowCsvUnguard(flowCsvGuard(s)), s);
      }
      expect(flowCsvGuard('plain'), 'plain');
      expect(flowCsvUnguard("'twas"), "'twas", reason: 'a legitimate leading apostrophe stays');
      expect(flowCsvUnguard("'=1"), '=1');
      expect(flowCsvUnguard("'"), "'");
    });
  });

  group('export', () {
    final d = flow(
      groups: [lane('g', 'Build, phase 1')],
      items: [
        item('a', title: 'Design "v2"', status: 'doing', order: 'a', more: {'start': '2026-12-01', 'end': '2026-12-05', 'group': 'g', 'owner': 'Sam', 'progress': 60}),
        item('b', title: '=cmd', order: 'b', more: {'parent': 'a', 'start': '2026-12-08'}),
        item('c', title: "'quoted", order: 'c'),
      ],
      links: [link('l1', 'a', 'c'), link('l2', 'b', 'c'), link('l3', 'a', 'b', kind: 'leads')],
    );

    test('the stated columns, tree order, quoting, labels and depends_on', () {
      final text = flowToCsv(d);
      expect(text.split('\r\n').first, 'id,name,status,owner,start,end,progress,group,parent,depends_on');
      final rows = readCsv(text);
      expect(rows[1], ['a', 'Design "v2"', 'In progress', 'Sam', '2026-12-01', '2026-12-05', '60', 'Build, phase 1', '', '']);
      expect(rows[2], ['b', "'=cmd", 'Not started', '', '2026-12-08', '', '', '', 'a', '']);
      expect(rows[3], ['c', "''quoted", 'Not started', '', '', '', '', '', '', 'a;b']);
    });

    test('export then import gives an equal model for the CSV columns', () {
      final r = flowFromCsvRows(readCsv(flowToCsv(d)));
      expect(r.error, isNull);
      expect(csvModel(r.data!), csvModel(d));
      expect(r.notice('x.csv'), isNull);
    });
  });

  group('import', () {
    test('the header check needs a name or title and a start or end', () {
      expect(flowCsvHeaderFits(['Title', 'END']), isTrue);
      expect(flowCsvHeaderFits(['name', 'start', 'owner']), isTrue);
      expect(flowCsvHeaderFits(['name', 'owner']), isFalse);
      expect(flowCsvHeaderFits(['start', 'end']), isFalse);
      expect(flowFromCsvRows([['a', 'b']]).error, isNotNull);
    });

    test('references resolve by id, then a unique name, then a row number; duplicates are unresolved', () {
      final r = flowFromCsvRows([
        ['id', 'name', 'start', 'parent', 'depends_on'],
        ['x1', 'Alpha', '2026-12-01', '', ''],
        ['', 'Beta', '', 'Alpha', ''],
        ['', 'Twin', '', '', ''],
        ['', 'Twin', '', '1', 'x1; Beta; Twin; 9'],
      ]);
      final d = r.data!;
      final rows = [for (final i in d.items) i];
      final alpha = rows[0], beta = rows[1], twin2 = rows[3];
      expect(alpha.id, 'x1');
      expect(beta.parent, 'x1');
      expect(twin2.parent, 'x1', reason: 'row number 1');
      expect({for (final l in d.links) l.from}, {'x1', beta.id});
      expect(d.links.every((l) => l.to == twin2.id), isTrue);
      expect(r.unresolved, 2, reason: 'the duplicated name and row 9');
    });

    test('a reference number that is also an id resolves as the id first', () {
      final r = flowFromCsvRows([
        ['id', 'name', 'start', 'parent'],
        ['2', 'A', '', ''],
        ['', 'B', '', ''],
        ['', 'C', '', '2'],
      ]);
      expect(r.data!.items[2].parent, '2');
    });

    test('a parent loop is unresolved', () {
      final r = flowFromCsvRows([
        ['name', 'start', 'parent'],
        ['A', '', 'B'],
        ['B', '', 'A'],
      ]);
      expect(r.unresolved, 1);
      expect(flowTreeRows(r.data!), hasLength(2));
    });

    test('statuses match by label or id; others are created once; bad dates and progress are named', () {
      final r = flowFromCsvRows([
        ['Name', 'Status', 'Start', 'End', 'Progress'],
        ['A', 'done', '2026-12-01', '2026-11-01', '50%'],
        ['B', 'In Progress', '12/01/2026', '', '120'],
        ['C', 'Waiting', '2026-02-30', '', ''],
        ['D', 'waiting', '', '', ''],
      ]);
      final d = r.data!;
      expect(d.items[0].status, 'done');
      expect(d.items[0].end, isNull, reason: 'an end before the start is left out');
      expect(d.items[0].progress, 50);
      expect(d.items[1].status, 'doing');
      expect(d.items[1].start, isNull);
      expect(d.items[2].status, d.items[3].status);
      expect(r.createdStatuses, ['Waiting']);
      expect(d.statuses.last.label, 'Waiting');
      expect(r.badDates, 3);
      expect(r.badProgress, 1);
      final n = r.notice('plan.csv')!;
      expect(n, contains('3 dates'));
      expect(n, contains('new statuses: Waiting'));
    });

    test('rows past 2,000 are cut and named; order keys stay short', () {
      final r = flowFromCsvRows([
        ['name', 'start'],
        for (var i = 0; i < 2005; i++) ['Task $i', ''],
      ]);
      expect(r.data!.items, hasLength(2000));
      expect(r.rowsCut, isTrue);
      expect(r.data!.items.every((i) => i.order.length <= 3), isTrue);
      expect([for (final i in flowTreeRows(r.data!)) i.item.title].take(3), ['Task 0', 'Task 1', 'Task 2']);
    });

    test('order keys are increasing and valid', () {
      for (final n in [0, 1, 34, 35, 36, 1295, 2000]) {
        final k = flowOrderKeys(n);
        expect(k, hasLength(n));
        for (var i = 1; i < k.length; i++) {
          expect(k[i - 1].compareTo(k[i]), lessThan(0), reason: 'n $n at $i');
        }
        expect(k.every((s) => s.isNotEmpty && !s.endsWith('0')), isTrue);
      }
    });

    test('an imported flow takes ops, and its encoding is canonical', () {
      final r = flowFromCsvRows([
        ['name', 'start', 'group'],
        ['A', '2026-12-01', 'Lane'],
      ]);
      final d = r.data!;
      expect(jsonEncode(FlowData.fromJson(jsonDecode(bytesOf(d))).toJson()), bytesOf(d));
      expect(applyFlowOps(d, [FlowWireOp.setStatus([d.items.single.id], 'done')]), isA<FlowOpsApplied>());
    });
  });

  group('flow file', () {
    test('export then import gives equal canonical bytes, ids and unknown keys kept', () {
      final d = generated(7, items: 30);
      final r = decodeFlowFile(encodeFlowFile(d));
      expect(r, isA<FlowFileOk>());
      // The file always names the layout mode and direction.
      final named = d.withTop({'layout': 'manual', 'direction': 'auto'});
      expect(bytesOf((r as FlowFileOk).data), bytesOf(named));
      expect(isFlowFileName('Plan.NOTED-FLOW.json'), isTrue);
    });

    test('a newer v, another format, invalid data and an over-limit flow are refused', () {
      List<int> file(Object? v, Object? data, {String format = 'noted-flow'}) =>
          utf8.encode(jsonEncode({'format': format, 'v': v, 'data': data}));
      final ok = flow().toJson();
      expect((decodeFlowFile(file(2, ok)) as FlowFileRefused).reason, contains('newer'));
      expect(decodeFlowFile(file(1, ok, format: 'other')), isA<FlowFileRefused>());
      expect(decodeFlowFile(file(1, {'items': 3})), isA<FlowFileRefused>());
      expect(decodeFlowFile(utf8.encode('not json')), isA<FlowFileRefused>());
      final big = flow(items: [item('a', title: 'x' * 501)]);
      expect((decodeFlowFile(encodeFlowFile(big)) as FlowFileRefused).reason, contains('title'));
    });
  });
}
