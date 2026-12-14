// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../../ai/box_settings.dart' show mergeBoxSettings;
import '../../box_api/box_codec.dart';
import 'flow_data.dart';

/// Fields that never conflict: when both sides changed one, mine wins.
const Set<String> flowPresentationFields = {'pos', 'order', 'color', 'shape', 'view', 'zoom', 'layout', 'direction', 'pin'};

// A field that is absent.
const Object _absent = _Absent();

final class _Absent {
  const _Absent();
}

Object? _get(Map<String, Object?>? m, String k) =>
    m != null && m.containsKey(k) ? m[k] : _absent;

bool _eq(Object? a, Object? b) {
  if (identical(a, _absent) || identical(b, _absent)) return identical(a, b);
  return flowJsonEquals(a, b);
}

// The date pair as one value.
List<Object?> _dates(Map<String, Object?>? m) => [_get(m, 'start'), _get(m, 'end')];

bool _datesEq(List<Object?> a, List<Object?> b) => _eq(a[0], b[0]) && _eq(a[1], b[1]);

/// Thrown inside the merge when it must return [Conflicted].
final class _Conflict implements Exception {
  const _Conflict();
}

/// Merges [m] and [t] (both changed from [b], or both new when [b] is null)
/// field by field. The keys of the result: [b]'s keys in [b]'s order, then
/// the new keys in name order, so swapping the sides gives the same map.
Map<String, Object?> _mergeFields(Map<String, Object?>? b, Map<String, Object?> m, Map<String, Object?> t) {
  final keys = <String>[
    ...?b?.keys,
    ...({...m.keys, ...t.keys}.where((k) => b == null || !b.containsKey(k)).toList()..sort()),
  ];
  final out = <String, Object?>{};
  void put(String k, Object? v) {
    if (!identical(v, _absent)) out[k] = v;
  }

  // The date pair merges as one field.
  final bd = _dates(b), md = _dates(m), td = _dates(t);
  final List<Object?> dates;
  if (_datesEq(md, td) || _datesEq(td, bd)) {
    dates = md;
  } else if (_datesEq(md, bd)) {
    dates = td;
  } else {
    throw const _Conflict();
  }

  for (final k in keys) {
    if (k == 'start') {
      put(k, dates[0]);
      continue;
    }
    if (k == 'end') {
      put(k, dates[1]);
      continue;
    }
    final bv = _get(b, k), mv = _get(m, k), tv = _get(t, k);
    if (_eq(mv, tv) || _eq(tv, bv)) {
      put(k, mv);
    } else if (_eq(mv, bv)) {
      put(k, tv);
    } else if (flowPresentationFields.contains(k)) {
      put(k, mv);
    } else {
      throw const _Conflict();
    }
  }
  return out;
}

/// The references an object holds to objects of [kind]: a link's `from` and
/// `to` (items), an item's `parent` (items), `group` (groups) or `status`
/// (statuses).
List<String> _refsTo(FlowRecord r, FlowKind kind) {
  final out = <String>[];
  void add(String key) {
    final v = r.fields[key];
    if (v is String) out.add(v);
  }

  switch ((r.kind, kind)) {
    case (FlowKind.link, FlowKind.item):
      add('from');
      add('to');
    case (FlowKind.item, FlowKind.item):
      add('parent');
    case (FlowKind.item, FlowKind.group):
      add('group');
    case (FlowKind.item, FlowKind.status):
      add('status');
    default:
      break;
  }
  return out;
}

/// Whether [side] newly refers to object [id] of [kind]: one of its objects
/// holds the id in a reference field that the same object in [base] didn't
/// (or the object is new).
bool _newlyRefers(FlowData base, FlowData side, FlowKind kind, String id) {
  for (final k in FlowKind.values) {
    for (final r in side.records(k)) {
      if (!_refsTo(r, kind).contains(id)) continue;
      final before = base.record(k, r.id);
      if (before == null || !_refsTo(before, kind).contains(id)) return true;
    }
  }
  return false;
}

List<FlowRecord> _mergeKind(FlowData base, FlowData mine, FlowData theirs, FlowKind kind) {
  final ids = <String>{
    for (final r in base.records(kind)) r.id,
    for (final r in mine.records(kind)) r.id,
    for (final r in theirs.records(kind)) r.id,
  }.toList()..sort();
  final out = <FlowRecord>[];
  for (final id in ids) {
    final b = base.record(kind, id);
    final m = mine.record(kind, id);
    final t = theirs.record(kind, id);
    if (m != null && t != null) {
      if (m == t) {
        out.add(m);
      } else if (b != null && m == b) {
        out.add(t);
      } else if (b != null && t == b) {
        out.add(m);
      } else {
        out.add(flowRecord(kind, _mergeFields(b?.fields, m.fields, t.fields)));
      }
      continue;
    }
    if (b == null) {
      out.add((m ?? t)!); // added on one side
      continue;
    }
    if (m == null && t == null) continue; // removed on both sides
    // Removed on one side.
    final kept = (m ?? t)!;
    final keeper = m != null ? mine : theirs;
    if (kept != b) throw const _Conflict(); // changed on the other side
    if (_newlyRefers(base, keeper, kind, id)) throw const _Conflict();
  }
  return out;
}

