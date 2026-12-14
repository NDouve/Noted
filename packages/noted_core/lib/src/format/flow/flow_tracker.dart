// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../model/ids.dart';
import 'flow_data.dart';
import 'flow_ops.dart';
import 'flow_steward.dart';
import 'flow_text.dart' show flowOneLine;
import 'flow_tree.dart';

// The development tracker (designs 2026-12-13-01-t10-flow-tracker and
// 2026-12-13-02-t7-flow-tracker, revision 2 of each): a flow box with the top-level
// `tracker` mark holds a work-tracking structure, and Noted enforces its rules
// on every path that can change it, rather than leaving them to steward rules.
// The rules are here, in one place:
//
// - [stewardTrackerOps] and [stewardTrackerResultRefusal], called by
//   `applyStewardFlowWrite` and `stewardNewFlowData` (so every steward and AI
//   edit and create path, in the app and closed, enforces them);
// - [flowTrackerUserRefusal], called by the UI's commit path and by approval
//   for the user's own edits;
// - [flowTrackerChecks]: what is wrong, shown and never fixed.
//
// All data is additive: data version 1 stays, and an older build keeps every
// new key (items and the top level keep unknown keys).

/// The top-level key of the tracker mark: `{"v": 1, "applied": [{id, at}]}`.
const String flowTrackerKey = 'tracker';

/// The top-level key of the last written review: `{at, by, text}`.
const String flowReviewKey = 'review';

/// The tracker mark's version this build reads and writes.
const int flowTrackerVersion = 1;

/// The item kinds of a tracker (`kind`). `later` and `done` are views over
/// phases in those states, not items.
abstract final class FlowItemKind {
  static const String inbox = 'inbox';
  static const String triage = 'triage';
  static const String phase = 'phase';
  static const Set<String> all = {inbox, triage, phase};
}

/// A phase's `state`.
abstract final class FlowPhaseStateValue {
  static const String active = 'active';
  static const String later = 'later';
  static const String done = 'done';
  static const Set<String> all = {active, later, done};
}

const Set<String> flowTrackerTypes = {'feature', 'bug', 'cleanup', 'flake'};
const Set<String> flowTrackerPriorities = {'p0', 'p1', 'p2'};
const Set<String> flowBriefSizes = {'S', 'M', 'L'};
const Set<String> flowBriefDecisions = {'open', 'now', 'later', 'cut'};

/// The phase cap when none is stored.
const int flowDefaultCap = 10;

/// The item fields only the user sets (or an approved proposal): structure.
const Set<String> flowTrackerStructure = {'kind', 'state', 'exitConfirmed', 'cap'};

/// The statuses a tracker is seeded with: Not started, In progress, Blocked,
/// Done (done) and Cut (done). "Closed" means a done status.
List<FlowStatus> flowTrackerStatuses() => [
  ...FlowData.defaultStatuses(),
  FlowStatus(const {'id': 'cut', 'label': 'Cut', 'done': true, 'order': 'e'}),
];

final RegExp _hash16 = RegExp(r'^[0-9a-f]{16}$');

/// Whether [v] is a 16-hex exit hash.
bool isFlowExitHash(Object? v) => v is String && _hash16.hasMatch(v);

/// The 16-hex hash of an exit line's text. `exitConfirmed` holds it: the line
/// counts as confirmed only while it equals the hash of the current `exit`, so
/// any edit to the text, local, by a steward or through a merge, unconfirms it.
String flowExitHash(String exit) => sha256.convert(utf8.encode(exit)).toString().substring(0, 16);

/// One entry of `tracker.applied`: a proposal applied to this box, at [at]
/// (milliseconds since the epoch, the approval time).
final class TrackerApplied {
  const TrackerApplied(this.id, this.at);

  final String id;

  /// Null when the stored value isn't a whole number: such an entry is left
  /// out of the age rules, never read as 1970.
  final int? at;

  Map<String, Object?> toJson() => {'id': id, 'at': ?at};
}

/// The last written review (`review`): [at] in milliseconds since the epoch.
final class FlowReview {
  const FlowReview(this.at, this.by, this.text);

  final int at;
  final String by;
  final String text;
}

/// The tracker's view of a flow box.
extension FlowTrackerData on FlowData {
  /// The `tracker` object, or null when the box is not a tracker.
  Map<String, Object?>? get trackerMark {
    final t = top[flowTrackerKey];
    return t is Map ? {for (final e in t.entries) '${e.key}': e.value} : null;
  }

