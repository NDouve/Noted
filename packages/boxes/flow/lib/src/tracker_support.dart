// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert' show jsonEncode;

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier, visibleForTesting;
import 'package:noted_core/noted_core.dart';
import 'tracker_words.dart';

// The development tracker's rules live in noted_core (flow_tracker.dart,
// flow_proposals.dart). This file holds what the flow box's UI adds around
// them: plain titles, the view's filter and sort, what the Review panel
// lists, the ops of the user's commands, and the caches. No rule is written
// a second time here: a refusal always comes from `flowTrackerUserRefusal`
// or from the op itself.

// ---------------------------------------------------------------------------
// Plain titles

/// The title of each Type.
const Map<String, String> flowTypeTitles = {'feature': 'Feature', 'bug': 'Bug', 'cleanup': 'Cleanup', 'flake': 'Flaky test'};

/// The chip text of each Priority.
const Map<String, String> flowPriorityLabels = {'p0': 'P0', 'p1': 'P1', 'p2': 'P2'};

/// The title of each Priority, in plain words.
const Map<String, String> flowPriorityTitles = {'p0': 'P0, most urgent', 'p1': 'P1, important', 'p2': 'P2, can wait'};

/// The chips of [item], as `(text, title)`: Type, then Priority. Empty for a
/// box that is not a tracker and for a section, a phase or a brief.
List<(String, String)> flowChipsOf(FlowData data, FlowItem item) {
  if (!data.isTracker || item.trackerKind != null || item.isBrief) return const [];
  final t = item.type, p = item.priority;
  return [
    if (t != null) (flowTypeTitles[t]!, 'Type: ${flowTypeTitles[t]}'),
    if (p != null) (flowPriorityLabels[p]!, 'Priority: ${flowPriorityTitles[p]}'),
  ];
}

// ---------------------------------------------------------------------------
// The view's filter and sort (memory only, never stored)

enum FlowTrackerSort { stored, type, priority }

/// The Type and Priority filter and the sort a tracker's views show.
final class FlowTrackerView {
  const FlowTrackerView({this.type, this.priority, this.sort = FlowTrackerSort.stored});

  static const FlowTrackerView none = FlowTrackerView();

  final String? type;
  final String? priority;
  final FlowTrackerSort sort;

  bool get filtering => type != null || priority != null;
  bool get active => filtering || sort != FlowTrackerSort.stored;

  FlowTrackerView withType(String? v) => FlowTrackerView(type: v, priority: priority, sort: sort);
  FlowTrackerView withPriority(String? v) => FlowTrackerView(type: type, priority: v, sort: sort);
  FlowTrackerView withSort(FlowTrackerSort v) => FlowTrackerView(type: type, priority: priority, sort: v);

  @override
  bool operator ==(Object other) => other is FlowTrackerView && other.type == type && other.priority == priority && other.sort == sort;

  @override
  int get hashCode => Object.hash(type, priority, sort);
}

/// The ids a filter keeps, or null when it keeps everything: the sections and
/// phases, the work items that match, and their ancestors (so a match stays
/// under its brief and its phase). Only for a tracker.
Set<String>? flowTrackerShownIds(FlowData data, FlowTrackerView view) {
  if (!view.filtering || !data.isTracker) return null;
  final keep = <String>{};
  for (final i in data.items) {
    if (i.trackerKind != null) {
      keep.add(i.id);
      continue;
    }
    if (i.isBrief) continue;
    if ((view.type == null || i.type == view.type) && (view.priority == null || i.priority == view.priority)) {
      var cur = i.id;
      final seen = <String>{};
      while (seen.add(cur)) {
        keep.add(cur);
        final p = data.itemsById[cur]?.parent;
        if (p == null || !data.itemsById.containsKey(p)) break;
        cur = p;
      }
    }
  }
  return keep;
}

const List<String> _typeRank = ['bug', 'feature', 'cleanup', 'flake'];

int _rank(FlowItem i, FlowTrackerSort s) => switch (s) {
  FlowTrackerSort.type => i.type == null ? 99 : _typeRank.indexOf(i.type!),
  FlowTrackerSort.priority => i.priority == null ? 99 : flowTrackerPriorities.toList().indexOf(i.priority!),
  FlowTrackerSort.stored => 0,
};

