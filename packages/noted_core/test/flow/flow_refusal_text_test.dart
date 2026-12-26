// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Review 2026-12-25, steward R-1: what a flow write is refused with says
// nothing of what the box holds. An unsaved title or a steward's level reached
// an AI in these texts.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_fixtures.dart';
import 'flow_proposals_test.dart' show file, filed, refused;

const String code = 'c0de0000c0de0000';
const String itemText = 'Item expectation failed.';
const String statusText = 'Status expectation failed.';
const String flowText = 'Flow expectation failed.';

/// A tracker whose every stored value an `expect` can name is a word of its
/// own: "sentinel", a date in 2031 or, for the direction and the layout, a
/// value that isn't in the request.
FlowData stored() => FlowData(
  top: {
    'view': 'roadmap',
    'direction': 'tb',
    'layout': 'manual',
    flowTrackerKey: const {'v': 1},
    'settings': {
      'v': 1,
      'steward': {
        'access': {code: 'organize'},
      },
    },
  },
  statuses: [...flowTrackerStatuses(), FlowStatus({'id': 'sentinel-status', 'label': 'Sentinel status', 'order': 'z'})],
  items: [
    item('inbox', title: 'Inbox', order: 'a', more: {'kind': 'inbox'}),
    item('triage', title: 'Triage', order: 'b', more: {'kind': 'triage'}),
    item('sentinel-phase', title: 'Sentinel phase', order: 'c', more: {'kind': 'phase', 'state': 'active', 'exit': 'Sentinel exit'}),
    item('p2', title: 'Sentinel other phase', order: 'd', more: {'kind': 'phase', 'state': 'later'}),
    item(
      's1',
      title: 'Sentinel title',
      status: 'sentinel-status',
      order: 'sentinel',
      more: {
        'parent': 'sentinel-phase',
        'start': '2031-01-02',
        'end': '2031-01-03',
        'type': 'bug',
        'priority': 'p1',
        'brief': {'goal': 'Sentinel goal'},
      },
    ),
  ],
);

/// Each op that takes an `expect`, with one that doesn't hold.
final Map<String, (Map<String, Object?>, String)> stale = {
  'updateItem': ({
    'op': 'updateItem', 'id': 's1', 'fields': {'title': 'New'}, 'expect': {'title': 'Old'}, //
  }, itemText),
  'setStatus': ({
    'op': 'setStatus', 'ids': ['s1'], 'status': 'done', 'expect': 'todo', //
  }, statusText),
  'setStatus, one value for each item': ({
    'op': 'setStatus', 'ids': ['s1'], 'status': 'done', 'expect': {'s1': 'todo'}, //
  }, statusText),
  'setDates': ({
    'op': 'setDates', 'id': 's1', 'start': '2026-01-01', 'end': '2026-01-02', 'expect': {'start': null, 'end': null}, //
  }, itemText),
  'move': ({
    'op': 'move', 'id': 's1', 'after': null, 'expect': {'order': 'x', 'parent': 'p2'}, //
  }, itemText),
  'setBrief': ({
    'op': 'setBrief', 'id': 's1', 'goal': 'New', 'expect': {'brief': null}, //
  }, itemText),
  'setDirection': ({'op': 'setDirection', 'direction': 'lr', 'expect': 'auto'}, flowText),
  'setLayout': ({'op': 'setLayout', 'layout': 'auto', 'expect': 'auto'}, flowText),
};

void holdsNothing(String? text) {
  expect(text, isNotNull);
  expect(text!.toLowerCase(), isNot(anyOf(contains('sentinel'), contains('2031'), contains('"tb"'), contains('"manual"'))));
}