  /// The box is a tracker (has the mark, of any version).
  bool get isTracker => top[flowTrackerKey] is Map;

  /// The mark's version, or null when it has none this build can read.
  int? get trackerVersion {
    final v = trackerMark?['v'];
    return v is int ? v : null;
  }

  /// The tracker was made by a newer version (or its version can't be read):
  /// read-only for stewards and for approval.
  bool get trackerIsNewer => isTracker && (trackerVersion == null || trackerVersion! > flowTrackerVersion);

  /// The readable entries of `tracker.applied`.
  List<TrackerApplied> get trackerApplied {
    final a = trackerMark?['applied'];
    if (a is! List) return const [];
    return [
      for (final e in a)
        if (e is Map && e['id'] is String) TrackerApplied(e['id']! as String, e['at'] is int ? e['at']! as int : null),
    ];
  }

  /// The ids of the proposals applied to this box.
  Set<String> get trackerAppliedIds => {for (final e in trackerApplied) e.id};

  /// The approval time of each applied proposal whose time is readable.
  Map<String, int> get trackerAppliedAt => {
    for (final e in trackerApplied)
      if (e.at != null) e.id: e.at!,
  };

  /// The last written review, or null.
  FlowReview? get trackerReview {
    final r = top[flowReviewKey];
    if (r is! Map || r['at'] is! int) return null;
    return FlowReview(r['at']! as int, r['by'] is String ? r['by']! as String : '', r['text'] is String ? r['text']! as String : '');
  }

  /// The items of [kind], in order.
  List<FlowItem> itemsOfKind(String kind) => [
    for (final i in items)
      if (i.trackerKind == kind) i,
  ];

  /// The phases (`kind: phase`), in order.
  List<FlowItem> get phases => itemsOfKind(FlowItemKind.phase);

  /// The Active phases, in order. More than one is a check; until it is fixed
  /// placement and "now" use [activePhase].
  List<FlowItem> get activePhases => [
    for (final p in phases)
      if (p.trackerState == FlowPhaseStateValue.active) p,
  ];

  /// The active phase with the lowest `order`, or null.
  FlowItem? get activePhase {
    final a = activePhases;
    return a.isEmpty ? null : a.first;
  }

  /// The Inbox (the first of its kind), or null.
  FlowItem? get inbox => itemsOfKind(FlowItemKind.inbox).firstOrNull;

  /// The Triage (the first of its kind), or null.
  FlowItem? get triage => itemsOfKind(FlowItemKind.triage).firstOrNull;

  /// Whether [item] is closed: its status is a done one.
  bool isClosed(FlowItem item) => statusOf(item)?.done == true;

  /// The id of the nearest ancestor of [id] (not [id] itself) that is a phase,
  /// or null. Stops at loops.
  String? nearestPhaseOf(String id) {
    final seen = <String>{id};
    var cur = itemsById[id]?.parent;
    while (cur != null && seen.add(cur)) {
      final i = itemsById[cur];
      if (i == null) return null;
      if (i.trackerKind == FlowItemKind.phase) return i.id;
      cur = i.parent;
    }
    return null;
  }

  /// The items under [phaseId] (its descendants through `parent`).
  List<FlowItem> itemsUnder(String phaseId) {
    final ids = flowDescendants(this, phaseId);
    return [
      for (final i in items)
        if (ids.contains(i.id)) i,
    ];
  }
}

/// The tracker's fields of an item.
extension FlowTrackerItem on FlowItem {
  String? get trackerKind {
    final v = fields['kind'];
    return v is String && FlowItemKind.all.contains(v) ? v : null;
  }

  String? get trackerState {
    final v = fields['state'];
    return v is String && FlowPhaseStateValue.all.contains(v) ? v : null;
  }

  /// The exit line, plain text ('' when none).
  String get exit => fields['exit'] is String ? fields['exit']! as String : '';

  /// The hash the user confirmed, as stored.
  String? get exitConfirmedHash => fields['exitConfirmed'] is String ? fields['exitConfirmed']! as String : null;

  /// The exit line is non-empty and the user confirmed exactly this text.
  bool get exitConfirmed => exit.isNotEmpty && exitConfirmedHash == flowExitHash(exit);

