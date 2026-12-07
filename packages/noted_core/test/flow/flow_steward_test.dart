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

/// A user's box whose auto-commit names [code].
FlowData autoCommit() => flow(
  items: [item('a', order: 'a'), item('b', order: 'b', more: {'parent': 'a'})],
  top: {
    'view': 'roadmap',
    'settings': {
      'v': 1,
      'steward': {
        'autoCommit': [code],
      },
    },
  },
);

List<FlowWireOp> ops(List<Map<String, Object?>> json) => parseFlowOps(json);

String? refusal(FlowData d, List<Map<String, Object?>> json, {String by = code, bool confirmed = true}) =>
    stewardFlowRefusal(d, by, ops(json), autoCommitConfirmed: confirmed);

FlowData write(FlowData d, List<Map<String, Object?>> json, {String by = code}) {
  final r = applyStewardFlowWrite(d, StewardWrite(content: '', mode: StewardWriteMode.append, code: by, ops: json));
  if (r is FlowOpError) throw StateError(r.message);
  return (r as FlowOpsApplied).data;
}

/// The user's edit in Noted (no steward, no settings change).
FlowData user(FlowData d, List<FlowOp> ops) => apply(d, ops).data;

const Map<String, Object?> addStep = {'op': 'addItem', 'parent': 'p2', 'title': 'New'};
const Map<String, Object?> rename = {
  'op': 'updateItem',
  'id': 's1',
  'fields': {'title': 'Renamed'},
};
const Map<String, Object?> tick = {
  'op': 'setStatus',
  'ids': ['s1'],
  'status': 'done',
  'expect': 'todo',
};