bool _overLimits(FlowData d) =>
    d.items.length > FlowLimits.items ||
    d.links.length > FlowLimits.links ||
    d.statuses.length > FlowLimits.statuses ||
    d.groups.length > FlowLimits.groups;

/// Merges concurrent edits of a flow box (the codec's `merge`).
///
/// Objects merge three-way by id: one side's addition is kept; the same id
/// added on both sides merges field by field from an empty base; a removal
/// conflicts with a change to the object on the other side, or with the
/// other side newly referring to it; otherwise it is removed. Fields: one
/// side's change is taken; different changes to a content field conflict
/// (content is every field but [flowPresentationFields], unknown keys
/// included); `start` and `end` merge as one field; presentation fields
/// never conflict, and mine wins.
///
/// The result is [Conflicted] when it holds an item whose dates are reversed
/// and that either side changed, or when it is over a count or size limit
/// that neither side was over. Links equal in every field but the id are
/// kept once, under the smallest id. References dangling in both inputs and
/// `parent` loops are kept as they are.
///
/// The top-level `settings` object ([flowSettingsKey]) is taken out of all
/// three versions and merged by rule ([mergeBoxSettings]); a settings
/// conflict (both sides changed one this build can't read) is [Conflicted].
///
/// For a [Merged] result, swapping [mine] and [theirs] gives equal objects;
/// only presentation values may differ.
MergeResult<FlowData> flowMerge(FlowData base, FlowData mine, FlowData theirs) {
  final settings = mergeBoxSettings(base.top[flowSettingsKey], mine.top[flowSettingsKey], theirs.top[flowSettingsKey]);
  if (!settings.ok) return const Conflicted<FlowData>();
  FlowData bare(FlowData d) => d.top.containsKey(flowSettingsKey) ? d.withTop(const {flowSettingsKey: null}) : d;
  final r = _mergeBare(bare(base), bare(mine), bare(theirs));
  if (r is! Merged<FlowData> || settings.value == null) return r;
  return Merged(r.data.withTop({flowSettingsKey: settings.value}));
}

MergeResult<FlowData> _mergeBare(FlowData base, FlowData mine, FlowData theirs) {
  try {
    final top = (_eq(mine.top, theirs.top) || _eq(theirs.top, base.top))
        ? mine.top
        : _eq(mine.top, base.top)
        ? theirs.top
        : _mergeFields(base.top, mine.top, theirs.top);
    final statuses = _mergeKind(base, mine, theirs, FlowKind.status);
    final groups = _mergeKind(base, mine, theirs, FlowKind.group);
    final items = _mergeKind(base, mine, theirs, FlowKind.item);
    final links = _dedupeLinks(_mergeKind(base, mine, theirs, FlowKind.link).cast<FlowLink>());
    final merged = FlowData(
      top: top,
      statuses: statuses.cast<FlowStatus>(),
      groups: groups.cast<FlowGroup>(),
      items: items.cast<FlowItem>(),
      links: links,
    );
    for (final i in merged.items) {
      if (i.datesReversed && i != base.itemsById[i.id]) return const Conflicted<FlowData>();
    }
    if (_overLimits(merged) && !_overLimits(mine) && !_overLimits(theirs)) {
      return const Conflicted<FlowData>();
    }
    final bytes = merged.encodedBytes;
    if (bytes > FlowLimits.bytes && mine.encodedBytes <= FlowLimits.bytes && theirs.encodedBytes <= FlowLimits.bytes) {
      return const Conflicted<FlowData>();
    }
    return Merged(merged);
  } on _Conflict {
    return const Conflicted<FlowData>();
  }
}

/// [links] with those equal in every field but the id kept once, under the
/// smallest id.
List<FlowLink> _dedupeLinks(Iterable<FlowLink> links) {
  final sorted = links.toList()..sort((a, b) => a.id.compareTo(b.id));
  final kept = <FlowLink>[];
  final seen = <String>{};
  for (final l in sorted) {
    final rest = {...l.fields}..remove('id');
    if (seen.add(jsonEncode(_sortedKeys(rest)))) kept.add(l);
  }
  return kept;
}

// [v] with every map's keys sorted, so equal values encode equally.
Object? _sortedKeys(Object? v) {
  if (v is Map) {
    final keys = v.keys.map((k) => '$k').toList()..sort();
    return {for (final k in keys) k: _sortedKeys(v[k])};
  }
  if (v is List) return [for (final e in v) _sortedKeys(e)];
  return v;
}