  /// The phase cap ([flowDefaultCap] when none is stored).
  int get cap => fields['cap'] is int ? fields['cap']! as int : flowDefaultCap;

  String? get type {
    final v = fields['type'];
    return v is String && flowTrackerTypes.contains(v) ? v : null;
  }

  String? get priority {
    final v = fields['priority'];
    return v is String && flowTrackerPriorities.contains(v) ? v : null;
  }

  String? get suggestedPhase => fields['suggestedPhase'] is String ? fields['suggestedPhase']! as String : null;

  /// A brief's fields `{goal, outcome, exit, size, decision}`, or null when
  /// the item is no brief.
  Map<String, Object?>? get brief {
    final v = fields['brief'];
    return v is Map ? {for (final e in v.entries) '${e.key}': e.value} : null;
  }

  bool get isBrief => fields['brief'] is Map;

  /// A brief's decision, `open` when none is stored.
  String get briefDecision {
    final d = brief?['decision'];
    return d is String && flowBriefDecisions.contains(d) ? d : 'open';
  }
}

String _name(FlowItem i) => i.title.isEmpty ? i.id : flowOneLine(i.title);

// ---------------------------------------------------------------------------
// Steward and AI writes

/// What a steward gets for a structure change.
const String flowProposeInstead = 'propose it instead';

String _opName(FlowWireOp o) => '`${o.op}`';

/// Why a steward or AI may not send [o] whatever the box, or null: setting
/// `kind`, `state`, `exitConfirmed` or `cap` (on `addItem` too), making a
/// tracker (`setTracker`), and a brief's `decision` (the user's).
String? flowStructureRefusal(FlowWireOp o) {
  if (o.op == 'setTracker') {
    return '${_opName(o)}: making a tracker is the user\'s call: $flowProposeInstead (propose, starting with setTracker).';
  }
  final carried = switch (o.op) {
    'addItem' => o.args,
    'updateItem' => o.args['fields'] is Map ? o.args['fields']! as Map : const {},
    _ => const {},
  };
  for (final k in flowTrackerStructure) {
    if (carried.containsKey(k)) return '${_opName(o)}: "$k" is structure, the user\'s: $flowProposeInstead (propose).';
  }
  if (o.op == 'setBrief' && o.args.containsKey('decision')) {
    return '${_opName(o)}: a brief\'s decision is the user\'s: $flowProposeInstead (propose).';
  }
  return null;
}