/// [data] as a view shows it: only the items in [only], and the work items
/// under each parent sorted by [sort] (sections and phases keep their place).
/// For display: never stored.
FlowData flowViewData(FlowData data, {Set<String>? only, FlowTrackerSort sort = FlowTrackerSort.stored}) {
  if (only != null) data = flowOnly(data, only);
  if (sort == FlowTrackerSort.stored || !data.isTracker) return data;
  final groups = <String?, List<FlowItem>>{};
  for (final i in data.items) {
    final p = i.parent;
    (groups[p != null && data.itemsById.containsKey(p) ? p : null] ??= []).add(i);
  }
  final order = <String, String>{};
  for (final g in groups.values) {
    final sorted = [...g]
      ..sort((a, b) {
        final ka = a.trackerKind != null || a.isBrief ? -1 : _rank(a, sort);
        final kb = b.trackerKind != null || b.isBrief ? -1 : _rank(b, sort);
        if (ka != kb) return ka.compareTo(kb);
        final c = a.order.compareTo(b.order);
        return c != 0 ? c : a.id.compareTo(b.id);
      });
    for (final (n, i) in sorted.indexed) {
      order[i.id] = 'o${n.toString().padLeft(6, '0')}';
    }
  }
  return data.withRecords(FlowKind.item, [for (final i in data.items) i.withFields({'order': order[i.id]})]);
}

// ---------------------------------------------------------------------------
// Why the tracker's controls are off

/// The reason every control that changes a tracker is off, or null when they
/// work. A newer tracker shows its structure and nothing changes; [editable]
/// is false for the read view and [readOnly] is the box's, each with its own
/// words. (A box in conflict only turns Approve off: [FlowProposals.approveBlocked].)
String? flowTrackerOffReason(FlowData data, {required bool editable, bool readOnly = false}) {
  if (data.isTracker && data.trackerIsNewer) return 'This tracker was made by a newer version of Noted.';
  if (readOnly) return 'This page is read-only.';
  if (!editable) return 'This box is shown read-only.';
  return null;
}

// ---------------------------------------------------------------------------
// The user's commands as ops

/// The result of building a command's ops: the [ops], or why not.
typedef TrackerOpsResult = ({List<FlowOp>? ops, String? refusal});

TrackerOpsResult _no(String why) => (ops: null, refusal: why);

List<FlowItem> _childrenOf(FlowData d, String parent) =>
    [
      for (final i in d.items)
        if (i.parent == parent) i,
    ]..sort((a, b) {
      final c = a.order.compareTo(b.order);
      return c != 0 ? c : a.id.compareTo(b.id);
    });

/// Moves [ids] (in order) to the end of [phaseId]'s children.
List<FlowOp> trackerMoveOps(FlowData d, List<String> ids, String phaseId) {
  final kids = _childrenOf(d, phaseId);
  String? after = kids.isEmpty ? null : kids.last.id;
  final ops = <FlowOp>[];
  for (final id in ids) {
    ops.add(FlowWireOp.move(id, {'parent': phaseId, 'after': after}));
    after = id;
  }
  return ops;
}

/// The fields a new item gets so that the view's filter shows it: the filter's
/// Type and Priority, where it names one. Empty for a box that is not a
/// tracker.
Map<String, Object?> flowTrackerNewItemFields(FlowData d, FlowTrackerView v) => {
  if (d.isTracker && v.type != null) 'type': v.type,
  if (d.isTracker && v.priority != null) 'priority': v.priority,
};

/// Whether [i] can be made a phase: a top-level item of a tracker that is no
/// section, no phase and no brief.
bool flowCanMakePhase(FlowData d, FlowItem i) =>
    d.isTracker && !d.trackerIsNewer && i.trackerKind == null && !i.isBrief && (i.parent == null || !d.itemsById.containsKey(i.parent));

/// The ops that make item [id] a Later phase: one undo step.
TrackerOpsResult trackerMakePhaseOps(FlowData d, String id) {
  final i = d.itemsById[id];
  if (i == null) return _no('The item is gone.');
  if (!flowCanMakePhase(d, i)) return _no('Only a top-level item that is no section, phase or brief can become a phase.');
  return (ops: [FlowWireOp.updateItem(id, {'kind': FlowItemKind.phase, 'state': FlowPhaseStateValue.later})], refusal: null);
}

