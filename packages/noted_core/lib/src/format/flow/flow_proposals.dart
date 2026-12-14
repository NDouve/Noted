// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../../binder/binder.dart';
import '../../json/raw_json.dart';
import '../../model/ids.dart';
import 'flow_data.dart';
import 'flow_ops.dart';
import 'flow_tracker.dart';

// Tracker proposals (design 2026-12-13-02-t7-flow-tracker, revision 2): what a
// steward or an AI asks of a tracker, kept in the binder file's top-level
// `trackerProposals` and synced with it, decided by the user in Noted.
//
// ```
// "trackerProposals":[
//   {"id","page","box","by":{"steward","code","label"},"at","reason","ops",
//    "state":"open"|"rejected","decidedAt"?},
//   {"id","state":"rejected","decidedAt"}          // a tombstone
// ]
// ```
//
// Times are milliseconds since the epoch. "Applied" has one source, the box's
// `tracker.applied`: a proposal whose id is there is applied, whatever its
// record says. "Out of date" is computed, never stored.
//
// Pure functions: no file is read or written here, and the clock is passed in.

/// The binder file's member that holds the proposals.
const String trackerProposalsKey = 'trackerProposals';

/// One filed proposal may encode to at most 64 KiB.
const int trackerProposalMaxBytes = 64 * 1024;

/// A binder holds at most 50 open proposals.
const int trackerProposalMaxOpen = 50;

/// How long a decided proposal is kept before cleanup acts on it.
const Duration trackerProposalKeep = Duration(days: 30);

/// Who filed a proposal: the steward, the code it used and a label.
final class TrackerProposalBy {
  const TrackerProposalBy({required this.steward, required this.code, required this.label});

  final String steward;
  final String code;
  final String label;

  Map<String, Object?> toJson() => {'steward': steward, 'code': code, 'label': label};
}

/// The stored state of a proposal: pending (`"open"` in the file), or rejected
/// (a tombstone is a rejected record without its content).
enum TrackerProposalRecordState { pending, rejected }

/// One readable record of `trackerProposals`. Unknown keys are kept.
final class TrackerProposal {
  TrackerProposal._(this.json, this.id, this.state, this.page, this.box, this.by, this.at, this.reason, this.ops, this.decidedAt);

  /// A new open proposal.
  factory TrackerProposal.filed({
    required String id,
    required String page,
    required String box,
    required TrackerProposalBy by,
    required int at,
    required String reason,
    required List<Object?> ops,
  }) => tryRead({
    'id': id,
    'page': page,
    'box': box,
    'by': by.toJson(),
    'at': at,
    'reason': reason,
    'ops': ops,
    'state': 'open',
  })!;

  /// Reads a record, or null when it isn't one this build can read (it is
  /// then kept byte for byte, not shown, skipped by cleanup and the merge).
  static TrackerProposal? tryRead(Object? raw) {
    if (raw is! Map) return null;
    final j = <String, Object?>{for (final e in raw.entries) '${e.key}': e.value};
    final id = j['id'];
    if (id is! String || !isValidFlowId(id)) return null;
    final state = switch (j['state']) {
      'open' => TrackerProposalRecordState.pending,
      'rejected' => TrackerProposalRecordState.rejected,
      _ => null,
    };
    if (state == null) return null;
    final decided = j['decidedAt'];
    if (state == TrackerProposalRecordState.rejected && decided is! int) return null;
    if (decided != null && decided is! int) return null;
    final hasContent = j.containsKey('page') || j.containsKey('ops') || j.containsKey('box');
    if (!hasContent) {
      // A tombstone.
      if (state != TrackerProposalRecordState.rejected) return null;
      return TrackerProposal._(j, id, state, null, null, null, null, null, null, decided as int?);
    }
    final by = j['by'];
    if (j['page'] is! String ||
        j['box'] is! String ||
        by is! Map ||
        by['steward'] is! String ||
        by['code'] is! String ||
        by['label'] is! String ||
        j['at'] is! int ||
        j['reason'] is! String ||
        j['ops'] is! List) {
      return null;
    }
    return TrackerProposal._(
      j,
      id,
      state,
      j['page']! as String,
      j['box']! as String,
      TrackerProposalBy(steward: by['steward']! as String, code: by['code']! as String, label: by['label']! as String),
      j['at']! as int,
      j['reason']! as String,
      List<Object?>.unmodifiable(j['ops']! as List),
      decided as int?,
    );
  }

  /// Every field, in stored order, unknown keys included.
  final Map<String, Object?> json;
  final String id;
  final TrackerProposalRecordState state;

  /// Null for a tombstone.
  final String? page;
  final String? box;
  final TrackerProposalBy? by;
  final int? at;
  final String? reason;
  final List<Object?>? ops;
  final int? decidedAt;

  /// A rejected record that has lost its content.
  bool get isTombstone => ops == null;