/// The ops of a steward's or AI's call for [data], with the tracker's rules
/// applied, or the reason it is refused. [code] and [now] (milliseconds) fill
/// `writeReview`'s `by` and `at`. On a box that is not a tracker only the
/// structure refusals apply, and `setBrief` and `writeReview` are refused.
///
/// On a tracker:
/// - an `addItem` is placed in Triage when a phase is active and the item is a
///   `bug`, `p0` or `p1`, else in Inbox. A parent other than that one is
///   refused, and so is an item without a Type and a Priority;
/// - two or more items for Inbox in one call become the children of a new
///   brief item "Brief: N ideas", whose fields come from a `setBrief` op
///   without an id in the same call (blank otherwise);
/// - a `setStatus` of a phase and an `updateStatus` of a status's `done` flag
///   are refused (structure).
///
/// A move into or out of a phase is checked on the result
/// ([stewardTrackerResultRefusal]).
({List<FlowWireOp>? ops, String? refusal, Map<String, String> placed}) stewardTrackerOps(
  FlowData data,
  List<FlowWireOp> ops, {
  required String code,
  required int now,
}) {
  ({List<FlowWireOp>? ops, String? refusal, Map<String, String> placed}) no(String why) => (ops: null, refusal: why, placed: const {});
  final tracker = data.isTracker;
  if (tracker && data.trackerIsNewer) {
    return no('This tracker was made by a newer version of Noted, so it can only be read.');
  }
  for (final o in ops) {
    if (o.op == 'propose') {
      return no('${_opName(o)}: a proposal is filed by Noted, alone in its call (it is never applied as an op).');
    }
    final why = flowStructureRefusal(o);
    if (why != null) return no(why);
    if (!tracker && (o.op == 'setBrief' || o.op == 'writeReview')) return no('${_opName(o)}: this flow box is not a tracker.');
  }
  if (!tracker) return (ops: ops, refusal: null, placed: const {});

  final active = data.activePhase;
  final inbox = data.inbox;
  final triage = data.triage;
  final out = <FlowWireOp>[];
  final ideas = <int>[]; // indices in [out] of the items placed in Inbox
  // Where Noted put each item the call adds: the result must keep it there.
  final placed = <String, String>{};
  final used = <String>{...data.itemsById.keys, for (final o in ops) if (o.args['id'] is String) o.args['id']! as String};
  String fresh() {
    var id = newId();
    while (!used.add(id)) {
      id = newId();
    }
    return id;
  }

  FlowWireOp? pendingBrief;
  for (final o in ops) {
    final a = o.args;
    switch (o.op) {
      case 'addItem':
        final type = a['type'], priority = a['priority'];
        if (type is! String || priority is! String) return no('${_opName(o)}: Give each item a Type and a Priority.');
        final toTriage = triage != null && active != null && (type == 'bug' || priority == 'p0' || priority == 'p1');
        final section = toTriage ? triage : inbox;
        if (section == null) return no('${_opName(o)}: this tracker has no Inbox to add to.');
        final parent = a['parent'];
        if (parent != null && parent != section.id) {
          return no('${_opName(o)}: items land in Inbox or Triage; $flowProposeInstead to move one.');
        }
        final id = a['id'] is String ? a['id']! as String : fresh();
        placed[id] = section.id;
        out.add(FlowWireOp('addItem', {...a, 'id': id, 'parent': section.id}));
        if (!toTriage) ideas.add(out.length - 1);
      case 'setBrief' when a['id'] == null:
        if (pendingBrief != null) return no('${_opName(o)}: one setBrief without an id per call.');
        pendingBrief = o;
      case 'setBrief':
        // Only a brief that is there; the call's own new brief is the one without an id.
        if (data.itemsById[a['id']]?.isBrief != true) {
          return no('${_opName(o)}: "${a['id']}" is no brief. A brief is made by Noted from two or more ideas for Inbox in one call.');
        }
        out.add(o);
      case 'writeReview':
        out.add(FlowWireOp('writeReview', {'text': a['text'], 'at': now, 'by': code}));
      case 'move':
        if (data.itemsById[a['id']]?.trackerKind != null) {
          return no('${_opName(o)}: a section or a phase stays where it is: $flowProposeInstead (propose).');
        }
        out.add(o);
      case 'setStatus':
        final ids = a['ids'];
        if (ids is List && ids.any((id) => data.itemsById[id]?.trackerKind == FlowItemKind.phase)) {
          return no('${_opName(o)}: a phase\'s status is structure: $flowProposeInstead (propose).');
        }
        out.add(o);
      case 'updateItem':
        final f = a['fields'];
        final target = data.itemsById[a['id']];
        if (f is Map && f.containsKey('status') && target?.trackerKind == FlowItemKind.phase) {
          return no('${_opName(o)}: a phase\'s status is structure: $flowProposeInstead (propose).');
        }
        if (f is Map && f.containsKey('parent') && target?.trackerKind != null) {
          return no('${_opName(o)}: a section or a phase stays where it is: $flowProposeInstead (propose).');
        }
        out.add(o);
      case 'updateStatus':
        final f = a['fields'];
        if (f is Map && f.containsKey('done')) {
          return no('${_opName(o)}: whether a status closes an item is structure: $flowProposeInstead (propose).');
        }
        out.add(o);
      default:
        out.add(o);
    }
  }
  if (ideas.length >= 2) {
    final briefId = fresh();
    for (final i in ideas) {
      final args = {...out[i].args, 'parent': briefId}..remove('after');
      out[i] = FlowWireOp('addItem', args);
      placed[args['id']! as String] = briefId;
    }
    placed[briefId] = inbox!.id;
    final fields = pendingBrief == null
        ? const <String, Object?>{}
        : {
            for (final e in pendingBrief.args.entries)
              if (e.key != 'id' && e.key != 'expect') e.key: e.value,
          };
    out.insertAll(ideas.first, [
      FlowWireOp('addItem', {'id': briefId, 'title': 'Brief: ${ideas.length} ideas', 'parent': inbox.id}),
      FlowWireOp('setBrief', {'id': briefId, ...fields}),
    ]);
  } else if (pendingBrief != null) {
    return no('${_opName(pendingBrief)}: without an id it describes the brief Noted makes from two or more ideas for Inbox in the same call.');
  }
  return (ops: out, refusal: null, placed: placed);
}