/// The last child of [parent] (null for the top level) in the stored order,
/// whatever a filter or a sort shows.
String? flowLastChildId(FlowData d, String? parent) {
  String? last;
  for (final i in d.items) {
    final p = i.parent != null && d.itemsById.containsKey(i.parent) ? i.parent : null;
    if (p == parent && i.id != parent) last = i.id;
  }
  return last;
}

/// The Cut status, or null.
FlowStatus? flowCutStatus(FlowData d) {
  for (final s in d.statuses) {
    if (s.id == 'cut' || s.label.trim().toLowerCase() == 'cut') return s;
  }
  return null;
}

/// The Later phases, in order.
List<FlowItem> flowLaterPhases(FlowData d) => [
  for (final p in d.phases)
    if (p.trackerState == FlowPhaseStateValue.later) p,
];

/// A brief's decision [decision] (`now`, `later` or `cut`) as ops, one undo
/// step: `now` moves its ideas into the Active phase and `later` into
/// [laterPhase] (the only Later phase when none is given), and `cut` sets Cut
/// on the brief and its ideas that are still open. The decision is saved on the brief. Refused
/// with the reason when there is no such phase or status.
TrackerOpsResult trackerBriefOps(FlowData d, String briefId, String decision, {String? laterPhase}) {
  final brief = d.itemsById[briefId];
  if (brief == null || !brief.isBrief) return _no('This is not a brief.');
  final ideas = [for (final i in _childrenOf(d, briefId)) i.id];
  final save = FlowWireOp.setBrief(briefId, {'decision': decision});
  switch (decision) {
    case 'now':
      final a = d.activePhase;
      if (a == null) return _no('Make a phase Active first.');
      return (ops: [...trackerMoveOps(d, ideas, a.id), save], refusal: null);
    case 'later':
      final later = flowLaterPhases(d);
      if (later.isEmpty) return _no('Add a Later phase first.');
      final target = laterPhase ?? (later.length == 1 ? later.first.id : null);
      if (target == null) return _no('Pick a Later phase.');
      if (!later.any((p) => p.id == target)) return _no('That phase is not a Later phase.');
      return (ops: [...trackerMoveOps(d, ideas, target), save], refusal: null);
    case 'cut':
      final cut = flowCutStatus(d);
      if (cut == null) return _no('This tracker has no Cut status.');
      // An idea that is closed already keeps the status it was closed with.
      final all = [
        briefId,
        for (final id in flowDescendants(d, briefId))
          if (!d.isClosed(d.itemsById[id]!)) id,
      ];
      return (ops: [FlowWireOp.setStatus(all, cut.id), save], refusal: null);
  }
  return _no('Unknown decision.');
}

/// The ops that put item [id] at the end of phase [phaseId] (a suggested
/// promotion).
TrackerOpsResult trackerPromoteOps(FlowData d, String id, String phaseId) {
  final phase = d.itemsById[phaseId];
  if (d.itemsById[id] == null) return _no('The item is gone.');
  if (phase == null || phase.trackerKind != FlowItemKind.phase) return _no('The suggested phase is gone.');
  if (phase.trackerState == FlowPhaseStateValue.done) return _no('${flowOneLine(phase.title)} is Done.');
  return (ops: trackerMoveOps(d, [id], phaseId), refusal: null);
}

/// The lines of the approval list: one plain sentence for each op
/// ([trackerOpSentences]); an item whose title another item shares is told
/// apart wherever it is named, and a status left out is named.
List<String> trackerApprovalLines(List<Object?> ops, FlowData box) => trackerOpSentences(ops, box);

/// Whether [a] and [b] hold the same items, statuses, lanes and links, field
/// for field (the records may be other objects), and the same top-level data
/// but for the view and the zoom: the words of a proposal then
/// are the same, and need not be worked out again.
bool trackerSameRecords(FlowData a, FlowData b) {
  Map<String, Object?> rest(FlowData d) => {
    for (final e in d.top.entries)
      if (e.key != 'view' && e.key != 'zoom') e.key: e.value,
  };
  if (!flowJsonEquals(rest(a), rest(b))) return false;
  for (final k in FlowKind.values) {
    final x = a.records(k), y = b.records(k);
    if (x.length != y.length) return false;
    for (var n = 0; n < x.length; n++) {
      if (x[n].id != y[n].id || !flowJsonEquals(x[n].fields, y[n].fields)) return false;
    }
  }
  return true;
}