  bool get isRejected => state == TrackerProposalRecordState.rejected;

  /// This record rejected at [decidedAt]; every other field is kept.
  TrackerProposal rejectedAt(int decidedAt) =>
      tryRead({...json, 'state': 'rejected', 'decidedAt': decidedAt})!;

  /// This record as a tombstone: `{id, state, decidedAt}`.
  TrackerProposal get tombstone => tryRead({'id': id, 'state': 'rejected', 'decidedAt': decidedAt ?? 0})!;

  // open 0 < rejected 1 < tombstone 2: a later state beats an earlier one.
  int get _rank => isTombstone ? 2 : (isRejected ? 1 : 0);
}

/// One element of the `trackerProposals` array: its exact text, and the record
/// when this build can read it. An unreadable one is kept byte for byte.
final class TrackerProposalEntry {
  const TrackerProposalEntry(this.raw, this.record);

  /// An entry for [record], written canonically (or, [raw] given, as it was).
  factory TrackerProposalEntry.of(TrackerProposal record, {String? raw}) =>
      TrackerProposalEntry(raw ?? jsonEncode(record.json), record);

  /// The element's JSON text, as stored.
  final String raw;

  /// Null when it can't be read.
  final TrackerProposal? record;
}

/// The `trackerProposals` member of a binder file.
extension BinderTrackerProposals on Binder {
  /// Whether the file has the member (readable or not).
  bool get hasTrackerProposals => fields.containsKey(trackerProposalsKey);

  /// The member's elements, or null when it is not an array (it is then left
  /// as it is and never rewritten). No member is an empty list.
  List<TrackerProposalEntry>? get trackerProposalEntries {
    final raw = fields[trackerProposalsKey];
    if (raw == null) return const [];
    if (!raw.isArray) return null;
    final List<RawJson> items;
    try {
      items = JsonSpanReader.readArray(raw.text);
    } on FormatException {
      return null;
    }
    return [
      for (final item in items)
        () {
          TrackerProposal? r;
          try {
            r = TrackerProposal.tryRead(item.decode());
          } on FormatException {
            r = null;
          }
          return TrackerProposalEntry(item.text, r);
        }(),
    ];
  }

  /// The readable records.
  List<TrackerProposal> get trackerProposals => [
    for (final e in trackerProposalEntries ?? const <TrackerProposalEntry>[])
      if (e.record != null) e.record!,
  ];

  /// A copy whose member holds [entries], each element's text as given. With
  /// no entries and no member, the file is left as it is. Throws
  /// [StateError] when the member is not an array: it is never overwritten.
  Binder withTrackerProposals(List<TrackerProposalEntry> entries) {
    if (trackerProposalEntries == null) throw StateError('trackerProposals is not an array');
    if (entries.isEmpty && !hasTrackerProposals) return this;
    final raw = RawJson.trusted('[${entries.map((e) => e.raw).join(',')}]');
    if (fields[trackerProposalsKey] == raw) return this;
    return Binder.tryRead(fields.set(trackerProposalsKey, raw))!;
  }
}

// ---------------------------------------------------------------------------
// Merge, cleanup and the copy check

String? _rawId(String raw) {
  try {
    final v = jsonDecode(raw);
    return v is Map && v['id'] is String ? v['id']! as String : null;
  } on FormatException {
    return null;
  }
}

TrackerProposal _winner(TrackerProposal a, TrackerProposal b) {
  if (a._rank != b._rank) return a._rank > b._rank ? a : b;
  final x = a.decidedAt ?? a.at ?? 0, y = b.decidedAt ?? b.at ?? 0;
  if (x != y) return x < y ? a : b;
  return jsonEncode(a.json).compareTo(jsonEncode(b.json)) <= 0 ? a : b;
}

/// [primary] (the binder file's records) merged with [others] (the records of
/// readable copies), by id: a rejected record beats an open one, among
/// rejected ones the earlier `decidedAt` is kept, and a tombstone beats a
/// full record. The primary's order is kept and new records follow in the
/// order found. An unreadable element of [primary] stays where it is; one of
/// [others] is skipped. [changed] is whether the result differs from
/// [primary]: a record was missing or differed.
({List<TrackerProposalEntry> entries, bool changed}) mergeTrackerProposals(
  List<TrackerProposalEntry> primary,
  Iterable<List<TrackerProposalEntry>> others,
) {
  final out = [...primary];
  final at = <String, int>{
    for (var i = 0; i < out.length; i++)
      if (out[i].record != null) out[i].record!.id: i,
  };
  var changed = false;
  // An unreadable element of the primary that carries an id blocks that id.
  final blocked = <String>{
    for (final e in primary)
      if (e.record == null) ?_rawId(e.raw),
  };
  for (final list in others) {
    for (final e in list) {
      final r = e.record;
      if (r == null || blocked.contains(r.id)) continue;
      final i = at[r.id];
      if (i == null) {
        at[r.id] = out.length;
        out.add(e);
        changed = true;
        continue;
      }
      final have = out[i].record!;
      final w = _winner(have, r);
      if (!identical(w, have) && jsonEncode(w.json) != jsonEncode(have.json)) {
        out[i] = identical(w, r) ? e : out[i];
        changed = true;
      }
    }
  }
  return (entries: out, changed: changed);
}