/// Why a steward's or AI's change from [before] to [after] is refused, or
/// null. Only for a tracker.
/// - An item that was there before is now under another nearest phase ("into
///   or out of a phase"), compared by the nearest `kind: phase` ancestor, not
///   the direct parent.
/// - An item the call added (in [placed], from [stewardTrackerOps]) is not
///   where Noted put it: a later `move` or parent update of a new item is a
///   move too.
String? stewardTrackerResultRefusal(FlowData before, FlowData after, {Map<String, String> placed = const {}}) {
  if (!before.isTracker) return null;
  for (final b in before.items) {
    final a = after.itemsById[b.id];
    if (a == null) continue;
    final was = before.nearestPhaseOf(b.id), is_ = after.nearestPhaseOf(b.id);
    if (was != is_) {
      return 'Moving work into or out of a phase is the user\'s call: $flowProposeInstead (propose). "${_name(b)}" would change phase.';
    }
  }
  for (final a in after.items) {
    if (before.itemsById.containsKey(a.id)) continue;
    if (placed[a.id] != a.parent) {
      return 'Items land in Inbox or Triage; $flowProposeInstead to move one. "${_name(a)}" was moved.';
    }
  }
  return null;
}

// ---------------------------------------------------------------------------
// Proposals filed by a steward or an AI

/// The static refusals of a `propose` op [o] on [data], or null. The call must
/// hold nothing else. A proposal may carry every wire op but the removals and
/// `propose` itself (so also `setTracker` and the structure fields, which the
/// user approves), never `exitConfirmed` (only the user sets it). Each change
/// to an existing item carries its `expect`; an item the proposal makes needs
/// none. A box that is not a tracker yet takes a proposal only when its first
/// op is `setTracker`.
String? trackerProposeRefusal(FlowData data, FlowWireOp o, {required int callOps}) {
  if (callOps != 1) return '`propose` must be the only op in its call.';
  final reason = o.args['reason'];
  if (reason is! String || reason.trim().isEmpty) return '`propose`: give a reason.';
  if (reason.length > 2000) return '`propose`: the reason is longer than 2000 characters.';
  final List<FlowWireOp> inner;
  try {
    inner = parseFlowOps(o.args['ops']);
  } on FlowOpError catch (e) {
    return '`propose`: ${e.message}';
  }
  if (inner.isEmpty) return '`propose`: there are no ops in it.';
  if (data.isTracker && data.trackerIsNewer) {
    return 'This tracker was made by a newer version of Noted, so it can only be read.';
  }
  if (!data.isTracker && inner.first.op != 'setTracker') {
    return '`propose`: this flow box is not a tracker; the first op of a proposal for it is setTracker.';
  }
  final created = <String>{};
  var auto = data.layoutMode == FlowLayoutMode.auto;
  for (final p in inner) {
    if (p.op.startsWith('remove') || p.op == 'propose') {
      return '`${p.op}`: a proposal never holds a removal or another proposal.';
    }
    final carried = p.op == 'addItem'
        ? p.args
        : p.op == 'updateItem' && p.args['fields'] is Map
        ? p.args['fields']! as Map
        : const {};
    if (carried.containsKey('exitConfirmed')) return '`${p.op}`: only the user confirms an exit line.';
    final layoutWhy = stewardFlowLayoutRefusal(p, auto: auto);
    if (layoutWhy != null) return layoutWhy;
    if (p.op == 'setLayout') auto = true;
    final changed = flowOpChangedFields(p);
    final id = p.args['id'];
    final fresh = id is String && created.contains(id);
    final ids = p.args['ids'];
    if (!fresh && !(ids is List && ids.every((i) => created.contains(i))) && !flowOpHasExpect(p, changed)) {
      return '`${p.op}`: a proposal\'s change to an existing item needs "expect" with the value it read of ${changed.join(', ')}.';
    }
    if (p.op == 'addItem' && id is String) created.add(id);
  }
  return null;
}

// ---------------------------------------------------------------------------
// The user's edits

