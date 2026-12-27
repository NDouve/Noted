// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Tracker proposals through the running app (design 2026-12-13-02,
// revision 2): filing by a steward into the binder file, the authorization
// asked again at the publish, reading with copies, Approve and Reject, and the
// check every deletion of a binder copy makes.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'support/binder_seams.dart';
import 'support/marked_file.dart';
import 'support/notebook_folder.dart';
import 'support/trouble_world.dart' show FailStore, until;

const _idea = {'op': 'addItem', 'title': 'Idea', 'type': 'feature', 'priority': 'p2', 'parent': 'inbox'};

/// What the binder's page store does on a read, for a test to act in the middle of one.
class _Hooks {
  Future<void> Function(String pageId)? onRead;
  int reads = 0;
}

class _HookStore extends PageStore {
  _HookStore(super.directory, this.hooks);

  final _Hooks hooks;

  @override
  Future<String> readText(String pageId) async {
    hooks.reads++;
    await hooks.onRead?.call(pageId);
    return super.readText(pageId);
  }
}

void main() {
  const codec = FlowCodec();
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late Seams seams;
  late _Hooks hooks;

  Future<Notebook> openNotebook({AiAccessService? access}) async {
    final n = Notebook(
      PageStore(Directory('${data.path}/pages')),
      buildModules(aiAccess: access),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: access,
      storeFactory: (d) => _HookStore(d, hooks),
      binderStoreFactory: (d) => SeamStore(d, seams),
    );
    n.aiApprover = (r) async => true;
    await n.load();
    return n;
  }

  setUp(() async {
    seams = Seams();
    hooks = _Hooks();
    root = await Directory.systemTemp.createTemp('noted_tracker_proposals');
    data = await Directory('${root.path}/data').create();
    await Directory('${data.path}/pages').create();
    service = AiAccessService(dataFolder: data);
    nb = await openNotebook(access: service);
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    final page = await nb.createPage(binderPath: binderPath);
    await nb.open(page);
  });
  tearDown(() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  String? boxOf(String typeId) {
    for (final n in nb.current!.page.nodes) {
      if (n is BoxRecord && n.typeId == typeId) return n.id;
    }
    return null;
  }

  Future<AiLinkResponse> tool(String code, String op, [Map<String, Object?> args = const {}]) =>
      nb.handleAiLink(AiLinkSteward(code: code, session: 's', app: 'Test', stewardOp: op, args: args));

  Future<String> connected() async {
    await nb.insertSteward();
    await nb.setStewardClosedWrites(boxOf(stewardBoxTypeId)!, true);
    final code = await nb.connectSteward(boxOf(stewardBoxTypeId)!, 'Mine');
    expect((await tool(code, 'steward_info')).ok, isTrue);
    return code;
  }

  FlowItem item(String id, String title, String order, [Map<String, Object?> more = const {}]) =>
      FlowItem({'id': id, 'title': title, 'status': 'todo', 'order': order, ...more});

  // A tracker made on the steward's flow box (the code owns it, so Organize),
  // by the user's own edit.
  Future<(String page, String box)> trackerBox(String code) async {
    final page = nb.currentId!;
    final made = await tool(code, 'create_flow_box', {
      'page_id': page,
      'ops': [
        {'op': 'addItem', 'id': 'x', 'title': 'x'},
      ],
    });
    expect(made, isA<AiLinkStewardDone>(), reason: '$made');
    final box = (made as AiLinkStewardDone).result['box']! as String;
    final existing = FlowData.fromJson(codec.encode(codec.decode((nb.current!.page.node(box)! as BoxRecord).data!.decode(), 1))! as Map<String, Object?>);
    final tracker = FlowData(
      top: {'view': 'roadmap', 'layout': 'auto', 'tracker': {'v': 1}, 'settings': existing.top['settings']},
      statuses: flowTrackerStatuses(),
      items: [
        item('inbox', 'Inbox', 'a', {'kind': 'inbox'}),
        item('triage', 'Triage', 'b', {'kind': 'triage'}),
        item('p1', 'M1', 'c', {'kind': 'phase', 'state': 'active', 'exit': 'Ship it'}),
        item('p2', 'M2', 'd', {'kind': 'phase', 'state': 'later'}),
        item('s1', 'Step', 'a', {'parent': 'p1', 'status': 'doing', 'type': 'feature', 'priority': 'p1'}),
      ],
    );
    expect(nb.current!.replaceBoxData({box: codec.decode(tracker.toJson(), 1)}), 1);
    await nb.flush();
    return (page, box);
  }

  FlowData flowOf(String box) => codec.decode((nb.current!.page.node(box)! as BoxRecord).data!.decode(), 1);

  Binder savedBinder() => Binder.parse(File('$binderPath/$binderFileName').readAsStringSync());

  Future<AiLinkResponse> propose(String code, String page, String box, List<Object?> ops, {String reason = 'Because'}) =>
      tool(code, 'edit_flow_box', {
        'page_id': page,
        'box_id': box,
        'ops': [
          {'op': 'propose', 'reason': reason, 'ops': ops},
        ],
      });

  String idOf(AiLinkResponse r) {
    expect(r, isA<AiLinkStewardDone>(), reason: r is AiLinkError ? r.message : '$r');
    return (r as AiLinkStewardDone).result['proposal']! as String;
  }

  List<String> tempsIn(String folder) => [
    for (final f in Directory(folder).listSync())
      if (f is File && f.path.split(RegExp(r'[\\/]')).last.endsWith('.tmp')) f.path,
  ];

  // A copy of the binder file as a sync client would leave it, holding
  // [records] in its trackerProposals.
  File writeCopy(List<TrackerProposal> records, {String name = 'noted-binder-conflict-1.json'}) {
    final b = savedBinder().withTrackerProposals([for (final r in records) TrackerProposalEntry.of(r)]);
    return File('$binderPath/$name')..writeAsStringSync(b.write());
  }

  TrackerProposal record(String id, String page, String box, List<Object?> ops) => TrackerProposal.filed(
    id: id,
    page: page,
    box: box,
    by: const TrackerProposalBy(steward: 'st', code: 'cd', label: 'Mine'),
    at: DateTime.now().millisecondsSinceEpoch,
    reason: 'Because',
    ops: ops,
  );

  // Approve with the record as the binder file holds it (what the user was shown).
  Future<void> approveOf(String page, String box, String id, {Map<String, String> exitsMet = const {}}) => nb.approveTrackerProposalOnPage(
    page,
    box,
    id,
    exitsMet: exitsMet,
    shown: NotebookTracker.trackerOpsSignature(savedBinder().trackerProposals.firstWhere((r) => r.id == id)),
    commitDraft: (_) => null,
  );

  TrackerProposalStatus statusOf(String page, String box, String id) =>
      nb.trackerProposalsFor(page, box).firstWhere((v) => v.proposal.id == id).state.status;

  // The setup's page saves ask for a steward reading 100 ms later (no seam
  // shows that timer), and a reading always tells the notebook's listeners.
  // Waits until every reading asked for has ended, so that what a listener
  // hears next is the test's own.
  Future<void> setupEnded() async {
    final asked = NotebookSteward.refreshedForTest = [];
    addTearDown(() => NotebookSteward.refreshedForTest = null);
    bool idle() => !nb.trackerBusyForTest && nb.inFlightForTest == null;
    int before;
    do {
      await until(idle, what: 'the work the setup started');
      before = asked.length;
      // no-fixed-wait: not a guess: timers fire in order, so one of the same length set now ends after any set before.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await until(idle, what: 'the readings the setup asked for');
    } while (asked.length > before);
  }

  group('approve and reject', () {
    late String code, page, box;
    setUp(() async {
      code = await connected();
      (page, box) = await trackerBox(code);
    });

    test('Approve is one commit and one undo step; Undo reopens the proposal; Redo applies it again', () async {
      final id = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      expect(statusOf(page, box, id), TrackerProposalStatus.pending);
      expect(nb.trackerPendingCount(binderPath), 1);
      await approveOf(page, box, id);
      expect(flowOf(box).items.where((i) => i.title == 'Idea'), hasLength(1));
      expect(flowOf(box).trackerAppliedIds, {id});
      await nb.refreshTrackerProposals(binderPath);
      expect(statusOf(page, box, id), TrackerProposalStatus.applied);
      nb.current!.undo();
      await nb.flush();
      expect(flowOf(box).items.where((i) => i.title == 'Idea'), isEmpty);
      expect(flowOf(box).trackerAppliedIds, isEmpty, reason: 'the ops and the id are taken back together');
      await nb.refreshTrackerProposals(binderPath);
      expect(statusOf(page, box, id), TrackerProposalStatus.pending);
      nb.current!.redo();
      await nb.flush();
      expect(flowOf(box).items.where((i) => i.title == 'Idea'), hasLength(1));
      expect(flowOf(box).trackerAppliedIds, {id});
    });

    test('data that moved on: nothing changes, the proposal shows out of date', () async {
      final id = idOf(await propose(code, page, box, [
        {
          'op': 'updateItem',
          'id': 's1',
          'fields': {'title': 'Renamed'},
          'expect': {'title': 'Step'},
        },
      ]));
      final moved = applyFlowOps(flowOf(box), [FlowWireOp.updateItem('s1', {'title': 'User title'})]) as FlowOpsApplied;
      nb.current!.editBox(box, moved.data, undo: FlowEdit(moved.inverse));
      await nb.flush();
      await nb.refreshTrackerProposals(binderPath);
      expect(statusOf(page, box, id), TrackerProposalStatus.outOfDate);
      // Binder settings gives the state in the words of the Review panel: the item and the field, no ids.
      expect(nb.trackerProposalsOfBinder(binderPath).single.words, 'Out of date: "User title": Title is "User title" now, not "Step"');
      await expectLater(approveOf(page, box, id), throwsA(isA<NotebookException>()));
      expect(flowOf(box).itemsById['s1']!.title, 'User title');
      expect(flowOf(box).trackerAppliedIds, isEmpty);
    });

    test('a second Active phase is refused; Done needs the exit line ticked, with the text that was shown', () async {
      Future<void> userEdit(List<FlowWireOp> ops) async {
        final r = applyFlowOps(flowOf(box), ops) as FlowOpsApplied;
        nb.current!.editBox(box, r.data, undo: FlowEdit(r.inverse));
        await nb.flush();
      }

      // Legal when filed (M1 is later), not when approved (M1 active again).
      await userEdit([FlowWireOp.updateItem('p1', {'state': 'later'})]);
      final two = idOf(await propose(code, page, box, [
        {
          'op': 'updateItem',
          'id': 'p2',
          'fields': {'state': 'active'},
          'expect': {'state': 'later'},
        },
      ]));
      await userEdit([FlowWireOp.updateItem('p1', {'state': 'active'})]);
      await nb.refreshTrackerProposals(binderPath);
      await expectLater(approveOf(page, box, two), throwsA(isA<NotebookException>()));
      final done = idOf(await propose(code, page, box, [
        {'op': 'setStatus', 'ids': ['s1'], 'status': 'done', 'expect': 'doing'},
        {
          'op': 'updateItem',
          'id': 'p1',
          'fields': {'state': 'done'},
          'expect': {'state': 'active'},
        },
      ]));
      await nb.refreshTrackerProposals(binderPath);
      expect(nb.trackerPhasesToConfirm(page, box, done).map((i) => i.id), ['p1']);
      await expectLater(approveOf(page, box, done), throwsA(isA<NotebookException>()));
      await expectLater(
        approveOf(page, box, done, exitsMet: {'p1': flowExitHash('Another line')}),
        throwsA(isA<NotebookException>()),
        reason: 'a hash of text that was not the one shown',
      );
      await approveOf(page, box, done, exitsMet: {'p1': flowExitHash('Ship it')});
      expect(flowOf(box).itemsById['p1']!.exitConfirmed, isTrue);
      expect(flowOf(box).itemsById['p1']!.trackerState, FlowPhaseStateValue.done);
    });

    test('approve on two devices: both approved the same proposal, the box holds its items once and it is applied once', () async {
      final id = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final p = nb.trackerProposalsFor(page, box).single.proposal;
      final before = flowOf(box);
      await approveOf(page, box, id);
      await nb.flush();
      final hereAt = flowOf(box).trackerApplied.single.at!;
      // The other device approved it too, a minute later, from the same base.
      final file = File('$binderPath/$page.canvas');
      final there = readPage(file.readAsStringSync());
      final r = approveTrackerProposal(before, p, at: DateTime.now().millisecondsSinceEpoch + 60000) as FlowOpsApplied;
      final node = there.node(box)! as BoxRecord;
      final codecF = codec;
      final changed = commitBox(node, codecF, codecF.decode(r.data.toJson(), 1), device: 'PC-B', at: DateTime.now().millisecondsSinceEpoch + 60000);
      file.writeAsStringSync(writePage(there.replaceNode(changed)));
      await nb.checkFile(file.path);
      await nb.flush();
      final d = flowOf(box);
      expect(d.items.where((i) => i.title == 'Idea'), hasLength(1));
      expect(d.trackerApplied.where((a) => a.id == id), hasLength(1));
      expect(d.trackerApplied.single.at, greaterThan(hereAt), reason: 'the other device\'s file was merged in: the later approval time wins');
      expect((nb.current!.page.node(box)! as BoxRecord).isConflicted, isFalse);
    });

    test('N-9: a record that changed under the question is not approved unseen', () async {
      final id = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final shown = NotebookTracker.trackerOpsSignature(nb.trackerProposalsFor(page, box).single.proposal);
      // Another device changed the record's ops (same id) before the press.
      final file = File('$binderPath/$binderFileName');
      final stored = savedBinder().trackerProposals.single;
      final other = TrackerProposal.tryRead({
        ...stored.json,
        'ops': [
          {..._idea, 'title': 'Something else', 'id': 'zz1'},
        ],
      })!;
      file.writeAsStringSync(savedBinder().withTrackerProposals([TrackerProposalEntry.of(other)]).write());
      await nb.refreshTrackerProposals(binderPath);
      await expectLater(
        nb.approveTrackerProposalOnPage(page, box, id, shown: shown, commitDraft: (_) => null),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', 'The proposal changed. Look at it again.')),
      );
      expect(flowOf(box).trackerAppliedIds, isEmpty);
      expect(flowOf(box).items.where((i) => i.title == 'Something else'), isEmpty);
    });

    test('Approve is off while an editor is open in the box, and nothing is committed', () async {
      final id = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      nb.current!.setEditing(box, true);
      expect(nb.trackerApproveOffReason(page, box), 'Finish editing this box first.');
      await expectLater(approveOf(page, box, id), throwsA(isA<NotebookException>()));
      expect(flowOf(box).trackerAppliedIds, isEmpty);
      nb.current!.setEditing(box, false);
      expect(nb.trackerApproveOffReason(page, box), isNull);
    });

    test('a page in conflict mode: Approve on a box in conflict is refused and nothing changes', () async {
      final id = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final b = nb.current!.page.node(box)! as BoxRecord;
      expect(nb.current!.putBoxRecord(b.withConflict(BoxConflict.other(node: b.toRaw(), at: 2000, device: 'PC-B'))), isTrue);
      await expectLater(approveOf(page, box, id), throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('conflict'))));
      expect(flowOf(box).trackerAppliedIds, isEmpty);
    });

    test('a pull-only binder: Approve is off (the page is read-only), Reject is refused, and nothing is written', () async {
      final id = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      await nb.flush();
      nb.dispose();
      service.dispose();
      service = AiAccessService(dataFolder: data);
      nb = Notebook(
        PageStore(Directory('${data.path}/pages')),
        buildModules(aiAccess: service),
        saveDelay: Duration.zero,
        bindersFile: File('${data.path}/binders.json'),
        aiAccess: service,
        binderStoreFactory: (d) => SeamStore(d, seams),
        readOnlyRoots: [binderPath],
      );
      await nb.load();
      await nb.open(page);
      await nb.refreshTrackerProposals(binderPath);
      final fileBefore = File('$binderPath/$binderFileName').readAsBytesSync();
      final pageBefore = File('$binderPath/$page.canvas').readAsBytesSync();
      expect(nb.trackerApproveOffReason(page, box), 'This page is read-only.', reason: 'the open page of a pull-only binder is read-only');
      await expectLater(approveOf(page, box, id), throwsA(isA<NotebookException>()));
      await expectLater(nb.rejectTrackerProposal(binderPath, id), throwsA(isA<NotebookException>()));
      expect(File('$binderPath/$binderFileName').readAsBytesSync(), fileBefore);
      expect(File('$binderPath/$page.canvas').readAsBytesSync(), pageBefore);
    });

    test('a proposal applied already is not applied again', () async {
      final id = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      await approveOf(page, box, id);
      await expectLater(
        approveOf(page, box, id),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('applied already'))),
      );
      expect(flowOf(box).items.where((i) => i.title == 'Idea'), hasLength(1));
    });

    test('Approve is off, with the reason, for a box in conflict and a tracker of a newer version', () async {
      final b = nb.current!.page.node(box)! as BoxRecord;
      final conflict = b.withConflict(BoxConflict.other(node: b.toRaw(), at: 2000, device: 'PC-B'));
      expect(nb.current!.putBoxRecord(conflict), isTrue);
      expect(nb.trackerApproveOffReason(page, box), contains('conflict'));
      expect(nb.current!.putBoxRecord(b), isTrue);
      expect(nb.trackerApproveOffReason(page, box), isNull);
      final newer = FlowData(
        top: {...flowOf(box).top, 'tracker': {'v': 2}},
        statuses: flowOf(box).statuses,
        items: flowOf(box).items,
      );
      expect(nb.current!.replaceBoxData({box: codec.decode(newer.toJson(), 1)}), 1);
      expect(nb.trackerApproveOffReason(page, box), contains('newer version'));
    });

    test('Approve is off, with the reason, for another page or a box that is gone', () async {
      expect(nb.trackerApproveOffReason(page, box), isNull);
      expect(nb.trackerApproveOffReason('no-such-page', box), isNotNull);
      expect(nb.trackerApproveOffReason(page, 'no-such-box'), contains('gone'));
    });

    test('Reject is a change of the binder file only; the box is untouched', () async {
      final id = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final boxBefore = jsonEncode(flowOf(box).toJson());
      await nb.rejectTrackerProposal(binderPath, id);
      expect(savedBinder().trackerProposals.single.isRejected, isTrue);
      expect(jsonEncode(flowOf(box).toJson()), boxBefore);
      expect(statusOf(page, box, id), TrackerProposalStatus.rejected);
    });

    test('Reject is refused, with the store reason, when the binder file can not be moved aside', () async {
      final id = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      seams.failMoves = 10;
      await expectLater(nb.rejectTrackerProposal(binderPath, id), throwsA(isA<NotebookException>()));
      seams.failMoves = 0;
      expect(savedBinder().trackerProposals.single.isRejected, isFalse);
      expect(tempsIn(binderPath), isEmpty, reason: 'N-4: a refused Reject leaves no temp');
    });

    test('approve here and reject there: approved first, the box says applied; rejected first, Approve is refused', () async {
      final a = idOf(await propose(code, page, box, [_idea]));
      final b = idOf(await propose(code, page, box, [
        {..._idea, 'title': 'Other idea'},
      ]));
      await nb.refreshTrackerProposals(binderPath);
      final file = File('$binderPath/$binderFileName');
      void rewrite(String id, int at) {
        file.writeAsStringSync(
          savedBinder().withTrackerProposals([
            for (final r in savedBinder().trackerProposals) TrackerProposalEntry.of(r.id == id ? r.rejectedAt(at) : r),
          ]).write(),
        );
      }

      // Approved here first, then the rejection (another device's) arrives.
      await approveOf(page, box, a);
      rewrite(a, DateTime.now().millisecondsSinceEpoch);
      await nb.checkBinderFile(file.path, force: true);
      await nb.refreshTrackerProposals(binderPath);
      expect(statusOf(page, box, a), TrackerProposalStatus.applied);
      // The other order: rejected in the file first, then approved here: refused
      // (Approve asks the file as it is now), and the box is not changed.
      rewrite(b, DateTime.now().millisecondsSinceEpoch);
      await nb.checkBinderFile(file.path, force: true);
      await nb.refreshTrackerProposals(binderPath);
      expect(statusOf(page, box, b), TrackerProposalStatus.rejected);
      await expectLater(approveOf(page, box, b), throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('no longer waiting'))));
      expect(statusOf(page, box, b), TrackerProposalStatus.rejected);
    });
  });

  group('cleanup by the 30-day rules', () {
    late String code, page, box;
    final day = const Duration(days: 1).inMilliseconds;
    setUp(() async {
      code = await connected();
      (page, box) = await trackerBox(code);
    });

    Map<String, Object?>? stored(String id) {
      final raw = savedBinder().trackerProposalEntries!.where((e) => e.record?.id == id);
      return raw.isEmpty ? null : jsonDecode(raw.single.raw) as Map<String, Object?>;
    }

    test('a proposal written cleans: an old applied record goes, an old rejected one becomes a tombstone, a tombstone stays', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final applied = record('appl0001', page, box, [_idea]);
      final rejected = record('rejd0001', page, box, [_idea]).rejectedAt(now - 40 * day);
      final tomb = record('tomb0001', page, box, [_idea]).rejectedAt(now - 100 * day).tombstone;
      final recent = record('rcnt0001', page, box, [_idea]).rejectedAt(now - 5 * day);
      // The box says appl0001 was applied 40 days ago.
      final top = {
        ...flowOf(box).top,
        'tracker': {
          'v': 1,
          'applied': [
            {'id': 'appl0001', 'at': now - 40 * day},
          ],
        },
      };
      final marked = FlowData(top: top, statuses: flowOf(box).statuses, items: flowOf(box).items);
      expect(nb.current!.replaceBoxData({box: codec.decode(marked.toJson(), 1)}), 1);
      await nb.flush();
      writeCopy([applied, rejected, tomb, recent]);
      await nb.refreshBinderCopies(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      idOf(await propose(code, page, box, [_idea]));
      expect(stored('appl0001'), isNull, reason: 'applied more than 30 days ago');
      final r = stored('rejd0001')!;
      expect(r.keys.toSet(), {'id', 'state', 'decidedAt'}, reason: 'rejected more than 30 days ago: a tombstone');
      expect(stored('tomb0001')!.keys.toSet(), {'id', 'state', 'decidedAt'}, reason: 'a tombstone stays');
      expect(stored('rcnt0001')!.containsKey('ops'), isTrue, reason: 'rejected 5 days ago: kept whole');
    });

    test('nothing written to trackerProposals, nothing cleaned: reading leaves the binder file as it is', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final old = record('rejd0002', page, box, [_idea]).rejectedAt(now - 40 * day);
      idOf(await propose(code, page, box, [_idea]));
      final file = File('$binderPath/$binderFileName');
      // The old record arrives with a copy; merging it in is a write of the
      // member, so it may be cleaned then. Once it is in, reading again writes nothing.
      writeCopy([old]);
      await nb.refreshBinderCopies(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      final bytes = file.readAsBytesSync();
      final stamp = file.lastModifiedSync();
      await nb.refreshTrackerProposals(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      expect(file.readAsBytesSync(), bytes);
      expect(file.lastModifiedSync(), stamp);
    });
  });

  group('copies of the binder file', () {
    late String code, page, box;
    setUp(() async {
      code = await connected();
      (page, box) = await trackerBox(code);
      nb.questioner = (q, title) async => true;
    });

    List<Object?> ops(String title) => [
      {'op': 'addItem', 'id': 'zz${title.hashCode.abs()}', 'title': title, 'type': 'feature', 'priority': 'p2', 'parent': 'inbox'},
    ];

    // The path of the listed copy [name], as the notebook lists it.
    String listed(String name) => nb.binderCopyRows(nb.binders.firstWhere((b) => b.path == binderPath)).firstWhere((r) => r.name == name).path;

    test('a proposal only in a conflict copy is shown, lands in the file, survives the copy\'s deletion and appears once', () async {
      final r = record('copyonly1', page, box, ops('From a copy'));
      final copy = writeCopy([r]);
      await nb.refreshBinderCopies(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      expect(nb.trackerProposalsFor(page, box).map((v) => v.proposal.id), ['copyonly1']);
      expect(savedBinder().trackerProposals.map((p) => p.id), ['copyonly1'], reason: 'the merge landed in the binder file');
      expect(await nb.deleteBinderCopy(binderPath, listed('noted-binder-conflict-1.json')), isTrue);
      expect(copy.existsSync(), isFalse);
      await nb.refreshTrackerProposals(binderPath);
      expect(nb.trackerProposalsFor(page, box).map((v) => v.proposal.id), ['copyonly1']);
    });

    test('V-1: a proposal only a counting copy holds, the merge not landed, is not approved; the message says to wait or reject', () async {
      final r = record('copyonly2', page, box, ops('From a copy'));
      seams.failMoves = 1000; // the merge can not land in the file
      writeCopy([r]);
      await nb.refreshBinderCopies(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      expect(nb.trackerProposalsFor(page, box).map((v) => v.proposal.id), ['copyonly2'], reason: 'shown from the copy');
      await expectLater(
        nb.approveTrackerProposalOnPage(page, box, 'copyonly2', shown: NotebookTracker.trackerOpsSignature(r), commitDraft: (_) => null),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', allOf(contains("isn't in the binder file yet"), contains('reject')))),
      );
      expect(flowOf(box).items.where((i) => i.title == 'From a copy'), isEmpty);
    });

    test('T-8: a record a counting copy holds as rejected is not approved, though the binder file still holds it open', () async {
      final a = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final rec = savedBinder().trackerProposals.firstWhere((r) => r.id == a);
      final shown = NotebookTracker.trackerOpsSignature(rec);
      seams.failMoves = 1000; // the merge can not land in the file
      writeCopy([rec.rejectedAt(DateTime.now().millisecondsSinceEpoch)]);
      await nb.refreshBinderCopies(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      expect(statusOf(page, box, a), TrackerProposalStatus.rejected, reason: 'the merged record is rejected');
      expect(savedBinder().trackerProposals.firstWhere((r) => r.id == a).isRejected, isFalse, reason: 'the file still holds it open');
      await expectLater(
        nb.approveTrackerProposalOnPage(page, box, a, shown: shown, commitDraft: (_) => null),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('no longer waiting'))),
      );
      expect(flowOf(box).items.where((i) => i.title == 'Idea'), isEmpty);
    });

    test('F-2: a refused landing is tried once and leaves no temp; with the file free again it lands', () async {
      final r = record('landing01', page, box, ops('Only in a copy'));
      writeCopy([r]);
      seams.failMoves = 1000;
      final base = seams.updates;
      await nb.refreshBinderCopies(binderPath);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      final attempts = seams.updates;
      await Future<void>.delayed(const Duration(milliseconds: 800));
      expect(seams.updates, attempts, reason: 'no landing of its own accord while the files are the same');
      expect(attempts - base, lessThanOrEqualTo(1), reason: 'one attempt');
      expect(tempsIn(binderPath), isEmpty);
      expect(savedBinder().trackerProposals, isEmpty);
      seams.failMoves = 0;
      await nb.refreshTrackerProposals(binderPath);
      expect(savedBinder().trackerProposals.map((p) => p.id), ['landing01']);
      expect(tempsIn(binderPath), isEmpty);
    });

    for (final what in ['proposal', 'steward revocation']) {
      test('a copy\'s $what merged in doubt is not written again of its own accord', () async {
        final a = idOf(await propose(code, page, box, [_idea]));
        final token = await nb.connectBinderSteward(binderPath, 'In the file');
        await nb.refreshTrackerProposals(binderPath);
        await nb.flush();
        final older = savedBinder();
        final base = seams.updates;
        final filesBefore = Directory(binderPath).listSync().length;
        var publishes = 0;
        seams.beforeFinalCheck = (path) async {
          if (!path.contains('.cas-')) return;
          publishes++;
          File('$binderPath/$binderFileName').writeAsStringSync(older.write());
        };
        addTearDown(() => seams.beforeFinalCheck = null);
        if (what == 'proposal') {
          writeCopy([record('doubt001', page, box, ops('Only in a copy'))]);
        } else {
          final st = older.steward!;
          File('$binderPath/noted-binder-conflict-1.json').writeAsStringSync(
            older.withSteward(st.restricted(revoked: {parseAiToken(token)!.id}, closedOff: false).json).write(),
          );
        }
        await nb.refreshBinderCopies(binderPath);
        await until(() => publishes > 0);
        // The readings that listing the copies starts have time to run.
        for (var i = 0; i < 8; i++) {
          // no-fixed-wait: a negative check, that nothing more is written
          await Future<void>.delayed(const Duration(milliseconds: 200));
          await nb.flush();
        }
        expect(seams.updates - base, 1, reason: '$publishes publishes');
        expect(Directory(binderPath).listSync().length, lessThanOrEqualTo(filesBefore + 2), reason: 'the copy, and one kept file');
        expect(savedBinder().trackerProposals.map((r) => r.id), [a]);
        seams.beforeFinalCheck = null;
        if (what == 'proposal') {
          // The user reading again lands it.
          await nb.refreshTrackerProposals(binderPath);
          expect(savedBinder().trackerProposals.map((r) => r.id), unorderedEquals([a, 'doubt001']));
        } else {
          expect((await tool(token, 'steward_info')).ok, isFalse, reason: 'the copy\'s revocation counts meanwhile');
        }
      });
    }

    test('N-1: a proposal that arrives with a synced binder file is read, and a reading that finds nothing new tells nobody', () async {
      final r = record('synced001', page, box, ops('Arrived with the file'));
      final b = savedBinder().withTrackerProposals([TrackerProposalEntry.of(r)]);
      File('$binderPath/$binderFileName').writeAsStringSync(b.write());
      await nb.checkBinderFile('$binderPath/$binderFileName', force: true);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await nb.flush();
      expect(nb.trackerProposalsFor(page, box).map((v) => v.proposal.id), ['synced001'], reason: 'no refresh call: the check of the file did it');
      expect(nb.trackerPendingCount(binderPath), 1);
      await setupEnded();
      var told = 0;
      void listener() => told++;
      nb.addListener(listener);
      addTearDown(() => nb.removeListener(listener));
      for (var i = 0; i < 3; i++) {
        await nb.refreshTrackerProposals(binderPath);
      }
      expect(told, 0, reason: 'nothing changed: nobody is told');
    });

    test('N-1: a member that is no array tells nobody however often it is read', () async {
      final text = savedBinder().write();
      File('$binderPath/$binderFileName').writeAsStringSync(text.replaceFirst(RegExp(r'\}\s*$'), ',"trackerProposals":"x"}\n'));
      await setupEnded();
      var told = 0;
      void listener() => told++;
      nb.addListener(listener);
      addTearDown(() => nb.removeListener(listener));
      for (var i = 0; i < 3; i++) {
        await nb.refreshTrackerProposals(binderPath);
      }
      expect(told, 0);
    });

    test('N-3: a proposal for a page the app deleted is gone, not waiting', () async {
      final other = await nb.createPage(binderPath: binderPath);
      await nb.open(page);
      final r = record('deleted01', other, 'nobox', ops('For a page that goes'));
      writeCopy([r]);
      await nb.refreshBinderCopies(binderPath);
      await nb.delete(other);
      await nb.refreshTrackerProposals(binderPath);
      expect(statusOf(other, 'nobox', 'deleted01'), TrackerProposalStatus.gone);
    });

    test('N-5: a copy holding only a record the cleanup would drop owes no merge: the binder file is not written', () async {
      final old = DateTime.now().millisecondsSinceEpoch - 40 * const Duration(days: 1).inMilliseconds;
      final top = {
        ...flowOf(box).top,
        'tracker': {
          'v': 1,
          'applied': [
            {'id': 'appl0005', 'at': old},
          ],
        },
      };
      final marked = FlowData(top: top, statuses: flowOf(box).statuses, items: flowOf(box).items);
      expect(nb.current!.replaceBoxData({box: codec.decode(marked.toJson(), 1)}), 1);
      await nb.flush();
      await nb.refreshTrackerProposals(binderPath);
      final file = File('$binderPath/$binderFileName');
      final bytes = file.readAsBytesSync();
      final updates = seams.updates;
      writeCopy([record('appl0005', page, box, ops('Applied long ago'))]);
      await nb.refreshBinderCopies(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      expect(seams.updates, updates, reason: 'nothing to write');
      expect(file.readAsBytesSync(), bytes);
    });

    test('a copy of another binder does not count: nothing shown, nothing merged', () async {
      final r = record('foreign01', page, box, ops('Another binder\'s'));
      final b = savedBinder().withTrackerProposals([TrackerProposalEntry.of(r)]);
      File('$binderPath/noted-binder-conflict-9.json').writeAsStringSync(b.write().replaceAll(savedBinder().id, 'ffffffffffffffff'));
      await nb.refreshBinderCopies(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      expect(nb.trackerProposalsFor(page, box), isEmpty);
      expect(savedBinder().trackerProposals, isEmpty);
    });

    test('deleting a copy lands the merge first, even when the listing had not: the proposal is in the file afterwards', () async {
      final r = record('beforedel1', page, box, ops('Held by a copy'));
      final copy = writeCopy([r]);
      seams.failMoves = 1000;
      await nb.refreshBinderCopies(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      seams.failMoves = 0;
      expect(savedBinder().trackerProposals, isEmpty, reason: 'the landing was refused');
      expect(await nb.deleteBinderCopy(binderPath, listed('noted-binder-conflict-1.json')), isTrue);
      expect(copy.existsSync(), isFalse);
      expect(savedBinder().trackerProposals.map((p) => p.id), ['beforedel1']);
    });

    test('Reject of a record only a copy holds writes it rejected into the file', () async {
      final r = record('copyrej01', page, box, ops('Only in a copy'));
      writeCopy([r]);
      seams.failMoves = 1000;
      await nb.refreshBinderCopies(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      seams.failMoves = 0;
      expect(nb.trackerProposalsFor(page, box).single.proposal.id, 'copyrej01');
      await nb.rejectTrackerProposal(binderPath, 'copyrej01');
      expect(savedBinder().trackerProposals.single.isRejected, isTrue);
    });

    test('Reject cleans by the 30-day rules: an old rejected record in the file becomes a tombstone', () async {
      final id = idOf(await propose(code, page, box, [_idea]));
      final old = record('oldrej001', page, box, ops('Rejected long ago')).rejectedAt(DateTime.now().millisecondsSinceEpoch - 40 * const Duration(days: 1).inMilliseconds);
      final b = savedBinder();
      File('$binderPath/$binderFileName').writeAsStringSync(b.withTrackerProposals([...b.trackerProposalEntries!, TrackerProposalEntry.of(old)]).write());
      await nb.refreshTrackerProposals(binderPath);
      await nb.rejectTrackerProposal(binderPath, id);
      final kept = savedBinder().trackerProposalEntries!.firstWhere((e) => e.record?.id == 'oldrej001');
      expect((jsonDecode(kept.raw) as Map).keys.toSet(), {'id', 'state', 'decidedAt'});
    });

    test('a temporary file and a set-aside do not count as copies', () async {
      final r = record('tempnot1', page, box, ops('From a temp'));
      final tmp = writeCopy([r], name: 'noted-binder.json.123-1.tmp');
      await nb.refreshBinderCopies(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      expect(nb.trackerProposalsFor(page, box), isEmpty);
      expect(savedBinder().trackerProposals, isEmpty);
      expect(tmp.existsSync(), isTrue);
    });

    test('the binder file replaced by a version without the record between the merge and the unlink: the copy is kept, then merged again', () async {
      final r = record('replaced1', page, box, ops('Replaced'));
      final copy = writeCopy([r]);
      final withoutRecords = savedBinder().write();
      await nb.refreshBinderCopies(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      expect(savedBinder().trackerProposals.map((p) => p.id), ['replaced1']);
      NotebookSteward.copyDeleteStartedHookForTest = () async {
        // Another device's older binder file arrives, without the record.
        File('$binderPath/$binderFileName').writeAsStringSync(Binder.parse(withoutRecords).withTrackerProposals(const []).write());
      };
      addTearDown(() => NotebookSteward.copyDeleteStartedHookForTest = null);
      // The store's own bytes: the older file without the member at all.
      final plain = Binder.parse(savedBinder().write());
      expect(plain.trackerProposals, isNotEmpty);
      await expectLater(
        nb.deleteBinderCopy(binderPath, listed('noted-binder-conflict-1.json')),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('holds proposals'))),
      );
      expect(copy.existsSync(), isTrue, reason: 'the copy is the only holder of the record now');
      NotebookSteward.copyDeleteStartedHookForTest = null;
      // Reload: the copy and the proposal survive.
      await nb.refreshBinderCopies(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      expect(nb.trackerProposalsFor(page, box).map((v) => v.proposal.id), ['replaced1']);
      expect(savedBinder().trackerProposals.map((p) => p.id), ['replaced1']);
    });

    test('reading again with nothing changed derives nothing again', () async {
      idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final runs = NotebookTracker.trackerDeriveRunsForTest;
      await nb.refreshTrackerProposals(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      expect(NotebookTracker.trackerDeriveRunsForTest, runs);
    });

    test('a proposal for a page that has not arrived is waiting; for a page of another box it is gone', () async {
      final waiting = record('waiting1', 'pagenotsyncedyet', 'boxnotsyncedyet', ops('Later'));
      final gone = record('gone0001', page, 'nosuchbox', ops('Nowhere'));
      writeCopy([waiting, gone]);
      await nb.refreshBinderCopies(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      expect(statusOf('pagenotsyncedyet', 'boxnotsyncedyet', 'waiting1'), TrackerProposalStatus.waiting);
      expect(statusOf(page, 'nosuchbox', 'gone0001'), TrackerProposalStatus.gone);
    });
  });

  group('reading the binder (G-1 to G-5), listeners, and the box views\' holders', () {
    late String code, page, box;
    setUp(() async {
      code = await connected();
      (page, box) = await trackerBox(code);
    });

    // A second page of the binder with a tracker box on it, left not open.
    Future<(String, String)> secondTracker() async {
      final other = await nb.createPage(binderPath: binderPath);
      await nb.open(other);
      final made = await trackerBox(code);
      await nb.open(page);
      return made;
    }

    test('G-1: an Undo saved while the boxes are read: the approval is not left applied, and the reading derives what is saved', () async {
      final (page2, box2) = await secondTracker();
      final fileA = File('$binderPath/$page.canvas');
      await nb.flush();
      // The page as it was before the approval: what an Undo, saved by another device, brings back.
      final undone = fileA.readAsStringSync();
      final a = idOf(await propose(code, page, box, [_idea]));
      final b = idOf(await propose(code, page2, box2, [_idea]));
      final c = idOf(await propose(code, page2, box2, [
        {..._idea, 'title': 'Third idea'},
      ]));
      await nb.refreshTrackerProposals(binderPath);
      await approveOf(page, box, a);
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.flush();
      await nb.refreshTrackerProposals(binderPath);
      expect(statusOf(page, box, a), TrackerProposalStatus.applied);
      await until(() => !nb.trackerBusyForTest, what: 'the readings the setup started');
      var fired = false;
      hooks.onRead = (id) async {
        if (id != page2 || fired) return;
        fired = true;
        fileA.writeAsStringSync(undone);
        await nb.checkFile(fileA.path);
      };
      // Rejecting one proposal changes the binder file: the boxes are read again.
      await nb.rejectTrackerProposal(binderPath, c);
      expect(fired, isTrue);
      await until(() => !nb.trackerBusyForTest, what: 'every reading to end');
      expect(statusOf(page, box, a), TrackerProposalStatus.pending, reason: 'the page was replaced during the reading: what is shown is what is saved');
      expect(statusOf(page2, box2, b), TrackerProposalStatus.pending);
      expect(nb.trackerPendingCount(binderPath), 2);
    });

    // Holds the first read of [held], and says when it is held.
    ({Future<void> held, void Function() release}) holdRead(String held) {
      final gate = Completer<void>();
      final reached = Completer<void>();
      var took = false;
      hooks.onRead = (id) async {
        if (id != held || took) return;
        took = true;
        reached.complete();
        await gate.future;
      };
      return (held: reached.future, release: gate.complete);
    }

    // A record another device filed, put into the binder file as sync does.
    void filedBySync(TrackerProposal r) {
      final b = savedBinder();
      File('$binderPath/$binderFileName').writeAsStringSync(
        b.withTrackerProposals([...?b.trackerProposalEntries, TrackerProposalEntry.of(r)]).write(),
      );
    }

    test('H-1: an older reading that ends last does not overwrite a newer one: a rejection made meanwhile stays', () async {
      final (page2, box2) = await secondTracker();
      final a = idOf(await propose(code, page, box, [_idea]));
      idOf(await propose(code, page2, box2, [_idea]));
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.refreshTrackerProposals(binderPath);
      await until(() => !nb.trackerBusyForTest, what: 'the readings the setup started');
      final h = holdRead(page2);
      filedBySync(record('sync0001', page2, box2, [_idea]));
      final older = nb.refreshTrackerProposals(binderPath);
      await h.held;
      // A newer reading (the rejection's) runs and ends while the older waits.
      await nb.rejectTrackerProposal(binderPath, a);
      expect(statusOf(page, box, a), TrackerProposalStatus.rejected);
      h.release();
      await older;
      await until(() => !nb.trackerBusyForTest, what: 'every reading to end');
      expect(statusOf(page, box, a), TrackerProposalStatus.rejected, reason: 'the older reading read the file before the rejection');
      expect(nb.trackerPendingCount(binderPath), 2);
    });

    test('H-1: the same for a proposal filed while an older reading waits: it is listed', () async {
      final (page2, box2) = await secondTracker();
      idOf(await propose(code, page, box, [_idea]));
      idOf(await propose(code, page2, box2, [_idea]));
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.refreshTrackerProposals(binderPath);
      await until(() => !nb.trackerBusyForTest, what: 'the readings the setup started');
      final h = holdRead(page2);
      filedBySync(record('sync0001', page2, box2, [_idea]));
      final older = nb.refreshTrackerProposals(binderPath);
      await h.held;
      final filed = idOf(await propose(code, page, box, [
        {..._idea, 'title': 'Filed meanwhile'},
      ]));
      await nb.refreshTrackerProposals(binderPath);
      expect(statusOf(page, box, filed), TrackerProposalStatus.pending);
      h.release();
      await older;
      await until(() => !nb.trackerBusyForTest, what: 'every reading to end');
      expect(statusOf(page, box, filed), TrackerProposalStatus.pending, reason: 'the older reading did not know it');
      expect(nb.trackerPendingCount(binderPath), 4);
    });

    test('H-1: Approve asks the binder file as it is now: a rejection saved and not read yet is not approved', () async {
      final a = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final shown = NotebookTracker.trackerOpsSignature(savedBinder().trackerProposals.firstWhere((r) => r.id == a));
      final b = savedBinder();
      File('$binderPath/$binderFileName').writeAsStringSync(
        b.withTrackerProposals([for (final r in b.trackerProposals) TrackerProposalEntry.of(r.id == a ? r.rejectedAt(DateTime.now().millisecondsSinceEpoch) : r)]).write(),
      );
      await expectLater(
        nb.approveTrackerProposalOnPage(page, box, a, shown: shown, commitDraft: (_) => null),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('no longer waiting'))),
      );
      expect(flowOf(box).items.where((i) => i.title == 'Idea'), isEmpty);
    });

    test('H-2: a binder that is added again shows the count of its proposals, without a click', () async {
      idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      expect(nb.trackerPendingCount(binderPath), 1);
      await nb.flush();
      await nb.removeBinder(binderPath);
      expect(nb.trackerPendingCount(binderPath), 0, reason: 'a binder removed shows nothing');
      await nb.addBinder(binderPath);
      await until(() => nb.trackerPendingCount(binderPath) == 1, what: 'the count of the binder added again');
    });

    test('H-3: a proposal of a page that moved to another binder is rejected where it is filed, never a success without a rejection', () async {
      final a = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final folder = await Directory('${root.path}/Other').create();
      final other = (await nb.addBinder(folder.path)).path;
      expect(await nb.moveToLocation(page, binderPath: other), isTrue);
      await nb.refreshTrackerProposals(binderPath);
      final rec = savedBinder().trackerProposals.firstWhere((r) => r.id == a);
      expect(await nb.trackerRejectFor(rec), isNull);
      expect(savedBinder().trackerProposals.firstWhere((r) => r.id == a).isRejected, isTrue, reason: 'rejected in the file it was filed in');
      // A record nobody holds: told, not a success.
      expect(await nb.trackerRejectFor(record('nobody0001', page, box, [_idea])), isNotNull);
    });

    test('H-4: Open on a page that is gone says so, and leaves no request set', () async {
      final notices = <String>[];
      final sub = nb.attachmentNotices.listen(notices.add);
      await nb.openTrackerProposal('nosuchpage', 'nosuchbox');
      await nb.openTrackerProposal(page, 'nosuchbox');
      await until(() => notices.length == 2, what: 'two notices');
      expect(notices.first, contains('gone'));
      expect(notices.last, contains('gone'));
      expect(nb.trackerRecordsFor('nosuchbox').review.value, isFalse);
      await sub.cancel();
    });

    test('A-1: a newer reading that can not read the binder file does not make a good older one stale', () async {
      final (page2, box2) = await secondTracker();
      idOf(await propose(code, page, box, [_idea]));
      idOf(await propose(code, page2, box2, [_idea]));
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.refreshTrackerProposals(binderPath);
      await until(() => !nb.trackerBusyForTest, what: 'the readings the setup started');
      final h = holdRead(page2);
      filedBySync(record('sync0001', page2, box2, [_idea]));
      final older = nb.refreshTrackerProposals(binderPath);
      await h.held;
      // The newer reading finds the file unreadable (a sync halfway), and gives up.
      final file = File('$binderPath/$binderFileName');
      final good = file.readAsStringSync();
      file.writeAsStringSync('{ not a binder');
      await nb.refreshTrackerProposals(binderPath);
      file.writeAsStringSync(good);
      h.release();
      await older;
      await until(() => !nb.trackerBusyForTest, what: 'every reading to end');
      expect(statusOf(page2, box2, 'sync0001'), TrackerProposalStatus.pending, reason: 'the older reading read the file well, and nothing newer did');
    });

    test('A-2/T-6: the view\'s draft is committed once the approval goes on, before the box is read; another box\'s draft is not touched', () async {
      final a = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final shown = NotebookTracker.trackerOpsSignature(savedBinder().trackerProposals.firstWhere((r) => r.id == a));
      var committed = 0, other = 0;
      // Another box's draft, registered with the page's canvas as a view does.
      nb.current!.addEditorCommit(() => other++);
      await nb.approveTrackerProposalOnPage(page, box, a, shown: shown, fromBoxView: true, commitDraft: (_) {
        committed++;
        // The user typed in a cell while the file was read: the draft lands first.
        final r = applyFlowOps(flowOf(box), [FlowWireOp.updateItem('s1', {'title': 'Typed meanwhile'})]) as FlowOpsApplied;
        nb.current!.editBox(box, r.data, undo: FlowEdit(r.inverse));
        return null;
      });
      expect(committed, 1, reason: 'the draft is committed again before the approval');
      expect(other, 0, reason: "another box's draft is left alone");
      expect(flowOf(box).itemsById['s1']!.title, 'Typed meanwhile');
      expect(flowOf(box).items.where((i) => i.title == 'Idea'), hasLength(1), reason: 'and the approval went on top of it');
    });

    test('U-1: a draft that makes the box another than the question showed stops the approval, the draft stays', () async {
      final a = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final shown = NotebookTracker.trackerOpsSignature(savedBinder().trackerProposals.firstWhere((r) => r.id == a));
      await expectLater(
        nb.approveTrackerProposalOnPage(page, box, a, shown: shown, fromBoxView: true, commitDraft: (_) {
          final r = applyFlowOps(flowOf(box), [FlowWireOp.updateItem('s1', {'title': 'Typed meanwhile'})]) as FlowOpsApplied;
          nb.current!.editBox(box, r.data, undo: FlowEdit(r.inverse));
          return 'The box changed. Look at it again.';
        }),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', 'The box changed. Look at it again.')),
      );
      expect(flowOf(box).itemsById['s1']!.title, 'Typed meanwhile', reason: "the user's draft is kept");
      expect(flowOf(box).items.where((i) => i.title == 'Idea'), isEmpty);
      expect(flowOf(box).trackerAppliedIds, isEmpty);
    });


    test('T-6: an approval that is refused commits no draft', () async {
      final a = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final shown = NotebookTracker.trackerOpsSignature(savedBinder().trackerProposals.firstWhere((r) => r.id == a));
      final b = savedBinder();
      File('$binderPath/$binderFileName').writeAsStringSync(
        b.withTrackerProposals([for (final r in b.trackerProposals) TrackerProposalEntry.of(r.id == a ? r.rejectedAt(DateTime.now().millisecondsSinceEpoch) : r)]).write(),
      );
      var committed = 0;
      await expectLater(
        nb.approveTrackerProposalOnPage(page, box, a, shown: shown, fromBoxView: true, commitDraft: (_) { committed++; return null; }),
        throwsA(isA<NotebookException>()),
      );
      await expectLater(
        nb.approveTrackerProposalOnPage(page, box, 'nosuchproposal', shown: shown, fromBoxView: true, commitDraft: (_) { committed++; return null; }),
        throwsA(isA<NotebookException>()),
      );
      expect(committed, 0);
    });

    test('T-7: a binder that goes and comes back keeps counting its readings: one that was running before is dropped', () async {
      final (page2, box2) = await secondTracker();
      final a = idOf(await propose(code, page, box, [_idea]));
      idOf(await propose(code, page2, box2, [_idea]));
      await nb.open(await nb.createPage(binderPath: binderPath));
      await nb.refreshTrackerProposals(binderPath);
      await until(() => !nb.trackerBusyForTest, what: 'the readings the setup started');
      final h = holdRead(page2);
      filedBySync(record('sync0001', page2, box2, [_idea]));
      final older = nb.refreshTrackerProposals(binderPath); // read the file with all three open
      await h.held;
      await nb.flush();
      await nb.removeBinder(binderPath);
      // While it is away, a proposal is rejected in its file; then it comes back.
      final b = savedBinder();
      File('$binderPath/$binderFileName').writeAsStringSync(
        b.withTrackerProposals([for (final r in b.trackerProposals) TrackerProposalEntry.of(r.id == a ? r.rejectedAt(DateTime.now().millisecondsSinceEpoch) : r)]).write(),
      );
      await nb.addBinder(binderPath);
      await until(() => nb.trackerPendingCount(binderPath) == 2, what: 'the reading after the binder came back');
      h.release();
      await older;
      await until(() => !nb.trackerBusyForTest, what: 'every reading to end');
      expect(nb.trackerPendingCount(binderPath), 2, reason: 'the reading that began before the binder went did not overwrite the newer one');
    });

    // R-1: a binder file that can't be read now can't say the proposal is still
    // open: nothing is approved, no draft is committed.
    for (final (name, damage) in <(String, void Function(File))>[
      ('unreadable', (f) => f.writeAsStringSync('{ not a binder')),
      ('missing', (f) => f.deleteSync()),
      ('from a newer version', (f) {
        final j = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
        j['format'] = 999;
        f.writeAsStringSync(jsonEncode(j));
      }),
      ('with proposals that can not be read', (f) {
        final j = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
        j['trackerProposals'] = 'oops';
        f.writeAsStringSync(jsonEncode(j));
      }),
    ]) {
      test('R-1: Approve when the binder file is $name now refuses, applies nothing and commits no draft', () async {
        final a = idOf(await propose(code, page, box, [_idea]));
        await nb.refreshTrackerProposals(binderPath);
        final shown = NotebookTracker.trackerOpsSignature(savedBinder().trackerProposals.firstWhere((r) => r.id == a));
        // A read of the binder file still open (a watcher check, a refresh)
        // makes the delete fail on Windows (errno 32): let the notebook's reads
        // settle first. A refresh timer can start as other work ends, so both
        // must be quiet in the same poll, after the settle as well.
        await until(() => !nb.trackerBusyForTest && nb.inFlightForTest == null, what: 'the readings of the proposals to end');
        await settleNotebooks(notebooks: [nb]);
        await until(() => !nb.trackerBusyForTest && nb.inFlightForTest == null, what: 'the readings of the proposals to end');
        damage(File('$binderPath/$binderFileName'));
        var committed = 0;
        await expectLater(
          nb.approveTrackerProposalOnPage(page, box, a, shown: shown, fromBoxView: true, commitDraft: (_) { committed++; return null; }),
          throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('Try again'))),
        );
        expect(committed, 0);
        expect(flowOf(box).items.where((i) => i.title == 'Idea'), isEmpty);
        expect(flowOf(box).trackerAppliedIds, isEmpty);
      });
    }

    test('V-1: a proposal whose own record the file holds unreadable is not approved from memory', () async {
      final a = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final shown = NotebookTracker.trackerOpsSignature(savedBinder().trackerProposals.firstWhere((r) => r.id == a));
      final file = File('$binderPath/$binderFileName');
      final j = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      for (final e in j['trackerProposals']! as List) {
        if (e is Map && e['id'] == a) e['state'] = 'from a newer version';
      }
      file.writeAsStringSync(jsonEncode(j));
      await expectLater(
        nb.approveTrackerProposalOnPage(page, box, a, shown: shown, commitDraft: (_) => null),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains("can't read"))),
      );
      expect(flowOf(box).items.where((i) => i.title == 'Idea'), isEmpty);
      expect(flowOf(box).trackerAppliedIds, isEmpty);
    });

    test('R-1: Reject (and so the Binder settings row) when the binder file is unreadable is refused, and writes nothing', () async {
      final a = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final file = File('$binderPath/$binderFileName');
      file.writeAsStringSync('{ not a binder');
      await expectLater(nb.rejectTrackerProposal(binderPath, a), throwsA(isA<NotebookException>()));
      expect(file.readAsStringSync(), '{ not a binder', reason: 'the damaged file is never overwritten');
    });

    test('A-3: a read of the binder file that hangs ends Approve with a message after the time limit', () async {
      final a = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final shown = NotebookTracker.trackerOpsSignature(savedBinder().trackerProposals.firstWhere((r) => r.id == a));
      final hang = Completer<void>();
      var armed = true;
      NotebookSteward.stewardPageReadHookForTest = (phase) async {
        if (phase != 'reading' || !armed) return;
        armed = false;
        await hang.future;
      };
      final was = NotebookTracker.trackerApproveReadLimit;
      NotebookTracker.trackerApproveReadLimit = const Duration(milliseconds: 200);
      addTearDown(() {
        NotebookTracker.trackerApproveReadLimit = was;
        NotebookSteward.stewardPageReadHookForTest = null;
      });
      await expectLater(
        nb.approveTrackerProposalOnPage(page, box, a, shown: shown, commitDraft: (_) => null),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('in time'))),
      );
      expect(flowOf(box).items.where((i) => i.title == 'Idea'), isEmpty);
      hang.complete();
    });

    test('A-4: Reject of a proposal this binder does not hold is told, and rejects nothing; of one it holds, rejects it in the file', () async {
      final a = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final before = File('$binderPath/$binderFileName').readAsStringSync();
      await expectLater(nb.rejectTrackerProposal(binderPath, 'nobody0001'), throwsA(isA<NotebookException>()));
      expect(File('$binderPath/$binderFileName').readAsStringSync(), before, reason: 'nothing was written');
      expect(savedBinder().trackerProposals.firstWhere((r) => r.id == a).isRejected, isFalse);
      await nb.rejectTrackerProposal(binderPath, a);
      expect(savedBinder().trackerProposals.firstWhere((r) => r.id == a).isRejected, isTrue);
    });

    test('G-5: a reading of unchanged files and pages reads no page, however often it is asked for', () async {
      final (page2, box2) = await secondTracker();
      idOf(await propose(code, page, box, [_idea]));
      idOf(await propose(code, page2, box2, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      await nb.refreshTrackerProposals(binderPath);
      await until(() => !nb.trackerBusyForTest, what: 'the readings the setup started');
      hooks.reads = 0;
      for (var i = 0; i < 3; i++) {
        await nb.refreshTrackerProposals(binderPath);
      }
      expect(hooks.reads, 0);
    });

    test('G-2: an older binder file that sync puts back after our own write is noticed, without a click', () async {
      final file = File('$binderPath/$binderFileName');
      final older = file.readAsStringSync();
      final id = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      expect(statusOf(page, box, id), TrackerProposalStatus.pending);
      // The older file, as a sync client puts it back: no file check saw our write.
      file.writeAsStringSync(older);
      await nb.checkBinderFile(file.path, force: true);
      await until(() => nb.trackerProposalsFor(page, box).isEmpty, within: const Duration(seconds: 4), what: 'the older file to be read');
      expect(nb.trackerPendingCount(binderPath), 0);
    });

    test('G-4: a copy whose merge is refused is kept, and no temporary file is left', () async {
      nb.questioner = (q, title) async => true;
      final copy = writeCopy([record('refusedd1', page, box, [_idea])]);
      seams.failMoves = 1000;
      await nb.refreshBinderCopies(binderPath);
      final row = nb.binderCopyRows(nb.binders.firstWhere((b) => b.path == binderPath)).firstWhere((r) => r.name == 'noted-binder-conflict-1.json');
      await expectLater(nb.deleteBinderCopy(binderPath, row.path), throwsA(isA<NotebookException>()));
      seams.failMoves = 0;
      expect(copy.existsSync(), isTrue);
      expect(tempsIn(binderPath), isEmpty);
    });

    test('a refresh called from a listener settles: a refused landing tells nobody, so it does not start itself again', () async {
      writeCopy([record('looping01', page, box, [_idea])]);
      seams.failMoves = 1000;
      await nb.refreshBinderCopies(binderPath);
      var calls = 0, running = 0;
      void listener() {
        if (calls >= 30) return;
        calls++;
        running++;
        unawaited(nb.refreshTrackerProposals(binderPath).whenComplete(() => running--));
      }

      nb.addListener(listener);
      addTearDown(() => nb.removeListener(listener));
      await nb.refreshTrackerProposals(binderPath);
      await until(() => running == 0, what: 'the readings the listener started');
      seams.failMoves = 0;
      expect(calls, lessThan(15), reason: 'a listener that reads again settles: only a change tells it');
    });

    test('Reject of a record rejected already changes nothing and tells nobody', () async {
      final id = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      await nb.rejectTrackerProposal(binderPath, id);
      await setupEnded();
      var told = 0;
      void listener() => told++;
      nb.addListener(listener);
      addTearDown(() => nb.removeListener(listener));
      final bytes = File('$binderPath/$binderFileName').readAsBytesSync();
      await nb.rejectTrackerProposal(binderPath, id);
      expect(File('$binderPath/$binderFileName').readAsBytesSync(), bytes);
      expect(told, 0);
    });

    test('a box view\'s holder: replaced only when a record changed, the same objects kept, dropped when its last listener leaves', () async {
      final a = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final holder = nb.trackerRecordsFor(box);
      var told = 0;
      void listener() => told++;
      holder.addListener(listener);
      expect(holder.value.map((r) => r.id), [a]);
      final first = holder.value.single;
      final b = idOf(await propose(code, page, box, [
        {..._idea, 'title': 'Another idea'},
      ]));
      await nb.refreshTrackerProposals(binderPath);
      expect(holder.value.map((r) => r.id).toSet(), {a, b});
      expect(holder.value.firstWhere((r) => r.id == a), same(first), reason: 'a record that did not change is the same object');
      final seen = told;
      await nb.refreshTrackerProposals(binderPath);
      expect(told, seen, reason: 'nothing changed: the list is not replaced');
      await nb.rejectTrackerProposal(binderPath, b);
      expect(told, greaterThan(seen));
      expect(holder.value.firstWhere((r) => r.id == a), same(first));
      holder.removeListener(listener);
      expect(nb.trackerHoldersForTest, 1, reason: 'it holds a record: kept');
      // A box nobody listens to any more, with nothing filed: nothing stays.
      for (var i = 0; i < 20; i++) {
        final h = nb.trackerRecordsFor('openedbox$i');
        h.addListener(listener);
        h.removeListener(listener);
      }
      expect(nb.trackerHoldersForTest, 1);
      nb.trackerRecordsFor('stays').addListener(listener);
      nb.dispose();
      expect(nb.trackerHoldersForTest, 0, reason: 'disposed with the notebook');
      nb = await openNotebook(access: service);
    });
  });

  group('reload equivalence', () {
    late String code, page, box;
    setUp(() async {
      code = await connected();
      (page, box) = await trackerBox(code);
    });

    // The notebook as a fresh start reads it from the folders.
    Future<Notebook> restarted({PageStore Function(Directory)? storeFactory}) async {
      await nb.flush();
      nb.dispose();
      service.dispose();
      service = AiAccessService(dataFolder: data);
      final n = Notebook(
        PageStore(Directory('${data.path}/pages')),
        buildModules(aiAccess: service),
        saveDelay: Duration.zero,
        bindersFile: File('${data.path}/binders.json'),
        aiAccess: service,
        storeFactory: storeFactory ?? PageStore.new,
        binderStoreFactory: (d) => SeamStore(d, seams),
      );
      n.aiApprover = (r) async => true;
      await n.load();
      nb = n;
      await nb.open(page);
      return n;
    }

    test('approve, then reload: applied, the data is the same, the binder file is unchanged', () async {
      final id = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final fileBefore = File('$binderPath/$binderFileName').readAsStringSync();
      await approveOf(page, box, id);
      final onScreen = jsonEncode(flowOf(box).toJson());
      await restarted();
      expect(jsonEncode(flowOf(box).toJson()), onScreen);
      await nb.refreshTrackerProposals(binderPath);
      expect(statusOf(page, box, id), TrackerProposalStatus.applied);
      expect(File('$binderPath/$binderFileName').readAsStringSync(), fileBefore, reason: 'an approval writes only the page');
    });

    test('approve and undo, then reload: open again, nothing applied', () async {
      final id = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      final before = jsonEncode(flowOf(box).toJson());
      await approveOf(page, box, id);
      nb.current!.undo();
      await nb.flush();
      await restarted();
      expect(jsonEncode(flowOf(box).toJson()), before);
      await nb.refreshTrackerProposals(binderPath);
      expect(statusOf(page, box, id), TrackerProposalStatus.pending);
    });

    test('a failed save, then a restart: the recovery entry replays the ops and the id together', () async {
      final id = idOf(await propose(code, page, box, [_idea]));
      await nb.refreshTrackerProposals(binderPath);
      // Restart on a store that fails its saves.
      FailStore? failing;
      await restarted(storeFactory: (d) => FailStore(d));
      // The binder's page store is the one the notebook made for the binder.
      failing = nb.binders.firstWhere((b) => b.path == binderPath).store as FailStore;
      failing.failWith = const FileSystemException('disk full');
      await nb.refreshTrackerProposals(binderPath);
      await expectLater(approveOf(page, box, id), throwsA(isA<NotebookException>()));
      final onScreen = jsonEncode(flowOf(box).toJson());
      expect(flowOf(box).trackerAppliedIds, {id}, reason: 'kept on screen');
      final file = readPage(File('$binderPath/$page.canvas').readAsStringSync());
      final saved = codec.decode((file.node(box)! as BoxRecord).data!.decode(), 1);
      expect(saved.trackerAppliedIds, isEmpty, reason: 'the file still holds the older box');
      // The app ends here; the next start finds the recovery entry.
      nb.dispose();
      service.dispose();
      service = AiAccessService(dataFolder: data);
      nb = Notebook(
        PageStore(Directory('${data.path}/pages')),
        buildModules(aiAccess: service),
        saveDelay: Duration.zero,
        bindersFile: File('${data.path}/binders.json'),
        aiAccess: service,
        binderStoreFactory: (d) => SeamStore(d, seams),
      );
      nb.aiApprover = (r) async => true;
      await nb.load();
      await nb.open(page);
      await nb.flush();
      expect(jsonEncode(flowOf(box).toJson()), onScreen, reason: 'the replay holds the ops and the id together');
      await nb.refreshTrackerProposals(binderPath);
      expect(statusOf(page, box, id), TrackerProposalStatus.applied);
    });
  });

  group('filing', () {
    test('a proposal is stored in the binder file and its id answered; the same ops again answer the same id', () async {
      final code = await connected();
      final (page, box) = await trackerBox(code);
      final first = idOf(await propose(code, page, box, [_idea]));
      final second = idOf(await propose(code, page, box, [_idea]));
      expect(second, first);
      final records = savedBinder().trackerProposals;
      expect(records.map((r) => r.id), [first]);
      expect(records.single.page, page);
      expect(records.single.box, box);
      expect(records.single.by!.label, 'Mine');
      // The box itself is untouched.
      expect(flowOf(box).items.where((i) => i.title == 'Idea'), isEmpty);
      expect(tempsIn(binderPath), isEmpty);
    });

    test('refused: Read level, a removal, exitConfirmed, and the 51st open one', () async {
      final code = await connected();
      final (page, box) = await trackerBox(code);
      await nb.setStewardLevel(box, parseAiToken(code)!.id, StewardLevel.read);
      final readOnly = await propose(code, page, box, [_idea]);
      expect((readOnly as AiLinkError).code, AiLinkCode.notPermitted);
      await nb.setStewardLevel(box, parseAiToken(code)!.id, StewardLevel.write);
      final removal = await propose(code, page, box, [
        {'op': 'removeItem', 'id': 's1'},
      ]);
      expect(removal.ok, isFalse, reason: '$removal');
      final confirmed = await propose(code, page, box, [
        {
          'op': 'updateItem',
          'id': 'p1',
          'fields': {'exitConfirmed': 'abcdabcdabcdabcd'},
          'expect': {'exitConfirmed': null},
        },
      ]);
      expect(confirmed.ok, isFalse, reason: '$confirmed');
      expect(savedBinder().trackerProposals, isEmpty);
      for (var n = 0; n < trackerProposalMaxOpen; n++) {
        idOf(await propose(code, page, box, [
          {..._idea, 'title': 'Idea $n'},
        ]));
      }
      final over = await propose(code, page, box, [
        {..._idea, 'title': 'One too many'},
      ]);
      expect(over.ok, isFalse, reason: '$over');
      expect(savedBinder().trackerProposals.length, trackerProposalMaxOpen);
    });

    for (final withdrawn in [false, true]) {
      test('a filing published in doubt${withdrawn ? ', the code gone from the file put back' : ''} is told as "may have been saved", never as not done', () async {
        final code = await connected();
        final (page, box) = await trackerBox(code);
        final token = await nb.connectBinderSteward(binderPath, 'In the file');
        await nb.flush();
        final older = savedBinder();
        final st = older.steward!;
        final back = withdrawn
            ? older.withSteward(st.restricted(revoked: {parseAiToken(token)!.id}, closedOff: false).json)
            : older;
        var publishes = 0;
        seams.beforeFinalCheck = (path) async {
          if (!path.contains('.cas-')) return;
          publishes++;
          File('$binderPath/$binderFileName').writeAsStringSync(back.write());
        };
        addTearDown(() => seams.beforeFinalCheck = null);
        final r = await propose(token, page, box, [_idea]);
        seams.beforeFinalCheck = null;
        expect(publishes, greaterThan(0), reason: '$r');
        expect(r, isA<AiLinkError>().having((e) => e.message, 'message', '$binderUnconfirmedText.'));
        expect((r as AiLinkError).code, AiLinkCode.saveFailed);
      });
    }

    test('a code withdrawn while the write waits for the publish: refused, nothing stored, the temp removed', () async {
      final code = await connected();
      final (page, box) = await trackerBox(code);
      final hold = seams.holdNext();
      final job = propose(code, page, box, [_idea]);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      // The revocation is committed on the open page at once; its save waits
      // behind the job on the chain.
      final revoked = nb.revokeSteward(boxOf(stewardBoxTypeId)!, parseAiToken(code)!.id);
      hold.complete();
      final r = await job;
      await revoked;
      expect(r.ok, isFalse, reason: '$r');
      expect((r as AiLinkError).code, isIn([AiLinkCode.badCode, AiLinkCode.notApproved]));
      expect(savedBinder().trackerProposals, isEmpty);
      expect(tempsIn(binderPath), isEmpty);
    });

    test('F-1: a revocation that syncs into the binder file while the filing waits: refused, nothing stored, no temp (a steward whose settings are in the binder file)', () async {
      final tokenText = await nb.connectBinderSteward(binderPath, 'Mine');
      expect((await tool(tokenText, 'steward_info')).ok, isTrue);
      final id = parseAiToken(tokenText)!.id;
      final (page, box) = await trackerBox(tokenText);
      expect(savedBinder().steward, isNotNull, reason: 'the steward is in the binder file');
      final hold = seams.holdNext();
      final job = propose(tokenText, page, box, [_idea]);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      // Another device's revocation arrives as a replaced binder file.
      final b = savedBinder();
      File('$binderPath/$binderFileName').writeAsStringSync(b.withSteward(b.steward!.withRevoked([id]).json).write());
      hold.complete();
      final r = await job;
      expect(r.ok, isFalse, reason: '$r');
      expect((r as AiLinkError).code, AiLinkCode.badCode);
      expect(savedBinder().trackerProposals, isEmpty);
      expect(tempsIn(binderPath), isEmpty);
    });

    for (final (marks, ok) in [(1, true), (2, false)]) {
      test('N-2: the closed page has $marks byte order mark(s) when the level is read again: ${ok ? 'filed' : 'refused'}', () async {
        final code = await nb.connectBinderSteward(binderPath, 'Mine');
        expect((await tool(code, 'steward_info')).ok, isTrue);
        final (page, box) = await trackerBox(code);
        // Another page is open, so the box is read from its file.
        await nb.open(await nb.createPage(binderPath: binderPath));
        await nb.flush();
        final hold = seams.holdNext();
        final job = propose(code, page, box, [_idea]);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        for (var n = 0; n < marks; n++) {
          addByteOrderMark(File('$binderPath/$page.canvas'));
        }
        hold.complete();
        final r = await job;
        expect(r.ok, ok, reason: '$r');
        expect(savedBinder().trackerProposals, hasLength(ok ? 1 : 0));
        expect(tempsIn(binderPath), isEmpty);
      });
    }

    test('N-2: a level lowered on the box while the filing waits refuses it', () async {
      final code = await connected();
      final (page, box) = await trackerBox(code);
      final hold = seams.holdNext();
      final job = propose(code, page, box, [_idea]);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final plain = FlowData(
        top: {...flowOf(box).top, 'settings': {'v': boxSettingsVersion}},
        statuses: flowOf(box).statuses,
        items: flowOf(box).items,
      );
      expect(nb.current!.replaceBoxData({box: codec.decode(plain.toJson(), 1)}), 1);
      hold.complete();
      final r = await job;
      expect(r.ok, isFalse, reason: '$r');
      expect(savedBinder().trackerProposals, isEmpty);
      expect(tempsIn(binderPath), isEmpty);
    });
  });
}
