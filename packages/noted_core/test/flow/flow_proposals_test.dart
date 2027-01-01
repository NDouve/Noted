// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Tracker proposals (design 2026-12-13-02, revision 2): the record in the
// binder file, filing with every id fixed, the derived state, approval, the
// merge by id, cleanup and the copy check.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_fixtures.dart';
import 'flow_tracker_test.dart' show code, merged, tracker, userOps;

const TrackerProposalBy by = TrackerProposalBy(steward: 'st1', code: 'c0de', label: 'Helper');
const int day = 24 * 60 * 60 * 1000;

TrackerFiling file(
  FlowData box,
  List<Object?> ops, {
  List<TrackerProposalEntry> existing = const [],
  int now = 1000,
  String reason = 'Because',
  Set<String> applied = const {},
}) => fileTrackerProposal(
  box: box,
  pageId: 'pg',
  boxId: 'bx',
  by: by,
  reason: reason,
  ops: ops,
  existing: existing,
  now: now,
  appliedIds: applied,
);

TrackerProposal filed(TrackerFiling f) => (f as TrackerFiled).record;

String refused(TrackerFiling f) => (f as TrackerFilingRefused).message;

FlowData approved(FlowData d, TrackerProposal p, {int at = 5000, Set<String> confirm = const {}}) {
  final r = approveTrackerProposal(d, p, at: at, confirmedExits: {
    for (final i in trackerPhasesBecomingDone(d, p))
      if (confirm.contains(i.id)) i.id: flowExitHash(i.exit),
  });
  if (r is FlowOpError) throw StateError(r.message);
  return (r as FlowOpsApplied).data;
}

TrackerProposalEntry entry(TrackerProposal p) => TrackerProposalEntry.of(p);

TrackerProposal record(String id, {int at = 10, Object? ops, String page = 'pg', String box = 'bx'}) => TrackerProposal.filed(
  id: id,
  page: page,
  box: box,
  by: by,
  at: at,
  reason: 'r',
  ops: [
    ops ?? {'op': 'addItem', 'id': 'n$id', 'title': 'T$id'},
  ],
);

Binder binder() => Binder.create(id: 'aa11', title: 'Work', color: binderPalette.first);

List<String> ids(List<TrackerProposalEntry> l) => [for (final e in l) e.record?.id ?? '?'];