/// Why the user's change from [before] to [after] is refused, or null. For the
/// UI's commit path and for approving a proposal; undo and redo are not
/// checked (0204 refuses a step over an outside change). Only for a box that
/// is a tracker after the change:
/// - a newer tracker version changes nothing in its structure;
/// - an item made Active while another phase is: "Finish or move (the other phase) first";
/// - a phase made Done needs an exit line the user confirmed, and every item
///   under it closed: "Close or move N items first";
/// - Inbox and Triage can't be removed.
String? flowTrackerUserRefusal(FlowData before, FlowData after) {
  if (!after.isTracker) return null;
  if (before.isTracker && before.trackerIsNewer && _structureChanged(before, after)) {
    return 'This tracker was made by a newer version of Noted, so its structure can only be read.';
  }
  if (before.isTracker) {
    // The last of a kind stays; one of several may go.
    for (final k in const [FlowItemKind.inbox, FlowItemKind.triage]) {
      if (before.itemsOfKind(k).isNotEmpty && after.itemsOfKind(k).isEmpty) {
        return 'A tracker keeps its ${k == FlowItemKind.inbox ? 'Inbox' : 'Triage'}.';
      }
    }
  }
  final activeBefore = {for (final p in before.activePhases) p.id};
  final activeAfter = after.activePhases;
  if (activeAfter.length > 1) {
    final fresh = activeAfter.where((p) => !activeBefore.contains(p.id)).toList();
    if (fresh.isNotEmpty) {
      final other = activeAfter.firstWhere((p) => p.id != fresh.first.id);
      return 'Finish or move ${_name(other)} first.';
    }
  }
  for (final p in after.phases) {
    if (p.trackerState != FlowPhaseStateValue.done) continue;
    final was = before.itemsById[p.id];
    // Already a Done phase: nothing changes. An item that was no phase, or not
    // done, becomes one whichever step comes last.
    if (was != null && was.trackerKind == FlowItemKind.phase && was.trackerState == FlowPhaseStateValue.done) continue;
    if (p.exit.isEmpty) return 'Give ${_name(p)} an exit line before marking it Done.';
    if (!p.exitConfirmed) return 'Confirm ${_name(p)}\'s exit line before marking it Done.';
    final open = after.itemsUnder(p.id).where((i) => !after.isClosed(i)).length;
    if (open > 0) return 'Close or move $open ${open == 1 ? 'item' : 'items'} first.';
  }
  return null;
}

bool _structureChanged(FlowData a, FlowData b) {
  if (!flowJsonEquals(a.top[flowTrackerKey], b.top[flowTrackerKey])) return true;
  final ids = {for (final i in a.items) i.id, for (final i in b.items) i.id};
  for (final id in ids) {
    final x = a.itemsById[id], y = b.itemsById[id];
    for (final k in const ['kind', 'state', 'exit', 'exitConfirmed', 'cap']) {
      if (!flowJsonEquals(x?.fields[k], y?.fields[k])) return true;
    }
  }
  return false;
}

// ---------------------------------------------------------------------------
// Resolving ids

/// [ops] with every id they would make fixed: an `addItem`, `addLink`,
/// `addStatus` or `addGroup` without an id gets one, and so does the section
/// or status a `setTracker` would seed. Every approval, on any device, then
/// runs the same ops, and two approvals of one addition merge as equal.
/// [ops] are checked by the caller; one that isn't a list of wire ops is
/// returned as it is.
List<Object?> flowResolveOpIds(FlowData data, List<Object?> ops) {
  final taken = <FlowKind, Set<String>>{
    for (final k in FlowKind.values) k: {for (final r in data.records(k)) r.id},
  };
  String fresh(FlowKind k, [String? preferred]) {
    var id = preferred != null && !taken[k]!.contains(preferred) ? preferred : newId();
    while (taken[k]!.contains(id)) {
      id = newId();
    }
    taken[k]!.add(id);
    return id;
  }

  // Sections and the Cut status a setTracker seeds, as the op would.
  var haveInbox = data.inbox != null, haveTriage = data.triage != null;
  var haveCut = _hasCut(data.statuses.map((s) => (s.id, s.label)));
  final out = <Object?>[];
  for (final o in ops) {
    if (o is! Map) {
      out.add(o);
      continue;
    }
    final m = {for (final e in o.entries) '${e.key}': e.value};
    final kind = switch (m['op']) {
      'addItem' => FlowKind.item,
      'addLink' => FlowKind.link,
      'addStatus' => FlowKind.status,
      'addGroup' => FlowKind.group,
      _ => null,
    };
    if (kind != null) {
      final id = m['id'];
      if (id == null) {
        m['id'] = fresh(kind);
      } else if (id is String) {
        taken[kind]!.add(id);
      }
      // An item that is a section makes the setTracker after it seed none.
      if (kind == FlowKind.item && m['kind'] == FlowItemKind.inbox) haveInbox = true;
      if (kind == FlowKind.item && m['kind'] == FlowItemKind.triage) haveTriage = true;
    } else if (m['op'] == 'setTracker') {
      if (!haveInbox && m['inbox'] == null) m['inbox'] = fresh(FlowKind.item, 'inbox');
      if (!haveTriage && m['triage'] == null) m['triage'] = fresh(FlowKind.item, 'triage');
      if (!haveCut && m['cut'] == null) m['cut'] = fresh(FlowKind.status, 'cut');
      haveInbox = haveTriage = haveCut = true;
    }
    out.add(m);
  }
  return out;
}