void main() {
  test('every op with an expect is here', () {
    expect({for (final k in stale.keys) k.split(',').first}, {
      for (final e in flowWireOps.entries)
        if (e.value.contains('expect')) e.key,
    });
  });

  for (final MapEntry(key: name, value: (op, text)) in stale.entries) {
    test('$name: a stale expect says only that it failed, on every path', () {
      final box = stored();
      expect(stewardFlowOpsError(box, [op]), text, reason: 'checked before the write');
      final r = applyStewardFlowWrite(box, StewardWrite(content: '', mode: StewardWriteMode.append, code: code, ops: [op]));
      expect((r as FlowOpError).message, text, reason: 'the write');
      expect((applyFlowOps(box, parseFlowOps([op])) as FlowOpError).message, text);
      final f = file(box, [op]);
      expect(refused(f), "The proposal's ops don't apply to the box: $text", reason: 'a proposal');
    });
  }

  test('a new flow box: an expect of its own ops says only that it failed', () {
    for (final (op, text) in [
      ({'op': 'updateItem', 'id': 'a', 'fields': {'title': 'New'}, 'expect': {'title': 'Old'}}, itemText),
      ({'op': 'setStatus', 'ids': ['a'], 'status': 'done', 'expect': 'doing'}, statusText),
      ({'op': 'setDirection', 'direction': 'lr', 'expect': 'tb'}, flowText),
    ]) {
      final r = stewardNewFlowData([{'op': 'addItem', 'id': 'a', 'title': 'Sentinel'}, op], code: code);
      expect((r as FlowOpError).message, text);
    }
  });

  test('a proposal that went out of date says only that', () {
    final box = stored();
    final p = filed(file(box, [
      {'op': 'updateItem', 'id': 's1', 'fields': {'title': 'New'}, 'expect': {'title': 'Sentinel title'}},
    ]));
    final moved = apply(box, [FlowWireOp.updateItem('s1', {'title': 'Sentinel two'})]).data;
    expect(deriveTrackerProposalState(p, box: moved), const TrackerProposalState(TrackerProposalStatus.outOfDate, itemText));
  });

  test('a level that is too low names the one needed, not the one stored', () {
    for (final stored in [StewardLevel.read, StewardLevel.write]) {
      expect(
        stewardLevelRefusal(StewardLevel.organize, stored, stored, 'Moving this box'),
        'Moving this box needs Organize in this box. The user can change it in the box\'s menu.',
      );
    }
  });

  group('a tracker', () {
    test('an item moved under another phase, or a new one moved, is not named', () {
      final box = stored();
      final out = apply(box, [FlowWireOp.move('s1', {'parent': 'p2'})]).data;
      holdsNothing(stewardTrackerResultRefusal(box, out));
      final added = apply(box, [FlowWireOp('addItem', {'id': 'n', 'title': 'Sentinel new', 'parent': 'p2'})]).data;
      holdsNothing(stewardTrackerResultRefusal(box, added, placed: {'n': 'inbox'}));
    });

    // The dry run of a proposal gives an AI the user's own refusals.
    test('a proposal refused by the user\'s rules names no phase and counts no items', () {
      final box = stored();
      Map<String, Object?> state(String id, String to, String from) => {'op': 'updateItem', 'id': id, 'fields': {'state': to}, 'expect': {'state': from}};
      const lead = "The proposal's ops don't apply to the box: ";
      expect(refused(file(box, [state('p2', 'active', 'later')])), '${lead}Finish or move the other active phase first.');
      expect(refused(file(box, [state('sentinel-phase', 'done', 'active')])), '${lead}Close or move its open items first.');
      final many = box.withRecords(FlowKind.item, [
        ...box.items,
        item('s2', title: 'Sentinel two', order: 'x', more: {'parent': 'sentinel-phase', 'type': 'bug', 'priority': 'p1'}),
      ]);
      expect(refused(file(many, [state('sentinel-phase', 'done', 'active')])), '${lead}Close or move its open items first.');
      expect(refused(file(box, [state('p2', 'done', 'later')])), contains('exit line'));
      holdsNothing(refused(file(box, [state('p2', 'done', 'later')])));
      final done = apply(box, [FlowWireOp.updateItem('sentinel-phase', {'state': 'done'})]).data;
      expect(flowTrackerUserRefusal(box, done), 'Confirm the phase\'s exit line before marking it Done.');
    });
  });
}