/// How many Type and Priority changes the approval question groups, at least.
const int flowApprovalGroupMin = 3;

/// The places in [ops] of the changes that set only Type and Priority of one
/// item: the approval question lists them as one group.
List<int> trackerTypePriorityOps(List<Object?> ops) => [
  for (var n = 0; n < ops.length; n++)
    if (ops[n] case {'op': 'updateItem', 'fields': final Map<Object?, Object?> f} when f.isNotEmpty && f.keys.every((k) => k == 'type' || k == 'priority')) n,
];

/// What approving [ops] on [box] would do, as a string two boxes can be
/// compared by: for each record the ops change, add or remove, its fields
/// before and after, and for each item among them its place (the parents up to
/// the top) and whether its status closes it, in the box and in the result.
/// A change the lines don't word (a status's done flag, a parent's place)
/// changes this. The rest of the box (other items, the view, the zoom) does not.
/// Null when the ops don't apply: two nulls are not the same.
String? trackerApprovalFingerprint(List<Object?> ops, FlowData box) {
  final FlowOpsResult r;
  try {
    // A `writeReview` is stamped by Noted when it is approved: as the words do.
    r = applyFlowOps(box, [
      for (final o in parseFlowOps(ops))
        o.op == 'writeReview' ? FlowWireOp('writeReview', {'text': o.args['text'], 'at': 0, 'by': ''}) : o,
    ]);
  } on Object {
    return null;
  }
  if (r is! FlowOpsApplied) return null;
  final after = r.data;
  final out = StringBuffer();
  void place(FlowData d, String id) {
    final seen = <String>{};
    for (String? cur = id; cur != null && seen.add(cur); cur = d.itemsById[cur]?.parent) {
      final i = d.itemsById[cur];
      out.write('|$cur^${i?.parent}^${i == null ? null : d.statusOf(i)?.done}');
    }
  }

  for (final kind in FlowKind.values) {
    final was = {for (final x in box.records(kind)) x.id: x};
    final now = {for (final x in after.records(kind)) x.id: x};
    for (final id in {...was.keys, ...now.keys}) {
      final a = was[id], b = now[id];
      if (a != null && b != null && flowJsonEquals(a.fields, b.fields)) continue;
      out.write('\n${kind.name}:$id:${a == null ? '' : jsonEncode(a.fields)}=>${b == null ? '' : jsonEncode(b.fields)}');
      if (kind == FlowKind.item) {
        place(box, id);
        out.write('=>');
        place(after, id);
      }
    }
  }
  return out.toString();
}

// ---------------------------------------------------------------------------
// The Review panel

/// What the Review panel lists, computed from the data and today.
final class TrackerReviewData {
  const TrackerReviewData({
    required this.closed,
    required this.blocked,
    required this.stalled,
    required this.active,
    required this.exitMet,
    required this.promotions,
    required this.briefs,
    required this.last,
  });

  /// Closed since the last review (all with an end date when there is none).
  final List<FlowItem> closed;
  final List<FlowItem> blocked;

  /// In progress with a start more than [flowStalledDays] days old.
  final List<FlowItem> stalled;
  final FlowItem? active;

  /// The Active phase's exit line is confirmed and every item under it closed.
  final bool exitMet;

  /// Inbox items with a `suggestedPhase`, and that phase.
  final List<(FlowItem, FlowItem)> promotions;

  /// Briefs still open.
  final List<FlowItem> briefs;
  final FlowReview? last;
}

const int flowStalledDays = 14;

bool _isInProgress(FlowData d, FlowItem i) {
  final s = d.statusOf(i);
  return s != null && !s.done && (s.id == 'doing' || s.label.trim().toLowerCase() == 'in progress');
}

bool _isBlocked(FlowData d, FlowItem i) {
  final s = d.statusOf(i);
  return s != null && !s.done && (s.id == 'blocked' || s.label.trim().toLowerCase() == 'blocked');
}

final Expando<(int, TrackerReviewData)> _reviewCache = Expando('tracker review');