void main() {  group('the derived state, as the dry run gives it, equals approval by its public steps', () {
    // The state as deriveTrackerProposalState computed it before the dry run
    // shared its one apply: the phases that become Done found by their own
    // apply, then a full approval with those exit lines ticked.
    TrackerProposalState byApproval(TrackerProposal p, FlowData box) {
      if (box.trackerAppliedIds.contains(p.id)) return const TrackerProposalState(TrackerProposalStatus.applied);
      if (p.isRejected) return const TrackerProposalState(TrackerProposalStatus.rejected);
      final r = approveTrackerProposal(box, p, at: 0, confirmedExits: {for (final i in trackerPhasesBecomingDone(box, p)) i.id: flowExitHash(i.exit)});
      if (r is FlowOpError) {
        final ops = p.ops;
        final setTracker = ops != null && ops.isNotEmpty && ops.first is Map && (ops.first! as Map)['op'] == 'setTracker';
        if (!box.isTracker && !setTracker) return const TrackerProposalState(TrackerProposalStatus.gone);
        return TrackerProposalState(TrackerProposalStatus.outOfDate, r.message);
      }
      return const TrackerProposalState(TrackerProposalStatus.pending);
    }

    TrackerProposal withOps(String id, List<Object?> ops) => TrackerProposal.tryRead({...record(id).json, 'ops': ops})!;

    test('across valid, stale, refused, applied, rejected and phase-changing proposals', () {
      final done = tracker().withRecords(FlowKind.item, [
        for (final i in tracker().items) i.id == 's1' ? i.withFields({'status': 'done'}) : i,
      ]);
      final confirmed = done.withRecords(FlowKind.item, [
        for (final i in done.items) i.id == 'p1' ? i.withFields({'exitConfirmed': flowExitHash('Ship it')}) : i,
      ]);
      final boxes = {
        'open': tracker(),
        'closed work': done,
        'closed and confirmed': confirmed,
        'a later active': tracker(p1Active: false),
        'applied one': tracker().withTop({
          flowTrackerKey: {'v': 1, 'applied': [{'id': 'applied1', 'at': 5}]},
        }),
        'newer': tracker(mark: {'v': 9}),
        'no tracker': tracker().withTop({flowTrackerKey: null}),
      };
      final proposals = <TrackerProposal>[
        withOps('ok1', [{'op': 'updateItem', 'id': 's1', 'fields': {'priority': 'p0'}, 'expect': {'priority': 'p1'}}]),
        withOps('stale', [{'op': 'updateItem', 'id': 's1', 'fields': {'priority': 'p0'}, 'expect': {'priority': 'p2'}}]),
        withOps('late', [
          {'op': 'addItem', 'id': 'nn1', 'title': 'Fresh', 'parent': 'inbox', 'type': 'bug', 'priority': 'p1'},
          {'op': 'updateItem', 'id': 's2', 'fields': {'priority': 'p0'}, 'expect': {'priority': 'p2'}},
          {'op': 'updateItem', 'id': 's1', 'fields': {'priority': 'p0'}, 'expect': {'priority': 'p2'}},
        ]),
        withOps('nope', [{'op': 'updateItem', 'id': 'zz', 'fields': {'priority': 'p0'}, 'expect': {'priority': 'p2'}}]),
        withOps('done', [{'op': 'updateItem', 'id': 'p1', 'fields': {'state': 'done'}, 'expect': {'state': 'active'}}]),
        withOps('activate', [{'op': 'updateItem', 'id': 'p2', 'fields': {'state': 'active'}, 'expect': {'state': 'later'}}]),
        withOps('move', [{'op': 'move', 'id': 's1', 'parent': 'p2', 'expect': {'parent': 'p1', 'order': 'a'}}]),
        withOps('review', [{'op': 'writeReview', 'text': 'All good'}]),
        withOps('setTracker', [{'op': 'setTracker'}]),
        withOps('applied1', [{'op': 'writeReview', 'text': 'x'}]),
        withOps('badop', [{'op': 'nonsense'}]),
        withOps('bigdone', [
          {'op': 'updateItem', 'id': 'p1', 'fields': {'state': 'done'}, 'expect': {'state': 'active'}},
          {'op': 'updateItem', 'id': 'p2', 'fields': {'state': 'active'}, 'expect': {'state': 'later'}},
        ]),
        record('rej').rejectedAt(3),
      ];
      var n = 0;
      for (final MapEntry(key: name, value: box) in boxes.entries) {
        for (final p in proposals) {
          expect(deriveTrackerProposalState(p, box: box), byApproval(p, box), reason: '${p.id} against $name');
          n++;
        }
      }
      expect(n, 91);
      final states = {
        for (final p in proposals) for (final b in boxes.values) deriveTrackerProposalState(p, box: b).status,
      };
      expect(states, containsAll([TrackerProposalStatus.pending, TrackerProposalStatus.outOfDate, TrackerProposalStatus.applied, TrackerProposalStatus.rejected, TrackerProposalStatus.gone]));
    });

    test('at the size limit: the same verdict as approval', () {
      var d = tracker();
      var n = 0;
      while (d.encodedBytes < FlowLimits.bytes - 30000) {
        d = d.withRecords(FlowKind.item, [...d.items, item('pad$n', order: 'p${(n++).toString().padLeft(3, '1')}', more: {'notes': 'x' * 20000})]);
      }
      for (var gap = 900; gap >= 0; gap -= 100) {
        var room = FlowLimits.bytes - d.encodedBytes - gap;
        FlowData last(int k) => d.withRecords(FlowKind.item, [...d.items, item('padlast', order: 'q', more: {'notes': 'y' * k})]);
        room -= last(room).encodedBytes - (FlowLimits.bytes - gap);
        final box = last(room);
        final p = withOps('big$gap', [{'op': 'updateItem', 'id': 's1', 'fields': {'priority': 'p0'}, 'expect': {'priority': 'p1'}}]);
        expect(deriveTrackerProposalState(p, box: box), byApproval(p, box), reason: 'gap $gap');
      }
    });
  });


  final box = tracker(level: 'write');
  final addIdea = {'op': 'addItem', 'title': 'Idea', 'type': 'feature', 'priority': 'p2', 'parent': 'inbox'};

  group('the record in the binder file', () {
    test('readable, tombstone and unreadable elements; an unreadable one is kept byte for byte', () {
      const odd = '{ "id" : "weird" , "state":"parked" }';
      const alsoOdd = '[1,  2]';
      final full = record('p1');
      final fileText = binder().write().replaceFirst(
        '{',
        '{"trackerProposals":[${jsonEncode(full.json)}, $odd,{"id":"gone1","state":"rejected","decidedAt":7},\n$alsoOdd,"text"],"x-future":{"a":1},',
      );
      final b = Binder.parse(fileText);
      final entries = b.trackerProposalEntries!;
      expect(entries.map((e) => e.record?.id), ['p1', null, 'gone1', null, null]);
      expect(entries[2].record!.isTombstone, isTrue);
      expect(entries[1].raw, odd);
      expect(entries[3].raw, alsoOdd);
      // Rewriting the list keeps the unreadable ones as they were, and every other key.
      final next = b.withTrackerProposals([...entries, entry(record('p2'))]);
      expect(next.write(), contains(',$odd,'));
      expect(next.write(), contains('$alsoOdd,"text"'));
      expect(next.write(), contains('"x-future":{"a":1}'));
      expect(next.trackerProposals.map((p) => p.id), ['p1', 'gone1', 'p2']);
      // Other changes to the binder keep the member.
      expect(Binder.parse(next.withTitle('Other').write()).trackerProposalEntries!.map((e) => e.raw), next.trackerProposalEntries!.map((e) => e.raw));
    });

    test('a member that is not an array is left alone', () {
      final b = Binder.parse(binder().write().replaceFirst('{', '{"trackerProposals":{"a":1},'));
      expect(b.trackerProposalEntries, isNull);
      expect(() => b.withTrackerProposals([entry(record('p1'))]), throwsStateError);
      expect(b.withTitle('T').write(), contains('"trackerProposals":{"a":1}'));
    });

    test('no member and no entries write nothing; an unknown key of a record is kept', () {
      final b = binder();
      expect(b.withTrackerProposals(const []).write(), b.write());
      final p = TrackerProposal.tryRead({...record('p1').json, 'x-more': [1, 2]})!;
      expect(jsonDecode(entry(p).raw)['x-more'], [1, 2]);
      expect(p.rejectedAt(9).json['x-more'], [1, 2]);
    });
  });

  group('filing', () {
    test('every id the ops make is fixed, so every approval runs the same ops', () {
      final f = filed(file(box, [
        addIdea,
        {'op': 'addStatus', 'label': 'Review'},
        {'op': 'addGroup', 'name': 'Lane'},
        {'op': 'addItem', 'id': 'given', 'title': 'Given', 'type': 'bug', 'priority': 'p1'},
        {'op': 'addLink', 'from': 'given', 'to': 's1', 'kind': 'depends'},
      ]));
      for (final o in f.ops!.cast<Map<String, Object?>>()) {
        expect(o['id'], isA<String>(), reason: '${o['op']}');
      }
      expect((f.ops![3]! as Map)['id'], 'given');
      expect(approved(box, f).items.where((i) => i.title == 'Idea'), hasLength(1));
      final plain = flow(items: [item('a', order: 'm')]);
      final m = filed(file(plain, [
        {'op': 'setTracker'},
      ]));
      expect(m.ops!.single, {'op': 'setTracker', 'inbox': 'inbox', 'triage': 'triage', 'cut': 'cut'});
      expect(filed(file(approved(plain, m), [
        {'op': 'setTracker'},
      ])).ops!.single, allOf(containsPair('op', 'setTracker'), contains('inbox'), contains('triage'), contains('cut')),
          reason: 'fixed even when nothing is missing now');
    });

    test('ops equal to an open proposal\'s for the same box answer with its id and store nothing', () {
      final first = filed(file(box, [addIdea]));
      final again = file(box, [addIdea], existing: [entry(first)]);
      expect((again as TrackerFiledAlready).id, first.id);
      // The stored ops carry the id; sending them back is the same too.
      expect((file(box, first.ops!, existing: [entry(first)]) as TrackerFiledAlready).id, first.id);
      // Other ops, or another box, are a new proposal.
      expect(file(box, [{...addIdea, 'title': 'Other'}], existing: [entry(first)]), isA<TrackerFiled>());
      final elsewhere = record('zz', ops: first.ops!.single, box: 'other');
      expect(file(box, [addIdea], existing: [entry(elsewhere)]), isA<TrackerFiled>());
      // A rejected one is no longer open.
      expect(file(box, [addIdea], existing: [entry(first.rejectedAt(1))]), isA<TrackerFiled>());
    });

    test('refused: reasons the steward gets', () {
      String why(List<Object?> ops, {String reason = 'x', FlowData? on}) => refused(file(on ?? box, ops, reason: reason));
      expect(why([{'op': 'removeItem', 'id': 's1'}]), contains('never holds a removal'));
      expect(why([{'op': 'propose', 'reason': 'x', 'ops': []}]), contains('never holds a removal or another proposal'));
      expect(why([{'op': 'updateItem', 'id': 'p1', 'fields': {'exitConfirmed': '0123456789abcdef'}, 'expect': {'exitConfirmed': null}}]), contains('only the user confirms'));
      expect(why([{'op': 'updateItem', 'id': 's1', 'fields': {'title': 'x'}}]), contains('needs "expect"'));
      expect(why([addIdea], reason: ' '), contains('give a reason'));
      expect(why([addIdea], on: flow(items: [item('a')])), contains('first op of a proposal for it is setTracker'));
      expect(why([{'op': 'warp'}]), contains('unknown op'));
      expect(why([]), contains('no ops'));
      expect(why([{'op': 'updateItem', 'id': 's1', 'fields': {'pin': true}, 'expect': {'pin': null}}]), contains('pinning'));
      expect(why([addIdea], on: tracker(mark: const {'v': 2})), contains('newer version'));
    });

    test('structure is allowed in a proposal, and an item it makes needs no expect', () {
      final f = file(box, [
        {'op': 'addItem', 'id': 'p9', 'title': 'M9', 'kind': 'phase', 'state': 'later'},
        {'op': 'updateItem', 'id': 'p9', 'fields': {'exit': 'Done when done', 'cap': 5}},
        {'op': 'updateItem', 'id': 'p2', 'fields': {'state': 'later'}, 'expect': {'state': 'later'}},
        {'op': 'move', 'id': 's1', 'parent': 'p2', 'expect': {'parent': 'p1'}},
      ]);
      expect(f, isA<TrackerFiled>(), reason: f is TrackerFilingRefused ? f.message : '');
    });

    test('a proposal whose ops don\'t apply to the saved box is refused', () {
      final f = file(box, [
        {'op': 'updateItem', 'id': 's1', 'fields': {'title': 'x'}, 'expect': {'title': 'Not this'}},
      ]);
      expect(refused(f), contains("don't apply"));
      // The user's rules hold at filing: a second Active phase.
      expect(refused(file(box, [
        {'op': 'updateItem', 'id': 'p2', 'fields': {'state': 'active'}, 'expect': {'state': 'later'}},
      ])), contains('Finish or move'));
    });

    test('limits: 50 open proposals and 64 KiB for one', () {
      final fifty = [for (var n = 0; n < 50; n++) entry(record('r$n', ops: {'op': 'addItem', 'id': 'n$n', 'title': 'T$n'}))];
      expect(refused(file(box, [addIdea], existing: fifty)), contains('50 open'));
      // Those applied or decided don't count.
      expect(file(box, [addIdea], existing: fifty, applied: {for (final e in fifty.take(1)) e.record!.id}), isA<TrackerFiled>());
      expect(file(box, [addIdea], existing: [for (final e in fifty) entry(e.record!.rejectedAt(1))]), isA<TrackerFiled>());
      final big = {...addIdea, 'notes': 'x' * 20000};
      expect(refused(file(box, [for (var n = 0; n < 4; n++) {...big, 'title': 'B$n'}])), contains('64 KiB'));
    });

    test('propose goes through the steward rights check, alone, at Write', () {
      List<FlowWireOp> call(List<Map<String, Object?>> ops) => parseFlowOps([
        {'op': 'propose', 'reason': 'r', 'ops': ops},
      ]);
      String? why(FlowData d, List<FlowWireOp> ops) => stewardFlowRefusal(d, code, ops, confirmedHere: StewardLevel.organize);
      expect(why(box, call([addIdea])), isNull);
      expect(why(tracker(level: 'read'), call([addIdea])), contains('needs Write'));
      expect(why(box, [...call([addIdea]), FlowWireOp.removeItem('s1')]), contains('must be the only op'));
      expect(why(box, call([{'op': 'removeItem', 'id': 's1'}])), contains('removal'));
      // Never applied as an op.
      final r = applyStewardFlowWrite(box, StewardWrite(content: '', mode: StewardWriteMode.append, code: code, ops: [
        {'op': 'propose', 'reason': 'r', 'ops': [addIdea]},
      ]));
      expect(r, isA<FlowOpError>());
    });
  });

  group('derived state', () {
    final p = filed(file(box, [addIdea]));

    test('open; then out of date with the reason when the data moved on; back to open when it returns', () {
      final move = filed(file(box, [
        {'op': 'move', 'id': 's1', 'parent': 'p2', 'expect': {'parent': 'p1'}},
      ]));
      expect(deriveTrackerProposalState(move, box: box).status, TrackerProposalStatus.pending);
      final moved = userOps(box, [FlowWireOp.move('s1', {'parent': 'p2'})]);
      final s = deriveTrackerProposalState(move, box: moved);
      expect(s.status, TrackerProposalStatus.outOfDate);
      expect(s.why, 'Item expectation failed.');
      expect(deriveTrackerProposalState(move, box: userOps(moved, [FlowWireOp.move('s1', {'parent': 'p1'})])).status, TrackerProposalStatus.pending);
      // A change that would now break a rule.
      final activate = filed(file(tracker(level: 'write', p1Active: false), [
        {'op': 'updateItem', 'id': 'p2', 'fields': {'state': 'active'}, 'expect': {'state': 'later'}},
      ]));
      expect(deriveTrackerProposalState(activate, box: box).status, TrackerProposalStatus.outOfDate);
    });

    test('applied wins over a rejection made elsewhere', () {
      final done = approved(box, p);
      expect(deriveTrackerProposalState(p, box: done).status, TrackerProposalStatus.applied);
      expect(deriveTrackerProposalState(p.rejectedAt(1), box: done).status, TrackerProposalStatus.applied);
      expect(deriveTrackerProposalState(p.rejectedAt(1), box: box).status, TrackerProposalStatus.rejected);
      expect(deriveTrackerProposalState(p.tombstone, box: box).status, TrackerProposalStatus.rejected);
    });

    test('gone when the box or its tracker mark is gone, waiting when the page hasn\'t arrived', () {
      expect(deriveTrackerProposalState(p, box: null).status, TrackerProposalStatus.gone);
      expect(deriveTrackerProposalState(p, box: null, waiting: true).status, TrackerProposalStatus.waiting);
      expect(deriveTrackerProposalState(p, box: flow(items: [item('a')])).status, TrackerProposalStatus.gone);
      final migration = filed(file(flow(items: [item('a')]), [
        {'op': 'setTracker'},
      ]));
      expect(deriveTrackerProposalState(migration, box: flow(items: [item('a')])).status, TrackerProposalStatus.pending);
    });

    test('the views list a box\'s open proposals and those decided in the last 30 days', () {
      final applied = approved(box, p, at: 100 * day);
      final old = record('old', ops: {'op': 'addItem', 'id': 'o1', 'title': 'O'});
      final rejectedNew = record('rn', ops: {'op': 'addItem', 'id': 'o2', 'title': 'O'}).rejectedAt(95 * day);
      final rejectedOld = record('ro', ops: {'op': 'addItem', 'id': 'o3', 'title': 'O'}).rejectedAt(10 * day);
      final other = record('ot', box: 'elsewhere');
      final views = trackerProposalViews(
        [entry(p), entry(old), entry(rejectedNew), entry(rejectedOld), entry(other), entry(old.tombstone), const TrackerProposalEntry('[]', null)],
        pageId: 'pg',
        boxId: 'bx',
        box: applied,
        now: 100 * day + 1,
      );
      expect({for (final v in views) v.proposal.id: v.state.status}, {
        p.id: TrackerProposalStatus.applied,
        'old': TrackerProposalStatus.pending,
        'rn': TrackerProposalStatus.rejected,
      });
      expect(trackerProposalViews([entry(p)], pageId: 'pg', boxId: 'bx', box: applied, now: 131 * day), isEmpty);
    });
  });

  group('approval', () {
    final p = filed(file(box, [
      addIdea,
      {'op': 'setStatus', 'ids': ['s1'], 'status': 'done', 'expect': 'doing'},
    ]));

    test('the ops and the id land together, as one change, and undo takes both back', () {
      final r = approveTrackerProposal(box, p, at: 777) as FlowOpsApplied;
      expect(r.data.items.any((i) => i.title == 'Idea'), isTrue);
      expect(r.data.itemsById['s1']!.status, 'done');
      expect(r.data.trackerApplied.single.id, p.id);
      expect(r.data.trackerApplied.single.at, 777);
      final undone = (applyFlowOps(r.data, r.inverse) as FlowOpsApplied).data;
      expect(undone, box);
      expect(deriveTrackerProposalState(p, box: undone).status, TrackerProposalStatus.pending);
      // Redo applies both again.
      final redo = applyFlowOps(undone, (applyFlowOps(r.data, r.inverse) as FlowOpsApplied).inverse) as FlowOpsApplied;
      expect(redo.data, r.data);
    });

    test('data that moved on changes nothing; applied twice is refused', () {
      final moved = userOps(box, [FlowWireOp.setStatus(['s1'], 'blocked')]);
      expect((approveTrackerProposal(moved, p, at: 1) as FlowOpError).message, 'Status expectation failed.');
      expect((approveTrackerProposal(approved(box, p), p, at: 1) as FlowOpError).message, contains('applied already'));
      expect((approveTrackerProposal(box, p.tombstone, at: 1) as FlowOpError).message, contains('no longer kept'));
    });

    test('a second Active phase is refused, with the same words as the user\'s own edit', () {
      // Filed while no phase was active.
      final act = filed(file(tracker(level: 'write', p1Active: false), [
        {'op': 'updateItem', 'id': 'p2', 'fields': {'state': 'active'}, 'expect': {'state': 'later'}},
      ]));
      expect((approveTrackerProposal(box, act, at: 1) as FlowOpError).message, 'Finish or move the other active phase first.');
    });

    test('Done needs the tick: the exit line is confirmed in the same step, and every item closed', () {
      final done = filed(file(box, [
        {'op': 'setStatus', 'ids': ['s1'], 'status': 'done', 'expect': 'doing'},
        {'op': 'updateItem', 'id': 'p1', 'fields': {'state': 'done'}, 'expect': {'state': 'active'}},
      ]));
      expect(trackerPhasesBecomingDone(box, done).map((i) => i.id), ['p1']);
      expect((approveTrackerProposal(box, done, at: 1) as FlowOpError).message, contains('Confirm the phase'));
      final d = approved(box, done, confirm: {'p1'});
      expect(d.itemsById['p1']!.exitConfirmed, isTrue);
      expect(d.itemsById['p1']!.trackerState, 'done');
      // An item left open refuses it, tick or not.
      final open = filed(file(userOps(box, [FlowWireOp.setStatus(['s1'], 'done')]), [
        {'op': 'updateItem', 'id': 'p1', 'fields': {'state': 'done'}, 'expect': {'state': 'active'}},
      ]));
      expect((approveTrackerProposal(box, open, at: 1, confirmedExits: {'p1': flowExitHash('Ship it')}) as FlowOpError).message, contains('Close or move its open items first.'));
    });

    test('the migration: one proposal makes the tracker, and its id is in applied', () {
      final plain = flow(items: [item('a', order: 'm')]);
      final m = filed(file(plain, [
        {'op': 'setTracker'},
        {'op': 'addItem', 'id': 'ph', 'title': 'First', 'kind': 'phase', 'state': 'active'},
      ]));
      final d = approved(plain, m);
      expect(d.isTracker, isTrue);
      expect(d.trackerAppliedIds, {m.id});
      expect(d.activePhase!.id, 'ph');
    });

    test('a writeReview in a proposal is stamped with the approval time and the steward\'s label', () {
      final r = filed(file(box, [
        {'op': 'writeReview', 'text': 'Good run'},
      ]));
      expect(approved(box, r, at: 4242).top['review'], {'at': 4242, 'by': 'Helper', 'text': 'Good run'});
    });

    test('reload equivalence: approve then reload; approve and undo then reload; a failed save replays', () {
      final r = approveTrackerProposal(box, p, at: 9) as FlowOpsApplied;
      FlowData reload(FlowData d) => FlowData.fromJson(jsonDecode(jsonEncode(d.toJson())));
      expect(reload(r.data), r.data);
      expect(deriveTrackerProposalState(p, box: reload(r.data)).status, TrackerProposalStatus.applied);
      final undone = (applyFlowOps(r.data, r.inverse) as FlowOpsApplied).data;
      expect(reload(undone), box);
      expect(deriveTrackerProposalState(p, box: reload(undone)).status, TrackerProposalStatus.pending);
      // The save failed: recovery replays the same ops from the saved box.
      expect((approveTrackerProposal(reload(box), p, at: 9) as FlowOpsApplied).data, r.data);
    });

    test('a 31-day-old proposal approved, another filed, then Undo: it is open again', () {
      final oldP = filed(file(box, [addIdea], now: 1));
      final r = approveTrackerProposal(box, oldP, at: 31 * day) as FlowOpsApplied;
      final second = filed(file(r.data, [
        {'op': 'updateItem', 'id': 's1', 'fields': {'title': 'Renamed'}, 'expect': {'title': 'Item s1'}},
      ], existing: [entry(oldP)], now: 31 * day, applied: {oldP.id}));
      final kept = cleanTrackerProposals([entry(oldP), entry(second)], now: 31 * day + 1, appliedAt: {oldP.id: 31 * day});
      expect(ids(kept), [oldP.id, second.id]);
      final undone = (applyFlowOps(r.data, r.inverse) as FlowOpsApplied).data;
      expect(deriveTrackerProposalState(oldP, box: undone).status, TrackerProposalStatus.pending);
    });
  });

  group('two devices', () {
    test('an addition filed without an id and approved on both merges as equal, in both orders and after a reload', () {
      final p = filed(file(box, [addIdea]));
      final a = approved(box, p, at: 100);
      final b = approved(box, p, at: 900);
      final ab = merged(box, a, b)!, ba = merged(box, b, a)!;
      expect(ab, ba);
      expect(ab.items.where((i) => i.title == 'Idea'), hasLength(1));
      expect(ab.trackerApplied.single.at, 900);
      FlowData reload(FlowData d) => FlowData.fromJson(jsonDecode(jsonEncode(d.toJson())));
      expect(reload(ab), ab);
      expect(merged(reload(box), reload(a), reload(b)), ab);
    });

    test('approve here and reject there: applied, in either order', () {
      final p = filed(file(box, [addIdea]));
      final here = approved(box, p);
      final there = p.rejectedAt(50);
      for (final list in [
        mergeTrackerProposals([entry(p)], [[entry(there)]]).entries,
        mergeTrackerProposals([entry(there)], [[entry(p)]]).entries,
      ]) {
        expect(deriveTrackerProposalState(list.single.record!, box: here).status, TrackerProposalStatus.applied);
        expect(list.single.record!.isRejected, isTrue);
      }
    });

    test('the box synced without the binder file, and the reverse', () {
      final p = filed(file(box, [addIdea]));
      final here = approved(box, p);
      // `applied` with no record: nothing to show.
      expect(trackerProposalViews(const [], pageId: 'pg', boxId: 'bx', box: here, now: 1), isEmpty);
      // A record with the box not there yet.
      expect(deriveTrackerProposalState(p, box: null, waiting: true).status, TrackerProposalStatus.waiting);
    });
  });

  group('records merge by id', () {
    final open = record('x', at: 10);
    final rej1 = open.rejectedAt(100), rej2 = open.rejectedAt(200);

    List<TrackerProposalEntry> m(TrackerProposal a, TrackerProposal b) => mergeTrackerProposals([entry(a)], [[entry(b)]]).entries;

    test('rejected beats open; the earlier decidedAt is kept; a tombstone beats a full record, in both orders', () {
      for (final (a, b, want) in [
        (open, rej1, rej1),
        (rej1, open, rej1),
        (rej2, rej1, rej1),
        (rej1, rej2, rej1),
        (rej2.tombstone, rej1, rej2.tombstone),
        (rej1, rej2.tombstone, rej2.tombstone),
        (open, rej1.tombstone, rej1.tombstone),
      ]) {
        expect(jsonEncode(m(a, b).single.record!.json), jsonEncode(want.json), reason: '${a.state} ${b.state}');
      }
      // Two tombstones: the earlier decidedAt.
      expect(m(rej2.tombstone, rej1.tombstone).single.record!.decidedAt, 100);
    });

    test('missing records are added, changes are reported, unreadable elements of the file stay and of a copy are skipped', () {
      const odd = TrackerProposalEntry('{"id":"q","state":"nope"}', null);
      const other = TrackerProposalEntry('{"id":"r","state":"nope"}', null);
      final r = mergeTrackerProposals([odd, entry(record('a'))], [[entry(record('b')), other], [entry(record('a'))]]);
      expect(r.entries.map((e) => e.raw).first, odd.raw);
      expect(ids(r.entries), ['?', 'a', 'b']);
      expect(r.changed, isTrue);
      expect(mergeTrackerProposals([entry(record('a'))], [[entry(record('a'))]]).changed, isFalse);
      expect(mergeTrackerProposals([entry(open)], [[entry(rej1)]]).changed, isTrue);
    });
  });

  group('cleanup', () {
    test('an applied record goes 30 days after the approval, a rejected one becomes a tombstone, the rest stays', () {
      final applied = record('ap'), rej = record('rj').rejectedAt(10 * day), fresh = record('fr').rejectedAt(95 * day);
      final tomb = record('tb').tombstone;
      const odd = TrackerProposalEntry('{"id":"w","state":"nope"}', null);
      final list = [entry(applied), entry(rej), entry(fresh), entry(tomb), odd, entry(record('op', at: 1))];
      final kept = cleanTrackerProposals(list, now: 100 * day, appliedAt: {'ap': 69 * day});
      expect(ids(kept), ['rj', 'fr', 'tb', '?', 'op'], reason: 'ap was approved 31 days ago');
      expect(kept[0].record!.isTombstone, isTrue);
      expect(kept[1].record!.isTombstone, isFalse);
      expect(kept[3].raw, odd.raw);
      // Exactly 30 days is not yet past it.
      expect(ids(cleanTrackerProposals(list, now: 100 * day, appliedAt: {'ap': 70 * day})), contains('ap'));
      expect(ids(cleanTrackerProposals(list, now: 100 * day, appliedAt: {'ap': 60 * day})), isNot(contains('ap')));
    });
  });

  group('the check that the binder file still holds a copy\'s records', () {
    final a = record('a'), b = record('b').rejectedAt(5);

    test('held at the same or a later state; lacking, older, unreadable or no file keeps the copy', () {
      final copy = [entry(a), entry(b)];
      expect(binderHoldsTrackerRecords([entry(a), entry(b)], copy, now: 1), isTrue);
      expect(binderHoldsTrackerRecords([entry(a.rejectedAt(9)), entry(b.tombstone)], copy, now: 1), isTrue);
      expect(binderHoldsTrackerRecords([entry(a)], copy, now: 1), isFalse, reason: 'b is lacking');
      expect(binderHoldsTrackerRecords([entry(a), entry(record('b'))], copy, now: 1), isFalse, reason: 'b is only open there');
      expect(binderHoldsTrackerRecords(null, copy, now: 1), isFalse);
      expect(binderHoldsTrackerRecords([entry(a)], [const TrackerProposalEntry('{"id":"w","state":"nope"}', null)], now: 1), isFalse);
      expect(binderHoldsTrackerRecords([const TrackerProposalEntry('{"id":"w","state":"nope"}', null)], [const TrackerProposalEntry('{"id":"w","state":"nope"}', null)], now: 1), isTrue);
    });

    test('a record the file lacks counts as held only more than 30 days after its approval', () {
      expect(binderHoldsTrackerRecords(const [], [entry(a)], now: 100 * day), isFalse);
      expect(binderHoldsTrackerRecords(const [], [entry(a)], appliedAt: {'a': 69 * day}, now: 100 * day), isTrue);
      expect(binderHoldsTrackerRecords(const [], [entry(a)], appliedAt: {'a': 70 * day}, now: 100 * day), isFalse);
      expect(binderHoldsTrackerRecords(const [], [entry(a)], appliedAt: {'a': 99 * day}, now: 100 * day), isFalse, reason: 'approved yesterday');
      expect(binderHoldsTrackerRecords(const [], [entry(b)], appliedAt: {'a': 1}, now: 100 * day), isFalse);
      expect(binderHoldsTrackerRecords(const [], null, now: 1), isFalse);
    });
  });
}