/// [entries] after cleanup at [now] (milliseconds): a full record whose id is
/// in [appliedAt] (id to the approval time, read from the boxes that were
/// readable) is dropped 30 days after the approval, and a rejected full record
/// becomes a tombstone 30 days after `decidedAt`. Tombstones, open records and
/// unreadable elements are kept.
List<TrackerProposalEntry> cleanTrackerProposals(
  List<TrackerProposalEntry> entries, {
  required int now,
  Map<String, int> appliedAt = const {},
}) {
  final keep = trackerProposalKeep.inMilliseconds;
  final out = <TrackerProposalEntry>[];
  for (final e in entries) {
    final r = e.record;
    if (r == null || r.isTombstone) {
      out.add(e);
      continue;
    }
    final applied = appliedAt[r.id];
    if (applied != null && now - applied > keep) continue;
    if (r.isRejected && now - (r.decidedAt ?? now) > keep) {
      out.add(TrackerProposalEntry.of(r.tombstone));
      continue;
    }
    out.add(e);
  }
  return out;
}

/// Whether the binder file's [file] elements still hold every record of a
/// copy ([copy]), each at the same or a later state: the check a copy's
/// deletion passes to `stillRedundant`. A record the file lacks counts as held
/// only when the box it is for was read with its id in `tracker.applied` at a
/// time [appliedAt] (id to milliseconds) more than 30 days before [now]: the
/// file drops a record then, and not before. An unreadable element must be
/// there byte for byte. A null [file] (the binder file is missing, unreadable
/// or another binder's) or a null [copy] (its member can't be read) holds
/// nothing.
bool binderHoldsTrackerRecords(
  List<TrackerProposalEntry>? file,
  List<TrackerProposalEntry>? copy, {
  Map<String, int> appliedAt = const {},
  required int now,
}) {
  if (file == null || copy == null) return false;
  final byId = <String, TrackerProposal>{
    for (final e in file)
      if (e.record != null) e.record!.id: e.record!,
  };
  final raws = {for (final e in file) e.raw};
  for (final e in copy) {
    final r = e.record;
    if (r == null) {
      if (!raws.contains(e.raw)) return false;
      continue;
    }
    final f = byId[r.id];
    if (f == null) {
      final at = appliedAt[r.id];
      if (at == null || now - at <= trackerProposalKeep.inMilliseconds) return false;
    } else if (f._rank < r._rank) {
      return false;
    }
  }
  return true;
}

// ---------------------------------------------------------------------------
// Derived state

/// What a proposal is now, derived from its record and the box.
enum TrackerProposalStatus {
  /// Open: can be approved.
  pending,

  /// Its ops no longer apply to the box ([TrackerProposalState.why]).
  outOfDate,

  /// Its id is in the box's `tracker.applied`.
  applied,

  /// Rejected.
  rejected,

  /// The box, its page or the tracker mark is gone.
  gone,

  /// The box isn't here yet (its page has not synced): "Waiting for the page".
  waiting;

  /// The state in plain words, for the AI text.
  String get word => switch (this) {
    pending => 'open',
    outOfDate => 'out of date',
    _ => name,
  };
}

final class TrackerProposalState {
  const TrackerProposalState(this.status, [this.why]);

  final TrackerProposalStatus status;

  /// For [TrackerProposalStatus.outOfDate]: the reason, plain text.
  final String? why;

  @override
  bool operator ==(Object other) => other is TrackerProposalState && other.status == status && other.why == why;

  @override
  int get hashCode => Object.hash(status, why);
}

/// The state of [p] against [box] (the flow box it is for as saved, or null
/// when it isn't found; [waiting] says the page is known to be coming, which
/// only the app can tell). An id in `applied` is applied whatever the record
/// says; then rejected; then gone or waiting; then the ops are tried on the
/// box with the user's rules: out of date, or open.
TrackerProposalState deriveTrackerProposalState(TrackerProposal p, {FlowData? box, bool waiting = false}) {
  if (box != null && box.trackerAppliedIds.contains(p.id)) return const TrackerProposalState(TrackerProposalStatus.applied);
  if (p.isRejected) return const TrackerProposalState(TrackerProposalStatus.rejected);
  if (box == null) {
    return TrackerProposalState(waiting ? TrackerProposalStatus.waiting : TrackerProposalStatus.gone);
  }
  final r = _tryApproval(box, p, at: 0);
  if (r is FlowOpError) {
    if (!box.isTracker && !startsWithSetTracker(p.ops)) return const TrackerProposalState(TrackerProposalStatus.gone);
    return TrackerProposalState(TrackerProposalStatus.outOfDate, r.message);
  }
  return const TrackerProposalState(TrackerProposalStatus.pending);
}

