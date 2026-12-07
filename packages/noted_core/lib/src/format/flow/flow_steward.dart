// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../../ai/ai_code_format.dart' show aiKeyHash;
import '../../ai/box_settings.dart';
import '../../steward/steward_write.dart';
import 'flow_data.dart';
import 'flow_ops.dart';

// A steward's writes to a flow box (design 2026-12-07-flow-roadmap-and-
// steward-writes, with the review's rulings): ownership and auto-commit as
// for note boxes; adds are allowed in an owned box or a confirmed
// auto-commit box; a status or progress change to an existing item is
// compare-and-set (`expect`) and allowed there too; every other change needs
// an owned box unedited since the code's last full write
// ([stewardFlowHash] == `settings.steward.text`). Pure Dart, shared by the
// app and the MCP server.

/// The item fields that are tracking, not plan: outside [stewardFlowHash],
/// and changed by a steward only compare-and-set.
const Set<String> stewardFlowTracking = {'status', 'progress'};

const Set<String> _addOps = {'addItem', 'addLink', 'addStatus', 'addGroup'};

Object? _sorted(Object? v) {
  if (v is Map) {
    final keys = [for (final k in v.keys) '$k']..sort();
    return {for (final k in keys) k: _sorted(v[k])};
  }
  if (v is List) return [for (final e in v) _sorted(e)];
  return v;
}

/// The SHA-256 (lowercase hex) a steward's full rights are checked against
/// (`settings.steward.text`): the canonical JSON (sorted keys; items, links
/// and groups by id; statuses by `order`, then id) of the box's data without
/// `settings`, the top-level `view` and `zoom`, and each item's `status` and
/// `progress`. Unknown keys are included. Everything else (titles, dates,
/// `parent`, `group`, `order`, `pos`, colours, shapes, the statuses) is plan.
String stewardFlowHash(FlowData data) {
  List<Map<String, Object?>> byId(Iterable<FlowRecord> rs, {Set<String> without = const {}}) {
    final list = rs.toList()..sort((a, b) => a.id.compareTo(b.id));
    return [
      for (final r in list)
        {
          for (final e in r.fields.entries)
            if (!without.contains(e.key)) e.key: e.value,
        },
    ];
  }

  final canonical = {
    'top': {
      for (final e in data.top.entries)
        if (e.key != 'view' && e.key != 'zoom' && e.key != flowSettingsKey) e.key: e.value,
    },
    // FlowData keeps statuses sorted by order, then id.
    FlowKind.status.key: [for (final s in data.statuses) s.fields],
    FlowKind.group.key: byId(data.groups),
    FlowKind.item.key: byId(data.items, without: stewardFlowTracking),
    FlowKind.link.key: byId(data.links),
  };
  return aiKeyHash(jsonEncode(_sorted(canonical)));
}

String _opLabel(FlowWireOp o) {
  final id = o.args['id'] ?? (o.args['ids'] is List && (o.args['ids']! as List).isNotEmpty ? (o.args['ids']! as List).first : null);
  if (id is! String) return '`${o.op}`';
  return '`${o.op}` (${id.length > 8 ? '${id.substring(0, 8)}…' : id})';
}

/// The tracking fields [o] changes on an existing item: `status` for
/// `setStatus`, the `status` and `progress` fields of an `updateItem`.
Set<String> _tracked(FlowWireOp o) {
  if (o.op == 'setStatus') return const {'status'};
  if (o.op != 'updateItem') return const {};
  final f = o.args['fields'];
  return {
    if (f is Map)
      for (final k in f.keys)
        if (stewardFlowTracking.contains('$k')) '$k',
  };
}

/// Whether [o] carries an `expect` for every tracking field it changes.
bool _expects(FlowWireOp o, Set<String> tracked) {
  if (tracked.isEmpty) return true;
  final e = o.args['expect'];
  if (o.op == 'setStatus') {
    if (e is String) return true;
    final ids = o.args['ids'];
    return e is Map && ids is List && ids.every(e.containsKey);
  }
  return e is Map && tracked.every(e.containsKey);
}

/// Whether [o] only adds, or only changes tracking fields of existing items.
bool _addOrTracking(FlowWireOp o) {
  if (_addOps.contains(o.op)) return true;
  if (o.op == 'setStatus') return true;
  if (o.op != 'updateItem') return false;
  final f = o.args['fields'];
  return f is Map && f.isNotEmpty && f.keys.every((k) => stewardFlowTracking.contains('$k'));
}

