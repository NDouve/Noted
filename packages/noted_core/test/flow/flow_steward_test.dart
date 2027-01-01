// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_fixtures.dart';

const String code = 'c0de0000c0de0000';
const String other = 'beef0000beef0000';

/// A roadmap the steward of [code] made: two phases with steps.
FlowData made() {
  final r = stewardNewFlowData([
    {'op': 'addItem', 'id': 'p1', 'title': 'Core'},
    {'op': 'addItem', 'id': 's1', 'parent': 'p1', 'title': 'Ops'},
    {'op': 'addItem', 'id': 's2', 'parent': 'p1', 'title': 'Merge'},
    {'op': 'addItem', 'id': 'p2', 'title': 'Steward'},
    {'op': 'addItem', 'id': 's3', 'parent': 'p2', 'title': 'Writes'},
  ], code: code);
  return (r as FlowOpsApplied).data;
}

/// The user's roadmap, giving [code] the level [level] (null: none).
FlowData users(String? level) => flow(
  items: [
    item('p1', order: 'a'),
    item('s1', order: 'a', more: {'parent': 'p1'}),
    item('p2', order: 'b'),
    item('s3', order: 'a', more: {'parent': 'p2'}),
  ],
  top: {
    'view': 'roadmap',
    if (level != null)
      'settings': {
        'v': 1,
        'steward': {
          'access': {code: level},
        },
      },
  },
);

String? refusal(FlowData d, List<Map<String, Object?>> json, {String by = code, StewardLevel confirmed = StewardLevel.organize}) =>
    stewardFlowRefusal(d, by, parseFlowOps(json), confirmedHere: confirmed);

FlowData write(FlowData d, List<Map<String, Object?>> json, {String by = code}) {
  final r = applyStewardFlowWrite(d, StewardWrite(content: '', mode: StewardWriteMode.append, code: by, ops: json));
  if (r is FlowOpError) throw StateError(r.message);
  return (r as FlowOpsApplied).data;
}

const Map<String, Object?> addStep = {'op': 'addItem', 'parent': 'p2', 'title': 'New'};
const Map<String, Object?> rename = {
  'op': 'updateItem',
  'id': 's1',
  'fields': {'title': 'Renamed'},
  'expect': {'title': 'Item s1'},
};
const Map<String, Object?> tick = {
  'op': 'setStatus',
  'ids': ['s1'],
  'status': 'done',
  'expect': 'todo',
};
const Map<String, Object?> reparent = {
  'op': 'move',
  'id': 's1',
  'parent': 'p2',
  'after': 's3',
  'expect': {'parent': 'p1', 'order': 'a'},
};
const Map<String, Object?> relabel = {
  'op': 'updateStatus',
  'id': 'done',
  'fields': {'label': 'Shipped'},
};