void main() {
  group('stewardNewFlowData', () {
    test('builds phases and steps in one call with forward-referencing ids, owned and hashed', () {
      final d = made();
      expect(d.view, FlowView.roadmap);
      expect(flowRollup(d).map((p) => p.item.id), ['p1', 'p2']);
      expect(d.itemsById['s1']!.parent, 'p1');
      final s = BoxSettings.read(d.top['settings'])!;
      expect(s.ownerCode, code);
      expect(s.stewardText, stewardFlowHash(d));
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

  group('the edit-check hash', () {
    test('a status, progress or view change keeps it; order, pos, parent, colour or a title change it', () {
      final d = made();
      final h = stewardFlowHash(d);
      expect(stewardFlowHash(user(d, [FlowWireOp.setStatus(['s1'], 'done')])), h);
      expect(stewardFlowHash(user(d, [FlowWireOp.updateItem('s1', {'progress': 40})])), h);
      expect(stewardFlowHash(d.withTop({'view': 'timeline', 'zoom': 'month'})), h);
      expect(stewardFlowHash(user(d, [FlowWireOp.move('p2', {'after': null})])), isNot(h), reason: 'phase order is the plan');
      expect(stewardFlowHash(user(d, [FlowWireOp.updateItem('s1', {'pos': [1, 2]})])), isNot(h));
      expect(stewardFlowHash(user(d, [FlowWireOp.updateItem('s1', {'color': '#ff112233'})])), isNot(h));
      expect(stewardFlowHash(user(d, [FlowWireOp.move('s3', {'parent': 'p1'})])), isNot(h));
      expect(stewardFlowHash(user(d, [FlowWireOp.updateItem('s1', {'title': 'X'})])), isNot(h));
      expect(stewardFlowHash(user(d, [FlowWireOp('updateStatus', {'id': 'done', 'fields': {'label': 'Shipped'}})])), isNot(h));
    });

    test('is canonical: key order and list order in the stored data do not matter', () {
      final d = made();
      final shuffled = FlowData.fromJson({
        for (final e in d.toJson().entries.toList().reversed)
          e.key: e.value is List
              ? [
                  for (final o in (e.value! as List).reversed)
                    {for (final f in (o as Map).entries.toList().reversed) f.key: f.value},
                ]
              : e.value,
      });
      expect(stewardFlowHash(shuffled), stewardFlowHash(d));
    });
  });

  group('refusal matrix', () {
    test('owned and unedited: every op', () {
      final d = made();
      expect(refusal(d, [rename]), isNull);
      expect(refusal(d, [{'op': 'removeItem', 'id': 's2'}]), isNull);
      expect(refusal(d, [{'op': 'move', 'id': 's3', 'parent': 'p1'}]), isNull);
      expect(refusal(d, [addStep, tick]), isNull);
    });

    test('owned with a user title edit: adds and compare-and-set only; a mixed list is refused whole, naming the op', () {
      final d = user(made(), [FlowWireOp.updateItem('s2', {'title': 'Mine'})]);
      expect(refusal(d, [addStep]), isNull);
      expect(refusal(d, [tick]), isNull);
      expect(refusal(d, [{'op': 'updateItem', 'id': 's1', 'fields': {'progress': 50}, 'expect': {'progress': null}}]), isNull);
      final why = refusal(d, [addStep, rename])!;
      expect(why, startsWith('`updateItem` (s1)'));
      expect(why, contains('changed in Noted'));
    });

    test('a user status, progress or view change keeps full rights; an order or pos change drops to adds', () {
      final d = made();
      expect(refusal(user(d, [FlowWireOp.setStatus(['s3'], 'doing')]), [rename]), isNull);
      expect(refusal(user(d, [FlowWireOp.updateItem('s3', {'progress': 10})]), [rename]), isNull);
      expect(refusal(d.withTop({'view': 'timeline'}), [rename]), isNull);
      expect(refusal(user(d, [FlowWireOp.move('p2', {'after': null})]), [rename]), isNotNull);
      expect(refusal(user(d, [FlowWireOp.updateItem('s3', {'pos': [5, 5]})]), [rename]), isNotNull);
    });

    test('a status or progress change without expect is refused, even in an owned unedited box', () {
      final d = made();
      final why = refusal(d, [
        {
          'op': 'setStatus',
          'ids': ['s1'],
          'status': 'done',
        },
      ])!;
      expect(why, contains('"expect"'));
      expect(refusal(d, [{'op': 'updateItem', 'id': 's1', 'fields': {'status': 'done'}}]), contains('"expect"'));
      expect(
        refusal(d, [
          {
            'op': 'setStatus',
            'ids': ['s1', 's2'],
            'status': 'done',
            'expect': {'s1': 'todo'},
          },
        ]),
        contains('"expect"'),
        reason: 'every listed item needs a value',
      );
    });

    test('a compare-and-set whose value changed since the read is a bad request, not applied', () {
      final d = user(made(), [FlowWireOp.setStatus(['s1'], 'done')]);
      final why = stewardFlowOpsError(d, [
        {
          'op': 'setStatus',
          'ids': ['s1'],
          'status': 'todo',
          'expect': 'todo',
        },
      ]);
      expect(why, contains('not the expected'));
      expect(stewardFlowOpsError(d, [tick]), isNotNull, reason: 's1 is done now');
      expect(stewardFlowOpsError(made(), [tick]), isNull);
    });

    test('confirmed auto-commit: adds and compare-and-set only; unconfirmed: pending_approval', () {
      final d = autoCommit();
      const add = {'op': 'addItem', 'parent': 'a', 'title': 'From the steward'};
      expect(refusal(d, [add]), isNull);
      expect(
        refusal(d, [
          {
            'op': 'setStatus',
            'ids': ['b'],
            'status': 'done',
            'expect': 'todo',
          },
        ]),
        isNull,
      );
      expect(refusal(d, [{'op': 'removeItem', 'id': 'b'}]), contains('only add items and update statuses'));
      expect(refusal(d, [add], confirmed: false), stewardAutoCommitUnconfirmed);
    });

    test('neither owned nor auto-commit: refused; another code is not the owner', () {
      expect(refusal(flow(items: [item('a')]), [addStep]), isNotNull);
      expect(refusal(made(), [addStep], by: other), isNotNull);
    });

    test('settings at an unknown version: read-only', () {
      final d = made().withTop({'settings': {'v': 2, 'owner': {'kind': 'steward', 'code': code}}});
      expect(refusal(d, [addStep]), contains('newer version'));
    });

    test('a restore op or an unknown op on the wire is refused', () {
      expect(() => parseFlowOps([{'op': 'restore', 'kind': 'item', 'id': 'x'}]), throwsA(isA<FlowOpError>()));
      expect(stewardFlowOpsError(made(), [{'op': 'restoreTop', 'top': {}}]), contains('unknown op'));
      expect(
        stewardRefusalFor(
          flowTypeId,
          made().toJson(),
          code,
          const StewardWrite(content: '', mode: StewardWriteMode.append, code: code, ops: [{'op': 'restore'}]),
          autoCommitConfirmed: true,
        ),
        isNotNull,
      );
    });

    test('stewardRefusalFor dispatches by type: ops only on flow boxes, markdown only on note boxes', () {
      const md = StewardWrite(content: 'x', mode: StewardWriteMode.append, code: code);
      const withOps = StewardWrite(content: '', mode: StewardWriteMode.append, code: code, ops: [addStep]);
      expect(stewardRefusalFor(flowTypeId, made().toJson(), code, md, autoCommitConfirmed: true), stewardFlowNeedsOpsText);
      expect(stewardRefusalFor(flowTypeId, made().toJson(), code, withOps, autoCommitConfirmed: true), isNull);
      final note = stewardNewNoteData('hi', code: code);
      expect(stewardRefusalFor('noted.note', note, code, withOps, autoCommitConfirmed: true), stewardOpsOnNoteText);
      expect(stewardRefusalFor('noted.note', note, code, md, autoCommitConfirmed: true), isNull);
      expect(stewardRefusalFor('noted.ai', const {}, code, md, autoCommitConfirmed: true), isNotNull);
      expect(isStewardWritable(flowTypeId, 1), isTrue);
      expect(isStewardWritable(flowTypeId, 2), isFalse);
      expect(isStewardWritable('noted.ai', 1), isFalse);
    });
  });

  group('refresh', () {
    test('on after a full write by the owner', () {
      final d = write(made(), [rename]);
      expect(BoxSettings.read(d.top['settings'])!.stewardText, stewardFlowHash(d));
      expect(refusal(d, [{'op': 'removeItem', 'id': 's2'}]), isNull, reason: 'still the steward\'s plan');
    });

    test('stale after an add to an edited box, so the user\'s edit stays protected', () {
      final edited = user(made(), [FlowWireOp.updateItem('s2', {'title': 'Mine'})]);
      final d = write(edited, [addStep]);
      expect(BoxSettings.read(d.top['settings'])!.stewardText, isNot(stewardFlowHash(d)));
      expect(refusal(d, [rename]), isNotNull);
    });

    test('only the owning code refreshes: another code\'s add through auto-commit leaves the owner\'s hash', () {
      final owned = made();
      final shared = owned.withTop({
        'settings': boxSettingsWith(owned.top['settings'], (s) {
          s['steward'] = {...(s['steward']! as Map), 'autoCommit': [other]};
        }),
      });
      final before = BoxSettings.read(shared.top['settings'])!.stewardText;
      final d = write(shared, [addStep], by: other);
      expect(BoxSettings.read(d.top['settings'])!.stewardText, before);
      expect(refusal(d, [rename]), isNotNull, reason: 'the owner lost full rights over the other code\'s step');
    });

    test('settings bytes are unchanged except steward.text', () {
      final owned = made();
      final raw = {
        'x-first': true,
        ...(owned.top['settings']! as Map<String, Object?>),
        'x-last': [1, 2],
      };
      final d0 = owned.withTop({'settings': raw});
      final d = write(d0, [rename]);
      final after = d.top['settings']! as Map;
      expect(after.keys.toList(), raw.keys.toList());
      final strip = {...after}..remove('steward');
      final was = {...raw}..remove('steward');
      expect(jsonEncode(strip), jsonEncode(was));
      expect((after['steward']! as Map).keys.toList(), ['text']);
    });
  });
}
