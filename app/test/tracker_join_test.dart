// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The development tracker's proposals through the running app with the real
// modules (design 2026-12-13-02, revision 2): filed by a steward, counted in
// the box and in the binder's steward badge, decided in the box's Review panel
// (Approve is the app's one commit path) and in Binder settings, and read again
// after a sync and a restart.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/settings_panel.dart';
import 'package:noted/src/tracker_proposals.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/settle_saves.dart';

const _idea = {
  'op': 'addItem',
  'title': 'Idea from the steward',
  'type': 'feature',
  'priority': 'p2',
  'parent': 'inbox',
};

void main() {
  const codec = FlowCodec();
  late Directory root;
  late AiAccessService service;
  late AppSettings settings;
  late Notebook nb;
  late String binderPath, code, page, box;

  Finder key(String k) => find.byKey(ValueKey(k));

  Notebook newNotebook() {
    final n = Notebook(
      PageStore(Directory('${root.path}/data/pages')),
      buildModules(aiAccess: service, flowProposals: flowProposalsOf(() => nb)),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}/data/binders.json'),
      aiAccess: service,
      settings: settings,
    );
    n.aiApprover = (r) async => true;
    return n;
  }

  Future<T> io<T>(WidgetTester t, Future<T> Function() f) async =>
      (await t.runAsync(f)) as T;

  // Test-clock time and real IO taking turns until [done], with no fixed wait.
  Future<void> until(WidgetTester t, bool Function() done, String what) =>
      pumpUntil(t, done, what, step: const Duration(milliseconds: 50));

  Future<void> untilFound(WidgetTester t, Finder f, String what) =>
      until(t, () => f.evaluate().isNotEmpty, what);

  Future<void> tap(WidgetTester t, String k) async {
    await untilFound(t, key(k), k);
    await t.ensureVisible(key(k));
    await t.tap(key(k));
    await t.pump();
  }

  Future<AiLinkResponse> tool(
    String op, [
    Map<String, Object?> args = const {},
  ]) => nb.handleAiLink(
    AiLinkSteward(
      code: code,
      session: 's',
      app: 'Test',
      stewardOp: op,
      args: args,
    ),
  );

  File pageFile() => File('$binderPath/$page.canvas');
  // The binder file as it is now; none while a change of it is being published.
  List<TrackerProposal> savedProposals() {
    try {
      return Binder.parse(
        File('$binderPath/$binderFileName').readAsStringSync(),
      ).trackerProposals;
    } on FileSystemException {
      return const [];
    }
  }

  Binder savedBinder() =>
      Binder.parse(File('$binderPath/$binderFileName').readAsStringSync());

  // The box as the page file holds it (what is saved).
  // Null while the file is being replaced.
  FlowData? onDisk() {
    try {
      return codec.decode(
        (readPage(pageFile().readAsStringSync()).node(box)! as BoxRecord).data!
            .decode(),
        1,
      );
    } on FileSystemException {
      return null;
    }
  }

  Future<String> file(
    WidgetTester t,
    List<Object?> ops, {
    String reason = 'Because the steward found it',
  }) async {
    final r = await io(
      t,
      () => tool('edit_flow_box', {
        'page_id': page,
        'box_id': box,
        'ops': [
          {'op': 'propose', 'reason': reason, 'ops': ops},
        ],
      }),
    );
    expect(
      r,
      isA<AiLinkStewardDone>(),
      reason: r is AiLinkError ? r.message : '$r',
    );
    return (r as AiLinkStewardDone).result['proposal']! as String;
  }

  // A notebook with a binder, a steward, and a tracker box on the open page.
  Future<void> boot(WidgetTester t, {bool asTracker = true}) async {
    t.view.physicalSize = const Size(1600, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      root = await Directory.systemTemp.createTemp('noted_tracker_join');
      await Directory('${root.path}/data/pages').create(recursive: true);
      service = AiAccessService(dataFolder: Directory('${root.path}/data'));
      settings = AppSettings(File('${root.path}/data/settings.json'));
      nb = newNotebook();
      await nb.load();
      final folder = await Directory('${root.path}/Work').create();
      binderPath = (await nb.addBinder(folder.path)).path;
      await nb.setBinderAiAccess(binderPath, AiAccess.open);
      page = await nb.createPage(binderPath: binderPath);
      await nb.open(page);
      await nb.insertSteward();
      String? boxOf(String typeId) {
        for (final n in nb.current!.page.nodes) {
          if (n is BoxRecord && n.typeId == typeId) return n.id;
        }
        return null;
      }

      await nb.setStewardClosedWrites(boxOf(stewardBoxTypeId)!, true);
      code = await nb.connectSteward(boxOf(stewardBoxTypeId)!, 'Mine');
      final made = await tool('create_flow_box', {
        'page_id': page,
        'width': 900,
        'height': 560,
        'x': 40,
        'y': 20,
        'ops': [
          {'op': 'addItem', 'id': 'x', 'title': 'x'},
        ],
      });
      box = (made as AiLinkStewardDone).result['box']! as String;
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
      final existing = FlowData.fromJson(
        codec.encode(
              codec.decode(
                (nb.current!.page.node(box)! as BoxRecord).data!.decode(),
                1,
              ),
            )!
            as Map<String, Object?>,
      );
      final tracker = FlowData(
        top: {
          'view': 'timeline',
          'layout': 'auto',
          'tracker': {'v': 1},
          'settings': existing.top['settings'],
        },
        statuses: flowTrackerStatuses(),
        items: [
          item('inbox', 'Inbox', 'a', {'kind': 'inbox'}),
          item('triage', 'Triage', 'b', {'kind': 'triage'}),
          item('p1', 'M1', 'c', {
            'kind': 'phase',
            'state': 'active',
            'exit': 'Ship it',
          }),
          item('s1', 'Step', 'a', {
            'parent': 'p1',
            'status': 'doing',
            'type': 'feature',
            'priority': 'p1',
          }),
        ],
      );
      if (asTracker) {
        nb.current!.replaceBoxData({box: codec.decode(tracker.toJson(), 1)});
      }
      await nb.flush();
    });
  }

  Future<void> showHome(WidgetTester t, {bool flowBox = true}) async {
    await t.pumpWidget(
      MaterialApp(
        home: Home(notebook: nb, settings: settings),
      ),
    );
    if (flowBox) await untilFound(t, key('flow-review'), 'the flow box');
  }

  Future<void> finish(WidgetTester t) async {
    // A decision ends with a reading, then a 500 ms guard against a second
    // click: both are over before the box goes.
    await settleNotebooks(tester: t, notebooks: [nb]);
    await t.pump(const Duration(milliseconds: 600));
    await t.pumpWidget(const SizedBox());
    await settleNotebooks(tester: t, notebooks: [nb]);
    await t.runAsync(() async {
      await nb.flush();
      nb.dispose();
      service.dispose();
      settings.dispose();
      await deleteTestFolder(root);
    });
  }

  Finder badgeCount() => find.descendant(
    of: key('steward-badge-$binderPath'),
    matching: key('steward-badge-count'),
  );

  Future<void> openReview(WidgetTester t) async {
    await tap(t, 'flow-review');
    await untilFound(t, key('flow-review-panel'), 'the Review panel');
  }

  testWidgets(
    'filed by the steward: counted in the box and in the steward badge; the Review panel lists it',
    (t) async {
      await boot(t);
      await showHome(t);
      expect(find.text('1 proposal'), findsNothing);
      final id = await file(t, [_idea]);
      await untilFound(t, find.text('1 proposal'), 'the count in the box');
      await untilFound(t, badgeCount(), 'the count in the badge');
      expect(
        find.descendant(of: badgeCount(), matching: find.text('1')),
        findsOneWidget,
      );
      expect(
        nb.trackerPendingCount(binderPath),
        1,
        reason: 'one count: the badge reads the same',
      );
      await openReview(t);
      expect(find.text('Because the steward found it'), findsOneWidget);
      expect(key('flow-proposal-approve-$id'), findsOneWidget);
      await finish(t);
    },
  );

  testWidgets(
    'Approve from the panel: one undo step, saved, applied; Undo opens it again; Reject; each from the panel',
    (t) async {
      await boot(t);
      await showHome(t);
      final id = await file(t, [_idea]);
      await openReview(t);
      await tap(t, 'flow-proposal-approve-$id');
      await tap(t, 'flow-approval-approve');
      await until(
        t,
        () => onDisk()?.trackerAppliedIds.contains(id) ?? false,
        'the approval to be saved',
      );
      expect(
        onDisk()!.items.where((i) => i.title == 'Idea from the steward'),
        hasLength(1),
        reason: 'saved to disk with its id in applied',
      );
      await untilFound(
        t,
        find.text('Idea from the steward'),
        'the new item on screen',
      );
      await until(
        t,
        () =>
            nb.trackerProposalsFor(page, box).single.state.status ==
            TrackerProposalStatus.applied,
        'the record to be applied',
      );
      await until(
        t,
        () => find.text('1 proposal').evaluate().isEmpty,
        'the count to go',
      );
      expect(key('flow-proposal-approve-$id'), findsNothing);
      // One undo step took the ops and the id back together. Not flushed from
      // runAsync: the save would wait 10 s for a reading that needs a pump.
      nb.current!.undo();
      await settleSaves(t, nb);
      await until(
        t,
        () => (onDisk()?.trackerAppliedIds.isEmpty ?? false),
        'the undo to be saved',
      );
      expect(
        onDisk()!.items.where((i) => i.title == 'Idea from the steward'),
        isEmpty,
      );
      await untilFound(
        t,
        key('flow-proposal-approve-$id'),
        'the proposal to be open again',
      );
      await untilFound(t, find.text('1 proposal'), 'the count to come back');
      // Reject, from the panel: the binder file only (after the box's guard against a second click).
      await t.pump(const Duration(milliseconds: 600));
      await tap(t, 'flow-proposal-reject-$id');
      await until(
        t,
        () => savedProposals().any((p) => p.isRejected),
        'the rejection to be saved',
      );
      await until(
        t,
        () => find.text('1 proposal').evaluate().isEmpty,
        'the count to go',
      );
      expect(nb.trackerPendingCount(binderPath), 0);
      expect(onDisk()!.trackerAppliedIds, isEmpty);
      await finish(t);
    },
  );

  testWidgets(
    'a box that cannot be changed: Approve is off with the app\'s reason',
    (t) async {
      await boot(t);
      await showHome(t);
      final id = await file(t, [_idea]);
      await openReview(t);
      await untilFound(
        t,
        key('flow-proposal-approve-$id'),
        'the proposal in the panel',
      );
      expect(
        t.widget<FilledButton>(key('flow-proposal-approve-$id')).onPressed,
        isNotNull,
        reason: 'on before the conflict',
      );
      final b = nb.current!.page.node(box)! as BoxRecord;
      await t.runAsync(
        () async => nb.current!.putBoxRecord(
          b.withConflict(
            BoxConflict.other(node: b.toRaw(), at: 2000, device: 'PC-B'),
          ),
        ),
      );
      await t.pump();
      expect(
        nb.trackerApproveBlockedFor(box),
        contains('conflict'),
        reason: 'the app says why, for the box view to show',
      );
      expect(
        key('flow-proposal-approve-$id').evaluate().isEmpty ||
            t
                    .widget<FilledButton>(key('flow-proposal-approve-$id'))
                    .onPressed ==
                null,
        isTrue,
      );
      await finish(t);
    },
  );

  testWidgets(
    'Binder settings: Open goes to the page and the box and opens its Review panel',
    (t) async {
      await boot(t);
      final id = await file(t, [_idea]);
      final other = await io(t, () async {
        final o = await nb.createPage(binderPath: binderPath);
        await nb.open(o);
        return o;
      });
      await showHome(t, flowBox: false);
      expect(nb.currentId, other);
      await until(t, () => badgeCount().evaluate().isNotEmpty, 'the badge');
      await t.tap(
        find.descendant(
          of: key('steward-badge-$binderPath'),
          matching: key('steward-badge'),
        ),
      );
      await untilFound(
        t,
        key('steward-proposal-$id'),
        'the proposal in Binder settings',
      );
      expect(find.text('Because the steward found it'), findsOneWidget);
      expect(
        t.widget<Text>(key('steward-proposal-text-$id')).data,
        allOf(contains('Mine'), contains('Waiting for your decision')),
      );
      expect(
        key('steward-proposal-reject-$id'),
        findsNothing,
        reason: 'it waits for a decision: decided in the box',
      );
      await tap(t, 'steward-proposal-open-$id');
      await until(t, () => nb.currentId == page, 'the page to open');
      await untilFound(
        t,
        key('flow-review-panel'),
        'the Review panel of the box',
      );
      expect(key('flow-proposal-approve-$id'), findsOneWidget);
      await finish(t);
    },
  );

  testWidgets(
    'Binder settings: a proposal whose box is gone can be rejected there, and goes',
    (t) async {
      await boot(t);
      await showHome(t);
      final lost = TrackerProposal.filed(
        id: 'lostbox0000001',
        page: page,
        box: 'nosuchbox',
        by: const TrackerProposalBy(steward: 'st', code: 'cd', label: 'Mine'),
        at: DateTime.now().millisecondsSinceEpoch,
        reason: 'For a box that is gone\u202e(reversed)\u2066',
        ops: const [_idea],
      );
      await t.runAsync(() async {
        final b = savedBinder();
        File('$binderPath/$binderFileName').writeAsStringSync(
          b.withTrackerProposals([
            ...b.trackerProposalEntries!,
            TrackerProposalEntry.of(lost),
          ]).write(),
        );
        await nb.refreshTrackerProposals(binderPath);
      });
      expect(
        nb.trackerPendingCount(binderPath),
        0,
        reason: 'a gone proposal waits for nothing',
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsPanel.binder(notebook: nb, binderPath: binderPath),
          ),
        ),
      );
      await untilFound(
        t,
        key('steward-proposal-lostbox0000001'),
        'the proposal in Binder settings',
      );
      expect(
        t.widget<Text>(key('steward-proposal-text-lostbox0000001')).data,
        contains('gone'),
      );
      expect(key('steward-proposal-open-lostbox0000001'), findsNothing);
      // The steward's text has no direction override: it can't reorder what is shown.
      expect(find.textContaining('\u202e'), findsNothing);
      expect(find.textContaining('\u2066'), findsNothing);
      expect(find.textContaining('For a box that is gone'), findsOneWidget);
      await tap(t, 'steward-proposal-reject-lostbox0000001');
      await until(
        t,
        () => savedProposals().any(
          (p) => p.id == 'lostbox0000001' && p.isRejected,
        ),
        'the rejection to be saved',
      );
      await until(
        t,
        () => key('steward-proposal-lostbox0000001').evaluate().isEmpty,
        'the row to go',
      );
      await finish(t);
    },
  );

  testWidgets(
    'a proposal that arrives with a synced binder file shows without a click',
    (t) async {
      await boot(t);
      await showHome(t);
      final synced = TrackerProposal.filed(
        id: 'synced00000001',
        page: page,
        box: box,
        by: const TrackerProposalBy(
          steward: 'st',
          code: 'cd',
          label: 'Other device',
        ),
        at: DateTime.now().millisecondsSinceEpoch,
        reason: 'Filed on another device',
        ops: const [_idea],
      );
      await t.runAsync(() async {
        final b = savedBinder();
        File('$binderPath/$binderFileName').writeAsStringSync(
          b.withTrackerProposals([TrackerProposalEntry.of(synced)]).write(),
        );
        await nb.checkBinderFile('$binderPath/$binderFileName', force: true);
      });
      await untilFound(t, find.text('1 proposal'), 'the count in the box');
      await untilFound(t, badgeCount(), 'the count in the badge');
      await finish(t);
    },
  );

  testWidgets(
    'after a restart the count is there: in the box and in the badge',
    (t) async {
      await boot(t);
      await showHome(t);
      await file(t, [_idea]);
      await untilFound(t, find.text('1 proposal'), 'the count in the box');
      await t.pumpWidget(const SizedBox());
      await settleNotebooks(tester: t, notebooks: [nb]);
      await t.runAsync(() async {
        await nb.flush();
        nb.dispose();
        nb = newNotebook();
        await nb.load();
        await nb.open(page);
      });
      await showHome(t);
      await untilFound(
        t,
        find.text('1 proposal'),
        'the count in the box after the restart',
      );
      await untilFound(
        t,
        badgeCount(),
        'the count in the badge after the restart',
      );
      expect(nb.trackerPendingCount(binderPath), 1);
      await finish(t);
    },
  );

  testWidgets(
    'an ordinary flow box and a proposal to make it a tracker: counted, opened from Binder settings, approved (the box is a tracker, saved), undone, rejected',
    (t) async {
      await boot(t, asTracker: false);
      final id = await file(t, [
        {'op': 'setTracker'},
      ], reason: 'Make this a tracker');
      final other = await io(t, () async {
        final o = await nb.createPage(binderPath: binderPath);
        await nb.open(o);
        return o;
      });
      expect(other, isNot(page));
      await showHome(t, flowBox: false);
      await until(t, () => badgeCount().evaluate().isNotEmpty, 'the badge');
      expect(
        find.descendant(of: badgeCount(), matching: find.text('1')),
        findsOneWidget,
      );
      // Open from Binder settings: the page, the box, its panel with the proposals only.
      await t.tap(
        find.descendant(
          of: key('steward-badge-$binderPath'),
          matching: key('steward-badge'),
        ),
      );
      await untilFound(t, key('steward-proposal-open-$id'), 'Open');
      await tap(t, 'steward-proposal-open-$id');
      await until(t, () => nb.currentId == page, 'the page to open');
      await untilFound(
        t,
        key('flow-review-panel'),
        'the Review panel of the box',
      );
      expect(find.text('1 proposal'), findsOneWidget);
      expect(key('flow-filter-type'), findsNothing);
      expect(key('flow-edit-item'), findsNothing);
      expect(key('flow-review-closed'), findsNothing);
      await untilFound(t, key('flow-proposal-approve-$id'), 'the proposal');
      // Approve: the box is a tracker, saved, in one undo step.
      await tap(t, 'flow-proposal-approve-$id');
      await tap(t, 'flow-approval-approve');
      await until(
        t,
        () => onDisk()?.isTracker ?? false,
        'the box to be saved as a tracker',
      );
      expect(onDisk()!.trackerAppliedIds, contains(id));
      await untilFound(t, key('flow-filter-type'), 'the tracker\'s whole row');
      // Undo: the plain box again, the proposal waiting again.
      nb.current!.undo();
      await t.pump();
      await until(
        t,
        () => onDisk() != null && !onDisk()!.isTracker,
        'the undo to be saved',
      );
      await untilFound(
        t,
        key('flow-proposal-approve-$id'),
        'the proposal waiting again',
      );
      expect(key('flow-filter-type'), findsNothing);
      // Reject: the binder file only; the panel closes.
      await t.pump(const Duration(milliseconds: 600));
      await tap(t, 'flow-proposal-reject-$id');
      await until(
        t,
        () => savedProposals().any((p) => p.isRejected),
        'the rejection to be saved',
      );
      await until(
        t,
        () => key('flow-review').evaluate().isEmpty,
        'the row to go',
      );
      expect(key('flow-review-panel'), findsNothing);
      expect(onDisk()!.isTracker, isFalse);
      await finish(t);
    },
  );
}
