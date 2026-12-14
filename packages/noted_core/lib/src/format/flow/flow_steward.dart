// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../../ai/box_settings.dart';
import '../../steward/steward_write.dart';
import 'flow_data.dart';
import 'flow_ops.dart';
import 'flow_tracker.dart';

// A steward's writes to a flow box (design 2026-12-07-flow-roadmap-and-
// steward-writes, with the review's rulings and the maintainer's steward
// levels of 2026-12-07): the box's level for the code decides (Read, Write,
// Organize); every change to an existing item is compare-and-set (`expect`),
// so a stale read never overwrites the user; nothing is ever removed. Pure
// Dart, shared by the app and the MCP server.

const Set<String> _addOps = {'addItem', 'addLink', 'addStatus', 'addGroup'};
const Set<String> _removeOps = {'removeItem', 'removeLink', 'removeStatus', 'removeGroup'};

/// The item fields that restructure a flow (Organize): its tree, lanes and
/// layout.
const Set<String> stewardFlowStructure = {'parent', 'group', 'pos', 'pin'};

String _opLabel(FlowWireOp o) {
  final ids = o.args['ids'];
  final id = o.args['id'] ?? (ids is List && ids.isNotEmpty ? ids.first : null);
  if (id is! String) return '`${o.op}`';
  return '`${o.op}` (${id.length > 8 ? '${id.substring(0, 8)}…' : id})';
}

/// The level a steward needs for [o]: null for an op no level allows (a
/// removal).
StewardLevel? stewardFlowLevelFor(FlowWireOp o) {
  if (_removeOps.contains(o.op)) return null;
  // Making a tracker is never a steward's.
  if (o.op == 'setTracker') return null;
  // A position on a new item is layout, as on an existing one.
  if (o.op == 'addItem' && (o.args.containsKey('pos') || o.args.containsKey('pin'))) return StewardLevel.organize;
  if (_addOps.contains(o.op) ||
      o.op == 'setStatus' ||
      o.op == 'setDates' ||
      o.op == 'setDirection' ||
      o.op == 'setLayout' ||
      o.op == 'setBrief' ||
      o.op == 'writeReview' ||
      o.op == 'propose') {
    return StewardLevel.write;
  }
  if (o.op == 'updateItem') {
    final f = o.args['fields'];
    final structural = f is Map && f.keys.any((k) => stewardFlowStructure.contains('$k'));
    return structural ? StewardLevel.organize : StewardLevel.write;
  }
  // move, and changes to existing links, statuses and lanes.
  return StewardLevel.organize;
}

/// The refusal a steward gets for a position in an Auto box.
const String stewardFlowAutoPosText =
    'This flow box lays itself out. Leave positioning to Noted: send items, links, groups and an optional direction.';

/// Why a steward or AI may not send [o] to a flow box that is [auto] (laid out
/// by Noted) or not, whatever its level, or null: a position (`pos`) in an Auto
/// box, a `pin` (the user's), and `setLayout` to anything but "auto".
String? stewardFlowLayoutRefusal(FlowWireOp o, {required bool auto}) {
  final a = o.args;
  final f = o.op == 'updateItem' && a['fields'] is Map ? a['fields']! as Map : const {};
  final carries = o.op == 'addItem' ? a : f;
  if (carries.containsKey('pin')) {
    return '${_opLabel(o)}: pinning an item is the user\'s. Leave positioning to Noted.';
  }
  if (auto && carries.containsKey('pos')) return '${_opLabel(o)}: $stewardFlowAutoPosText';
  if (o.op == 'setLayout' && a['layout'] != FlowLayoutMode.auto.value) {
    return '${_opLabel(o)}: a steward can turn automatic layout on, never off. Manual layout is the user\'s.';
  }
  return null;
}

/// The item fields [o] changes on an existing item, which its `expect` must
/// name: every field of an `updateItem`, the status of a `setStatus`, the
/// dates a `setDates` sets, and a `move`'s parent, group and order.
Set<String> flowOpChangedFields(FlowWireOp o) {
  final a = o.args;
  switch (o.op) {
    case 'updateItem':
      final f = a['fields'];
      return {if (f is Map) for (final k in f.keys) '$k'};
    case 'setStatus':
      return const {'status'};
    case 'setBrief':
      // Without an id it describes the brief Noted makes from several ideas.
      return a['id'] == null ? const {} : const {'brief'};
    case 'setDates':
      return {for (final k in const ['start', 'end']) if (a.containsKey(k)) k};
    case 'move':
      return {
        if (a.containsKey('parent')) 'parent',
        if (a.containsKey('group')) 'group',
        if (a.containsKey('after')) 'order',
      };
  }
  return const {};
}