/// Whether [ops] start with `setTracker`: a proposal that makes the box a tracker.
bool startsWithSetTracker(List<Object?>? ops) => ops != null && ops.isNotEmpty && ops.first is Map && (ops.first! as Map)['op'] == 'setTracker';

/// A proposal with its derived state, for display and for `flowAiText`.
final class TrackerProposalView {
  const TrackerProposalView(this.proposal, this.state);

  final TrackerProposal proposal;
  final TrackerProposalState state;
}

/// The proposals of [entries] for the box [boxId] on [pageId], each with its
/// derived state against [box]: the open ones (and out of date, gone, waiting)
/// and those decided in the last 30 days before [now]. Tombstones and
/// unreadable elements are left out.
List<TrackerProposalView> trackerProposalViews(
  List<TrackerProposalEntry> entries, {
  required String pageId,
  required String boxId,
  required FlowData? box,
  required int now,
  bool waiting = false,
}) {
  final keep = trackerProposalKeep.inMilliseconds;
  final out = <TrackerProposalView>[];
  for (final e in entries) {
    final p = e.record;
    if (p == null || p.isTombstone || p.page != pageId || p.box != boxId) continue;
    final s = deriveTrackerProposalState(p, box: box, waiting: waiting);
    final decided = switch (s.status) {
      TrackerProposalStatus.applied => box!.trackerApplied.where((a) => a.id == p.id).map((a) => a.at).firstOrNull,
      TrackerProposalStatus.rejected => p.decidedAt,
      _ => null,
    };
    if (decided != null && now - decided > keep) continue;
    out.add(TrackerProposalView(p, s));
  }
  return out;
}

// ---------------------------------------------------------------------------
// Approval

/// Applies the proposal [p] to [data] as the user's own edit, all or nothing,
/// as the one change an approval is: its ops (with the user's rights; a
/// `writeReview` is stamped with [at] and the proposal's label), the
/// confirmation of the exit lines of the phases in [confirmedExits] (the user
/// ticked "Exit line met": phase id to the hash of the exit text the user was
/// shown, [flowExitHash]; each gets `exitConfirmed`, and a line that has
/// changed since is refused) and
/// the id in `tracker.applied` with [at]. Then the user's tracker rules
/// ([flowTrackerUserRefusal]) must hold. The result's inverse undoes the ops
/// and the id together.
///
/// A [FlowOpError] when the proposal has lost its content, is applied already,
/// the tracker is from a newer version, the box is no tracker and the ops don't
/// start with `setTracker`, an op no longer applies (data moved on), or a rule
/// refuses.
FlowOpsResult approveTrackerProposal(
  FlowData data,
  TrackerProposal p, {
  required int at,
  Map<String, String> confirmedExits = const {},
}) {
  final r = _applyApproval(data, p, at);
  if (r is! FlowOpsApplied) return r;
  return _finishApproval(data, p, r, at, confirmedExits, dry: false);
}

// The checks of an approval and its ops applied to [data]: the result, or the
// refusal.
FlowOpsResult _applyApproval(FlowData data, TrackerProposal p, int at) {
  final ops = p.ops;
  if (ops == null) return const FlowOpError('The proposal is no longer kept');
  if (data.trackerAppliedIds.contains(p.id)) return const FlowOpError('The proposal is applied already');
  if (data.isTracker && data.trackerIsNewer) {
    return const FlowOpError('This tracker was made by a newer version of Noted');
  }
  if (!data.isTracker && !startsWithSetTracker(ops)) return const FlowOpError('This flow box is not a tracker');
  // The checks of filing, again: a record a hand or a bug made can't carry
  // what a steward may not propose.
  final why0 = trackerProposeRefusal(data, FlowWireOp('propose', {'reason': p.reason ?? '', 'ops': ops}), callOps: 1);
  if (why0 != null) return FlowOpError(why0);
  final List<FlowWireOp> stamped;
  try {
    stamped = _stamped(p, at);
  } on FlowOpError catch (e) {
    return e;
  }
  return applyFlowOps(data, stamped);
}

