// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The development tracker (designs 2026-12-13-01 and -02): data, ops, the
// rules on the steward and user paths, checks, AI text and merge.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_fixtures.dart';

const String code = 'c0de0000c0de0000';

Map<String, Object?> settings(String level) => {
  'v': 1,
  'steward': {
    'access': {code: level},
  },
};

/// A tracker: Inbox, Triage, an active phase p1 (exit line "Ship it") with a
/// step in progress and a closed one, and a later phase p2. [level] gives
/// [code] that steward level.
FlowData tracker({
  String level = 'organize',
  List<FlowItem> more = const [],
  bool p1Active = true,
  Map<String, Object?> mark = const {'v': 1},
}) => FlowData(
  top: {'view': 'roadmap', 'layout': 'auto', flowTrackerKey: mark, 'settings': settings(level)},
  statuses: flowTrackerStatuses(),
  items: [
    item('inbox', title: 'Inbox', order: 'a', more: {'kind': 'inbox'}),
    item('triage', title: 'Triage', order: 'b', more: {'kind': 'triage'}),
    item('p1', title: 'M1', order: 'c', more: {'kind': 'phase', 'state': p1Active ? 'active' : 'later', 'exit': 'Ship it'}),
    item('p2', title: 'M2', order: 'd', more: {'kind': 'phase', 'state': 'later'}),
    item('s1', status: 'doing', order: 'a', more: {'parent': 'p1', 'type': 'feature', 'priority': 'p1'}),
    item('s2', status: 'done', order: 'b', more: {'parent': 'p1', 'type': 'bug', 'priority': 'p2'}),
    ...more,
  ],
);

List<String> refusals(FlowData d, List<Map<String, Object?>> ops, {String by = code}) {
  final why = stewardFlowRefusal(d, by, parseFlowOps(ops), confirmedHere: StewardLevel.organize);
  return [?why];
}

FlowOpsResult swrite(FlowData d, List<Map<String, Object?>> ops, {int now = 1000}) =>
    applyStewardFlowWrite(d, StewardWrite(content: '', mode: StewardWriteMode.append, code: code, ops: ops), now: now);

FlowData ok(FlowOpsResult r) {
  if (r is FlowOpError) throw StateError(r.message);
  return (r as FlowOpsApplied).data;
}

String error(FlowOpsResult r) => (r as FlowOpError).message;

Map<String, Object?> add(String title, {String type = 'feature', String priority = 'p2', Map<String, Object?> more = const {}}) => {
  'op': 'addItem',
  'title': title,
  'type': type,
  'priority': priority,
  ...more,
};

FlowData userOps(FlowData d, List<FlowOp> ops) => apply(d, ops).data;

String? userRefusal(FlowData d, List<FlowOp> ops) => flowTrackerUserRefusal(d, userOps(d, ops));

FlowData? merged(FlowData b, FlowData m, FlowData t) => switch (flowMerge(b, m, t)) {
  Merged(:final data) => data,
  Conflicted() => null,
};