/// Whether [o] carries an `expect` for every field it changes.
bool flowOpHasExpect(FlowWireOp o, Set<String> changed) {
  if (changed.isEmpty) return true;
  final e = o.args['expect'];
  if (o.op == 'setStatus') {
    if (e is String) return true;
    final ids = o.args['ids'];
    return e is Map && ids is List && ids.every(e.containsKey);
  }
  return e is Map && changed.every(e.containsKey);
}

/// Why a steward with the box's [stored] level, of which this machine
/// confirmed [confirmed], may not do what needs [needed] ([what] names it),
/// or null. [stewardAutoCommitUnconfirmed] when [stored] allows it but the
/// level was loosened elsewhere and not confirmed here.
String? stewardLevelRefusal(StewardLevel needed, StewardLevel stored, StewardLevel confirmed, String what) {
  if (!stored.covers(needed)) {
    return '$what needs ${needed.label}; this box gives this steward ${stored.label}. The user can change it in the box\'s menu.';
  }
  if (!confirmed.covers(needed)) return stewardAutoCommitUnconfirmed;
  return null;
}

/// The level the steward of [code] has in the box whose settings are
/// [settings] ([BoxSettings.stewardLevel]; read for none or an unknown
/// version), and the level confirmed for it on this machine: a box the code
/// made counts as confirmed at Organize while no level was stored for it (the
/// owner implies Organize); once one is stored (the user set it, here or on
/// another computer) and any other box, it is [confirmedHere].
({StewardLevel stored, StewardLevel confirmed}) stewardLevelsFor(
  Object? settings,
  String code,
  StewardLevel confirmedHere, {
  String? typeId,
  StewardRef? steward,
}) {
  final s = BoxSettings.read(settings);
  if (s == null) return (stored: StewardLevel.read, confirmed: confirmedHere);
  final ref = steward ?? StewardRef.forCode(code);
  final implied = s.ownedBy(ref) && !s.storesLevelFor(ref);
  // [typeId] given: the type's cap applies ([stewardLevelFor]).
  final stored = typeId == null ? s.levelFor(ref) : stewardLevelFor(typeId, settings, code, steward: steward);
  return (stored: stored, confirmed: implied ? StewardLevel.organize : confirmedHere);
}

/// Why the steward of [code] may not apply [ops] to the flow box [data], or
/// null if it may. The whole list is refused when any op is, and the reason
/// names the first such op:
/// - a settings object of an unknown version: the box is read-only;
/// - a removal: a steward never deletes (it files a delete request);
/// - a change to an existing item without an `expect` naming every field it
///   changes;
/// - an op above the box's level for [code] ([stewardFlowLevelFor]), or above
///   what this machine confirmed ([confirmedHere]; then
///   [stewardAutoCommitUnconfirmed]).
String? stewardFlowRefusal(
  FlowData data,
  String code,
  List<FlowWireOp> ops, {
  required StewardLevel confirmedHere,
  StewardRef? steward,
}) {
  final raw = data.top[flowSettingsKey];
  if (raw != null && !isKnownBoxSettings(raw)) {
    return 'This box was set up by a newer version of Noted, so it can only be read.';
  }
  if (ops.isEmpty) return 'There are no ops to apply.';
  if (data.isTracker && data.trackerIsNewer) {
    return 'This tracker was made by a newer version of Noted, so it can only be read.';
  }
  final levels = stewardLevelsFor(raw, code, confirmedHere, steward: steward);
  String? pending;
  var auto = data.layoutMode == FlowLayoutMode.auto;
  for (final o in ops) {
    if (o.op == 'propose') {
      final why = trackerProposeRefusal(data, o, callOps: ops.length);
      if (why != null) return why;
    }
    final structure = flowStructureRefusal(o);
    if (structure != null) return structure;
    final needed = stewardFlowLevelFor(o);
    if (needed == null) {
      return '${_opLabel(o)}: a steward never deletes. File a delete request (request_delete) instead.';
    }
    final layoutWhy = stewardFlowLayoutRefusal(o, auto: auto);
    if (layoutWhy != null) return layoutWhy;
    if (o.op == 'setLayout') auto = true;
    final changed = flowOpChangedFields(o);
    if (!flowOpHasExpect(o, changed)) {
      return '${_opLabel(o)}: a steward\'s change to an existing item needs "expect" with the value it read of ${changed.join(', ')}.';
    }
    final why = stewardLevelRefusal(needed, levels.stored, levels.confirmed, _opLabel(o));
    if (why == stewardAutoCommitUnconfirmed) {
      pending = why;
    } else if (why != null) {
      return why;
    }
  }
  return pending;
}