// The rest of an approval, on the ops applied ([r]): the exit lines, the id in
// `applied`, the user's rules and the limit. With [dry] only the verdict
// matters (the derived state): the result carries no inverse.
FlowOpsResult _finishApproval(FlowData data, TrackerProposal p, FlowOpsApplied r, int at, Map<String, String> confirmedExits, {required bool dry}) {
  var next = r.data;
  for (final e in confirmedExits.entries) {
    final i = next.itemsById[e.key];
    if (i == null) continue;
    if (flowExitHash(i.exit) != e.value) return FlowOpError('The exit line of "${i.title}" has changed since it was shown');
  }
  if (confirmedExits.isNotEmpty) {
    next = next.withRecords(FlowKind.item, [
      for (final i in next.items)
        confirmedExits.containsKey(i.id) && i.exit.isNotEmpty ? i.withFields({'exitConfirmed': flowExitHash(i.exit)}) : i,
    ]);
  }
  final mark = next.trackerMark;
  if (mark == null) return const FlowOpError('This flow box is not a tracker');
  final applied = [if (mark['applied'] is List) ...(mark['applied']! as List), {'id': p.id, 'at': at}];
  next = next.withTop({flowTrackerKey: {...mark, 'applied': applied}});
  final why = flowTrackerUserRefusal(data, next);
  if (why != null) return FlowOpError(why);
  // The limit on the final data, with the id in `applied`. The size of the
  // applied ops is known already; what is added since (the id and each
  // confirmed exit line) is a few hundred bytes, so a size well under the limit
  // needs no second measure of the whole box.
  final room = 512 + 2 * p.id.length + 160 * confirmedExits.length;
  if (r.data.encodedBytes + room > FlowLimits.bytes) {
    final bytes = next.encodedBytes;
    if (bytes > FlowLimits.bytes && bytes > data.encodedBytes) {
      return const FlowOpError('a flow holds at most 1 MiB of data');
    }
  }
  return FlowOpsApplied(next, dry ? const [] : flowInverse(data, next));
}

// The ops of [p] as approval runs them: a `writeReview` is stamped with [at]
// and the proposal's label.
List<FlowWireOp> _stamped(TrackerProposal p, int at) => [
  for (final o in parseFlowOps(p.ops))
    o.op == 'writeReview' ? FlowWireOp('writeReview', {'text': o.args['text'], 'at': at, 'by': p.by?.label ?? ''}) : o,
];

// The approval as a dry run: a phase the ops mark Done counts as ticked
// ("Exit line met"), since the tick is the user's, asked at approval.
FlowOpsResult _tryApproval(FlowData box, TrackerProposal p, {required int at}) {
  final r = _applyApproval(box, p, at);
  if (r is! FlowOpsApplied) return r;
  return _finishApproval(box, p, r, at, {for (final i in _phasesBecomingDone(box, r.data)) i.id: flowExitHash(i.exit)}, dry: true);
}

// The rule of [flowTrackerUserRefusal]: only a phase that was Done already.
bool _wasDonePhase(FlowItem? i) => i != null && i.trackerKind == FlowItemKind.phase && i.trackerState == FlowPhaseStateValue.done;

// The phases that are Done in [after] and were not in [before].
List<FlowItem> _phasesBecomingDone(FlowData before, FlowData after) => [
  for (final ph in after.phases)
    if (ph.trackerState == FlowPhaseStateValue.done && !_wasDonePhase(before.itemsById[ph.id])) ph,
];

/// The phases the ops of [p] would mark Done on [data]: the approval's
/// question shows each one's exit line with the unticked "Exit line met".
/// Empty when the ops don't apply.
List<FlowItem> trackerPhasesBecomingDone(FlowData data, TrackerProposal p) {
  final ops = p.ops;
  if (ops == null) return const [];
  try {
    final r = applyFlowOps(data, _stamped(p, 0));
    if (r is! FlowOpsApplied) return const [];
    return _phasesBecomingDone(data, r.data);
  } on FlowOpError {
    return const [];
  }
}

// ---------------------------------------------------------------------------
// Filing

/// The outcome of [fileTrackerProposal].
sealed class TrackerFiling {
  const TrackerFiling();
}

/// A new record to add to the binder file's list.
final class TrackerFiled extends TrackerFiling {
  const TrackerFiled(this.record);

  final TrackerProposal record;
}

/// The same ops were filed already: nothing is stored, and the answer is this
/// proposal's id.
final class TrackerFiledAlready extends TrackerFiling {
  const TrackerFiledAlready(this.id);

  final String id;
}

/// The proposal is refused: [message] says why, plain text.
final class TrackerFilingRefused extends TrackerFiling {
  const TrackerFilingRefused(this.message);

  final String message;
}

// Keys a filing fills in on an op: the ids it fixes.
const Set<String> _resolvedKeys = {'id', 'inbox', 'triage', 'cut'};