bool _hasCut(Iterable<(String, String)> statuses) =>
    statuses.any((s) => s.$1 == 'cut' || s.$2.trim().toLowerCase() == 'cut');

/// Whether the status list (id, label) already has a Cut status.
bool flowHasCutStatus(FlowData data) => _hasCut(data.statuses.map((s) => (s.id, s.label)));

// ---------------------------------------------------------------------------
// Checks

/// The kinds of check [flowTrackerChecks] makes.
enum FlowTrackerCheckKind { overCap, noTypeOrPriority, possibleDuplicate, notTied, doneNotClosed, severalActive, sections }

/// One thing a tracker shows as wrong. Never fixed by Noted.
final class FlowTrackerCheck {
  const FlowTrackerCheck(this.kind, this.message, this.ids);

  final FlowTrackerCheckKind kind;

  /// A plain-text sentence.
  final String message;

  /// The items it is about.
  final List<String> ids;
}

final RegExp _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

Set<String> _tokens(String title) => {
  for (final t in title.toLowerCase().split(_nonWord))
    if (t.isNotEmpty) t,
};

/// The normalized-token Jaccard similarity of two titles (0 when either has
/// no token).
double flowTitleSimilarity(String a, String b) {
  final x = _tokens(a), y = _tokens(b);
  if (x.isEmpty || y.isEmpty) return 0;
  final inter = x.intersection(y).length;
  return inter / (x.length + y.length - inter);
}

/// What is wrong with a tracker, computed and never fixed ([] for a box that
/// is not a tracker):
/// - a phase over its cap (open items under it, not counting briefs);
/// - items without a Type or a Priority (briefs are left out);
/// - possible duplicates in Inbox (title similarity of at least 0.7);
/// - In progress items not under the active phase;
/// - a Done phase with an item that isn't closed;
/// - more than one Active phase, a missing or doubled Inbox or Triage.
List<FlowTrackerCheck> flowTrackerChecks(FlowData data) {
  if (!data.isTracker) return const [];
  final out = <FlowTrackerCheck>[];
  final inboxes = data.itemsOfKind(FlowItemKind.inbox), triages = data.itemsOfKind(FlowItemKind.triage);
  for (final entry in [('Inbox', inboxes), ('Triage', triages)]) {
    if (entry.$2.isEmpty) {
      out.add(FlowTrackerCheck(FlowTrackerCheckKind.sections, 'The tracker has no ${entry.$1}.', const []));
    } else if (entry.$2.length > 1) {
      out.add(FlowTrackerCheck(FlowTrackerCheckKind.sections, 'The tracker has ${entry.$2.length} ${entry.$1} sections.', [for (final s in entry.$2) s.id]));
    }
  }
  final active = data.activePhases;
  if (active.length > 1) {
    out.add(FlowTrackerCheck(FlowTrackerCheckKind.severalActive, 'More than one phase is Active: ${active.map(_name).join(', ')}.', [for (final p in active) p.id]));
  }
  for (final p in data.phases) {
    final under = data.itemsUnder(p.id);
    final open = under.where((i) => !i.isBrief && !data.isClosed(i)).length;
    if (open > p.cap) {
      out.add(FlowTrackerCheck(FlowTrackerCheckKind.overCap, 'Phase "${_name(p)}" has $open open items; its cap is ${p.cap}.', [p.id]));
    }
    if (p.trackerState == FlowPhaseStateValue.done) {
      final notClosed = [for (final i in under) if (!data.isClosed(i)) i.id];
      if (notClosed.isNotEmpty) {
        out.add(FlowTrackerCheck(FlowTrackerCheckKind.doneNotClosed, 'Phase "${_name(p)}" is Done but ${notClosed.length} ${notClosed.length == 1 ? 'item is' : 'items are'} not closed.', notClosed));
      }
    }
  }
  final untyped = [
    for (final i in data.items)
      if (i.trackerKind == null && !i.isBrief && (i.type == null || i.priority == null)) i.id,
  ];
  if (untyped.isNotEmpty) {
    out.add(FlowTrackerCheck(FlowTrackerCheckKind.noTypeOrPriority, '${untyped.length} ${untyped.length == 1 ? 'item has' : 'items have'} no Type or no Priority.', untyped));
  }
  out.addAll(_duplicateChecks([
    for (final s in inboxes.take(1))
      for (final i in data.itemsUnder(s.id))
        if (!i.isBrief && i.trackerKind == null) i,
  ]));
  final current = data.activePhase;
  final loose = [
    for (final i in data.items)
      if (i.trackerKind == null && _inProgress(data, i) && (current == null || data.nearestPhaseOf(i.id) != current.id)) i.id,
  ];
  if (loose.isNotEmpty) {
    out.add(FlowTrackerCheck(FlowTrackerCheckKind.notTied, '${loose.length} in progress ${loose.length == 1 ? 'item is' : 'items are'} not tied to the active phase.', loose));
  }
  return out;
}