/// The Review panel's lists for [d] on day [today], computed once per data.
TrackerReviewData trackerReviewOf(FlowData d, int today) {
  final c = _reviewCache[d];
  if (c != null && c.$1 == today) return c.$2;
  final work = [
    for (final i in d.items)
      if (i.trackerKind == null && !i.isBrief) i,
  ];
  final last = d.trackerReview;
  final since = last == null ? null : flowDayOf(DateTime.fromMillisecondsSinceEpoch(last.at));
  final active = d.activePhase;
  final inbox = d.inbox;
  final r = TrackerReviewData(
    closed: [
      for (final i in work)
        if (d.isClosed(i) && i.endDay != null && (since == null || i.endDay! >= since)) i,
    ],
    blocked: [
      for (final i in work)
        if (_isBlocked(d, i)) i,
    ],
    stalled: [
      for (final i in work)
        if (_isInProgress(d, i) && i.startDay != null && today - i.startDay! > flowStalledDays) i,
    ],
    active: active,
    exitMet: active != null && active.exitConfirmed && d.itemsUnder(active.id).every(d.isClosed),
    promotions: [
      if (inbox != null)
        for (final i in d.itemsUnder(inbox.id))
          if (i.trackerKind == null && !i.isBrief && i.suggestedPhase != null && d.itemsById[i.suggestedPhase]?.trackerKind == FlowItemKind.phase)
            (i, d.itemsById[i.suggestedPhase]!),
    ],
    briefs: [
      for (final i in d.items)
        if (i.isBrief && i.briefDecision == 'open') i,
    ],
    last: last,
  );
  _reviewCache[d] = (today, r);
  return r;
}

// ---------------------------------------------------------------------------
// Caches: the checks and the proposals' states are computed once per data

final Expando<List<FlowTrackerCheck>> _checksCache = Expando('tracker checks');

/// How many times the checks were computed (for tests).
@visibleForTesting
int trackerChecksRuns = 0;

/// [flowTrackerChecks] of [d], computed once per data object: a rebuild with
/// the same data costs nothing.
List<FlowTrackerCheck> trackerChecksOf(FlowData d) {
  final c = _checksCache[d];
  if (c != null) return c;
  trackerChecksRuns++;
  return _checksCache[d] = flowTrackerChecks(d);
}

/// What the app supplies for a flow box's proposals (task 7b): the records
/// filed for the box, and what the user can do with them here. Without it the
/// Review panel has no proposals section.
final class FlowProposals {
  const FlowProposals({
    required this.recordsFor,
    required this.reject,
    required this.approve,
    this.approveBlocked,
    this.reviewRequest,
  });

  /// The records filed for the flow box [boxId] (its page's; tombstones and
  /// other boxes' records are skipped here). The list is replaced, never
  /// changed in place, and keeps the same record objects while they are the
  /// same: the states are derived again when a record in it is another object.
  /// The view listens while it is on screen and lets go of it when it leaves.
  final ValueListenable<List<TrackerProposal>> Function(String boxId) recordsFor;

  /// Approves [shown], the record the user was shown for the box [boxId], with
  /// the phases whose exit line the user ticked (phase id to [flowExitHash] of
  /// the line shown): null when it was approved, else why not. The app commits
  /// it, as one undo step and saved, and refuses a record that is another now;
  /// the box's view commits nothing of the box itself. [commitDraft] is the view's
  /// own: the app calls it, once nothing refuses the approval and just before it
  /// reads the box, so a draft opened while it waited is kept first, as the
  /// user's own edit, and no other box's draft is touched. It returns why the
  /// approval must not go on (the box is not as the question showed it), else null;
  /// it is given [live], the box as the page holds it at that moment (the view's
  /// own copy may be a frame behind).
  final Future<String?> Function(String boxId, TrackerProposal shown, Map<String, String> exitsMet, String? Function(FlowData Function() live) commitDraft) approve;

  /// Set to true by the app when the box's Review panel should open (Binder
  /// settings' "Open"): the view opens it and sets it back to false. A request
  /// made before the view is on screen is met when it appears.
  final ValueNotifier<bool> Function(String boxId)? reviewRequest;

  /// Rejects [p]: null when it was rejected, else why not (the binder file is
  /// busy or read-only). Changes the binder file only, never the box.
  final Future<String?> Function(String boxId, TrackerProposal p) reject;