bool _sameOps(List<Object?> incoming, List<Object?> stored) {
  if (incoming.length != stored.length) return false;
  for (var i = 0; i < incoming.length; i++) {
    final x = incoming[i], y = stored[i];
    if (x is! Map || y is! Map) {
      if (!flowJsonEquals(x, y)) return false;
      continue;
    }
    final xm = {for (final e in x.entries) if (e.value != null || !_resolvedKeys.contains('${e.key}')) '${e.key}': e.value};
    for (final e in y.entries) {
      final k = '${e.key}';
      if (!xm.containsKey(k)) {
        if (!_resolvedKeys.contains(k)) return false;
      } else if (!flowJsonEquals(xm[k], e.value)) {
        return false;
      }
    }
    if (xm.keys.any((k) => !y.containsKey(k))) return false;
  }
  return true;
}

/// Files a proposal for the flow box [boxId] on [pageId] (as saved: [box]),
/// from the steward [by], with the records already in the binder file
/// ([existing]) and the clock [now]:
/// - the static refusals ([trackerProposeRefusal]);
/// - ops equal to an open proposal's for the same box (compared before ids are
///   added) answer with that proposal's id and store nothing;
/// - 50 open proposals ([appliedIds] excluded) or 64 KiB for one refuse it;
/// - every id the ops would make is fixed ([flowResolveOpIds]);
/// - the ops must apply cleanly to the saved box with the user's rules.
///
/// The caller adds [TrackerFiled.record] to the list read from disk, under the
/// binder store's change path.
TrackerFiling fileTrackerProposal({
  required FlowData box,
  required String pageId,
  required String boxId,
  required TrackerProposalBy by,
  required String reason,
  required List<Object?> ops,
  required List<TrackerProposalEntry> existing,
  required int now,
  Set<String> appliedIds = const {},
}) {
  final refusal = trackerProposeRefusal(box, FlowWireOp('propose', {'reason': reason, 'ops': ops}), callOps: 1);
  if (refusal != null) return TrackerFilingRefused(refusal);
  for (final e in existing) {
    final p = e.record;
    if (p == null || p.isTombstone || p.isRejected || p.page != pageId || p.box != boxId) continue;
    // One that is applied is done: the same ops may be proposed again.
    if (box.trackerAppliedIds.contains(p.id) || appliedIds.contains(p.id)) continue;
    if (_sameOps(ops, p.ops!)) return TrackerFiledAlready(p.id);
  }
  final open = existing.where((e) => e.record != null && !e.record!.isTombstone && !e.record!.isRejected && !appliedIds.contains(e.record!.id)).length;
  if (open >= trackerProposalMaxOpen) {
    return const TrackerFilingRefused('There are 50 open proposals in this binder. Wait for the user to decide on some.');
  }
  final resolved = flowResolveOpIds(box, ops);
  final taken = {for (final e in existing) ?e.record?.id};
  var id = newId();
  while (taken.contains(id)) {
    id = newId();
  }
  final record = TrackerProposal.filed(id: id, page: pageId, box: boxId, by: by, at: now, reason: reason, ops: resolved);
  if (utf8.encode(jsonEncode(record.json)).length > trackerProposalMaxBytes) {
    return const TrackerFilingRefused('The proposal is larger than 64 KiB. Wait for the user, or split it.');
  }
  final tried = _tryApproval(box, record, at: now);
  if (tried is FlowOpError) return TrackerFilingRefused("The proposal's ops don't apply to the box: ${tried.message}");
  return TrackerFiled(record);
}

