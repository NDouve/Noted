// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Faults the review of the tracker's core part found (7a): each test here
// failed on 2e0d11f8 before its fix.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_fixtures.dart';
import 'flow_proposals_test.dart' show day, entry, file, filed, record;
import 'flow_tracker_test.dart' show add, error, merged, ok, swrite, tracker, userOps, userRefusal;

void main() {
  final box = tracker(level: 'write');
  final addIdea = {'op': 'addItem', 'title': 'Idea', 'type': 'feature', 'priority': 'p2', 'parent': 'inbox'};

  group('B1 an item added in a call stays where Noted put it', () {
    test('a move, or a parent update, of a new item into a phase, under an item of a phase, or to the top level is refused', () {
      for (final later in [
        {'op': 'move', 'id': 'nx', 'parent': 'p1'},
        {'op': 'move', 'id': 'nx', 'parent': 's1'},
        {'op': 'move', 'id': 'nx', 'parent': null},
        {'op': 'updateItem', 'id': 'nx', 'fields': {'parent': 'p2'}},
        {'op': 'updateItem', 'id': 'nx', 'fields': {'parent': null}},
        {'op': 'move', 'id': 'nx', 'parent': 'triage'},
      ]) {
        final r = swrite(box, [add('New', more: {'id': 'nx'}), later]);
        // The expects of a change to a new item aren't asked for by the apply path.
        expect(r, isA<FlowOpError>(), reason: '$later');
        expect(error(r), contains('propose it instead'), reason: '$later');
      }
    });

    test('an item added in the call, then renamed, stays; so does one in a brief', () {
      final d = ok(swrite(box, [
        add('A', more: {'id': 'na'}),
        add('B', more: {'id': 'nb'}),
        {'op': 'updateItem', 'id': 'na', 'fields': {'title': 'A2'}},
      ]));
      expect(d.itemsById['na']!.title, 'A2');
      expect(d.itemsById['na']!.parent, d.items.singleWhere((i) => i.isBrief).id);
    });
  });

  group('R-1 the merged size counts what the merge puts back', () {
    test('a review on one side and notes on the other that together pass the limit conflict, in both orders', () {
      var base = box;
      final bare = base.encodedBytes;
      final pad = FlowLimits.bytes - 12 * 1024 - bare;
      base = base.withTop({'tracker': {'v': 1, 'x-pad': 'p' * pad}});
      final mine = base.withTop({'review': {'at': 5, 'by': 'a', 'text': 'r' * (8 * 1024)}});
      final theirs = userOps(base, [FlowWireOp.updateItem('s1', {'notes': 'n' * (8 * 1024)})]);
      expect(mine.encodedBytes, lessThanOrEqualTo(FlowLimits.bytes));
      expect(theirs.encodedBytes, lessThanOrEqualTo(FlowLimits.bytes));
      expect(merged(base, mine, theirs), isNull);
      expect(merged(base, theirs, mine), isNull);
      final small = base.withTop({'review': {'at': 5, 'by': 'a', 'text': 'r'}});
      expect(merged(base, small, theirs), isNotNull);
    });

    test('two flows already over the limit still merge, also when they are over only by the review', () {
      final base = box.withTop({
        'review': {'at': 1, 'by': 'a', 'text': 'r' * 8192},
        'x-pad': 'p' * (FlowLimits.bytes - box.encodedBytes - 1000),
      });
      // Over the limit already, so no op could make these.
      FlowData noted(String id) =>
          base.withRecords(FlowKind.item, [for (final i in base.items) i.id == id ? i.withFields({'notes': 'n' * 700}) as FlowItem : i]);
      final mine = noted('s1');
      final theirs = noted('s2');
      expect(mine.encodedBytes, greaterThan(FlowLimits.bytes));
      expect(merged(base, mine, theirs), isNotNull);
      expect(merged(base, theirs, mine), isNotNull);
    });
  });

  group('B3 an entry both sides don\'t hold stays removed', () {
    test('removed on one side, approved again (a later at) on the other: removed, in both orders, with the items', () {
      final b = box.withTop({'tracker': {'v': 1, 'applied': [{'id': 'pr1', 'at': 100}]}});
      final undone = userOps(b, [FlowWireOp.updateItem('s1', {'title': 'Undone'})]).withTop({'tracker': {'v': 1}});
      final again = b.withTop({'tracker': {'v': 1, 'applied': [{'id': 'pr1', 'at': 900}]}});
      for (final r in [merged(b, undone, again), merged(b, again, undone)]) {
        expect(r!.trackerApplied, isEmpty);
        expect(r.itemsById['s1']!.title, 'Undone');
      }
    });
  });

  group('B4 the same ops can be proposed again after an approval', () {
    test('an applied proposal is not a duplicate, by the box or by the ids given', () {
      final p = filed(file(box, [addIdea]));
      final done = approveForTest(box, p);
      expect(file(done, [addIdea], existing: [entry(p)]), isA<TrackerFiled>());
      expect(file(box, [addIdea], existing: [entry(p)], applied: {p.id}), isA<TrackerFiled>());
      expect(file(box, [addIdea], existing: [entry(p)]), isA<TrackerFiledAlready>());
    });
  });

  group('the ids of a setTracker are fixed when the proposal is filed', () {
    for (final (what, first) in [
      ('clears the Inbox', {'op': 'updateItem', 'id': 'inbox', 'fields': {'kind': null}, 'expect': {'kind': 'inbox'}}),
      ('clears the Triage', {'op': 'updateItem', 'id': 'triage', 'fields': {'kind': null}, 'expect': {'kind': 'triage'}}),
    ]) {
      test('one that first $what: two approvals merge as equal, with one Inbox and one Triage', () {
        final p = filed(file(box, [first, {'op': 'setTracker'}]));
        final a = approveForTest(box, p), b = approveForTest(box, p);
        for (final m in [merged(box, a, b), merged(box, b, a)]) {
          expect(m!.itemsOfKind('inbox'), hasLength(1));
          expect(m.itemsOfKind('triage'), hasLength(1));
          expect(m.items.length, a.items.length);
        }
      });
    }
  });

  group('B5 checks and text stay bounded at the item limit', () {
    test('2000 near-identical Inbox titles: few checks, short tracker text, a bounded proposals part', () {
      final many = tracker(more: [
        for (var n = 0; n < FlowLimits.items - 6; n++)
          item('i$n', title: 'Fix the login crash number $n', order: 'm${n.toString().padLeft(4, '0')}'.replaceAll('0', '5'), more: {'parent': 'inbox', 'type': 'bug', 'priority': 'p2'}),
      ]);
      expect(many.items.length, FlowLimits.items);
      final checks = flowTrackerChecks(many);
      expect(checks.length, lessThanOrEqualTo(30));
      final proposals = [
        for (var n = 0; n < 200; n++)
          TrackerProposalView(record('q$n', ops: {'op': 'addItem', 'id': 'z$n', 'title': 'T' * 400}), const TrackerProposalState(TrackerProposalStatus.pending)),
      ];
      final text = flowTrackerText(many, proposals: proposals)!;
      expect(text.length, lessThan(20000));
    });
  });

  group('B6 an unreadable tracker mark merges as one value', () {
    test('a newer or unreadable v, or an applied that is no list, conflicts when both sides changed it', () {
      for (final odd in [
        {'v': 2},
        {'v': 'x'},
        <String, Object?>{},
        {'v': 1, 'applied': 'no'},
      ]) {
        final b = box.withTop({'tracker': odd});
        final m = b.withTop({'tracker': {...odd, 'x-a': 1}});
        final t = b.withTop({'tracker': {...odd, 'x-b': 2}});
        expect(merged(b, m, t), isNull, reason: '$odd');
        expect(merged(b, t, m), isNull, reason: '$odd');
        expect(merged(b, m, b), m, reason: 'one side changed: taken');
      }
    });
  });

  group('N1 a proposal with Done and a writeReview can be filed', () {
    test('the dry run stamps the ops as approval does', () {
      final f = file(box, [
        {'op': 'setStatus', 'ids': ['s1'], 'status': 'done', 'expect': 'doing'},
        {'op': 'updateItem', 'id': 'p1', 'fields': {'state': 'done'}, 'expect': {'state': 'active'}},
        {'op': 'writeReview', 'text': 'Closed M1'},
      ]);
      expect(f, isA<TrackerFiled>(), reason: f is TrackerFilingRefused ? f.message : '');
      expect(trackerPhasesBecomingDone(box, (f as TrackerFiled).record).map((i) => i.id), ['p1']);
    });
  });

  group('N2 what a denied update leaves', () {
    test('the temporary file stays until removeTemps runs', () async {
      final dir = await Directory.systemTemp.createTemp('noted_denied_temp');
      addTearDown(() => dir.delete(recursive: true));
      final store = BinderStore(dir, retryDelay: Duration.zero);
      expect(await store.create(Binder.create(id: 'aa11', title: 'W', color: binderPalette.first)), BinderCreated.created);
      final d = BinderDelta(binderId: 'aa11', kind: BinderDeltaKind.cover, apply: (b) => b.withTitle('N'));
      final r = await store.update(d, stillAllowed: () => false);
      expect((r as BinderRefused).kind, BinderRefusal.denied);
      expect(d.temps, hasLength(1));
      expect(File(d.temps.single.path).existsSync(), isTrue);
      expect(await store.removeTemps(d), isEmpty);
      expect(dir.listSync().map((e) => e.path.split(RegExp(r'[\\/]')).last).where((n) => n.endsWith('.tmp')), isEmpty);
    });
  });

  group('N3 an unreadable at is left out of the age rules', () {
    test('it reads as null, not as 1970, and the view is not aged out', () {
      final d = box.withTop({'tracker': {'v': 1, 'applied': [{'id': 'pr1', 'at': 'soon'}]}});
      expect(d.trackerApplied.single.at, isNull);
      final p = record('pr1');
      final views = trackerProposalViews([entry(p)], pageId: 'pg', boxId: 'bx', box: d, now: 1000 * day);
      expect(views, hasLength(1));
      expect(views.single.state.status, TrackerProposalStatus.applied);
    });
  });

  group('N5 an unreadable element with the same id', () {
    test('a copy\'s record is not added beside it', () {
      const odd = TrackerProposalEntry('{"id":"a","state":"nope"}', null);
      final r = mergeTrackerProposals([odd], [[entry(record('a')), entry(record('b'))]]);
      expect(r.entries.map((e) => e.record?.id), [null, 'b']);
    });
  });

  group('N9 approval re-runs the filing checks', () {
    test('a record holding a removal is not applied', () {
      final bad = TrackerProposal.tryRead({...record('rm').json, 'ops': [{'op': 'removeItem', 'id': 's1'}]})!;
      expect(approveTrackerProposal(box, bad, at: 1), isA<FlowOpError>());
      expect(box.itemsById.containsKey('s1'), isTrue);
    });
  });

  group('N10 / N11 / N12 / N13', () {
    test('N10 a steward may not move a section or a phase, or change its parent', () {
      for (final o in [
        {'op': 'move', 'id': 'p2', 'after': 'p1', 'expect': {'order': 'd'}},
        {'op': 'move', 'id': 'inbox', 'parent': 's1', 'expect': {'parent': null}},
        {'op': 'updateItem', 'id': 'triage', 'fields': {'parent': 'inbox'}, 'expect': {'parent': null}},
      ]) {
        expect(error(swrite(box, [o])), contains('propose it instead'), reason: '$o');
      }
    });

    test('N11 a steward\'s setBrief with an id works only on an existing brief', () {
      final withBrief = tracker(level: 'write', more: [item('bf', order: 'z', more: {'parent': 'inbox', 'brief': <String, Object?>{}})]);
      expect(error(swrite(box, [
        {'op': 'setBrief', 'id': 's1', 'goal': 'g', 'expect': {'brief': null}},
      ])), contains('brief'));
      expect(ok(swrite(withBrief, [
        {'op': 'setBrief', 'id': 'bf', 'goal': 'g', 'expect': {'brief': <String, Object?>{}}},
      ])).itemsById['bf']!.brief, {'goal': 'g'});
      expect(error(swrite(box, [
        {'op': 'setBrief', 'id': 's1', 'goal': 'g', 'expect': {'brief': null}},
      ])), contains('no brief'));
    });

    test('N12 one of two Inboxes may go; the last one may not', () {
      final two = tracker(more: [item('inbox2', title: 'Inbox 2', order: 'a2', more: {'kind': 'inbox'})]);
      expect(userRefusal(two, [FlowWireOp.removeItem('inbox2')]), isNull);
      expect(userRefusal(two, [FlowWireOp.removeItem('inbox')]), isNull);
      expect(userRefusal(two, [FlowWireOp.removeItem('inbox'), FlowWireOp.removeItem('inbox2')]), 'A tracker keeps its Inbox.');
    });

    test('N13 becoming a phase that is done is checked whatever order the steps come in', () {
      final d = tracker(more: [item('x', title: 'X', order: 'e', more: {'state': 'done'})]);
      // `state` first, then `kind`: the second step makes it a Done phase with no exit line.
      expect(userRefusal(d, [FlowWireOp.updateItem('x', {'kind': 'phase'})]), contains('exit line'));
    });
  });

  group('N15 text a hidden page could carry goes through linkTarget', () {
    test('exit, brief and review.text in the snapshot and in the data', () {
      const link = '[secret](noted:page/hidden)';
      final d = tracker(more: [item('bf', order: 'z', more: {'parent': 'inbox', 'brief': {'goal': 'See $link', 'outcome': link, 'exit': link}})])
          .withTop({'review': {'at': 1, 'by': 'x', 'text': 'Look at $link'}});
      final p1 = d.itemsById['p1']!.withFields({'exit': 'Read $link first'}) as FlowItem;
      final shown = d.withRecords(FlowKind.item, [for (final i in d.items) i.id == 'p1' ? p1 : i]);
      final text = flowAiText(shown, linkTarget: (h) => h.contains('hidden') ? null : h);
      expect(text, isNot(contains('noted:page/hidden')));
      expect(text, contains('Read secret first'));
      expect(flowAiText(shown), contains('noted:page/hidden'));
      expect(jsonEncode(shown.toJson()), contains('noted:page/hidden'));
    });
  });

  group('B2 / N4 the copy check asks for the age of the approval', () {
    test('a record the file lacks is held only more than 30 days after its approval; a copy that can\'t be read holds nothing', () {
      final a = entry(record('a'));
      expect(binderHoldsTrackerRecords(const [], [a], appliedAt: {'a': 99 * day}, now: 100 * day), isFalse);
      expect(binderHoldsTrackerRecords(const [], [a], appliedAt: {'a': 60 * day}, now: 100 * day), isTrue);
      expect(binderHoldsTrackerRecords(const [], null, now: 100 * day), isFalse);
    });
  });

  group('N7 the exit line the user was shown', () {
    final done = filed(file(box, [
      {'op': 'setStatus', 'ids': ['s1'], 'status': 'done', 'expect': 'doing'},
      {'op': 'updateItem', 'id': 'p1', 'fields': {'state': 'done'}, 'expect': {'state': 'active'}},
    ]));

    test('a hash of the text shown confirms it; one of another text is refused', () {
      final shown = flowExitHash('Ship it');
      expect(approveTrackerProposal(box, done, at: 1, confirmedExits: {'p1': shown}), isA<FlowOpsApplied>());
      final changed = userOps(box, [FlowWireOp.updateItem('p1', {'exit': 'Ship it, and more'})]);
      final r = approveTrackerProposal(changed, done, at: 1, confirmedExits: {'p1': shown});
      expect((r as FlowOpError).message, contains('changed since it was shown'));
    });
  });

  group('N8 the list of changes shows what they do', () {
    test('every op and field, each id looked up in its own list; nothing is cut', () {
      final d = box
          .withRecords(FlowKind.item, [...box.items, item('doing', title: 'Wrong: an item with a status id', order: 'zz')])
          .withRecords(FlowKind.group, [FlowGroup({'id': 'g1', 'name': 'Lane A', 'order': 'a'})]);
      final long = ('long ' * 100).trimRight();
      final lines = describeTrackerOps([
        {'op': 'setStatus', 'ids': ['s1', 's2'], 'status': 'doing'},
        {'op': 'updateItem', 'id': 's1', 'fields': {'title': 'New title', 'priority': 'p0', 'group': 'g1', 'status': 'doing'}},
        {'op': 'move', 'id': 's1', 'parent': null},
        {'op': 'move', 'id': 's2', 'parent': 'p2', 'after': 's1'},
        {'op': 'writeReview', 'text': long},
        {'op': 'addItem', 'id': 'n1', 'title': 'Fresh', 'parent': 'inbox', 'exit': 'Done when X', 'cap': 4, 'start': '2026-01-01', 'end': '2026-02-01', 'owner': 'Me', 'notes': 'Some notes', 'status': 'blocked'},
        {'op': 'addStatus', 'id': 'st', 'label': 'Review', 'done': true},
        {'op': 'addLink', 'from': 'n1', 'to': 's1', 'kind': 'depends'},
        {'op': 'removeStatus', 'id': 'blocked', 'reassignTo': 'doing'},
      ], box: d);
      expect(lines, [
        'setStatus: ids = "Item s1", "Item s2", status = "In progress"',
        'updateItem "Item s1": title = "New title", priority = "p0", group = "Lane A", status = "In progress"',
        'move "Item s1": parent = the top level',
        'move "Item s2": parent = "M2", after = "Item s1"',
        'writeReview: text = "$long"',
        'addItem: title = "Fresh", parent = "Inbox", exit = "Done when X", cap = 4, start = "2026-01-01", end = "2026-02-01", owner = "Me", notes = "Some notes", status = "Blocked"',
        'addStatus: label = "Review", done = true',
        'addLink: from = "Fresh", to = "Item s1", kind = "depends"',
        'removeStatus "Blocked": reassignTo = "In progress"',
      ]);
    });

    test('telling: every reference to an item of a shared title says where it is, added items counted', () {
      final d = FlowData(
        statuses: flowTrackerStatuses(),
        items: [
          item('inbox', title: 'Inbox', order: 'a', more: {'kind': 'inbox'}),
          item('p1', title: 'M1', order: 'b', more: {'kind': 'phase', 'state': 'active'}),
          item('x1', title: 'Fix', order: 'a', more: {'parent': 'inbox'}),
          item('x2', title: 'Fix', order: 'a', more: {'parent': 'p1'}),
          item('y1', title: 'Fix', order: 'b', more: {'parent': 'p1'}),
          item('z1', title: 'Solo', order: 'c'),
        ],
      );
      final ops = [
        {'op': 'updateItem', 'id': 'x1', 'fields': {'priority': 'p0'}},
        {'op': 'setStatus', 'ids': ['x2', 'z1'], 'status': 'doing'},
        {'op': 'move', 'id': 'z1', 'parent': 'x1', 'after': 'x2'},
        {'op': 'addItem', 'id': 'n1', 'title': 'Solo', 'parent': 'p1', 'suggestedPhase': 'p1'},
        {'op': 'updateItem', 'id': 'z1', 'fields': {'parent': 'n1'}},
        {'op': 'addLink', 'from': 'x1', 'to': 'n1', 'kind': 'depends'},
      ];
      expect(describeTrackerOps(ops, box: d, telling: true), [
        'updateItem "Fix" (under "Inbox"): priority = "p0"',
        'setStatus: ids = "Fix" (under "M1", id "x2"), "Solo", status = "In progress"',
        'move "Solo": parent = "Fix" (under "Inbox"), after = "Fix" (under "M1", id "x2")',
        'addItem: title = "Solo", parent = "M1", suggestedPhase = "M1"',
        'updateItem "Solo" (under "Fix"): parent = "Solo" (under "M1")',
        'addLink: from = "Fix" (under "Inbox"), to = "Solo" (under "M1"), kind = "depends"',
      ]);
      // Without it nothing changes.
      expect(describeTrackerOps(ops, box: d).first, 'updateItem "Fix": priority = "p0"');
    });

    test('telling: twins under two parents that are displayed alike get their ids, two parents titled alike', () {
      final d = FlowData(
        statuses: flowTrackerStatuses(),
        items: [
          item('a', title: 'Phase', order: 'a'),
          item('b', title: 'Phase', order: 'b'),
          item('x1', title: 'Fix', order: 'a', more: {'parent': 'a'}),
          item('x2', title: 'Fix', order: 'a', more: {'parent': 'b'}),
        ],
      );
      final lines = describeTrackerOps([
        {'op': 'updateItem', 'id': 'x1', 'fields': {'priority': 'p0'}},
        {'op': 'updateItem', 'id': 'x2', 'fields': {'priority': 'p0'}},
      ], box: d, telling: true);
      expect(lines[0], 'updateItem "Fix" (under "Phase", id "x1"): priority = "p0"');
      expect(lines[1], 'updateItem "Fix" (under "Phase", id "x2"): priority = "p0"');
    });

    test('T-5: fillers, variation selectors, tag characters and controls are shown; an emoji keeps its joiner and selector', () {
      for (final c in [0x115F, 0x1160, 0x2800, 0x3164, 0xFFA0, 0xFE00, 0xFE0E, 0xFE0F, 0xE0100, 0xE01EF, 0xE0001, 0xE007F, 0x01, 0x7F, 0x9F, 0x200D]) {
        final shown = flowShowInvisible('A${String.fromCharCode(c)}B');
        expect(shown, contains('‹U+'), reason: 'U+${c.toRadixString(16)} after a letter is shown');
        expect(shown, isNot(contains(String.fromCharCode(c))));
      }
      final family = '\u{1F468}‍\u{1F469}‍\u{1F467}';
      expect(flowShowInvisible(family), family, reason: 'a joined emoji is as written');
      expect(flowShowInvisible('❤️ ok'), '❤️ ok');
      expect(flowShowInvisible('1‍2'), contains('U+200D'), reason: 'digits are no emoji');
      expect(flowShowInvisible('\u{1F600}‍A'), contains('U+200D'), reason: 'a joiner needs an emoji on both sides');
    });

    test('U-3: a variation selector after a digit, # or * stays only with the keycap mark after it', () {
      String s(List<int> r) => String.fromCharCodes(r);
      for (final base in [0x31, 0x23, 0x2A]) {
        final keycap = s([base, 0xFE0F, 0x20E3]);
        expect(flowShowInvisible(keycap), keycap, reason: 'a keycap is as written');
        expect(flowShowInvisible(s([base, 0xFE0F, 0x32])), contains('U+FE0F'), reason: 'no keycap mark: the selector is shown');
        expect(flowShowInvisible(s([base, 0xFE0F])), contains('U+FE0F'), reason: 'at the end too');
      }
      final heart = s([0x2764, 0xFE0F]);
      expect(flowShowInvisible('$heart ok'), '$heart ok', reason: 'a heart keeps its selector');
    });

    test('invisible characters and odd spaces in a title are shown, so look-alike titles differ', () {
      final d = FlowData(
        statuses: flowTrackerStatuses(),
        items: [
          item('a', title: 'Fix', order: 'a'),
          item('b', title: 'Fix​', order: 'b'),
          item('c', title: ' Fix', order: 'c'),
          item('d', title: 'Fix‎', order: 'd'),
        ],
      );
      final lines = describeTrackerOps([
        for (final id in ['a', 'b', 'c', 'd']) {'op': 'removeItem', 'id': id},
      ], box: d);
      expect(lines.toSet(), hasLength(4), reason: '$lines');
      expect(lines[1], contains('U+200B'));
      expect(lines[2], contains('␣Fix'));
      expect(lines[3], contains('U+200E'));
    });

    test('flowTrackerText: an ordinary box has a section only for its proposals', () {
      final plain = FlowData.empty();
      expect(flowTrackerText(plain), isNull);
      final p = TrackerProposal.filed(
        id: 'pm1',
        page: 'p',
        box: 'b',
        by: const TrackerProposalBy(steward: 's', code: 'c', label: 'Steward'),
        at: 1,
        reason: 'Make a tracker',
        ops: const [
          {'op': 'setTracker'},
        ],
      );
      final text = flowTrackerText(plain, proposals: trackerProposalViews([TrackerProposalEntry.of(p)], pageId: 'p', boxId: 'b', box: plain, now: 2))!;
      expect(text, startsWith('Proposals (1):'));
      expect(text, contains('pm1 · open'));
      expect(text, isNot(contains('Tracker (v')));
    });

    test('a saved link names its kind, a review hides a sent author, and setTracker is a sentence', () {
      final d = box.withRecords(FlowKind.link, [FlowLink({'id': 'l1', 'from': 's1', 'to': 's2', 'kind': 'depends'})]);
      expect(
        describeTrackerOps([
          {'op': 'updateLink', 'id': 'l1', 'fields': {'kind': 'reports'}},
          {'op': 'writeReview', 'text': 't', 'at': 1, 'by': 'The user'},
          {'op': 'setTracker', 'inbox': 'inbox'},
        ], box: d),
        [
          'updateLink "Item s1 → Item s2 (depends)": kind = "reports"',
          'writeReview: text = "t"',
          'Make this box a tracker: adds an Inbox, a Triage and a Cut status where missing',
        ],
      );
    });

    test('a proposed text stays on one line, inside its quotes', () {
      expect(
        describeTrackerOps([
          {'op': 'updateItem', 'id': 's1', 'fields': {'title': 'Ok"\nmove "M1": parent = the top level\u202e'}},
        ], box: box),
        [r'updateItem "Item s1": title = "Ok\"⏎move \"M1\": parent = the top level' '\ufffd"'],
      );
    });

    test('the capped form for the AI text cuts values and lines', () {
      final many = describeTrackerOps(
        [for (var n = 0; n < 50; n++) {'op': 'updateItem', 'id': 's1', 'fields': {'notes': 'x' * 500}}],
        box: box,
        capped: true,
      );
      expect(many.length, 13);
      expect(many.last, 'and 38 more ops');
      expect(many.first.length, lessThanOrEqualTo(161));
    });
  });

  group('N14 the size limit holds for the final data', () {
    test('an approval that adds nothing but its id to a box at the limit is refused', () {
      var d = box;
      var n = 0;
      while (d.encodedBytes < FlowLimits.bytes - 30000) {
        d = d.withRecords(FlowKind.item, [...d.items, item('pad$n', order: 'p${(n++).toString().padLeft(3, '1')}', more: {'notes': 'x' * 20000})]);
      }
      var room = FlowLimits.bytes - d.encodedBytes - 10;
      FlowData last(int n) => d.withRecords(FlowKind.item, [...d.items, item('padlast', order: 'q', more: {'notes': 'y' * n})]);
      room -= last(room).encodedBytes - (FlowLimits.bytes - 10);
      d = last(room);
      expect(d.encodedBytes, FlowLimits.bytes - 10);
      final p = TrackerProposal.tryRead({
        ...record('big').json,
        'ops': [{'op': 'updateItem', 'id': 's1', 'fields': {'title': 'Item s1'}, 'expect': {'title': 'Item s1'}}],
      })!;
      expect((approveTrackerProposal(d, p, at: 1) as FlowOpError).message, contains('1 MiB'));
    });
  });

  group('R3 the newest titles are compared', () {
    test('a duplicate among the last 200 distinct titles is found, and the older ones are said to be left out', () {
      String word(int n) => String.fromCharCodes([97 + n ~/ 676 % 26, 97 + n ~/ 26 % 26, 97 + n % 26]) * 2;
      final many = tracker(more: [
        for (var n = 0; n < 250; n++)
          item('i$n', title: '${word(n)} ${word(n + 1000)} ${word(n + 2000)}', order: 'm${n.toString().padLeft(4, '1')}', more: {'parent': 'inbox', 'type': 'bug', 'priority': 'p2'}),
        item('dup', title: '${word(249)} ${word(1249)} ${word(2249)} again', order: 'n1', more: {'parent': 'inbox', 'type': 'bug', 'priority': 'p2'}),
      ]);
      final checks = flowTrackerChecks(many).where((c) => c.kind == FlowTrackerCheckKind.possibleDuplicate).toList();
      expect(checks.any((c) => c.ids.contains('dup') && c.ids.contains('i249')), isTrue);
      expect(checks.any((c) => c.message.startsWith('51 of 251 ')), isTrue);
    });
  });

  group('R4 a phase becoming Done is the same rule as the user check', () {
    test('an item that was no phase but has state done is listed when it becomes a phase', () {
      final d = tracker(more: [item('x', title: 'X', order: 'e', more: {'state': 'done', 'exit': 'Ok'})]);
      final p = TrackerProposal.tryRead({
        ...record('kk').json,
        'ops': [{'op': 'updateItem', 'id': 'x', 'fields': {'kind': 'phase'}, 'expect': {'kind': null}}],
      })!;
      expect(trackerPhasesBecomingDone(d, p).map((i) => i.id), ['x']);
    });
  });

  test('the AI text says a state in plain words', () {
    expect(TrackerProposalStatus.values.map((s) => s.word), ['open', 'out of date', 'applied', 'rejected', 'gone', 'waiting']);
  });

  group('R2 a filtered exit line keeps its confirmation', () {
    test('the phase is shown confirmed when the saved line is, though the shown line was filtered', () {
      const line = 'Read [x](noted:page/hidden)';
      var d = box.withRecords(FlowKind.item, [for (final i in box.items) i.id == 'p1' ? i.withFields({'exit': line}) as FlowItem : i]);
      d = userOps(d, [FlowWireOp.updateItem('p1', {'exitConfirmed': flowExitHash(line)})]);
      expect(d.itemsById['p1']!.exitConfirmed, isTrue);
      final text = flowAiText(d, linkTarget: (h) => h.contains('hidden') ? null : h);
      expect(text, contains('(confirmed)'));
      expect(text, isNot(contains('not confirmed')));
    });

    test('a bare address whose scheme is not in lower case is filtered only when asked', () {
      const line = 'Read NOTED:page/hidden';
      final d = box.withRecords(FlowKind.item, [for (final i in box.items) i.id == 'p1' ? i.withFields({'exit': line}) as FlowItem : i]);
      String? target(String h) => h.contains('hidden') ? null : h;
      expect(flowAiText(d, linkTarget: target), contains(line));
      expect(flowTrackerText(d, linkTarget: target), contains(line));
      expect(flowAiText(d, linkTarget: target, anyCase: true), isNot(contains('hidden')));
    });
  });

}

FlowData approveForTest(FlowData d, TrackerProposal p) => ((approveTrackerProposal(d, p, at: 5) as FlowOpsApplied).data);