  /// Why no proposal can be approved for the box now (it is in conflict), or
  /// null. Asked when the panel is built and again when the user approves.
  final String? Function(String boxId)? approveBlocked;
}

/// How many times proposal states were derived (for tests).
@visibleForTesting
int trackerProposalDerivations = 0;

/// The proposals of [records] filed for the box [boxId], with their state
/// against [d]. Tombstones and the records of other boxes are left out: the
/// app's list is not trusted to hold this box's only. Each state is an
/// approval tried on the whole box, so the caller derives once per change
/// ([flowSameForProposals]), never per build.
List<TrackerProposalView> trackerProposalViewsOf(FlowData d, List<TrackerProposal> records, String boxId) {
  trackerProposalDerivations++;
  return [
    for (final p in records)
      if (!p.isTombstone && p.box == boxId) TrackerProposalView(p, deriveTrackerProposalState(p, box: d)),
  ];
}

bool _sameRecords(List<FlowRecord> a, List<FlowRecord> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!identical(a[i], b[i])) return false;
  }
  return true;
}

/// Whether [a] and [b] hold what a proposal's state depends on alike: the same
/// items, statuses, lanes and links (as objects, so the check costs nothing
/// like a derivation) and the same top-level data but for the view and the
/// zoom, which no op reads. A zoom or a view switch makes a new data object but
/// not a new state.
bool flowSameForProposals(FlowData a, FlowData b) {
  if (identical(a, b)) return true;
  if (!_sameRecords(a.items, b.items) || !_sameRecords(a.statuses, b.statuses) || !_sameRecords(a.groups, b.groups) || !_sameRecords(a.links, b.links)) {
    return false;
  }
  Map<String, Object?> rest(FlowData d) => {
    for (final e in d.top.entries)
      if (e.key != 'view' && e.key != 'zoom') e.key: e.value,
  };
  return flowJsonEquals(rest(a), rest(b));
}

/// The proposals that wait for the user: open, or out of date.
int trackerPendingCount(List<TrackerProposalView> views) =>
    views.where((v) => v.state.status == TrackerProposalStatus.pending || v.state.status == TrackerProposalStatus.outOfDate).length;

// ---------------------------------------------------------------------------
// The Roadmap's columns

/// The place of a top-level item in a tracker's Roadmap: Inbox, Triage, the
/// Active phase, the Later phases (and whatever else is at the top level),
/// then the Done phases.
int flowTrackerColumnRank(FlowItem item) {
  switch (item.trackerKind) {
    case FlowItemKind.inbox:
      return 0;
    case FlowItemKind.triage:
      return 1;
    case FlowItemKind.phase:
      return switch (item.trackerState) {
        FlowPhaseStateValue.active => 2,
        FlowPhaseStateValue.done => 4,
        _ => 3,
      };
  }
  return 3;
}

/// Whether Roadmap column [item] is a Done phase (shown collapsed).
bool flowIsDonePhase(FlowItem item) => item.trackerKind == FlowItemKind.phase && item.trackerState == FlowPhaseStateValue.done;

/// [phases] (the roll-up) in a tracker's column order, the Active phase being
/// the current one. Stable: columns of one rank keep their stored order.
List<FlowPhase> flowTrackerColumns(FlowData data, List<FlowPhase> phases) {
  final active = data.activePhase?.id;
  final sorted = [...phases.indexed]
    ..sort((a, b) {
      final c = flowTrackerColumnRank(a.$2.item).compareTo(flowTrackerColumnRank(b.$2.item));
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
  return [
    for (final (_, p) in sorted)
      FlowPhase(
        item: p.item,
        loop: p.loop,
        rows: p.rows,
        leaves: p.leaves,
        done: p.done,
        byStatus: p.byStatus,
        state: p.state,
        current: p.item.id == active,
      ),
  ];
}

/// The items of a tracker as the header counts them: the work items. The
/// Inbox, Triage, the phases and the briefs are structure, not items.
bool trackerCountsAsItem(FlowItem i) => i.trackerKind == null && !i.isBrief;

/// How many items [d] holds for the header ([trackerCountsAsItem]).
int trackerItemCount(FlowData d) => d.items.where(trackerCountsAsItem).length;
