// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Flowchart's layout mode (task 9): `layout`, `direction` and `pin` as data,
// the steward's refusals in an Auto box, and the keys through merge, undo,
// the JSON file and the AI text.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_fixtures.dart';

const String code = 'c0de0000c0de0000';

FlowData autoBox({List<FlowItem>? items}) =>
    flow(items: items ?? [item('a'), item('b')], top: {'view': 'flow', 'layout': 'auto'});

FlowData manualBox({List<FlowItem>? items}) =>
    flow(items: items ?? [item('a'), item('b')], top: {'view': 'flow', 'layout': 'manual'});

String? refusal(FlowData d, List<Map<String, Object?>> json, {StewardLevel level = StewardLevel.organize}) {
  final withLevel = d.withTop({
    'settings': {
      'v': 1,
      'steward': {
        'access': {code: level.wire},
      },
    },
  });
  return stewardFlowRefusal(withLevel, code, parseFlowOps(json), confirmedHere: StewardLevel.organize);
}

void main() {
  group('data', () {
    // A regression guard: it passes without the change.
    test('a box with no layout key reads as Manual and direction as auto, and keeps no key', () {
      final d = flow(items: [item('a', more: {'pos': [10, 20]})]);
      expect(d.layoutMode, FlowLayoutMode.manual);
      expect(d.direction, FlowDirection.auto);
      expect(d.toJson().containsKey('layout'), isFalse);
      expect(d.itemsById['a']!.pos, (10, 20));
    });

    test('a new box and a CSV import are Auto; an unknown value reads as Manual and is kept', () {
      expect(FlowData.empty().layoutMode, FlowLayoutMode.auto);
      final future = flow(top: {'layout': 'radial', 'direction': 'diag'});
      expect(future.layoutMode, FlowLayoutMode.manual);
      expect(future.direction, FlowDirection.auto);
      expect(future.toJson()['layout'], 'radial');
      expect(future.toJson()['direction'], 'diag');
      final csv = flowFromCsvRows([['name', 'start'], ['One', '2026-12-01']]);
      expect(csv.data!.layoutMode, FlowLayoutMode.auto);
    });

    test('pin is read from the item and is true only when stored as true', () {
      expect(item('a', more: {'pin': true}).pinned, isTrue);
      expect(item('a', more: {'pin': 'yes'}).pinned, isFalse);
      expect(item('a').pinned, isFalse);
    });
  });

  group('ops', () {
    test('setLayout and setDirection set the top-level keys; expect is checked', () {
      var d = apply(flow(items: [item('a')]), [FlowWireOp.setLayout(FlowLayoutMode.auto), FlowWireOp.setDirection(FlowDirection.tb)]).data;
      expect(d.layoutMode, FlowLayoutMode.auto);
      expect(d.direction, FlowDirection.tb);
      expect(applyFlowOps(d, [FlowWireOp.setDirection(FlowDirection.lr, expect: FlowDirection.auto)]), isA<FlowOpError>());
      d = apply(d, [FlowWireOp.setDirection(FlowDirection.lr, expect: FlowDirection.tb)]).data;
      expect(d.direction, FlowDirection.lr);
      expect(applyFlowOps(d, [FlowWireOp('setDirection', {'direction': 'diag'})]), isA<FlowOpError>());
      expect(applyFlowOps(d, [FlowWireOp('setLayout', {'layout': 'radial'})]), isA<FlowOpError>());
    });

    test('pin is true or cleared', () {
      final d = apply(flow(items: [item('a')]), [FlowWireOp.updateItem('a', {'pin': true})]).data;
      expect(d.itemsById['a']!.pinned, isTrue);
      expect(apply(d, [FlowWireOp.updateItem('a', {'pin': null})]).data.itemsById['a']!.fields.containsKey('pin'), isFalse);
      expect(applyFlowOps(d, [FlowWireOp.updateItem('a', {'pin': false})]), isA<FlowOpError>());
    });

    test('an undo of a layout change restores only the layout key, not a later direction', () {
      final before = autoBox();
      final r = apply(before, [FlowWireOp.setLayout(FlowLayoutMode.manual), FlowWireOp.updateItem('a', {'pos': [5, 6]})]);
      final top = r.inverse.whereType<FlowRestoreTopOp>().single;
      expect(top.only, {'layout'});
      // A direction change after the edit.
      final later = r.data.withTop({'direction': 'tb'});
      final undone = apply(later, r.inverse).data;
      expect(undone.layoutMode, FlowLayoutMode.auto);
      expect(undone.direction, FlowDirection.tb);
      expect(undone.itemsById['a']!.pos, isNull);
    });
  });

  group('merge', () {
    test('a change to layout, direction or pin on both sides takes mine with no conflict, either way round', () {
      final base = flow(items: [item('a')], top: {'view': 'flow', 'layout': 'auto', 'direction': 'auto'});
      FlowData side(String layout, String direction, bool? pin) => base
          .withTop({'layout': layout, 'direction': direction})
          .withRecords(FlowKind.item, [base.itemsById['a']!.withFields({'pin': pin == true ? true : null}) as FlowItem]);
      final mine = side('manual', 'lr', true);
      final theirs = side('auto', 'tb', null).withTop({'layout': 'radial'});
      final r = flowMerge(base, mine, theirs);
      expect(r, isA<Merged<FlowData>>());
      final m = (r as Merged<FlowData>).data;
      expect(m.top['layout'], 'manual');
      expect(m.top['direction'], 'lr');
      expect(m.itemsById['a']!.pinned, isTrue);
      final back = flowMerge(base, theirs, mine);
      expect(back, isA<Merged<FlowData>>());
      expect((back as Merged<FlowData>).data.top['layout'], 'radial');
    });
  });

  group('files', () {
    test('a Manual box exports with layout and direction named and imports as Manual with the same pos', () {
      final d = flow(items: [item('a', more: {'pos': [40, 80]}), item('b')]);
      final read = decodeFlowFile(encodeFlowFile(d)) as FlowFileOk;
      expect(read.data.layoutMode, FlowLayoutMode.manual);
      expect(read.data.top['layout'], 'manual');
      expect(read.data.top['direction'], 'auto');
      expect(read.data.itemsById['a']!.pos, (40, 80));
    });

    test('a file with no layout key imports without one, so it reads as Manual', () {
      final bytes = encodeFlowFile(flow(items: [item('a')])).toList();
      final text = String.fromCharCodes(bytes).replaceAll(RegExp(r'\s*"layout": "manual",?'), '');
      final read = decodeFlowFile(text.codeUnits) as FlowFileOk;
      expect(read.data.top.containsKey('layout'), isFalse);
      expect(read.data.layoutMode, FlowLayoutMode.manual);
    });
  });

  group('steward', () {
    test('pos is refused in an Auto box (addItem and updateItem), whatever the level', () {
      final d = autoBox();
      for (final ops in [
        [
          {'op': 'addItem', 'title': 'X', 'pos': [1, 2]},
        ],
        [
          {'op': 'updateItem', 'id': 'a', 'fields': {'pos': [1, 2]}, 'expect': {'pos': null}},
        ],
      ]) {
        final why = refusal(d, ops);
        expect(why, contains('This flow box lays itself out. Leave positioning to Noted'));
        expect(why, contains('send items, links, groups and an optional direction'));
      }
    });

    test('in a Manual box pos stays Organize, and addItem with pos now needs Organize too', () {
      final d = manualBox();
      const add = [
        {'op': 'addItem', 'title': 'X', 'pos': [1, 2]},
      ];
      expect(refusal(d, add, level: StewardLevel.write), contains('needs Organize'));
      expect(refusal(d, add), isNull);
      expect(refusal(d, [
        {'op': 'addItem', 'title': 'X'},
      ], level: StewardLevel.write), isNull);
    });

    test('setDirection needs Write, takes an optional expect, and is allowed in an Auto box', () {
      final d = autoBox();
      const set = [
        {'op': 'setDirection', 'direction': 'lr'},
      ];
      expect(refusal(d, set, level: StewardLevel.read), contains('needs Write'));
      expect(refusal(d, set, level: StewardLevel.write), isNull);
      expect(refusal(d, [
        {'op': 'setDirection', 'direction': 'tb', 'expect': 'auto'},
      ], level: StewardLevel.write), isNull);
    });

    test('a steward can turn Auto on with Write, never off; pin is always refused', () {
      expect(refusal(manualBox(), [
        {'op': 'setLayout', 'layout': 'auto'},
      ], level: StewardLevel.write), isNull);
      expect(refusal(autoBox(), [
        {'op': 'setLayout', 'layout': 'manual'},
      ]), contains('never off'));
      expect(refusal(manualBox(), [
        {'op': 'updateItem', 'id': 'a', 'fields': {'pin': true}, 'expect': {'pin': null}},
      ]), contains('user\'s'));
      expect(refusal(manualBox(), [
        {'op': 'addItem', 'title': 'X', 'pin': true},
      ]), contains('user\'s'));
    });

    test('a position after setLayout auto in the same list is refused', () {
      expect(refusal(manualBox(), [
        {'op': 'setLayout', 'layout': 'auto'},
        {'op': 'addItem', 'title': 'X', 'pos': [1, 2]},
      ]), contains('lays itself out'));
    });

    test('a new steward box is Auto, and create refuses pos, pin and setLayout manual', () {
      final r = stewardNewFlowData([
        {'op': 'addItem', 'id': 'p', 'title': 'Phase'},
      ], code: code);
      expect((r as FlowOpsApplied).data.layoutMode, FlowLayoutMode.auto);
      for (final op in [
        {'op': 'addItem', 'id': 'q', 'title': 'Q', 'pos': [0, 0]},
        {'op': 'addItem', 'id': 'q', 'title': 'Q', 'pin': true},
        {'op': 'setLayout', 'layout': 'manual'},
      ]) {
        final bad = stewardNewFlowData([op], code: code);
        expect(bad, isA<FlowOpError>(), reason: '$op');
      }
      final pos = stewardNewFlowData([
        {'op': 'addItem', 'id': 'q', 'title': 'Q', 'pos': [0, 0]},
      ], code: code) as FlowOpError;
      expect(pos.message, contains('lays itself out'));
    });
  });

  group('text', () {
    test('the AI text names the layout mode and direction, stored or not', () {
      expect(flowAiText(autoBox()), contains('Layout: auto · direction: auto'));
      expect(flowAiText(flow(items: [item('a')])), contains('Layout: manual · direction: auto'));
      expect(flowAiText(manualBox().withTop({'direction': 'tb'})), contains('Layout: manual · direction: tb'));
      expect(flowSnapshot(autoBox()), contains('Layout: auto · direction: auto'));
    });
  });
}