/// [data] after the steward applied `write.ops`: parsed as wire ops only
/// ([parseFlowOps], so no restore op comes from outside), then applied all or
/// nothing ([applyFlowOps]). Settings are never touched. The caller checks
/// the rights first ([stewardFlowRefusal]).
///
/// A tracker's rules are enforced here ([stewardTrackerOps],
/// [stewardTrackerResultRefusal]): placement in Inbox or Triage, grouping into
/// a brief, and no structure of the user's. [now] (milliseconds since the
/// epoch, the clock when null) stamps a `writeReview`.
FlowOpsResult applyStewardFlowWrite(FlowData data, StewardWrite write, {int? now}) {
  final ops = write.ops;
  if (ops == null) return const FlowOpError(stewardFlowNeedsOpsText);
  final List<FlowWireOp> parsed;
  try {
    parsed = parseFlowOps(ops);
  } on FlowOpError catch (e) {
    return e;
  }
  final ruled = stewardTrackerOps(data, parsed, code: write.code, now: now ?? DateTime.now().millisecondsSinceEpoch);
  if (ruled.refusal != null) return FlowOpError(ruled.refusal!);
  final r = applyFlowOps(data, ruled.ops!);
  if (r is! FlowOpsApplied) return r;
  final why = stewardTrackerResultRefusal(data, r.data, placed: ruled.placed);
  return why == null ? r : FlowOpError(why);
}

/// The data of a flow box the steward of [code] creates: the empty flow
/// (default statuses) shown as [view], owned by [code] at Organize, with
/// [ops] applied. Ops may name ids supplied by earlier ops, so a roadmap's
/// phases and steps go in one list. A [FlowOpError] when [view] is unknown,
/// the ops are over 1 MiB, or an op is refused.
FlowOpsResult stewardNewFlowData(List<Object?> ops, {required String code, String view = 'roadmap', String? stewardId}) {
  if (!FlowView.values.any((v) => v.value == view)) return FlowOpError('unknown view "$view"');
  if (utf8.encode(jsonEncode(ops)).length > FlowLimits.bytes) return const FlowOpError('The ops are larger than 1 MiB.');
  final base = FlowData.empty().withTop({
    'view': view,
    flowSettingsKey: {
      'v': boxSettingsVersion,
      'owner': stewardOwnerOf(code, stewardId),
    },
  });
  final List<FlowWireOp> parsed;
  try {
    parsed = parseFlowOps(ops);
  } on FlowOpError catch (e) {
    return e;
  }
  // The new box is Auto, so its ops get the refusals of an Auto box.
  for (final o in parsed) {
    final why = stewardFlowLayoutRefusal(o, auto: true);
    if (why != null) return FlowOpError(why);
  }
  // The tracker's rules: a new box is no tracker, so only the structure
  // refusals apply.
  final ruled = stewardTrackerOps(base, parsed, code: code, now: DateTime.now().millisecondsSinceEpoch);
  if (ruled.refusal != null) return FlowOpError(ruled.refusal!);
  final r = applyFlowOps(base, ruled.ops!);
  if (r is! FlowOpsApplied) return r;
  return FlowOpsApplied(r.data, const []);
}

/// Why [ops] can't be applied to [data] at all, or null: over 1 MiB as JSON,
/// not a list of known wire ops, or refused by [applyFlowOps] (a bad value,
/// an id in use, an `expect` that no longer holds). The callers answer it as
/// a bad request, apart from a rights refusal ([stewardFlowRefusal]).
String? stewardFlowOpsError(FlowData data, List<Object?> ops) {
  if (utf8.encode(jsonEncode(ops)).length > FlowLimits.bytes) return 'The ops are larger than 1 MiB.';
  final r = applyStewardFlowWrite(data, StewardWrite(content: '', mode: StewardWriteMode.append, code: '', ops: ops));
  return r is FlowOpError ? r.message : null;
}