/// How many distinct Inbox titles are compared with each other for
/// duplicates; the rest of a very long Inbox is left alone.
const int flowDuplicateCompareLimit = 200;

/// How many duplicate checks are listed; the others are counted ("and N more").
const int flowDuplicateMessageLimit = 20;

// Possible duplicates among [work] (the Inbox's items): every title is
// tokenized once, titles with the same words form one group, and at most
// [flowDuplicateCompareLimit] groups are compared in pairs.
List<FlowTrackerCheck> _duplicateChecks(List<FlowItem> work) {
  final groups = <String, List<FlowItem>>{};
  final tokens = <String, Set<String>>{};
  for (final i in work) {
    final t = _tokens(i.title);
    if (t.isEmpty) continue;
    final k = (t.toList()..sort()).join(' ');
    (groups[k] ??= []).add(i);
    tokens[k] = t;
  }
  final out = <FlowTrackerCheck>[];
  var more = 0;
  void emit(String message, List<String> ids) {
    if (out.length < flowDuplicateMessageLimit) {
      out.add(FlowTrackerCheck(FlowTrackerCheckKind.possibleDuplicate, message, ids));
    } else {
      more++;
    }
  }

  final keys = groups.keys.toList();
  for (final k in keys) {
    final g = groups[k]!;
    if (g.length > 1) {
      emit('Possible duplicates in Inbox: "${_name(g[0])}" and ${g.length - 1} more with the same words.', [for (final i in g) i.id]);
    }
  }
  // The newest groups are compared; a long Inbox's older ones are said to be left out.
  final skipped = keys.length > flowDuplicateCompareLimit ? keys.length - flowDuplicateCompareLimit : 0;
  final compared = keys.sublist(skipped);
  for (var x = 0; x < compared.length; x++) {
    for (var y = x + 1; y < compared.length; y++) {
      final a = tokens[compared[x]]!, b = tokens[compared[y]]!;
      final inter = a.intersection(b).length;
      if (inter / (a.length + b.length - inter) >= 0.7) {
        final i = groups[compared[x]]!.first, j = groups[compared[y]]!.first;
        emit('Possible duplicates in Inbox: "${_name(i)}" and "${_name(j)}".', [i.id, j.id]);
      }
    }
  }
  if (skipped > 0) {
    out.add(FlowTrackerCheck(
      FlowTrackerCheckKind.possibleDuplicate,
      'The $skipped oldest of $flowDuplicateCompareLimit+ different titles in Inbox were not compared for duplicates.',
      const [],
    ));
  }
  if (more > 0) out.add(FlowTrackerCheck(FlowTrackerCheckKind.possibleDuplicate, 'and $more more possible duplicates in Inbox.', const []));
  return out;
}

bool _inProgress(FlowData data, FlowItem i) {
  final s = data.statusOf(i);
  return s != null && !s.done && (s.id == 'doing' || s.label.trim().toLowerCase() == 'in progress');
}