/// A plain-text line for each op of [ops], for the list of changes a proposal
/// shows. Every op and every field it sets is listed, with items, statuses,
/// lanes and links named by their titles (from [box], or from an earlier
/// `addItem`, `addStatus`, `addGroup` or `addLink` of the proposal) each in
/// its own list; a move to the top level says so. Text from a proposal is
/// shown as plain text, on one line: a line break shows as `⏎`. Left out are the
/// `expect` guards and a `writeReview`'s `at` and `by`, which approval sets.
///
/// With [capped] (for the AI text) a value is cut, each line is at most
/// [maxChars] characters, and at most [maxLines] lines are listed ("and N more
/// ops"); without it nothing is cut.
///
/// With [telling] an item whose title another item has too (in the box, or
/// added by the proposal) is told apart wherever it is named, as
/// `"Fix crash" (under "Phase one")` or `(top level)`, and with its id when its
/// parent has the same title twice. The ops are followed in order: a move or an
/// added item counts from its line on. Meant for the approval list, not for the
/// capped AI text.
List<String> describeTrackerOps(
  List<Object?> ops, {
  FlowData? box,
  bool capped = false,
  int maxLines = 12,
  int maxChars = 160,
  bool telling = false,
}) {
  String cut(String s, int n) => capped && s.length > n ? '${s.substring(0, n)}…' : s;
  final items = <String, String>{for (final i in box?.items ?? const <FlowItem>[]) i.id: i.title};
  final parents = <String, String?>{for (final i in box?.items ?? const <FlowItem>[]) i.id: i.parent};
  final statuses = <String, String>{for (final x in box?.statuses ?? const <FlowStatus>[]) x.id: x.label};
  final groups = <String, String>{for (final g in box?.groups ?? const <FlowGroup>[]) g.id: g.name};
  final links = <String, String>{
    for (final l in box?.links ?? const <FlowLink>[]) l.id: '${items[l.from] ?? l.from} → ${items[l.to] ?? l.to} (${l.linkKind})',
  };
  // A quoted text can't look like another field, or another op's line.
  String quoted(String s, int n) =>
      '"${flowShowInvisible(cut(s, n).replaceAll('"', r'\"').replaceAll(RegExp('\r\n|[\n\r\v\f\u0085\u2028\u2029]'), '⏎').replaceAll(RegExp('[\u202a-\u202e\u2066-\u2069]'), '\ufffd'))}"';
  String ref(Map<String, String> m, String noun, Object? id) {
    if (id is! String) return cut(jsonEncode(id), 80);
    final t = m[id];
    return t == null ? '$noun ${quoted(id, 40)}' : quoted(t, 60);
  }

  // The item [id] as `ref` shows it, and with [telling] what tells it from
  // another item of the same title.
  String itemRef(Object? id) {
    final base = ref(items, 'item', id);
    if (!telling || id is! String) return base;
    final title = items[id];
    if (title == null) return base;
    // Told apart as they are displayed (quoted and cut): two titles that look
    // the same are twins, and two parents that look the same make equal
    // "under" labels, so the id is added.
    String shown(String t) => quoted(t, 60);
    String underOf(String o) {
      final parent = parents[o];
      final p = parent == null ? null : items[parent];
      return p == null ? 'top level' : 'under ${shown(p)}';
    }

    final same = [
      for (final e in items.entries)
        if (shown(e.value) == shown(title)) e.key,
    ];
    if (same.length < 2) return base;
    final under = underOf(id);
    final twins = same.where((o) => underOf(o) == under).length;
    return '$base (${twins > 1 ? '$under, id ${quoted(id, 40)}' : under})';
  }

  String val(String op, String key, Object? v) {
    if (v == null) {
      return switch (key) {
        'parent' => 'the top level',
        'after' => 'first',
        _ => 'cleared',
      };
    }
    switch (key) {
      case 'parent' || 'suggestedPhase' || 'from' || 'to':
        return itemRef(v);
      case 'status' || 'reassignTo':
        return ref(statuses, 'status', v);
      case 'group':
        return ref(groups, 'lane', v);
      case 'after':
        return op == 'addStatus' ? ref(statuses, 'status', v) : op == 'addGroup' ? ref(groups, 'lane', v) : itemRef(v);
      case 'ids':
        return v is List ? v.map(itemRef).join(', ') : cut(jsonEncode(v), 80);
    }
    return v is String ? quoted(v, 80) : cut(jsonEncode(v), 80);
  }

  final lines = <String>[];
  for (final o in ops) {
    if (o is! Map) {
      lines.add('(not an op)');
      continue;
    }
    final a = {for (final e in o.entries) '${e.key}': e.value};
    final op = '${a['op']}';
    if (op == 'setTracker') {
      lines.add('Make this box a tracker: adds an Inbox, a Triage and a Cut status where missing');
      continue;
    }
    final id = a['id'];
    final target = switch (op) {
      'updateItem' || 'removeItem' || 'move' || 'setDates' || 'setBrief' => id == null ? '' : ' ${itemRef(id)}',
      'updateLink' || 'removeLink' => id == null ? '' : ' ${ref(links, 'link', id)}',
      'updateStatus' || 'removeStatus' => id == null ? '' : ' ${ref(statuses, 'status', id)}',
      'updateGroup' || 'removeGroup' => id == null ? '' : ' ${ref(groups, 'lane', id)}',
      _ => '',
    };
    final parts = <String>[];
    for (final e in a.entries) {
      if (e.key == 'op' || e.key == 'expect') continue;
      if (op == 'writeReview' && (e.key == 'at' || e.key == 'by')) continue;
      if (e.key == 'id' && target.isNotEmpty) continue;
      if (e.key == 'id' && (op.startsWith('add'))) continue;
      if (e.key == 'fields' && e.value is Map) {
        for (final f in (e.value! as Map).entries) {
          parts.add('${f.key} = ${val(op, '${f.key}', f.value)}');
        }
        continue;
      }
      parts.add('${e.key} = ${val(op, e.key, e.value)}');
    }
    // Later ops of the proposal can name what this one adds.
    if (id is String) {
      switch (op) {
        case 'addItem' when a['title'] is String:
          items[id] = a['title']! as String;
          final p = a['parent'];
          parents[id] = p is String ? p : null;
        case 'move' when a.containsKey('parent'):
          final p = a['parent'];
          parents[id] = p is String ? p : null;
        case 'updateItem' when a['fields'] is Map:
          final f = a['fields']! as Map;
          if (telling && f['title'] is String && items.containsKey(id)) items[id] = f['title']! as String;
          if (f.containsKey('parent')) parents[id] = f['parent'] is String ? f['parent']! as String : null;
        case 'addStatus' when a['label'] is String:
          statuses[id] = a['label']! as String;
        case 'addGroup' when a['name'] is String:
          groups[id] = a['name']! as String;
        case 'addLink':
          links[id] = '${items[a['from']] ?? a['from']} → ${items[a['to']] ?? a['to']} (${a['kind']})';
      }
    }
    final line = '$op$target${parts.isEmpty ? '' : ': ${parts.join(', ')}'}';
    lines.add(cut(line, maxChars));
  }
  if (!capped || lines.length <= maxLines) return lines;
  return [...lines.take(maxLines), 'and ${lines.length - maxLines} more ops'];
}