/// Why the steward of [code] may not apply [ops] to the flow box [data], or
/// null if it may. The whole list is refused when any op needs more than the
/// box grants, and the reason names the first such op.
/// - a settings object of an unknown version: the box is read-only;
/// - a status or progress change to an existing item without `expect`;
/// - adds and compare-and-set tracking changes: an owned box, or a box whose
///   `autoCommit` names [code] and that this machine confirmed
///   ([autoCommitConfirmed]; otherwise [stewardAutoCommitUnconfirmed]);
/// - anything else: a box owned by [code] whose plan is unchanged since the
///   code's last full write.
String? stewardFlowRefusal(
  FlowData data,
  String code,
  List<FlowWireOp> ops, {
  required bool autoCommitConfirmed,
}) {
  final raw = data.top[flowSettingsKey];
  if (raw != null && !isKnownBoxSettings(raw)) {
    return 'This box was set up by a newer version of Noted, so it can only be read.';
  }
  if (ops.isEmpty) return 'There are no ops to apply.';
  for (final o in ops) {
    final tracked = _tracked(o);
    if (!_expects(o, tracked)) {
      return '${_opLabel(o)}: a steward\'s change to ${tracked.join(' or ')} needs "expect", the value it read.';
    }
  }
  final s = BoxSettings.read(raw);
  final owned = s?.ownerCode == code;
  if (!owned) {
    if (!(s?.autoCommit ?? const []).contains(code)) {
      return 'This steward may write only to its own boxes or boxes set to let it add.';
    }
    if (!autoCommitConfirmed) return stewardAutoCommitUnconfirmed;
    for (final o in ops) {
      if (!_addOrTracking(o)) {
        return '${_opLabel(o)}: this box lets this steward only add items and update statuses.';
      }
    }
    return null;
  }
  if (s?.stewardText == stewardFlowHash(data)) return null;
  for (final o in ops) {
    if (!_addOrTracking(o)) {
      return '${_opLabel(o)}: the box was changed in Noted since this steward wrote it, so it can only add items and update statuses.';
    }
  }
  return null;
}

Object? _withStewardText(Object? settings, String hash) {
  final s = <String, Object?>{
    if (settings is Map)
      for (final e in settings.entries) '${e.key}': e.value,
  };
  final old = s['steward'];
  s['steward'] = <String, Object?>{
    if (old is Map)
      for (final e in old.entries) '${e.key}': e.value,
    'text': hash,
  };
  return s;
}

/// [data] after the steward of `write.code` applied `write.ops`: parsed as
/// wire ops only ([parseFlowOps], so no restore op comes from outside), then
/// applied all or nothing ([applyFlowOps]). `settings.steward.text` is
/// refreshed in the same data only when the box is owned by that code and
/// its plan was unchanged before the write; every other settings byte stays.
/// The caller checks the rights first ([stewardFlowRefusal]).
FlowOpsResult applyStewardFlowWrite(FlowData data, StewardWrite write) {
  final ops = write.ops;
  if (ops == null) return const FlowOpError(stewardFlowNeedsOpsText);
  final List<FlowWireOp> parsed;
  try {
    parsed = parseFlowOps(ops);
  } on FlowOpError catch (e) {
    return e;
  }
  final r = applyFlowOps(data, parsed);
  if (r is! FlowOpsApplied) return r;
  final raw = data.top[flowSettingsKey];
  final s = BoxSettings.read(raw);
  if (s == null || s.ownerCode != write.code || s.stewardText != stewardFlowHash(data)) return r;
  final next = r.data.withTop({flowSettingsKey: _withStewardText(raw, stewardFlowHash(r.data))});
  return FlowOpsApplied(next, r.inverse);
}

/// The data of a flow box the steward of [code] creates: the empty flow
/// (default statuses) shown as [view], owned by [code], with [ops] applied
/// and `steward.text` set. Ops may name ids supplied by earlier ops, so a
/// roadmap's phases and steps go in one list. A [FlowOpError] when [view] is
/// unknown or an op is refused.
FlowOpsResult stewardNewFlowData(List<Object?> ops, {required String code, String view = 'roadmap'}) {
  if (!FlowView.values.any((v) => v.value == view)) return FlowOpError('unknown view "$view"');
  if (utf8.encode(jsonEncode(ops)).length > FlowLimits.bytes) return const FlowOpError('The ops are larger than 1 MiB.');
  final base = FlowData.empty().withTop({
    'view': view,
    flowSettingsKey: {
      'v': boxSettingsVersion,
      'owner': {'kind': 'steward', 'code': code},
    },
  });
  final List<FlowWireOp> parsed;
  try {
    parsed = parseFlowOps(ops);
  } on FlowOpError catch (e) {
    return e;
  }
  final r = applyFlowOps(base, parsed);
  if (r is! FlowOpsApplied) return r;
  final next = r.data.withTop({flowSettingsKey: _withStewardText(r.data.top[flowSettingsKey], stewardFlowHash(r.data))});
  return FlowOpsApplied(next, const []);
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
