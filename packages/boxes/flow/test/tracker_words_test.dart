// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The approval question's sentences: every field of every op the core allows in
// a proposal is in the sentence, quoted text can't imitate another line, twins
// are told apart, a status left out is named, and what has no words is shown raw.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/src/tracker_words.dart';
import 'package:noted_core/noted_core.dart';

import 'tracker_test_support.dart';

void main() {
  final box = trackerFlow();

  List<String> say(List<Object?> ops, [FlowData? d]) =>
      trackerOpSentences(ops, d ?? box);

  test('plain sentences for the usual ops', () {
    expect(
      say([
        {
          'op': 'addItem',
          'title': 'Idea',
          'parent': 'inbox',
          'type': 'feature',
          'priority': 'p2',
        },
      ]),
      [
        'Add "Idea" to "Inbox": Type Feature, Priority P2, status "Not started", the first',
      ],
    );
    expect(
      say([
        {
          'op': 'updateItem',
          'id': 'w1',
          'fields': {'priority': 'p0'},
        },
      ]),
      ['Change "Fix crash": Priority P1 → P0'],
    );
    expect(
      say([
        {
          'op': 'updateItem',
          'id': 'p1',
          'fields': {'state': 'done'},
        },
      ]).single,
      startsWith('Change "Phase one": State '),
    );
    expect(
      say([
        {'op': 'move', 'id': 'w1', 'parent': 'p2', 'after': 'w4'},
      ]),
      ['Move "Fix crash" to "Phase two", after "Loose idea"'],
    );
    expect(
      say([
        {'op': 'addLink', 'from': 'w1', 'to': 'w4', 'kind': 'depends'},
      ]),
      ['Link "Fix crash" → "Loose idea" (depends on)'],
    );
    expect(
      say([
        {'op': 'setTracker'},
      ]).single,
      startsWith('Make this box a tracker: '),
    );
  });

  test('an item whose title another has is told apart; two parents that look alike add the id', () {
    FlowItem i(
      String id,
      String title,
      String order, [
      Map<String, Object?> more = const {},
    ]) => FlowItem({
      'id': id,
      'title': title,
      'status': 'todo',
      'order': order,
      ...more,
    });
    final d = FlowData(
      statuses: flowTrackerStatuses(),
      items: [
        i('a', 'Phase', 'a'),
        i('b', 'Phase', 'b'),
        i('x1', 'Fix', 'a', {'parent': 'a'}),
        i('x2', 'Fix', 'a', {'parent': 'b'}),
        i('z', 'Fix', 'c'),
      ],
    );
    final lines = say([
      {'op': 'removeItem', 'id': 'x1'},
      {'op': 'removeItem', 'id': 'z'},
    ], d);
    expect(lines[0], 'Remove "Fix" (under "Phase", id "x1")');
    expect(lines[1], 'Remove "Fix" (top level)');
  });

  test('quoted text can not imitate another line or reorder what is shown', () {
    final rlo = String.fromCharCode(0x202e);
    final lines = say([
      {
        'op': 'addItem',
        'title': 'a "quoted"\nRemove everything$rlo',
        'parent': 'inbox',
      },
    ]);
    expect(lines, hasLength(1));
    expect(lines.single, isNot(contains('\n')));
    expect(lines.single, isNot(contains(rlo)));
    expect(lines.single, contains(r'\"quoted\"'));
    expect(lines.single, contains('⏎'));
  });

  test('an unknown op, an unknown field and something that is no op are shown, never dropped', () {
    expect(
      say([
        {'op': 'frobnicate', 'x': 1},
      ]).single,
      allOf(startsWith('Unknown change:'), contains('frobnicate')),
    );
    expect(
      say([
        {'op': 'removeItem', 'id': 'w1', 'because': 'zzprobe'},
      ]).single,
      contains('zzprobe'),
    );
    expect(say(['text']).single, contains('text'));
  });

  test('every op and field the core allows is in its sentence, and a new field must be given words', () {
    // What this file has words for, op by op: the core's list is compared with it,
    // so a new op or field fails here until it is described and added.
    const covered = <String, Set<String>>{
      'addItem': {
        'id',
        'after',
        'title',
        'notes',
        'status',
        'owner',
        'start',
        'end',
        'progress',
        'parent',
        'group',
        'color',
        'shape',
        'pos',
        'pin',
        'kind',
        'state',
        'exit',
        'exitConfirmed',
        'cap',
        'type',
        'priority',
        'suggestedPhase',
      },
      'updateItem': {'id', 'fields', 'expect'},
      'removeItem': {'id'},
      'setStatus': {'ids', 'status', 'expect'},
      'setDates': {'id', 'start', 'end', 'expect'},
      'move': {'id', 'parent', 'group', 'after', 'expect'},
      'addLink': {'id', 'from', 'to', 'kind', 'label'},
      'updateLink': {'id', 'fields'},
      'removeLink': {'id'},
      'addStatus': {'id', 'after', 'label', 'color', 'done'},
      'updateStatus': {'id', 'fields'},
      'removeStatus': {'id', 'reassignTo'},
      'addGroup': {'id', 'after', 'name'},
      'updateGroup': {'id', 'fields'},
      'removeGroup': {'id'},
      'setDirection': {'direction', 'expect'},
      'setLayout': {'layout', 'expect'},
      'setTracker': {'inbox', 'triage', 'cut'},
      'setBrief': {
        'id',
        'goal',
        'outcome',
        'exit',
        'size',
        'decision',
        'expect',
      },
      'writeReview': {'text', 'at', 'by'},
      'propose': {'reason', 'ops'},
    };
    expect(
      {for (final e in flowWireOps.entries) e.key: e.value},
      covered,
      reason: "the core's ops and fields changed: describe the new one in words (tracker_words.dart) and list it here",
    );

    // The fields of the `fields` of the update ops are the add op's.
    Set<String> inner(String add, Set<String> not) =>
        flowWireOps[add]!.difference(not);
    final nested = <String, Set<String>>{
      'updateItem': inner('addItem', {'id', 'after'}),
      'updateLink': inner('addLink', {'id'}),
      'updateStatus': inner('addStatus', {'id', 'after'}),
      'updateGroup': inner('addGroup', {'id', 'after'}),
    };
    const ownIds = {'addItem.id', 'addLink.id', 'addStatus.id', 'addGroup.id', 'setTracker.inbox', 'setTracker.triage', 'setTracker.cut'};
    for (final op in flowWireOps.keys.where((o) => o != 'propose')) {
      for (final field in flowWireOps[op]!) {
        if (field == 'op') continue;
        final probe = 'zzprobe-$op-$field';
        final value = switch (field) {
          'fields' => {for (final f in nested[op]!) f: 'zzprobe-$op-fields-$f'},
          'ids' => [probe],
          'expect' => {'zzfield': probe},
          _ => probe,
        };
        final text = say([
          {'op': op, field: value},
        ]).join('\n');
        if (field == 'fields') {
          for (final f in nested[op]!) {
            expect(
              text,
              contains('zzprobe-$op-fields-$f'),
              reason: '$op fields.$f is in the sentence',
            );
          }
        } else if (ownIds.contains('$op.$field')) {
          // The id a steward gives what the op adds is the box's bookkeeping: not
          // shown (only where it tells twins apart, tested below).
          expect(text, isNot(contains(probe)), reason: '$op.$field is not shown');
        } else {
          expect(
            text,
            contains(probe),
            reason: '$op.$field is in the sentence',
          );
        }
      }
    }
  });

  TrackerProposal proposalOf(List<Object?> ops) => TrackerProposal.filed(
    id: 'p00000000000001',
    page: 'p',
    box: 'b',
    by: const TrackerProposalBy(steward: 's', code: 'c', label: 'Steward'),
    at: 1,
    reason: 'r',
    ops: ops,
  );

  group('out of date, in words', () {
    test('a field that changed names the item and the field, without ids or op names', () {
      final why = trackerOutOfDateReason(
        proposalOf([
          {
            'op': 'updateItem',
            'id': 'w1',
            'fields': {'priority': 'p0'},
            'expect': {'priority': 'p2'},
          },
        ]),
        box,
      );
      expect(why, '"Fix crash": Priority is P1 now, not P2');
    });

    test('an item that moved says where it is and where it was', () {
      final why = trackerOutOfDateReason(
        proposalOf([
          {
            'op': 'move',
            'id': 'w1',
            'parent': 'p1',
            'expect': {'parent': 'triage'},
          },
        ]),
        box,
      );
      expect(why, '"Fix crash" has moved: it is in "Inbox", not in "Triage"');
    });

    test(
      'a status that changed, an item that is gone, and what has no words',
      () {
        expect(
          trackerOutOfDateReason(
            proposalOf([
              {
                'op': 'setStatus',
                'ids': ['w1'],
                'status': 'doing',
                'expect': 'done',
              },
            ]),
            box,
          ),
          '"Fix crash": Status is "Not started" now, not "Done"',
        );
        expect(
          trackerOutOfDateReason(
            proposalOf([
              {'op': 'removeItem', 'id': 'zz'},
            ]),
            box,
          ),
          'An item it changes is no longer in the box',
        );
        expect(
          trackerOutOfDateReason(proposalOf([]), box),
          'the box has changed since',
        );
      },
    );

    test('one function gives the state its words for the panel and Binder settings', () {
      expect(
        trackerStateWords(
          const TrackerProposalState(TrackerProposalStatus.pending),
        ),
        'Waiting for your decision',
      );
      expect(
        trackerStateWords(
          const TrackerProposalState(TrackerProposalStatus.waiting),
        ),
        'Waiting for the page',
      );
      expect(
        trackerStateWords(
          const TrackerProposalState(TrackerProposalStatus.gone),
        ),
        'The box is gone',
      );
      expect(
        trackerStateWords(
          const TrackerProposalState(
            TrackerProposalStatus.outOfDate,
            'raw ids',
          ),
          outOfDate: 'words',
        ),
        'Out of date: words',
      );
    });
  });
}