/// [s] with the characters that look like nothing, or like a plain space, made
/// visible: a zero-width or invisible character, a left-to-right or
/// right-to-left mark, a filler, a variation selector, a tag character, a
/// control character, a no-break or other odd space, a tab, as `‹U+200B›`; a
/// space at the start or the end of the text, or beside another space, as `␣`.
/// Two titles that look the same only until this is applied are told apart. An
/// emoji's own joiner and variation selector (between or after emoji) stay as
/// they are.
String flowShowInvisible(String s) {
  final runes = s.runes.toList();
  final b = StringBuffer();
  for (var i = 0; i < runes.length; i++) {
    final c = runes[i];
    if (c == 0x20) {
      final odd = i == 0 || i == runes.length - 1 || runes[i - 1] == 0x20 || runes[i + 1] == 0x20;
      b.write(odd ? '␣' : ' ');
    } else if (_looksLikeNothing(c) && !_emojiGlue(runes, i)) {
      b.write('‹U+${c.toRadixString(16).toUpperCase().padLeft(4, '0')}›');
    } else {
      b.writeCharCode(c);
    }
  }
  return b.toString();
}

// A character that is part of an emoji: a pictograph, a symbol that has an
// emoji form, or the digit, # or * of a keycap.
bool _emojiBase(int c) =>
    (c >= 0x1F000 && c <= 0x1FAFF) ||
    (c >= 0x2190 && c <= 0x2BFF) ||
    c == 0xA9 ||
    c == 0xAE ||
    c == 0x203C ||
    c == 0x2049 ||
    c == 0x2122 ||
    c == 0x2139 ||
    c == 0x3030 ||
    c == 0x303D ||
    c == 0x3297 ||
    c == 0x3299 ||
    c == 0x23 ||
    c == 0x2A ||
    (c >= 0x30 && c <= 0x39);

// A pictograph an emoji sequence is joined from (not a digit or an arrow).
bool _pictograph(int c) => (c >= 0x1F000 && c <= 0x1FAFF) || (c >= 0x2600 && c <= 0x27BF) || (c >= 0x2B00 && c <= 0x2BFF);

// The zero-width joiner between two emoji, and the emoji variation selector
// (U+FE0F) after one, are how an emoji is written: they stay. After a digit,
// # or * the selector belongs to a keycap, so it stays only when the keycap
// mark (U+20E3) follows: in "1<FE0F>2" it hides nothing worth keeping (U-3).
bool _emojiGlue(List<int> r, int i) {
  final c = r[i];
  if (c == 0xFE0F) {
    if (i == 0 || !_emojiBase(r[i - 1])) return false;
    final p = r[i - 1];
    final keycapBase = p == 0x23 || p == 0x2A || (p >= 0x30 && p <= 0x39);
    return !keycapBase || (i + 1 < r.length && r[i + 1] == 0x20E3);
  }
  if (c == 0x200D) return i > 0 && i + 1 < r.length && (_pictograph(r[i - 1]) || r[i - 1] == 0xFE0F) && _pictograph(r[i + 1]);
  return false;
}

bool _looksLikeNothing(int c) =>
    c < 0x20 ||
    (c >= 0x7F && c <= 0x9F) ||
    c == 0xAD ||
    c == 0x34F ||
    c == 0x61C ||
    c == 0x115F ||
    c == 0x1160 ||
    c == 0x1680 ||
    (c >= 0x180B && c <= 0x180F) ||
    (c >= 0x2000 && c <= 0x200F) ||
    c == 0x202F ||
    c == 0x205F ||
    (c >= 0x2060 && c <= 0x206F) ||
    c == 0x2800 ||
    c == 0x3000 ||
    c == 0x3164 ||
    (c >= 0xFE00 && c <= 0xFE0F) ||
    c == 0xFEFF ||
    c == 0xFFA0 ||
    c == 0xA0 ||
    (c >= 0xE0000 && c <= 0xE007F) ||
    (c >= 0xE0100 && c <= 0xE01EF);
