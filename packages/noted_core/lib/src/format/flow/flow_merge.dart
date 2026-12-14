// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../../ai/box_settings.dart' show mergeBoxSettings;
import '../../box_api/box_codec.dart';
import 'flow_data.dart';
import 'flow_tracker.dart';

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
/// The tracker's top-level keys merge by rule, not as one value:
/// - `tracker` merges by key, and `tracker.applied` (the proposals applied to
///   the box, `{id, at}`) three-way as a set: an entry the base held and a
///   side lacks (an undo) stays removed, one added on either side is kept, and
///   the same id on both sides keeps the later `at`. A mark this build can't
///   read merges as one value;
/// - `review` takes the one with the later `at` (it never conflicts);
/// - a result with more than one Active phase is [Conflicted], unless a side
///   already had more than one (an import or an older build's data).
///
/// For a [Merged] result, swapping [mine] and [theirs] gives equal objects;
/// only presentation values may differ.
MergeResult<FlowData> flowMerge(FlowData base, FlowData mine, FlowData theirs) {
  final settings = mergeBoxSettings(base.top[flowSettingsKey], mine.top[flowSettingsKey], theirs.top[flowSettingsKey]);
  if (!settings.ok) return const Conflicted<FlowData>();
  final tracker = _mergeTrackerMark(base, mine, theirs);
  if (tracker == null) return const Conflicted<FlowData>();
  final review = _mergeReview(base, mine, theirs);
  const ruled = [flowSettingsKey, flowTrackerKey, flowReviewKey];
  FlowData bare(FlowData d) => d.top.keys.any(ruled.contains) ? d.withTop({for (final k in ruled) k: null}) : d;
  final r = _mergeBare(bare(base), bare(mine), bare(theirs));
  if (r is! Merged<FlowData>) return r;
  var data = r.data;
  if (settings.value != null) data = data.withTop({flowSettingsKey: settings.value});
  if (tracker.present) data = data.withTop({flowTrackerKey: tracker.value});
  if (review.present) data = data.withTop({flowReviewKey: review.value});
  // What was put back counts too: the size and count limits hold for the result.
  if (_overLimits(data) && !_overLimits(mine) && !_overLimits(theirs)) return const Conflicted<FlowData>();
  if (data.encodedBytes > FlowLimits.bytes && mine.encodedBytes <= FlowLimits.bytes && theirs.encodedBytes <= FlowLimits.bytes) {
    return const Conflicted<FlowData>();
  }
  if (data.activePhases.length > 1 && mine.activePhases.length <= 1 && theirs.activePhases.length <= 1) {
    return const Conflicted<FlowData>();
  }
  return Merged(data);
}

/// A merged top-level value that may be absent.
typedef _Top = ({bool present, Object? value});

// The `tracker` mark of the merge, or null on a conflict.
_Top? _mergeTrackerMark(FlowData base, FlowData mine, FlowData theirs) {
  final bv = _get(base.top, flowTrackerKey), mv = _get(mine.top, flowTrackerKey), tv = _get(theirs.top, flowTrackerKey);
  _Top of(Object? v) => (present: !identical(v, _absent), value: identical(v, _absent) ? null : v);
  if (_eq(mv, tv) || _eq(tv, bv)) return of(mv);
  if (_eq(mv, bv)) return of(tv);
  if (mv is! Map || tv is! Map || (bv is! Map && !identical(bv, _absent))) return null;
  // A mark this build can't read (a newer or missing `v`, an `applied` that
  // isn't a list) is one value: both sides changing it conflicts.
  bool readable(Object? v) =>
      identical(v, _absent) || (v is Map && v['v'] is int && (v['v']! as int) <= flowTrackerVersion && (v['applied'] == null || v['applied'] is List));
  if (!readable(bv) || !readable(mv) || !readable(tv)) return null;
  Map<String, Object?> plain(Object? m) => {for (final e in (m as Map).entries) '${e.key}': e.value};
  final b = bv is Map ? plain(bv) : null, m = plain(mv), t = plain(tv);
  List<Object?> applied(Map<String, Object?>? x) => x?['applied'] is List ? List<Object?>.of(x!['applied']! as List) : <Object?>[];
  Map<String, Object?> rest(Map<String, Object?>? x) => x == null ? {} : ({...x}..remove('applied'));
  final Map<String, Object?> merged;
  try {
    merged = _mergeFields(b == null ? null : rest(b), rest(m), rest(t));
  } on _Conflict {
    return null;
  }
  final list = _mergeApplied(applied(b), applied(m), applied(t));
  if (list.isNotEmpty || m.containsKey('applied') || t.containsKey('applied')) merged['applied'] = list;
  return (present: true, value: merged);
}

// `tracker.applied` of three versions, merged as a set by id. Entries that
// aren't `{id, at}` objects are kept whole, as values.
List<Object?> _mergeApplied(List<Object?> base, List<Object?> mine, List<Object?> theirs) {
  String key(Object? e) => e is Map && e['id'] is String ? 'i:${e['id']}' : 'v:${jsonEncode(_sortedKeys(e))}';
  Map<String, Object?> by(List<Object?> l) => {for (final e in l) key(e): e};
  final b = by(base), m = by(mine), t = by(theirs);
  int at(Object? e) => e is Map && e['at'] is int ? e['at']! as int : 0;
  final out = <String, Object?>{};
  for (final k in {...b.keys, ...m.keys, ...t.keys}) {
    final me = m[k], te = t[k], be = b[k];
    if (m.containsKey(k) && t.containsKey(k)) {
      if (_eq(me, te)) {
        out[k] = me;
      } else if (at(me) != at(te)) {
        out[k] = at(me) > at(te) ? me : te;
      } else {
        // The same time, different content: the smaller encoding, whichever side.
        final x = jsonEncode(_sortedKeys(me)), y = jsonEncode(_sortedKeys(te));
        out[k] = x.compareTo(y) <= 0 ? me : te;
      }
    } else if (m.containsKey(k) || t.containsKey(k)) {
      final kept = m.containsKey(k) ? me : te;
      // Added on one side. One the base held and a side lacks stays removed,
      // even when the other side changed its time (an undo wins over a
      // re-approval that raced it).
      if (be == null) out[k] = kept;
    }
  }
  final keys = out.keys.toList()..sort();
  return [for (final k in keys) out[k]];
}

// `review`: the value with the later `at`, never a conflict.
_Top _mergeReview(FlowData base, FlowData mine, FlowData theirs) {
  final bv = _get(base.top, flowReviewKey), mv = _get(mine.top, flowReviewKey), tv = _get(theirs.top, flowReviewKey);
  _Top of(Object? v) => (present: !identical(v, _absent), value: identical(v, _absent) ? null : v);
  if (_eq(mv, tv) || _eq(tv, bv)) return of(mv);
  if (_eq(mv, bv)) return of(tv);
  if (identical(mv, _absent)) return of(tv);
  if (identical(tv, _absent)) return of(mv);
  int at(Object? v) => v is Map && v['at'] is int ? v['at']! as int : -1;
  if (at(mv) != at(tv)) return of(at(mv) > at(tv) ? mv : tv);
  final x = jsonEncode(_sortedKeys(mv)), y = jsonEncode(_sortedKeys(tv));
  return of(x.compareTo(y) <= 0 ? mv : tv);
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
