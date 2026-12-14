// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The approval question follows a proposal's own ops: what an op names is
// named as the ops before it leave the box (applied by the core), names that
// look the same are told apart, and what looks the same only by invisible
// characters is made visible.

import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/src/tracker_words.dart';
import 'package:noted_core/noted_core.dart';

import 'tracker_test_support.dart';

void main() {
  final box = trackerFlow();
  List<String> say(List<Object?> ops, [FlowData? d]) =>
      trackerOpSentences(ops, d ?? box);

  FlowItem item(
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

  test('two statuses that swap names: a later op names the status as the earlier ones left it', () {
    final out = say([
      {
        'op': 'updateStatus',
        'id': 'todo',
        'fields': {'label': 'Done'},
      },
      {
        'op': 'updateStatus',
        'id': 'done',
        'fields': {'label': 'Not started'},
      },
      {
        'op': 'setStatus',
        'ids': ['w1'],
        'status': 'done',
      },
    ]);
    expect(
      out[2],
      'Set the status of "Fix crash" to "Not started" (counts as done)',
      reason: 'the status with the id `done` is called Not started now',
    );
    final d = applyFlowOps(box, [
      for (final o in parseFlowOps([
        {
          'op': 'updateStatus',
          'id': 'todo',
          'fields': {'label': 'Done'},
        },
        {
          'op': 'updateStatus',
          'id': 'done',
          'fields': {'label': 'Not started'},
        },
        {
          'op': 'setStatus',
          'ids': ['w1'],
          'status': 'done',
        },
      ]))
        o,
    ]) as FlowOpsApplied;
    expect(d.data.statusOf(d.data.itemsById['w1']!)!.label, 'Not started');
  });

  test(
    'a status added first is the first status of the item added after it',
    () {
      final out = say([
        {'op': 'addStatus', 'id': 'shipped', 'label': 'Shipped', 'after': null},
        {'op': 'addItem', 'id': 'n1', 'title': 'New', 'parent': 'inbox'},
      ]);
      expect(out[1], contains('status "Shipped", the first'));
      expect(out[1], isNot(contains('Not started')));
    },
  );

  test('a renamed lane has its new name; lanes and statuses with one name are told apart', () {
    final d = FlowData(
      statuses: [
        FlowStatus(const {
          'id': 'a',
          'label': 'Review',
          'done': false,
          'order': 'a',
        }),
        FlowStatus(const {
          'id': 'b',
          'label': 'Review',
          'done': true,
          'order': 'b',
        }),
        FlowStatus(const {
          'id': 'c',
          'label': 'Review',
          'done': true,
          'order': 'c',
        }),
      ],
      groups: [
        FlowGroup(const {'id': 'g1', 'name': 'Team', 'order': 'a'}),
        FlowGroup(const {'id': 'g2', 'name': 'Team', 'order': 'b'}),
      ],
      items: [
        item('x', 'X', 'a', {'status': 'a'}),
      ],
      links: const [],
    );
    final out = say([
      {
        'op': 'updateGroup',
        'id': 'g1',
        'fields': {'name': 'Crew'},
      },
      {'op': 'move', 'id': 'x', 'group': 'g1'},
      {'op': 'move', 'id': 'x', 'group': 'g2'},
      {
        'op': 'setStatus',
        'ids': ['x'],
        'status': 'a',
      },
      {
        'op': 'setStatus',
        'ids': ['x'],
        'status': 'b',
      },
      {
        'op': 'setStatus',
        'ids': ['x'],
        'status': 'c',
      },
    ], d);
    expect(out[1], 'Move "X" into lane "Crew"');
    expect(
      out[2],
      'Move "X" into lane "Team" (lane 2 of 2)',
      reason: 'only one lane is called Team now',
    );
    expect(out[3], contains('"Review" (does not count as done)'));
    expect(out[4], contains('"Review" (counts as done, id "b")'));
    expect(out[5], contains('"Review" (counts as done, id "c")'));
  });

  test('the "was" of a change is what the earlier ops left: after addItem, setStatus, setDates, setBrief', () {
    final out = say([
      {
        'op': 'addItem',
        'id': 'n1',
        'title': 'New',
        'parent': 'inbox',
        'priority': 'p2',
        'status': 'todo',
      },
      {
        'op': 'updateItem',
        'id': 'n1',
        'fields': {'priority': 'p1'},
      },
      {
        'op': 'setStatus',
        'ids': ['n1'],
        'status': 'doing',
      },
      {
        'op': 'updateItem',
        'id': 'n1',
        'fields': {'status': 'done'},
      },
      {
        'op': 'setDates',
        'id': 'n1',
        'start': '2026-01-01',
        'end': '2026-01-05',
      },
      {
        'op': 'updateItem',
        'id': 'n1',
        'fields': {'start': '2026-01-02'},
      },
    ]);
    expect(out[1], contains('Priority P2 → P1'));
    expect(out[3], contains('Status "In progress" → "Done"'));
    expect(out[5], contains('Start "2026-01-01" → "2026-01-02"'));
    final r = trackerOutOfDateReason(
      TrackerProposal.filed(
        id: 'p00000000000001',
        page: 'p',
        box: 'b',
        by: const TrackerProposalBy(steward: 's', code: 'c', label: 'S'),
        at: 1,
        reason: 'r',
        ops: [
          {
            'op': 'setStatus',
            'ids': ['w1'],
            'status': 'doing',
          },
          {
            'op': 'updateItem',
            'id': 'w1',
            'fields': {'priority': 'p0'},
            'expect': {'status': 'doing', 'priority': 'p2'},
          },
        ],
      ),
      box,
    );
    expect(
      r,
      '"Fix crash": Priority is P1 now, not P2',
      reason: 'judged on the box as the first op leaves it',
    );
  });

  test(
    "a tracker's own rows made by setTracker are named in the ops after it",
    () {
      final plain = FlowData(
        statuses: FlowData.defaultStatuses(),
        groups: const [],
        items: [item('a', 'A', 'a')],
        links: const [],
      );
      final out = say([
        {'op': 'setTracker', 'inbox': 'ibx', 'triage': 'trg', 'cut': 'cutx'},
        {'op': 'addItem', 'id': 'n1', 'title': 'Idea', 'parent': 'ibx'},
        {'op': 'move', 'id': 'n1', 'parent': 'trg'},
        {
          'op': 'setStatus',
          'ids': ['n1'],
          'status': 'cutx',
        },
      ], plain);
      expect(out[1], startsWith('Add "Idea" to "Inbox"'));
      expect(out[2], 'Move "Idea" to "Triage"');
      expect(out[3], 'Set the status of "Idea" to "Cut"');
    },
  );

  test('an op that does not apply: the ops after it are shown as raw text', () {
    final out = say([
      {'op': 'removeItem', 'id': 'nothing'},
      {
        'op': 'updateItem',
        'id': 'w1',
        'fields': {'title': 'Other', 'notes': 'a\u200Bb'},
      },
    ]);
    expect(out[0], 'Remove item "nothing"');
    expect(out[1], startsWith('Not checked against the box'));
    expect(out[1], contains('"Other"'));
    expect(out[1], contains('U+200B'), reason: 'a hidden character shows in raw text too');
  });

  test('titles that look the same only by invisible characters are told apart, visibly', () {
    final d = FlowData(
      statuses: FlowData.defaultStatuses(),
      groups: const [],
      items: [
        item('a', 'Same', 'a'),
        item('b', 'Same​', 'b'),
        item('c', 'Same‎', 'c'),
        item('d', ' Same', 'd'),
        item('e', 'Same ', 'e'),
        item('f', 'Sa  me', 'f'),
        item('g', 'Sa me', 'g'),
      ],
      links: const [],
    );
    final names = [
      for (final id in 'abcdefg'.split(''))
        say([
          {'op': 'removeItem', 'id': id},
        ], d).single,
    ];
    expect(
      names.toSet(),
      hasLength(7),
      reason: 'no two sentences look the same: $names',
    );
    expect(names[1], contains('U+200B'));
    expect(names[2], contains('U+200E'));
    expect(names[3], contains('␣Same'));
    expect(names[4], contains('Same␣'));
    expect(names[5], contains('Sa␣␣me'));
    expect(names[6], 'Remove "Sa me"');
  });

  test('a link is named by the items it joins, not by ids', () {
    final d = FlowData(
      statuses: FlowData.defaultStatuses(),
      groups: const [],
      items: [item('a', 'Alpha', 'a'), item('b', 'Beta', 'b')],
      links: [
        FlowLink(const {'id': 'l1', 'from': 'a', 'to': 'b', 'kind': 'depends'}),
      ],
    );
    final out = say([
      {
        'op': 'updateLink',
        'id': 'l1',
        'fields': {'label': 'x'},
      },
      {'op': 'removeLink', 'id': 'l1'},
    ], d);
    expect(out[0], startsWith('Change the link "Alpha" → "Beta"'));
    expect(out[1], 'Remove the link "Alpha" → "Beta"');
    expect(out.join(), isNot(contains('l1')));
  });

  test('50 ops on 1,950 items are worded in a few seconds', () {
    final big = FlowData(
      statuses: FlowData.defaultStatuses(),
      groups: const [],
      items: [
        for (var i = 0; i < 1950; i++)
          item('i$i', 'Item ${i % 700}', i.toString().padLeft(5, '0')),
      ],
      links: const [],
    );
    final ops = [
      for (var k = 0; k < 50; k++)
        k.isEven
            ? {
                'op': 'addItem',
                'id': 'n$k',
                'title': 'Item $k',
                'parent': 'i${k * 7}',
              }
            : {
                'op': 'updateItem',
                'id': 'i${k * 11}',
                'fields': {'title': 'Renamed $k'},
              },
    ];
    final w = Stopwatch()..start();
    final out = say(ops, big);
    w.stop();
    // ignore: avoid_print
    print('[words] 50 ops on 1950 items: ${w.elapsedMilliseconds} ms');
    expect(out.where((s) => s.startsWith('Not checked')), isEmpty);
    expect(w.elapsedMilliseconds, lessThan(10000));
  });

  // The random comparison: every status, lane, item and parent a sentence names
  // is, by name, the one in the state the op refers to, and names that look
  // the same are told apart.
  test('2,000 accepted proposals, fixed seeds: each sentence names what the state has', () {
    const names = ['Done', 'Not started', 'Review', 'Alpha', 'Beta', 'Same'];
    var accepted = 0;
    for (var seed = 0; accepted < 2000; seed++) {
      final rnd = Random(seed);
      var state = FlowData(
        statuses: [
          FlowStatus(const {
            'id': 'todo',
            'label': 'Not started',
            'done': false,
            'order': 'a',
          }),
          FlowStatus(const {
            'id': 'done',
            'label': 'Done',
            'done': true,
            'order': 'b',
          }),
        ],
        groups: [
          FlowGroup(const {'id': 'g0', 'name': 'Alpha', 'order': 'a'}),
        ],
        items: [
          item('i0', 'Alpha', 'a'),
          item('i1', 'Beta', 'b', {'parent': 'i0'}),
          item('i2', 'Same', 'c'),
          item('i3', 'Same', 'd', {'parent': 'i0'}),
        ],
        links: const [],
      );
      final start = state;
      var next = 0;
      String pick(Iterable<String> ids) =>
          ids.elementAt(rnd.nextInt(ids.length));
      final count = 1 + rnd.nextInt(6);
      final ops = <Map<String, Object?>>[];
      for (var tries = 0; ops.length < count && tries < 60; tries++) {
        final n = next++;
        final nm = names[rnd.nextInt(names.length)];
        final itemId = pick(state.items.map((i) => i.id));
        final statusId = pick(state.statuses.map((s) => s.id));
        final r = rnd.nextInt(12);
        Map<String, Object?> op;
        List<(String, String)> ref;
        switch (r) {
          case 0 || 1:
            op = {
              'op': 'updateStatus',
              'id': statusId,
              'fields': {'label': nm},
            };
            ref = [('status', statusId)];
          case 2:
            op = {
              'op': 'addStatus',
              'id': 's$n',
              'label': nm,
              if (rnd.nextBool()) 'after': null,
            };
            ref = [];
          case 3:
            op = {'op': 'addGroup', 'id': 'g$n', 'name': nm};
            ref = [];
          case 4:
            final g = pick(state.groups.map((g) => g.id));
            op = {
              'op': 'updateGroup',
              'id': g,
              'fields': {'name': nm},
            };
            ref = [('lane', g)];
          case 5 || 6:
            final parent = pick(state.items.map((i) => i.id));
            final withStatus = rnd.nextBool();
            op = {
              'op': 'addItem',
              'id': 'n$n',
              'title': nm,
              'parent': parent,
              if (withStatus) 'status': statusId,
            };
            ref = [
              ('item', parent),
              ('status', withStatus ? statusId : state.statuses.first.id),
            ];
          case 7:
            op = {
              'op': 'setStatus',
              'ids': [itemId],
              'status': statusId,
            };
            ref = [('item', itemId), ('status', statusId)];
          case 8:
            final parent = pick(state.items.map((i) => i.id));
            op = {'op': 'move', 'id': itemId, 'parent': parent};
            ref = [('item', itemId), ('item', parent)];
          case 10:
            op = {'op': 'removeItem', 'id': itemId};
            ref = [('item', itemId)];
          case 11:
            final to = pick(state.items.map((i) => i.id));
            op = {
              'op': 'addLink',
              'id': 'l$n',
              'from': itemId,
              'to': to,
              'kind': 'depends',
            };
            ref = [('item', itemId), ('item', to)];
          default:
            op = {
              'op': 'updateItem',
              'id': itemId,
              'fields': {'title': nm},
            };
            ref = [('item', itemId)];
        }
        final res = applyFlowOps(state, [FlowWireOp.fromJson(op)]);
        if (res is! FlowOpsApplied) continue;
        // The sentence is checked against the state before the op.
        final before = state;
        final sentence = trackerOpSentences([...ops, op], start).last;
        for (final (kind, id) in ref) {
          final label = switch (kind) {
            'status' => before.statusesById[id]!.label,
            'lane' => before.groupsById[id]!.name,
            _ => before.itemsById[id]!.title,
          };
          expect(
            sentence,
            contains(trackerQuoted(label)),
            reason:
                'seed $seed: $sentence names the $kind $id as "$label" in the state before',
          );
          final alike = switch (kind) {
            'status' => before.statuses.where((s) => s.label == label).length,
            'lane' => before.groups.where((g) => g.name == label).length,
            _ => before.items.where((i) => i.title == label).length,
          };
          if (alike > 1) {
            expect(
              sentence,
              anyOf(
                contains('${trackerQuoted(label)} ('),
                contains('the new ${trackerQuoted(label)}'),
                contains('the existing ${trackerQuoted(label)}'),
              ),
              reason: 'seed $seed: $sentence: twins of "$label" are told apart',
            );
          }
        }
        ops.add(op);
        state = (res).data;
      }
      // The whole proposal: an id on a line is also on the line that adds it (or
      // the thing was in the box); a mark ("the new …") is on the line that adds
      // it; and two lines about different things never read the same.
      final lines = trackerOpSentences(ops, start);
      final before = {
        for (final i in start.items) i.id,
        for (final s in start.statuses) s.id,
        for (final g in start.groups) g.id,
        for (final l in start.links) l.id,
      };
      for (var k = 0; k < lines.length; k++) {
        for (final mt in RegExp(r'id "([^"]+)"').allMatches(lines[k])) {
          final id = mt.group(1)!;
          if (before.contains(id)) continue;
          final adder = [
            for (var j = 0; j <= k; j++)
              if (ops[j]['id'] == id) j,
          ];
          expect(
            adder,
            isNotEmpty,
            reason:
                'seed $seed: line ${k + 1} shows id "$id" that nothing introduced: ${lines.join(' | ')}',
          );
          expect(
            lines[adder.first],
            contains('id "$id"'),
            reason:
                'seed $seed: the line that adds "$id" carries the id: ${lines.join(' | ')}',
          );
        }
        for (final mt in RegExp(
          r'the new (?:status |lane )?("(?:[^"\\]|\\.)*")',
        ).allMatches(lines[k])) {
          final q = mt.group(1)!;
          // By its name at the time (a thing renamed since is the one the add line named).
          final earlier = [
            for (var j = 0; j <= k; j++)
              if (lines[j].startsWith('Add the new ') ||
                  (ops[j]['op'] == 'setTracker' &&
                      lines[j].contains('the new ')))
                j,
          ];
          expect(
            earlier,
            isNotEmpty,
            reason:
                'seed $seed: line ${k + 1} calls something "the new $q" that no earlier line marks: ${lines.join(' | ')}',
          );
        }
      }
      for (var a = 0; a < lines.length; a++) {
        if (ops[a]['op'].toString().startsWith('add')) continue;
        for (var b = a + 1; b < lines.length; b++) {
          if (ops[b]['op'].toString().startsWith('add')) continue;
          if (lines[a] == lines[b]) {
            expect(
              jsonEncode(ops[a]),
              jsonEncode(ops[b]),
              reason:
                  'seed $seed: lines ${a + 1} and ${b + 1} read the same about different things: ${lines[a]}',
            );
          }
        }
      }
      accepted++;
    }
    expect(accepted, 2000);
  });

  test('an id is shown only where it tells twins apart', () {
    final plain = say([
      {'op': 'addItem', 'id': 'n1', 'title': 'Brand new', 'parent': 'inbox'},
      {'op': 'addStatus', 'id': 's9', 'label': 'Shipped'},
      {'op': 'addGroup', 'id': 'g9', 'name': 'Crew'},
      {'op': 'addLink', 'id': 'l9', 'from': 'w1', 'to': 'w4'},
    ]);
    expect(
      plain.join('\n'),
      isNot(
        anyOf(
          contains('n1'),
          contains('s9'),
          contains('g9'),
          contains('l9'),
          contains('ibx'),
          contains('trg'),
          contains('cutx'),
        ),
      ),
    );
    final bare = FlowData(
      statuses: FlowData.defaultStatuses(),
      groups: const [],
      items: [item('a', 'A', 'a')],
      links: const [],
    );
    expect(
      say([
        {'op': 'setTracker', 'inbox': 'ibx', 'triage': 'trg', 'cut': 'cutx'},
      ], bare).single,
      'Make this box a tracker: adds an Inbox, a Triage and a Cut status where missing',
    );
    // Nothing later tells them apart: nothing is marked.
    final quiet = say([
      {'op': 'addItem', 'id': 'n1', 'title': 'Fix crash', 'parent': 'inbox'},
      {'op': 'addStatus', 'id': 's9', 'label': 'Done'},
    ]);
    expect(
      quiet[0],
      'Add "Fix crash" to "Inbox": status "Not started", the first',
    );
    expect(quiet[1], 'Add the status "Done"');
  });

  test('T-1: the new and the existing one are told apart in words, and the line that adds the new one carries the mark', () {
    final out = say([
      {'op': 'addItem', 'id': 'n1', 'title': 'Fix crash', 'parent': 'inbox'},
      {'op': 'addStatus', 'id': 's9', 'label': 'Done'},
      {'op': 'move', 'id': 'n1', 'parent': 'triage'},
      {
        'op': 'updateItem',
        'id': 'w1',
        'fields': {'priority': 'p0'},
      },
      {
        'op': 'setStatus',
        'ids': ['w4'],
        'status': 's9',
      },
      {
        'op': 'setStatus',
        'ids': ['w4'],
        'status': 'done',
      },
    ]);
    expect(out[0], startsWith('Add the new "Fix crash" to "Inbox"'));
    expect(out[1], 'Add the new status "Done"');
    expect(out[2], 'Move the new "Fix crash" to "Triage"');
    expect(out[3], startsWith('Change the existing "Fix crash"'));
    expect(out[4], 'Set the status of "Loose idea" to the new "Done"');
    expect(out[5], 'Set the status of "Loose idea" to the existing "Done"');
    expect(
      out.join('\n'),
      isNot(contains('id "')),
      reason: 'no id where words tell them apart',
    );
  });

  test('T-1: an id only between two that are new, or two that were there, and the adding line carries it', () {
    final out = say([
      {'op': 'addItem', 'id': 'n1', 'title': 'Twin', 'parent': 'inbox'},
      {'op': 'addItem', 'id': 'n2', 'title': 'Twin', 'parent': 'inbox'},
      {
        'op': 'updateItem',
        'id': 'n1',
        'fields': {'priority': 'p0'},
      },
    ]);
    expect(
      out[0],
      endsWith('(id "n1")'),
      reason: 'a later line shows the id of n1',
    );
    expect(
      out[1],
      isNot(contains('id "')),
      reason: 'nothing shows n2 by its id',
    );
    expect(out[2], contains('id "n1"'));
  });

  test("T-1: setTracker's Inbox, Triage and Cut against items of the same name in a plain box", () {
    final plain = FlowData(
      statuses: FlowData.defaultStatuses(),
      groups: const [],
      items: [item('a', 'Inbox', 'a'), item('b', 'Triage', 'b')],
      links: const [],
    );
    final out = say([
      {'op': 'setTracker', 'inbox': 'ibx', 'triage': 'trg', 'cut': 'cutx'},
      {'op': 'addItem', 'id': 'n1', 'title': 'Idea', 'parent': 'ibx'},
      {'op': 'move', 'id': 'a', 'parent': 'trg'},
    ], plain);
    expect(out[1], startsWith('Add "Idea" to the new "Inbox"'));
    expect(out[2], 'Move the existing "Inbox" to the new "Triage"');
    expect(
      out[0],
      contains('the new "Inbox"'),
      reason: 'the line that adds them carries the mark',
    );
    expect(out[0], contains('the new "Triage"'));
    expect(
      out[0],
      isNot(contains('the new status')),
      reason: 'only what a later line calls by a mark',
    );
  });

  test('T-2: links with the same ends are told apart by kind and label, then by words, then by id', () {
    final d = FlowData(
      statuses: FlowData.defaultStatuses(),
      groups: const [],
      items: [item('a', 'Alpha', 'a'), item('b', 'Beta', 'b')],
      links: [
        FlowLink(const {'id': 'l1', 'from': 'a', 'to': 'b', 'kind': 'depends'}),
        FlowLink(const {
          'id': 'l2',
          'from': 'a',
          'to': 'b',
          'kind': 'leads',
          'label': 'x',
        }),
        FlowLink(const {
          'id': 'l3',
          'from': 'a',
          'to': 'b',
          'kind': 'leads',
          'label': 'x',
        }),
      ],
    );
    final out = say([
      {'op': 'removeLink', 'id': 'l1'},
      {'op': 'removeLink', 'id': 'l2'},
      {'op': 'removeLink', 'id': 'l3'},
    ], d);
    expect(out[0], 'Remove the link "Alpha" → "Beta" (depends on)');
    expect(
      out[1],
      'Remove the link "Alpha" → "Beta" (leads to, labelled "x", id "l2")',
    );
    expect(
      out[2],
      'Remove the link "Alpha" → "Beta"',
    );
  });

  test('T-3: the size limit is judged on the whole proposal, as Approve does, not after each op', () {
    // A box near its 1 MiB limit: the first op grows it past the limit, the
    // second shrinks it again. Applied together (as Approve does) it is fine.
    final big = 'x' * 450;
    final d = FlowData(
      statuses: FlowData.defaultStatuses(),
      groups: const [],
      items: [
        for (var i = 0; i < 1900; i++)
          item('i$i', 'Item $i', i.toString().padLeft(5, '0'), {'notes': big}),
      ],
      links: const [],
    );
    final size = d.encodedBytes;
    expect(
      size,
      greaterThan(FlowLimits.bytes - 60000),
      reason: 'the box is built close to the limit',
    );
    final grow = 'y' * 20000;
    final ops = <Map<String, Object?>>[
      for (var k = 0; k < 3; k++)
        {
          'op': 'updateItem',
          'id': 'i$k',
          'fields': {'notes': grow},
        },
      for (var k = 0; k < 3; k++)
        {
          'op': 'updateItem',
          'id': 'i$k',
          'fields': {'notes': 'short'},
        },
      {
        'op': 'updateItem',
        'id': 'i10',
        'fields': {'title': 'Renamed after'},
      },
      {
        'op': 'updateItem',
        'id': 'i10',
        'fields': {'title': 'Renamed again'},
      },
    ];
    final whole = applyFlowOps(d, [
      for (final o in ops) FlowWireOp.fromJson(o),
    ]);
    expect(
      whole,
      isA<FlowOpsApplied>(),
      reason: 'Approve applies the ops together: the size is judged at the end',
    );
    final out = say(ops, d);
    expect(
      out.last,
      'Change "Renamed after": Title "Renamed after" → "Renamed again"',
      reason: out.join(' | '),
    );
  });

  test('U-2: ops after a step the box is too full for are shown as sent, with invisible characters made visible', () {
    final big = 'x' * 450;
    final d = FlowData(
      statuses: FlowData.defaultStatuses(),
      groups: const [],
      items: [
        for (var i = 0; i < 1900; i++)
          item('i$i', 'Item $i', i.toString().padLeft(5, '0'), {'notes': big}),
      ],
      links: const [],
    );
    final zw = String.fromCharCode(0x200B);
    final ops = <Map<String, Object?>>[
      for (var k = 0; k < 6; k++)
        {
          'op': 'updateItem',
          'id': 'i$k',
          'fields': {'notes': 'y' * 20000},
        },
      {
        'op': 'updateItem',
        'id': 'i1',
        'fields': {'title': 'A${zw}B'},
      },
      {
        'op': 'updateItem',
        'id': 'i2',
        'fields': {'title': 'Later'},
      },
    ];
    expect(applyFlowOps(d, [for (final o in ops) FlowWireOp.fromJson(o)]), isNot(isA<FlowOpsApplied>()));
    final out = say(ops, d);
    for (final n in [6, 7]) {
      expect(out[n], startsWith('Shown as sent: the box is too full to follow this step by step'), reason: out.join(' | '));
    }
    expect(out[6], contains('A‹U+200B›B'), reason: 'raw text, with the invisible character shown');
    expect(out[6], isNot(contains(zw)));
    expect(out.where((s) => s.startsWith('Not checked')), isEmpty);
  });
}
