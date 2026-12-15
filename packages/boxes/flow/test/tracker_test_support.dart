// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// A development tracker: Inbox, Triage, an Active phase (cap 1, two open
/// items), a Later phase, a Done phase with its closed item, and loose work.
///
/// With [p1Closed] the Active phase's items are all closed (and, with
/// [p1Confirmed], its exit line is confirmed), so it can be marked Done.
FlowData trackerFlow({
  String view = 'timeline',
  bool later = true,
  bool p1Closed = false,
  bool p1Confirmed = false,
  Object? mark = const {'v': 1},
  bool briefs = true,
}) {
  FlowItem i(Map<String, Object?> f) => FlowItem({'status': 'todo', ...f});
  return FlowData(
    top: {'view': view, 'zoom': 'day', 'tracker': mark},
    statuses: flowTrackerStatuses(),
    groups: const [],
    items: [
      i({'id': 'inbox', 'title': 'Inbox', 'kind': 'inbox', 'order': 'a'}),
      i({'id': 'triage', 'title': 'Triage', 'kind': 'triage', 'order': 'b'}),
      i({
        'id': 'p1',
        'title': 'Phase one',
        'kind': 'phase',
        'state': 'active',
        'exit': 'Ship it',
        'cap': 1,
        'order': 'c',
        'exitConfirmed': ?(p1Confirmed ? flowExitHash('Ship it') : null),
      }),
      if (later) i({'id': 'p2', 'title': 'Phase two', 'kind': 'phase', 'state': 'later', 'exit': 'Docs done', 'order': 'd'}),
      i({'id': 'p3', 'title': 'Phase zero', 'kind': 'phase', 'state': 'done', 'exit': 'Old', 'exitConfirmed': flowExitHash('Old'), 'status': 'done', 'order': 'e'}),
      i({'id': 'w0', 'title': 'Old chore', 'parent': 'p3', 'status': 'done', 'type': 'cleanup', 'priority': 'p2', 'end': '2026-10-01', 'order': 'a'}),
      i({'id': 'w1', 'title': 'Fix crash', 'parent': 'inbox', 'type': 'bug', 'priority': 'p1', 'order': 'a'}),
      i({'id': 'w4', 'title': 'Loose idea', 'parent': 'inbox', 'order': 'b'}),
      i({'id': 'w5', 'title': 'Promote me', 'parent': 'inbox', 'type': 'feature', 'priority': 'p2', 'suggestedPhase': later ? 'p2' : 'p1', 'order': 'c'}),
      i({
        'id': 'w2',
        'title': 'Build chips',
        'parent': 'p1',
        'type': 'feature',
        'priority': 'p0',
        'status': p1Closed ? 'done' : 'doing',
        'start': '2026-11-01',
        'end': '2026-12-12',
        'order': 'a',
      }),
      i({'id': 'w6', 'title': 'Write docs', 'parent': 'p1', 'type': 'cleanup', 'priority': 'p2', 'status': 'done', 'end': '2026-12-10', 'order': 'b'}),
      i({'id': 'w7', 'title': 'Blocked thing', 'parent': 'p1', 'type': 'bug', 'priority': 'p1', 'status': p1Closed ? 'done' : 'blocked', 'order': 'c'}),
      if (briefs) ...[
        i({'id': 'b1', 'title': 'Brief: 2 ideas', 'parent': 'inbox', 'brief': {'goal': 'Be faster'}, 'order': 'd'}),
        i({'id': 'i1', 'title': 'Idea one', 'parent': 'b1', 'type': 'feature', 'priority': 'p2', 'order': 'a'}),
        i({'id': 'i2', 'title': 'Idea two', 'parent': 'b1', 'type': 'feature', 'priority': 'p2', 'order': 'b'}),
      ],
    ],
    links: const [],
  );
}

const codec = FlowCodec();

/// The id of the flow box [pumpTracker] makes, so a proposal can be filed for it.
const String trackerBoxId = 'tracker-box';

/// A page with one flow box holding [data].
final class TrackerPage {
  TrackerPage(this.c, this.s, this.boxId, this.module);

  final CanvasController c;
  final FlowBoxViewState s;
  final String boxId;
  final FlowModule module;

  FlowData get saved => codec.decode((c.page.node(boxId)! as BoxRecord).data!.decode(), 1);
}

/// Pumps a page canvas with a flow box (900 px wide unless [width]) holding
/// [data]. The clock is 13 December 2026.
Future<TrackerPage> pumpTracker(
  WidgetTester t,
  FlowData data, {
  FlowModule? module,
  String? boxId,
  double width = 900,
  double height = 500,
  ThemeData? theme,
}) async {
  t.view.physicalSize = const Size(1400, 900);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  module ??= FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 13, 12)), weekStart: DateTime.monday);
  final box = BoxRecord.create(
    id: boxId ?? newId(),
    typeId: codec.typeId,
    dataVersion: codec.dataVersion,
    bounds: Bounds(40, 40, width, height),
    data: RawJson.encode(codec.encode(data)),
    snapshotText: codec.snapshotText(data),
    rev: newId(),
  );
  final c = CanvasController(
    NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
    ModuleRegistry()..register(module),
  );
  await t.pumpWidget(MaterialApp(theme: theme, home: Scaffold(body: PageCanvas(controller: c))));
  await t.pump();
  // The proposals' states are derived after the frame, and shown by the next.
  await t.pump();
  return lastTrackerPage = TrackerPage(c, t.state<FlowBoxViewState>(find.byType(FlowBoxView)), box.id, module);
}

/// Undoes then redoes the last step, and checks [after] holds after the redo
/// and [before] after the undo.
Future<void> expectUndoRedo(WidgetTester t, TrackerPage p, {required void Function(FlowData) before, required void Function(FlowData) after}) async {
  p.c.undo();
  await t.pump();
  await t.pump();
  before(p.saved);
  p.c.redo();
  await t.pump();
  await t.pump();
  after(p.saved);
}

/// The page [pumpTracker] pumped last.
TrackerPage? lastTrackerPage;

/// An `approve` for [FlowProposals] that does what the app does, so a flow test
/// has no commit path of its own: the box's saved data and the record that is
/// there now ([records]) are checked, the approval is applied through
/// [approveTrackerProposal] and committed as one undo step on the page
/// [pumpTracker] pumped last. [blocked] is why Approve is off, if it is.
Future<String?> Function(String, TrackerProposal, Map<String, String>, String? Function(FlowData Function())) trackerApproveSource(
  ValueListenable<List<TrackerProposal>> records, {
  String? Function()? blocked,
}) =>
    (boxId, shown, exitsMet, commitDraft) async {
      final page = lastTrackerPage!;
      if (blocked?.call() case final why?) return why;
      final now = records.value.where((r) => r.id == shown.id).firstOrNull;
      if (now == null || jsonEncode(now.ops) != jsonEncode(shown.ops)) return 'The proposal changed. Look at it again.';
      if (commitDraft(() => page.saved) case final why?) return why;
      final r = approveTrackerProposal(page.saved, shown, at: 1, confirmedExits: exitsMet);
      if (r is! FlowOpsApplied) return (r as FlowOpError).message;
      if (page.c.editBox(boxId, r.data, undo: FlowEdit(r.inverse)) == null) return "This box can't be changed now.";
      return null;
    };