void main() {
  group('adding lands in Inbox or Triage', () {
    test('a steward addItem is placed in Inbox', () {
      final d = ok(swrite(tracker(), [add('Idea')]));
      final i = d.items.firstWhere((i) => i.title == 'Idea');
      expect(i.parent, 'inbox');
      expect(i.type, 'feature');
      expect(i.priority, 'p2');
    });

    test('a bug, p0 or p1 lands in Triage while a phase is active, in Inbox otherwise', () {
      for (final (type, priority) in [('bug', 'p2'), ('feature', 'p0'), ('cleanup', 'p1')]) {
        final d = ok(swrite(tracker(), [add('X', type: type, priority: priority)]));
        expect(d.items.firstWhere((i) => i.title == 'X').parent, 'triage', reason: '$type $priority');
        final later = ok(swrite(tracker(p1Active: false), [add('X', type: type, priority: priority)]));
        expect(later.items.firstWhere((i) => i.title == 'X').parent, 'inbox', reason: 'no active phase');
      }
    });

    test('a missing Type or Priority is refused with the words to use', () {
      for (final o in [
        {'op': 'addItem', 'title': 'No type', 'priority': 'p1'},
        {'op': 'addItem', 'title': 'No priority', 'type': 'bug'},
        {'op': 'addItem', 'title': 'Neither'},
      ]) {
        expect(error(swrite(tracker(), [o])), contains('Give each item a Type and a Priority'));
      }
    });

    test('a parent other than the one Noted chooses is refused; the right one is accepted', () {
      expect(error(swrite(tracker(), [add('Idea', more: {'parent': 'p1'})])), contains('items land in Inbox or Triage'));
      expect(error(swrite(tracker(), [add('Idea', more: {'parent': 'triage'})])), contains('items land in Inbox or Triage'));
      expect(ok(swrite(tracker(), [add('Idea', more: {'parent': 'inbox'})])).items.any((i) => i.title == 'Idea'), isTrue);
    });

    test('three ideas in one call become one brief in Inbox; a bug in the call stays out of it', () {
      final d = ok(swrite(tracker(), [add('A'), add('B'), add('C'), add('Crash', type: 'bug')]));
      final brief = d.items.singleWhere((i) => i.isBrief);
      expect(brief.title, 'Brief: 3 ideas');
      expect(brief.parent, 'inbox');
      expect(brief.fields['brief'], isA<Map<String, Object?>>());
      expect(d.items.where((i) => i.parent == brief.id).map((i) => i.title).toSet(), {'A', 'B', 'C'});
      expect(d.items.firstWhere((i) => i.title == 'Crash').parent, 'triage');
    });

    test('a setBrief without an id fills the brief Noted makes; without ideas it is refused', () {
      final d = ok(swrite(tracker(), [
        add('A'),
        add('B'),
        {'op': 'setBrief', 'goal': 'Faster', 'outcome': 'Two screens', 'size': 'M'},
      ]));
      final brief = d.items.singleWhere((i) => i.isBrief);
      expect(brief.brief, {'goal': 'Faster', 'outcome': 'Two screens', 'size': 'M'});
      expect(error(swrite(tracker(), [add('A'), {'op': 'setBrief', 'goal': 'x'}])), contains('two or more ideas'));
    });

    test('one idea makes no brief', () {
      expect(ok(swrite(tracker(), [add('A')])).items.any((i) => i.isBrief), isFalse);
    });

    test('a steward never sets a brief decision', () {
      final d = ok(swrite(tracker(), [add('A'), add('B')]));
      final id = d.items.singleWhere((i) => i.isBrief).id;
      expect(
        refusals(d, [
          {'op': 'setBrief', 'id': id, 'decision': 'now', 'expect': {'brief': {}}},
        ]),
        [contains('propose it instead')],
      );
    });
  });

  group('no direct structure', () {
    test('a move into a phase, or out of one, is refused by the nearest phase, not the direct parent', () {
      final d = tracker(more: [item('i1', order: 'a', more: {'parent': 'inbox', 'type': 'bug', 'priority': 'p1'}), item('deep', order: 'a', more: {'parent': 's1'})]);
      for (final o in [
        {'op': 'move', 'id': 'i1', 'parent': 'p1', 'expect': {'parent': 'inbox'}},
        {'op': 'updateItem', 'id': 'i1', 'fields': {'parent': 's1'}, 'expect': {'parent': 'inbox'}},
        {'op': 'move', 'id': 's1', 'parent': 'inbox', 'expect': {'parent': 'p1'}},
        // The direct parent is an item, not a phase: still into p2.
        {'op': 'move', 'id': 'deep', 'parent': 'p2', 'expect': {'parent': 's1'}},
      ]) {
        expect(error(swrite(d, [o])), contains('propose it instead'), reason: '${o['op']} ${o['id']}');
      }
    });

    test('a move that keeps the nearest phase is allowed', () {
      final d = tracker(more: [item('deep', order: 'a', more: {'parent': 's1'})]);
      final r = swrite(d, [
        {'op': 'move', 'id': 'deep', 'parent': 's2', 'expect': {'parent': 's1'}},
      ]);
      expect(ok(r).itemsById['deep']!.parent, 's2');
    });

    test('kind, state, exitConfirmed and cap are refused on addItem and updateItem, on every flow box', () {
      final plain = flow(items: [item('a')], top: {'view': 'timeline', 'settings': settings('organize')});
      for (final d in [plain, tracker()]) {
        for (final f in ['kind', 'state', 'exitConfirmed', 'cap']) {
          final value = switch (f) {
            'kind' => 'phase',
            'state' => 'done',
            'cap' => 3,
            _ => '0123456789abcdef',
          };
          final id = d.itemsById.containsKey('s1') ? 's1' : 'a';
          expect(refusals(d, [add('N', more: {f: value})]), [contains('propose it instead')], reason: 'addItem $f');
          expect(
            refusals(d, [
              {'op': 'updateItem', 'id': id, 'fields': {f: value}, 'expect': {f: null}},
            ]),
            [contains('propose it instead')],
            reason: 'updateItem $f',
          );
          expect(error(swrite(d, [add('N', more: {f: value})])), contains('propose it instead'), reason: 'apply addItem $f');
        }
      }
    });

    test('the create path refuses structure too', () {
      final r = stewardNewFlowData([add('P', more: {'kind': 'phase'})], code: code);
      expect(error(r), contains('propose it instead'));
      final okay = stewardNewFlowData([{'op': 'addItem', 'title': 'P', 'type': 'bug', 'priority': 'p1'}], code: code);
      expect(okay, isA<FlowOpsApplied>());
      expect(error(stewardNewFlowData([{'op': 'setBrief', 'id': 'x', 'goal': 'g'}], code: code)), contains('not a tracker'));
    });

    test('a steward never makes a tracker, and a tracker keeps what a proposal asks for', () {
      expect(refusals(flow(items: [item('a')], top: {'settings': settings('organize')}), [
        {'op': 'setTracker'},
      ]), [contains('propose it instead')]);
    });

    test('a phase item\'s status is structure; so is a status\'s done flag', () {
      expect(error(swrite(tracker(), [
        {'op': 'setStatus', 'ids': ['p1'], 'status': 'done', 'expect': 'todo'},
      ])), contains('propose it instead'));
      expect(error(swrite(tracker(), [
        {'op': 'updateItem', 'id': 'p1', 'fields': {'status': 'done'}, 'expect': {'status': 'todo'}},
      ])), contains('propose it instead'));
      expect(error(swrite(tracker(), [
        {'op': 'updateStatus', 'id': 'doing', 'fields': {'done': true}},
      ])), contains('propose it instead'));
      // A label is content.
      expect(swrite(tracker(), [
        {'op': 'updateStatus', 'id': 'doing', 'fields': {'label': 'Doing'}},
      ]), isA<FlowOpsApplied>());
    });

    test('a newer tracker is read-only for a steward', () {
      final d = tracker(mark: const {'v': 2});
      expect(refusals(d, [add('A')]), [contains('newer version')]);
      expect(error(swrite(d, [add('A')])), contains('newer version'));
    });

    test('content is Write: Type, Priority, suggestedPhase and exit; an edited exit is unconfirmed', () {
      final d0 = tracker(level: 'write');
      final confirmed = userOps(d0, [FlowWireOp.updateItem('p1', {'exitConfirmed': flowExitHash('Ship it')})]);
      expect(confirmed.itemsById['p1']!.exitConfirmed, isTrue);
      final ops = [
        {'op': 'updateItem', 'id': 'p1', 'fields': {'exit': 'Ship it, then party'}, 'expect': {'exit': 'Ship it'}},
        {'op': 'updateItem', 'id': 's1', 'fields': {'priority': 'p0', 'suggestedPhase': 'p2'}, 'expect': {'priority': 'p1', 'suggestedPhase': null}},
      ];
      expect(refusals(confirmed, ops), isEmpty);
      final after = ok(swrite(confirmed, ops));
      expect(after.itemsById['p1']!.exitConfirmed, isFalse);
      expect(after.itemsById['s1']!.priority, 'p0');
    });
  });

  group('writeReview, setBrief, setTracker', () {
    test('writeReview stamps who and when, whatever the op says; a non-tracker refuses it', () {
      final d = ok(swrite(tracker(), [
        {'op': 'writeReview', 'text': 'All quiet', 'at': 5, 'by': 'someone else'},
      ], now: 777));
      expect(d.top['review'], {'at': 777, 'by': code, 'text': 'All quiet'});
      expect(d.trackerReview!.text, 'All quiet');
      expect(error(swrite(flow(items: [item('a')], top: {'settings': settings('organize')}), [
        {'op': 'writeReview', 'text': 'x'},
      ])), contains('not a tracker'));
    });

    test('setTracker seeds Inbox, Triage and Cut, and is idempotent', () {
      final plain = flow(items: [item('a', order: 'm')]);
      final t = userOps(plain, [FlowWireOp.setTracker()]);
      expect(t.top[flowTrackerKey], {'v': 1});
      expect(t.inbox!.id, 'inbox');
      expect(t.triage!.id, 'triage');
      expect(t.items.first.id, 'inbox');
      expect(t.statusesById['cut']!.done, isTrue);
      expect(userOps(t, [FlowWireOp.setTracker()]), t);
      // Ids the op names are used.
      final named = userOps(plain, [FlowWireOp.setTracker(inbox: 'in1', triage: 'tr1', cut: 'ct1')]);
      expect({named.inbox!.id, named.triage!.id}, {'in1', 'tr1'});
      expect(named.statusesById.containsKey('ct1'), isTrue);
      // A taken default id gets another one.
      final taken = userOps(flow(items: [item('inbox', order: 'm')]), [FlowWireOp.setTracker()]);
      expect(taken.inbox!.id, isNot('inbox'));
      expect(taken.itemsById['inbox']!.trackerKind, isNull);
    });

    test('setBrief and writeReview are refused on a box that is not a tracker; decisions are validated', () {
      final plain = flow(items: [item('a')]);
      expect(applyFlowOps(plain, [FlowWireOp.setBrief('a', {'goal': 'g'})]), isA<FlowOpError>());
      final t = tracker(more: [item('b1', order: 'z', more: {'brief': <String, Object?>{}})]);
      expect(userOps(t, [FlowWireOp.setBrief('b1', {'goal': 'g', 'decision': 'cut'})]).itemsById['b1']!.brief, {'goal': 'g', 'decision': 'cut'});
      expect(applyFlowOps(t, [FlowWireOp.setBrief('b1', {'size': 'XL'})]), isA<FlowOpError>());
      expect(applyFlowOps(t, [FlowWireOp.setBrief('b1', {'decision': 'soon'})]), isA<FlowOpError>());
      expect(applyFlowOps(t, [FlowWireOp.setBrief('b1', {'goal': 'g'}, expect: {'brief': {'goal': 'other'}})]), isA<FlowOpError>());
    });

    test('item field values are validated', () {
      final t = tracker();
      for (final f in [
        {'kind': 'chapter'},
        {'state': 'paused'},
        {'type': 'epic'},
        {'priority': 'p9'},
        {'cap': 0},
        {'exitConfirmed': 'yes'},
        {'suggestedPhase': 'no spaces'},
      ]) {
        expect(applyFlowOps(t, [FlowWireOp.updateItem('s1', f)]), isA<FlowOpError>(), reason: '$f');
      }
    });
  });

  group('the user\'s rules', () {
    test('one Active phase: a second is refused; unrelated edits on an invalid box are not', () {
      final t = tracker();
      expect(userRefusal(t, [FlowWireOp.updateItem('p2', {'state': 'active'})]), 'Finish or move the other active phase first.');
      expect(userRefusal(t, [FlowWireOp.updateItem('p1', {'state': 'later'}), FlowWireOp.updateItem('p2', {'state': 'active'})]), isNull);
      final two = tracker(more: [item('p3', order: 'e', more: {'kind': 'phase', 'state': 'active'})]);
      expect(two.activePhases, hasLength(2));
      expect(userRefusal(two, [FlowWireOp.updateItem('s1', {'title': 'Renamed'})]), isNull);
      expect(userRefusal(two, [FlowWireOp.updateItem('p2', {'state': 'active'})]), contains('Finish or move'));
    });

    test('Done needs an exit line, a confirmed one, and every item closed', () {
      final t = tracker();
      String? done(FlowData d, [List<FlowOp> before = const []]) =>
          userRefusal(userOps(d, before), [FlowWireOp.updateItem('p1', {'state': 'done'})]);
      expect(done(t, [FlowWireOp.updateItem('p1', {'exit': null})]), contains('exit line'));
      expect(done(t), contains('Confirm the phase'));
      final confirmed = [FlowWireOp.updateItem('p1', {'exitConfirmed': flowExitHash('Ship it')})];
      expect(done(t, confirmed), 'Close or move its open items first.');
      final closed = [...confirmed, FlowWireOp.setStatus(['s1'], 'done')];
      expect(done(t, closed), isNull);
      // Moved instead of closed.
      expect(done(t, [...confirmed, FlowWireOp.move('s1', {'parent': 'p2'})]), isNull);
      // Two open items.
      final d2 = tracker(more: [item('s3', order: 'c', more: {'parent': 'p1', 'type': 'bug', 'priority': 'p2'})]);
      expect(done(d2, confirmed), 'Close or move its open items first.');
    });

    test('an exit line edited after the confirmation is unconfirmed, whoever edits it', () {
      final c = userOps(tracker(), [FlowWireOp.updateItem('p1', {'exitConfirmed': flowExitHash('Ship it')}), FlowWireOp.setStatus(['s1'], 'done')]);
      expect(c.itemsById['p1']!.exitConfirmed, isTrue);
      expect(userRefusal(c, [FlowWireOp.updateItem('p1', {'state': 'done'})]), isNull);
      final edited = userOps(c, [FlowWireOp.updateItem('p1', {'exit': 'Ship it now'})]);
      expect(edited.itemsById['p1']!.exitConfirmed, isFalse);
      expect(userRefusal(edited, [FlowWireOp.updateItem('p1', {'state': 'done'})]), contains('Confirm the phase'));
      // A steward's edit does the same.
      final stew = ok(swrite(c, [
        {'op': 'updateItem', 'id': 'p1', 'fields': {'exit': 'Different'}, 'expect': {'exit': 'Ship it'}},
      ]));
      expect(userRefusal(stew, [FlowWireOp.updateItem('p1', {'state': 'done'})]), contains('Confirm the phase'));
    });

    test('Inbox and Triage can\'t be removed or turned into something else; other items can', () {
      final t = tracker();
      expect(userRefusal(t, [FlowWireOp.removeItem('inbox')]), 'A tracker keeps its Inbox.');
      expect(userRefusal(t, [FlowWireOp.removeItem('triage')]), 'A tracker keeps its Triage.');
      expect(userRefusal(t, [FlowWireOp.updateItem('triage', {'kind': null})]), 'A tracker keeps its Triage.');
      expect(userRefusal(t, [FlowWireOp.removeItem('s1')]), isNull);
    });

    test('a box that is not a tracker has no rules; a newer tracker has a read-only structure', () {
      final plain = flow(items: [item('p', more: {'kind': 'phase', 'state': 'active'}), item('q', more: {'kind': 'phase'})]);
      expect(userRefusal(plain, [FlowWireOp.updateItem('q', {'state': 'active'})]), isNull);
      final newer = tracker(mark: const {'v': 2});
      expect(userRefusal(newer, [FlowWireOp.updateItem('p2', {'state': 'later', 'cap': 3})]), contains('newer version'));
      expect(userRefusal(newer, [FlowWireOp.updateItem('s1', {'title': 'x'})]), isNull);
    });
  });

  group('checks', () {
    List<FlowTrackerCheckKind> kinds(FlowData d) => [for (final c in flowTrackerChecks(d)) c.kind];

    test('none for a box that is not a tracker, and for a clean tracker', () {
      expect(flowTrackerChecks(flow(items: [item('a')])), isEmpty);
      expect(kinds(tracker()), isEmpty);
    });

    test('a phase over its cap', () {
      final d = tracker(more: [for (var n = 0; n < 3; n++) item('x$n', order: 'm$n', more: {'parent': 'p2', 'type': 'bug', 'priority': 'p2'})]);
      final capped = userOps(d, [FlowWireOp.updateItem('p2', {'cap': 2})]);
      final c = flowTrackerChecks(capped).singleWhere((c) => c.kind == FlowTrackerCheckKind.overCap);
      expect(c.ids, ['p2']);
      expect(c.message, contains('3 open items; its cap is 2'));
      expect(kinds(d), isEmpty);
    });

    test('items without a Type or a Priority; briefs are left out', () {
      final d = tracker(more: [
        item('n1', order: 'm', more: {'parent': 'inbox', 'type': 'bug'}),
        item('n2', order: 'n', more: {'parent': 'inbox'}),
        item('b', order: 'o', more: {'parent': 'inbox', 'brief': <String, Object?>{}}),
      ]);
      final c = flowTrackerChecks(d).singleWhere((c) => c.kind == FlowTrackerCheckKind.noTypeOrPriority);
      expect(c.ids, ['n1', 'n2']);
    });

    test('possible duplicates in Inbox by title similarity of at least 0.7', () {
      Map<String, Object?> inInbox() => {'parent': 'inbox', 'type': 'bug', 'priority': 'p2'};
      final d = tracker(more: [
        item('d1', title: 'Fix the login crash on start', order: 'm', more: inInbox()),
        item('d2', title: 'fix login crash on start!', order: 'n', more: inInbox()),
        item('d3', title: 'Something else entirely', order: 'o', more: inInbox()),
        item('d4', title: 'Fix the login crash on start', order: 'p', more: {'parent': 'p2', 'type': 'bug', 'priority': 'p2'}),
      ]);
      final c = flowTrackerChecks(d).where((c) => c.kind == FlowTrackerCheckKind.possibleDuplicate).toList();
      expect(c, hasLength(1));
      expect(c.single.ids, ['d1', 'd2']);
      expect(flowTitleSimilarity('a b c', 'a b d'), 0.5);
    });

    test('in progress items not under the active phase', () {
      final d = tracker(more: [item('w', status: 'doing', order: 'm', more: {'parent': 'p2', 'type': 'bug', 'priority': 'p2'})]);
      expect(flowTrackerChecks(d).singleWhere((c) => c.kind == FlowTrackerCheckKind.notTied).ids, ['w']);
      expect(kinds(tracker(p1Active: false)), [FlowTrackerCheckKind.notTied]);
    });

    test('a Done phase with an item that is not closed, more than one Active phase, missing sections', () {
      final done = userOps(tracker(), [FlowWireOp.updateItem('p1', {'state': 'done'})]);
      expect(flowTrackerChecks(done).singleWhere((c) => c.kind == FlowTrackerCheckKind.doneNotClosed).ids, ['s1']);
      final two = userOps(tracker(), [FlowWireOp.updateItem('p2', {'state': 'active'})]);
      expect(kinds(two), contains(FlowTrackerCheckKind.severalActive));
      final noInbox = userOps(tracker(), [FlowWireOp.removeItem('inbox')]);
      expect(kinds(noInbox), contains(FlowTrackerCheckKind.sections));
    });

    test('flowAiText shows structure, Type, Priority, proposals with their state and the checks', () {
      final d = tracker(more: [item('n2', order: 'n', title: 'No type', more: {'parent': 'inbox'})]);
      final p = TrackerProposal.filed(
        id: 'prop1',
        page: 'pg',
        box: 'bx',
        by: const TrackerProposalBy(steward: 'st', code: 'cd', label: 'Helper'),
        at: 5,
        reason: 'Move it\nnow',
        ops: [
          {'op': 'move', 'id': 'n2', 'parent': 'p1', 'expect': {'parent': 'inbox'}},
        ],
      );
      final text = flowAiText(d, proposals: [TrackerProposalView(p, deriveTrackerProposalState(p, box: d))]);
      expect(text, contains('Tracker (v1):'));
      expect(text, contains('- Phase "M1" · active · 1 open of cap 10 · exit "Ship it" (not confirmed)'));
      expect(text, contains('[In progress] Item s1 · feature · p1'));
      expect(text, contains('Proposals (1):'));
      expect(text, contains('- prop1 · open · by Helper · Move it⏎now'));
      expect(text, contains('Checks (1):'));
      expect(text, contains('1 item has no Type or no Priority.'));
      expect(flowAiText(flow(items: [item('a')])), isNot(contains('Tracker (')));
    });
  });

  group('merge', () {
    final base = tracker(level: 'write');
    const a1 = {'id': 'pr1', 'at': 100};
    FlowData withApplied(FlowData d, List<Map<String, Object?>> applied) => d.withTop({
      flowTrackerKey: {'v': 1, if (applied.isNotEmpty) 'applied': applied},
    });

    test('applied merges three-way as a set: an undo on one side and an approval on the other both hold', () {
      final b = withApplied(base, [a1]);
      final undone = withApplied(base, []);
      final approved = withApplied(b, [a1, {'id': 'pr2', 'at': 200}]);
      for (final r in [merged(b, undone, approved), merged(b, approved, undone)]) {
        expect(r!.trackerAppliedIds, {'pr2'});
      }
    });

    test('the same id approved on both sides keeps the later at, in both orders', () {
      final x = withApplied(base, [{'id': 'pr1', 'at': 100}]);
      final y = withApplied(base, [{'id': 'pr1', 'at': 300}]);
      for (final r in [merged(base, x, y), merged(base, y, x)]) {
        expect(r!.trackerApplied.single.at, 300);
      }
    });

    test('an undo on one side wins over a re-approval (a later at) on the other, in both orders', () {
      final b = withApplied(base, [a1]);
      final undone = withApplied(base, []);
      final again = withApplied(base, [{'id': 'pr1', 'at': 900}]);
      for (final r in [merged(b, undone, again), merged(b, again, undone)]) {
        expect(r!.trackerApplied, isEmpty);
      }
    });

    test('unknown keys in the tracker mark and in applied entries are kept', () {
      final x = base.withTop({
        flowTrackerKey: {'v': 1, 'x-future': {'k': 1}, 'applied': [{'id': 'pr1', 'at': 1, 'x-e': true}]},
      });
      final theirs = x.withTop({
        flowTrackerKey: {'v': 1, 'x-future': {'k': 1}, 'applied': [{'id': 'pr1', 'at': 1, 'x-e': true}, {'id': 'pr2', 'at': 2}]},
      });
      final r = merged(x, x.withTop({'x-top': 1}), theirs)!;
      expect(r.trackerMark!['x-future'], {'k': 1});
      expect(r.trackerApplied.map((e) => e.id), ['pr1', 'pr2']);
      expect((r.trackerMark!['applied']! as List).first, {'id': 'pr1', 'at': 1, 'x-e': true});
    });

    test('review: the later at wins, in both orders, with no conflict', () {
      final x = base.withTop({'review': {'at': 10, 'by': 'a', 'text': 'old'}});
      final y = base.withTop({'review': {'at': 20, 'by': 'b', 'text': 'new'}});
      for (final r in [merged(base, x, y), merged(base, y, x)]) {
        expect(r!.trackerReview!.text, 'new');
      }
      // The same time: the same result in both orders.
      final z = base.withTop({'review': {'at': 20, 'by': 'c', 'text': 'tie'}});
      expect(merged(base, y, z)!.trackerReview!.text, merged(base, z, y)!.trackerReview!.text);
    });

    test('two devices activating different phases conflict, in both orders; one activation merges', () {
      final b = tracker(p1Active: false);
      final m = userOps(b, [FlowWireOp.updateItem('p1', {'state': 'active'})]);
      final t = userOps(b, [FlowWireOp.updateItem('p2', {'state': 'active'})]);
      expect(merged(b, m, t), isNull);
      expect(merged(b, t, m), isNull);
      expect(merged(b, m, b)!.activePhases.single.id, 'p1');
      // A side that already had two (an import) doesn't conflict forever.
      final two = userOps(b, [FlowWireOp.updateItem('p1', {'state': 'active'}), FlowWireOp.updateItem('p2', {'state': 'active'})]);
      expect(merged(two, two, userOps(two, [FlowWireOp.updateItem('s1', {'title': 'x'})])), isNotNull);
    });

    test('a confirmation on one device and an edit of the exit line on the other leave it unconfirmed, in both orders', () {
      final m = userOps(base, [FlowWireOp.updateItem('p1', {'exitConfirmed': flowExitHash('Ship it')})]);
      final t = userOps(base, [FlowWireOp.updateItem('p1', {'exit': 'Ship it later'})]);
      for (final r in [merged(base, m, t), merged(base, t, m)]) {
        expect(r!.itemsById['p1']!.exit, 'Ship it later');
        expect(r.itemsById['p1']!.exitConfirmed, isFalse);
      }
    });

    test('setTracker on two devices merges as equal', () {
      final plain = flow(items: [item('a', order: 'm')]);
      final m = userOps(plain, [FlowWireOp.setTracker()]);
      final t = userOps(plain, [FlowWireOp.setTracker()]);
      expect(merged(plain, m, t), m);
      expect(merged(plain, t, m), m);
    });
  });

  group('an older build', () {
    // What a build that doesn't know the tracker writes for [item]: its known
    // keys in its order, then every other key in stored order.
    const oldKeys = ['id', 'title', 'notes', 'status', 'owner', 'start', 'end', 'progress', 'parent', 'group', 'color', 'shape', 'order', 'pos', 'pin'];
    Map<String, Object?> oldWrite(Map<String, Object?> m) => {
      for (final k in oldKeys)
        if (m.containsKey(k)) k: m[k],
      for (final e in m.entries)
        if (!oldKeys.contains(e.key)) e.key: e.value,
    };

    test('every new key survives a round trip byte for byte, in the order an older build writes them', () {
      final d = ok(swrite(tracker(), [add('Idea'), add('Other')]));
      final json = d.toJson();
      expect(json.containsKey(flowTrackerKey), isTrue);
      for (final r in json['items']! as List) {
        final m = (r as Map).cast<String, Object?>();
        expect(jsonEncode(oldWrite(m)), jsonEncode(m), reason: 'item ${m['id']}');
      }
      final again = FlowData.fromJson(jsonDecode(jsonEncode(json)));
      expect(jsonEncode(again.toJson()), jsonEncode(json));
    });

    test('an older build editing a title keeps kind, state, exit, brief and the top-level keys', () {
      final d = tracker().withTop({'review': {'at': 1, 'by': 'x', 'text': 't'}, flowTrackerKey: {'v': 1, 'applied': [{'id': 'a', 'at': 1}]}});
      final edited = d.withRecords(FlowKind.item, [
        for (final i in d.items) i.id == 'p1' ? i.withFields({'title': 'Renamed'}) : i,
      ]);
      expect(edited.itemsById['p1']!.fields['exit'], 'Ship it');
      expect(edited.top['review'], d.top['review']);
      expect(edited.top[flowTrackerKey], d.top[flowTrackerKey]);
    });
  });
}