void main() {
  group('stewardNewFlowData', () {
    test('builds phases and steps in one call with forward-referencing ids, owned at organize', () {
      final d = made();
      expect(d.view, FlowView.roadmap);
      expect(flowRollup(d).map((p) => p.item.id), ['p1', 'p2']);
      expect(d.itemsById['s1']!.parent, 'p1');
      final s = BoxSettings.read(d.top['settings'])!;
      expect(s.ownerCode, code);
      expect(s.stewardLevel(code), StewardLevel.organize);
      expect(s.stewardLevel(other), StewardLevel.read);
    });

    test('an unknown view or a refused op gives an error', () {
      expect(stewardNewFlowData(const [], code: code, view: 'kanban'), isA<FlowOpError>());
      expect(
        stewardNewFlowData([
          {'op': 'addItem', 'parent': 'nope'},
        ], code: code),
        isA<FlowOpError>(),
      );
    });
  });

  group('level matrix', () {
    test('read: nothing, naming the level needed', () {
      for (final ops in [
        [addStep],
        [tick],
        [reparent],
      ]) {
        expect(refusal(users(null), ops), contains('needs '), reason: '${ops.single['op']}');
        expect(refusal(users('read'), ops), allOf(contains('needs '), isNot(contains('Read'))));
      }
    });

    test('write: adds and compare-and-set changes to item fields; not structure, links, statuses or lanes', () {
      final d = users('write');
      expect(refusal(d, [addStep, tick, rename]), isNull);
      expect(
        refusal(d, [
          {
            'op': 'setDates',
            'id': 's1',
            'start': '2026-12-01',
            'end': '2026-12-02',
            'expect': {'start': null, 'end': null},
          },
        ]),
        isNull,
      );
      expect(refusal(d, [addStep, reparent]), allOf(startsWith('`move` (s1)'), contains('needs Organize')));
      expect(
        refusal(d, [
          {
            'op': 'updateItem',
            'id': 's1',
            'fields': {'pos': [1, 2]},
            'expect': {'pos': null},
          },
        ]),
        contains('needs Organize'),
      );
      expect(refusal(d, [relabel]), contains('needs Organize'));
    });

    test('organize: write plus restructure', () {
      final d = users('organize');
      expect(refusal(d, [addStep, tick, rename, reparent, relabel]), isNull);
      expect(refusal(made(), [reparent], confirmed: StewardLevel.read), isNull, reason: 'its own box needs no confirmation');
    });

    test('no delete at any level', () {
      for (final level in ['read', 'write', 'organize']) {
        for (final op in [
          {'op': 'removeItem', 'id': 's1'},
          {'op': 'removeLink', 'id': 'l'},
          {'op': 'removeStatus', 'id': 'blocked', 'reassignTo': 'todo'},
          {'op': 'removeGroup', 'id': 'g'},
        ]) {
          expect(refusal(users(level), [op]), contains('never deletes'), reason: '$level ${op['op']}');
        }
      }
      expect(refusal(made(), [{'op': 'removeItem', 'id': 's1'}]), contains('never deletes'), reason: 'not even in its own box');
    });

    test('every change to an existing item needs expect for each field it changes', () {
      final d = users('organize');
      expect(
        refusal(d, [
          {
            'op': 'setStatus',
            'ids': ['s1'],
            'status': 'done',
          },
        ]),
        contains('"expect"'),
      );
      expect(
        refusal(d, [
          {
            'op': 'updateItem',
            'id': 's1',
            'fields': {'title': 'X', 'notes': 'Y'},
            'expect': {'title': 'Item s1'},
          },
        ]),
        contains('notes'),
      );
      expect(refusal(d, [{'op': 'move', 'id': 's1', 'after': null}]), contains('order'));
      expect(
        refusal(d, [
          {
            'op': 'setStatus',
            'ids': ['s1', 's3'],
            'status': 'done',
            'expect': {'s1': 'todo'},
          },
        ]),
        contains('"expect"'),
      );
    });

    test('a level loosened elsewhere is pending until confirmed here; a refusal outranks pending', () {
      final d = users('organize');
      expect(refusal(d, [reparent], confirmed: StewardLevel.write), stewardAutoCommitUnconfirmed);
      expect(refusal(d, [tick], confirmed: StewardLevel.write), isNull);
      expect(refusal(d, [reparent, {'op': 'removeItem', 'id': 's1'}], confirmed: StewardLevel.read), contains('never deletes'));
    });

    test('another code and an unknown settings version', () {
      expect(refusal(made(), [addStep], by: other), contains('needs Write'));
      final v2 = made().withTop({
        'settings': {'v': 2, 'owner': {'kind': 'steward', 'code': code}},
      });
      expect(refusal(v2, [addStep]), contains('newer version'));
    });
  });

  group('compare-and-set', () {
    test('a stale expect is a bad request and nothing applies', () {
      final d = apply(users('write'), [FlowWireOp.setStatus(['s1'], 'done')]).data;
      expect(stewardFlowOpsError(d, [tick]), contains('expectation failed'));
      expect(stewardFlowOpsError(d, [addStep, tick]), contains('expectation failed'), reason: 'all or nothing');
      expect(stewardFlowOpsError(users('write'), [tick]), isNull);
      final moved = apply(users('organize'), [FlowWireOp.move('s1', {'after': null})]).data;
      expect(stewardFlowOpsError(moved, [reparent]), contains('expectation failed'), reason: 'the user reordered it since the read');
    });

    test('expect on setDates and move is checked against the item', () {
      final d = users('organize');
      expect(
        stewardFlowOpsError(d, [
          {
            'op': 'setDates',
            'id': 's1',
            'start': '2026-12-01',
            'end': '2026-12-02',
            'expect': {'start': '2026-01-01', 'end': null},
          },
        ]),
        contains('expectation failed'),
      );
      expect(
        stewardFlowOpsError(d, [
          {
            'op': 'move',
            'id': 's1',
            'parent': 'p2',
            'expect': {'parent': 'p2'},
          },
        ]),
        contains('expectation failed'),
      );
    });
  });

  test('a write changes the items only: settings stay byte for byte', () {
    final d = users('write');
    final before = jsonEncode(d.top['settings']);
    final w = write(d, [addStep, tick]);
    expect(jsonEncode(w.top['settings']), before);
    expect(w.itemsById['s1']!.status, 'done');
  });

  test('a restore op or an unknown op on the wire is refused', () {
    expect(() => parseFlowOps([{'op': 'restore', 'kind': 'item', 'id': 'x'}]), throwsA(isA<FlowOpError>()));
    expect(stewardFlowOpsError(made(), [{'op': 'restoreTop', 'top': {}}]), contains('unknown op'));
  });

  test('stewardRefusalFor dispatches by type: ops only on flow boxes, markdown only on note boxes', () {
    const md = StewardWrite(content: 'x', mode: StewardWriteMode.append, code: code);
    const withOps = StewardWrite(content: '', mode: StewardWriteMode.append, code: code, ops: [addStep]);
    const read = StewardLevel.read;
    expect(stewardRefusalFor(flowTypeId, made().toJson(), code, md, confirmedHere: read), stewardFlowNeedsOpsText);
    expect(stewardRefusalFor(flowTypeId, made().toJson(), code, withOps, confirmedHere: read), isNull);
    final note = stewardNewNoteData('hi', code: code);
    expect(stewardRefusalFor('noted.note', note, code, withOps, confirmedHere: read), stewardOpsOnNoteText);
    expect(stewardRefusalFor('noted.note', note, code, md, confirmedHere: read), isNull);
    expect(stewardRefusalFor('noted.ai', const {}, code, md, confirmedHere: read), isNotNull);
    expect(isStewardWritable(flowTypeId, 1), isTrue);
    expect(isStewardWritable(flowTypeId, 2), isFalse);
    expect(isStewardWritable('noted.ai', 1), isFalse);
  });
}
