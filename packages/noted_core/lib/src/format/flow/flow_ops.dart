// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../../model/ids.dart';
import 'flow_data.dart';
import 'flow_dates.dart';
import 'flow_tracker.dart';
import 'flow_tree.dart';

const String _digits = '0123456789abcdefghijklmnopqrstuvwxyz';

bool _validKey(String k) =>
    k.isNotEmpty && !k.endsWith('0') && k.split('').every(_digits.contains);

String _midpoint(String a, String? b) {
  if (b != null) {
    var n = 0;
    while (n < b.length && (n < a.length ? a[n] : '0') == b[n]) {
      n++;
    }
    if (n > 0) return b.substring(0, n) + _midpoint(n < a.length ? a.substring(n) : '', b.substring(n));
  }
  final da = a.isEmpty ? 0 : _digits.indexOf(a[0]);
  final db = b == null ? _digits.length : _digits.indexOf(b[0]);
  if (db - da > 1) return _digits[((da + db) / 2).round()];
  if (b != null && b.length > 1) return b.substring(0, 1);
  return _digits[da] + _midpoint(a.isEmpty ? '' : a.substring(1), null);
}

/// An `order` key that sorts after [before] and before [after] (null: no
/// bound). Keys are fractional base-36 strings without trailing zeros. When
/// the bounds aren't such keys or aren't in order (foreign data), the result
/// sorts after [before] and ties fall back to the id.
String flowOrderBetween(String? before, String? after) {
  // Not a key this code makes: sort after it by extending it.
  if (before != null && before.isNotEmpty && !_validKey(before)) return '${before}i';
  final a = before ?? '';
  var b = after != null && _validKey(after) ? after : null;
  if (b != null && a.compareTo(b) >= 0) b = null;
  return _midpoint(a, b);
}

/// One change to a flow. [FlowWireOp] is what the UI, an AI or an import
/// sends; [FlowRestoreOp] and [FlowRestoreTopOp] are made only by undo and
/// are never read from the wire.
sealed class FlowOp {
  const FlowOp();
}

const Set<String> _itemFields = {
  'title', 'notes', 'status', 'owner', 'start', 'end', 'progress', //
  'parent', 'group', 'color', 'shape', 'pos', 'pin', //
  // The development tracker's fields (flow_tracker.dart). `brief` is set by
  // `setBrief` only.
  'kind', 'state', 'exit', 'exitConfirmed', 'cap', 'type', 'priority', 'suggestedPhase',
};
const Set<String> _linkFields = {'from', 'to', 'kind', 'label'};
const Set<String> _statusFields = {'label', 'color', 'done'};
const Set<String> _groupFields = {'name'};

/// The fields each wire op takes.
const Map<String, Set<String>> flowWireOps = {
  'addItem': {'id', 'after', ..._itemFields},
  'updateItem': {'id', 'fields', 'expect'},
  'removeItem': {'id'},
  'setStatus': {'ids', 'status', 'expect'},
  'setDates': {'id', 'start', 'end', 'expect'},
  'move': {'id', 'parent', 'group', 'after', 'expect'},
  'addLink': {'id', ..._linkFields},
  'updateLink': {'id', 'fields'},
  'removeLink': {'id'},
  'addStatus': {'id', 'after', ..._statusFields},
  'updateStatus': {'id', 'fields'},
  'removeStatus': {'id', 'reassignTo'},
  'addGroup': {'id', 'after', ..._groupFields},
  'updateGroup': {'id', 'fields'},
  'removeGroup': {'id'},
  'setDirection': {'direction', 'expect'},
  'setLayout': {'layout', 'expect'},
  // The development tracker (flow_tracker.dart). `setTracker` is the user's
  // (or an approved proposal's), `propose` is filed by Noted and never
  // applied as an op.
  'setTracker': {'inbox', 'triage', 'cut'},
  'setBrief': {'id', 'goal', 'outcome', 'exit', 'size', 'decision', 'expect'},
  'writeReview': {'text', 'at', 'by'},
  'propose': {'reason', 'ops'},
};

/// A change as sent on the wire: `{"op": "setStatus", "ids": [...],
/// "status": "done"}`. A key that is present with null differs from a key
/// that is absent (null clears a field, or for `after` means "first").
///
/// `expect` (wire only, never stored) makes a change to an existing item
/// compare-and-set: on `setStatus` a status id every listed item must have
/// now, or an object of item id to status id; on `updateItem`, `setDates`
/// and `move` an object of item field (`order` included) to the value it must
/// have now (null: absent). The op is refused when a value differs.
final class FlowWireOp extends FlowOp {
  FlowWireOp(this.op, Map<String, Object?> args) : args = Map.unmodifiable(args);

  /// Reads one op. Throws [FlowOpError] for an unknown op or field.
  factory FlowWireOp.fromJson(Object? json) {
    if (json is! Map) throw const FlowOpError('an op is not an object');
    final op = json['op'];
    if (op is! String || !flowWireOps.containsKey(op)) {
      throw FlowOpError('unknown op "$op"');
    }
    final allowed = flowWireOps[op]!;
    final args = <String, Object?>{};
    for (final e in json.entries) {
      final k = '${e.key}';
      if (k == 'op') continue;
      if (!allowed.contains(k)) throw FlowOpError('$op: unknown field "$k"');
      args[k] = e.value;
    }
    return FlowWireOp(op, args);
  }

  final String op;
  final Map<String, Object?> args;

  Map<String, Object?> toJson() => {'op': op, ...args};

  // Builders for the UI and tests.
  static FlowWireOp addItem(Map<String, Object?> fields) => FlowWireOp('addItem', fields);
  static FlowWireOp updateItem(String id, Map<String, Object?> fields) =>
      FlowWireOp('updateItem', {'id': id, 'fields': fields});
  static FlowWireOp removeItem(String id) => FlowWireOp('removeItem', {'id': id});
  static FlowWireOp setStatus(List<String> ids, String status) =>
      FlowWireOp('setStatus', {'ids': ids, 'status': status});
  static FlowWireOp setDates(String id, {required String? start, required String? end}) =>
      FlowWireOp('setDates', {'id': id, 'start': start, 'end': end});
  static FlowWireOp move(String id, Map<String, Object?> to) => FlowWireOp('move', {'id': id, ...to});
  static FlowWireOp addLink(Map<String, Object?> fields) => FlowWireOp('addLink', fields);
  static FlowWireOp removeLink(String id) => FlowWireOp('removeLink', {'id': id});
  static FlowWireOp setDirection(FlowDirection direction, {FlowDirection? expect}) =>
      FlowWireOp('setDirection', {'direction': direction.value, if (expect != null) 'expect': expect.value});
  static FlowWireOp setLayout(FlowLayoutMode layout, {FlowLayoutMode? expect}) =>
      FlowWireOp('setLayout', {'layout': layout.value, if (expect != null) 'expect': expect.value});
  static FlowWireOp setTracker({String? inbox, String? triage, String? cut}) =>
      FlowWireOp('setTracker', {'inbox': ?inbox, 'triage': ?triage, 'cut': ?cut});
  static FlowWireOp setBrief(String id, Map<String, Object?> fields, {Map<String, Object?>? expect}) =>
      FlowWireOp('setBrief', {'id': id, ...fields, 'expect': ?expect});
}

/// Reads a wire op list (`[{"op": ...}, ...]`). Throws [FlowOpError].
List<FlowWireOp> parseFlowOps(Object? json) {
  if (json is! List) throw const FlowOpError('the ops are not a list');
  return [for (final o in json) FlowWireOp.fromJson(o)];
}

/// Undo only: puts the object [id] of [kind] back as [raw], or removes it
/// when [raw] is null. Carries the raw fields, unknown keys included.
final class FlowRestoreOp extends FlowOp {
  const FlowRestoreOp(this.kind, this.id, this.raw);

  final FlowKind kind;
  final String id;
  final Map<String, Object?>? raw;
}

/// Undo only: puts the top-level fields (`view`, `zoom`, unknown keys) back.
/// With [only], just those keys are put back (to their value in [top], or
/// removed when [top] has none) and the others are left as they are now, so an
/// undo doesn't undo a later change to another key.
final class FlowRestoreTopOp extends FlowOp {
  const FlowRestoreTopOp(this.top, {this.only});

  final Map<String, Object?> top;
  final Set<String>? only;
}

/// The outcome of [applyFlowOps].
sealed class FlowOpsResult {
  const FlowOpsResult();
}

/// The ops applied: the new [data], and the restore ops that undo them.
final class FlowOpsApplied extends FlowOpsResult {
  const FlowOpsApplied(this.data, this.inverse);

  final FlowData data;
  final List<FlowOp> inverse;
}

/// An op was refused; nothing was applied. [message] names the op and the
/// bad id or field.
final class FlowOpError extends FlowOpsResult implements Exception {
  const FlowOpError(this.message);

  final String message;

  @override
  String toString() => 'FlowOpError: $message';
}

// The flow being changed: each kind's objects by id, as mutable field maps.
final class _Work {
  _Work(FlowData d)
    : top = {...d.top},
      objects = {
        for (final k in FlowKind.values)
          k: {for (final r in d.records(k)) r.id: <String, Object?>{...r.fields}},
      };

  final Map<String, Object?> top;
  final Map<FlowKind, Map<String, Map<String, Object?>>> objects;

  Map<String, Map<String, Object?>> of(FlowKind k) => objects[k]!;

  FlowData build() => FlowData(
    top: top,
    statuses: [for (final f in of(FlowKind.status).values) FlowStatus(f)],
    groups: [for (final f in of(FlowKind.group).values) FlowGroup(f)],
    items: [for (final f in of(FlowKind.item).values) FlowItem(f)],
    links: [for (final f in of(FlowKind.link).values) FlowLink(f)],
  );
}

/// Applies [ops] to [data], all or nothing. Refuses an unknown op or field,
/// a missing or invalid id, a supplied id that is in use, a bad value, dates
/// with `start` after `end`, a `move` into the item's own subtree, and a
/// result over a limit (unless it holds no more than [data] did, so a
/// foreign box over a limit can still be edited).
FlowOpsResult applyFlowOps(FlowData data, List<FlowOp> ops) {
  final w = _Work(data);
  try {
    for (final op in ops) {
      switch (op) {
        case FlowWireOp():
          _applyWire(w, op);
        case FlowRestoreOp(:final kind, :final id, :final raw):
          if (raw == null) {
            w.of(kind).remove(id);
          } else {
            w.of(kind)[id] = {...raw};
          }
        case FlowRestoreTopOp(:final top, :final only) when only != null:
          for (final k in only) {
            if (k == flowSettingsKey) continue;
            if (top.containsKey(k)) {
              w.top[k] = top[k];
            } else {
              w.top.remove(k);
            }
          }
        case FlowRestoreTopOp(:final top):
          // `settings` is the host's: an undo never brings back a revoked
          // grant, so the current value stays (in the restored place).
          final had = w.top.containsKey(flowSettingsKey);
          final kept = w.top[flowSettingsKey];
          final next = <String, Object?>{};
          for (final e in top.entries) {
            if (e.key != flowSettingsKey) {
              next[e.key] = e.value;
            } else if (had) {
              next[flowSettingsKey] = kept;
            }
          }
          if (had && !next.containsKey(flowSettingsKey)) next[flowSettingsKey] = kept;
          w.top
            ..clear()
            ..addAll(next);
      }
    }
    final next = w.build();
    _checkLimits(data, next);
    return FlowOpsApplied(next, flowInverse(data, next));
  } on FlowOpError catch (e) {
    return e;
  } on FormatException catch (e) {
    return FlowOpError(e.message);
  }
}

/// The restore ops that turn [after] back into [before]: each object that
/// differs is put back as it was (or removed), and the top-level fields if
/// they differ. `settings` is left out: it never takes part in an undo.
List<FlowOp> flowInverse(FlowData before, FlowData after) {
  final out = <FlowOp>[];
  Map<String, Object?> bare(Map<String, Object?> top) => {
    for (final e in top.entries)
      if (e.key != flowSettingsKey) e.key: e.value,
  };
  final bt = bare(before.top);
  final at = bare(after.top);
  if (!flowJsonEquals(bt, at)) {
    out.add(FlowRestoreTopOp(bt, only: {
      for (final k in {...bt.keys, ...at.keys})
        if (!flowJsonEquals(bt[k], at[k]) || bt.containsKey(k) != at.containsKey(k)) k,
    }));
  }
  for (final k in FlowKind.values) {
    final ids = {for (final r in before.records(k)) r.id, for (final r in after.records(k)) r.id};
    for (final id in ids) {
      final b = before.record(k, id);
      final a = after.record(k, id);
      if (b == a) continue;
      out.add(FlowRestoreOp(k, id, b?.fields));
    }
  }
  return out;
}

void _checkLimits(FlowData before, FlowData after) {
  void count(String what, int now, int was, int limit) {
    if (now > limit && now > was) throw FlowOpError('a flow holds at most $limit $what');
  }

  count('items', after.items.length, before.items.length, FlowLimits.items);
  count('links', after.links.length, before.links.length, FlowLimits.links);
  count('statuses', after.statuses.length, before.statuses.length, FlowLimits.statuses);
  count('groups', after.groups.length, before.groups.length, FlowLimits.groups);
  final bytes = after.encodedBytes;
  if (bytes > FlowLimits.bytes && bytes > before.encodedBytes) {
    throw const FlowOpError('a flow holds at most 1 MiB of data');
  }
}

String _newIdIn(Map<String, Object?> taken) {
  var id = newId();
  while (taken.containsKey(id)) {
    id = newId();
  }
  return id;
}

/// The id for an add: the supplied one when valid and unused, else a new one.
String _idFor(String op, Map<String, Object?> args, Map<String, Object?> taken) {
  if (!args.containsKey('id') || args['id'] == null) return _newIdIn(taken);
  final id = args['id'];
  if (id is! String || !isValidFlowId(id)) throw FlowOpError('$op: "${id is String ? id : '$id'}" is not a valid id');
  if (taken.containsKey(id)) throw FlowOpError('$op: the id "$id" is in use');
  return id;
}

String _idOf(String op, Map<String, Object?> args, Map<String, Object?> objects, String what) {
  final id = args['id'];
  if (id is! String) throw FlowOpError('$op: no id');
  if (!objects.containsKey(id)) throw FlowOpError('$op: no $what "$id"');
  return id;
}

Map<String, Object?> _fieldsArg(String op, Map<String, Object?> args, Set<String> allowed) {
  final f = args['fields'];
  if (f is! Map) throw FlowOpError('$op: no fields');
  final out = <String, Object?>{};
  for (final e in f.entries) {
    final k = '${e.key}';
    if (!allowed.contains(k)) throw FlowOpError('$op: unknown field "$k"');
    out[k] = e.value;
  }
  return out;
}

String _text(String op, String key, Object? v, int max) {
  if (v is! String) throw FlowOpError('$op: "$key" is not text');
  if (v.length > max) throw FlowOpError('$op: "$key" is longer than $max characters');
  return v;
}

/// Checks one item field value; null (clear) is accepted for optional fields.
Object? _itemValue(_Work w, String op, String itemId, String key, Object? v) {
  if (v == null) {
    if (key == 'title' || key == 'status') throw FlowOpError('$op: "$key" can\'t be cleared');
    return null;
  }
  switch (key) {
    case 'title':
      return _text(op, key, v, FlowLimits.title);
    case 'owner':
      return _text(op, key, v, FlowLimits.owner);
    case 'notes':
      return _text(op, key, v, FlowLimits.notes);
    case 'status':
      if (v is! String || !w.of(FlowKind.status).containsKey(v)) throw FlowOpError('$op: no status "$v"');
      return v;
    case 'start' || 'end':
      if (v is! String || parseFlowDate(v) == null) throw FlowOpError('$op: "$key" is not a date (yyyy-mm-dd)');
      return v;
    case 'progress':
      if (v is! int || v < 0 || v > 100) throw FlowOpError('$op: "progress" is not a whole number from 0 to 100');
      return v;
    case 'parent':
      if (v is! String || !w.of(FlowKind.item).containsKey(v)) throw FlowOpError('$op: no item "$v"');
      if (v == itemId || _descendants(w, itemId).contains(v)) {
        throw FlowOpError('$op: "$v" is "$itemId" or inside it, so it can\'t be its parent');
      }
      return v;
    case 'group':
      if (v is! String || !w.of(FlowKind.group).containsKey(v)) throw FlowOpError('$op: no group "$v"');
      return v;
    case 'color':
      if (parseFlowColor(v) == null) throw FlowOpError('$op: "color" is not #AARRGGBB');
      return v;
    case 'shape':
      if (v is! String || !FlowShape.all.contains(v)) throw FlowOpError('$op: unknown shape "$v"');
      return v;
    case 'pin':
      if (v != true) throw FlowOpError('$op: "pin" is true (or null to unpin)');
      return true;
    case 'pos':
      if (v is! List || v.length != 2 || v[0] is! int || v[1] is! int) {
        throw FlowOpError('$op: "pos" is not [x, y] in whole numbers');
      }
      return [v[0], v[1]];
    case 'kind':
      if (v is! String || !FlowItemKind.all.contains(v)) throw FlowOpError('$op: "kind" is inbox, triage or phase');
      return v;
    case 'state':
      if (v is! String || !FlowPhaseStateValue.all.contains(v)) throw FlowOpError('$op: "state" is active, later or done');
      return v;
    case 'exit':
      return _text(op, key, v, FlowLimits.title);
    case 'exitConfirmed':
      if (!isFlowExitHash(v)) throw FlowOpError('$op: "exitConfirmed" is the 16-hex hash of the exit line');
      return v;
    case 'cap':
      if (v is! int || v < 1 || v > 1000) throw FlowOpError('$op: "cap" is a whole number from 1 to 1000');
      return v;
    case 'type':
      if (v is! String || !flowTrackerTypes.contains(v)) throw FlowOpError('$op: "type" is feature, bug, cleanup or flake');
      return v;
    case 'priority':
      if (v is! String || !flowTrackerPriorities.contains(v)) throw FlowOpError('$op: "priority" is p0, p1 or p2');
      return v;
    case 'suggestedPhase':
      if (v is! String || !isValidFlowId(v)) throw FlowOpError('$op: "suggestedPhase" is a phase id');
      return v;
  }
  throw FlowOpError('$op: unknown field "$key"');
}

Set<String> _descendants(_Work w, String id) {
  final items = w.of(FlowKind.item);
  final children = <String, List<String>>{};
  items.forEach((k, f) {
    final p = f['parent'];
    if (p is String) (children[p] ??= []).add(k);
  });
  final out = <String>{};
  final stack = [...?children[id]];
  while (stack.isNotEmpty) {
    final c = stack.removeLast();
    if (c == id || !out.add(c)) continue;
    stack.addAll(children[c] ?? const []);
  }
  return out;
}

void _setField(Map<String, Object?> f, String key, Object? value) {
  if (value == null) {
    f.remove(key);
  } else {
    f[key] = value;
  }
}

void _checkDates(String op, Map<String, Object?> item) {
  final s = item['start'], e = item['end'];
  if (s is String && e is String) {
    final sd = parseFlowDate(s), ed = parseFlowDate(e);
    if (sd != null && ed != null && sd > ed) throw FlowOpError('$op: "start" is after "end"');
  }
}

String _orderOf(Map<String, Object?> f) {
  final o = f['order'];
  return o is String ? o : '';
}

/// The order key for an object placed among [siblings] (field maps, any
/// order): after [after] when the key is present (null: first), else last.
String _placeAmong(String op, List<Map<String, Object?>> siblings, Map<String, Object?> args) {
  final sorted = siblings.toList()
    ..sort((a, b) {
      final c = _orderOf(a).compareTo(_orderOf(b));
      return c != 0 ? c : (a['id']! as String).compareTo(b['id']! as String);
    });
  if (!args.containsKey('after')) {
    return flowOrderBetween(sorted.isEmpty ? null : _orderOf(sorted.last), null);
  }
  final after = args['after'];
  if (after == null) return flowOrderBetween(null, sorted.isEmpty ? null : _orderOf(sorted.first));
  final i = sorted.indexWhere((s) => s['id'] == after);
  if (i < 0) throw FlowOpError('$op: no "$after" to place after');
  return flowOrderBetween(_orderOf(sorted[i]), i + 1 < sorted.length ? _orderOf(sorted[i + 1]) : null);
}

List<Map<String, Object?>> _siblingsOf(_Work w, String? parent, {String? except}) => [
  for (final f in w.of(FlowKind.item).values)
    if (f['id'] != except && (f['parent'] is String ? f['parent'] : null) == parent) f,
];

void _applyWire(_Work w, FlowWireOp o) {
  final op = o.op, a = o.args;
  final items = w.of(FlowKind.item);
  final links = w.of(FlowKind.link);
  final statuses = w.of(FlowKind.status);
  final groups = w.of(FlowKind.group);
  final allowed = flowWireOps[op];
  if (allowed == null) throw FlowOpError('unknown op "$op"');
  for (final k in a.keys) {
    if (!allowed.contains(k)) throw FlowOpError('$op: unknown field "$k"');
  }
  switch (op) {
    case 'addItem':
      final id = _idFor(op, a, items);
      final f = <String, Object?>{'id': id, 'title': ''};
      for (final k in FlowItem.keys) {
        if (k == 'id' || k == 'order' || !a.containsKey(k)) continue;
        _setField(f, k, _itemValue(w, op, id, k, a[k]));
      }
      if (!f.containsKey('status')) {
        if (statuses.isEmpty) throw const FlowOpError('addItem: the flow has no statuses');
        final first = statuses.values.toList()
          ..sort((x, y) {
            final c = _orderOf(x).compareTo(_orderOf(y));
            return c != 0 ? c : (x['id']! as String).compareTo(y['id']! as String);
          });
        f['status'] = first.first['id'];
      }
      _checkDates(op, f);
      f['order'] = _placeAmong(op, _siblingsOf(w, f['parent'] as String?), a);
      items[id] = f;
    case 'updateItem':
      final id = _idOf(op, a, items, 'item');
      final fields = _fieldsArg(op, a, _itemFields);
      final f = items[id]!;
      _checkExpect(op, id, f, a);
      for (final e in fields.entries) {
        _setField(f, e.key, _itemValue(w, op, id, e.key, e.value));
      }
      if (fields.containsKey('start') || fields.containsKey('end')) _checkDates(op, f);
    case 'removeItem':
      final id = _idOf(op, a, items, 'item');
      final removed = items.remove(id)!;
      final grand = removed['parent'];
      for (final f in items.values) {
        if (f['parent'] == id) _setField(f, 'parent', grand is String && grand != id ? grand : null);
      }
      links.removeWhere((_, l) => l['from'] == id || l['to'] == id);
    case 'setStatus':
      final ids = a['ids'];
      final status = a['status'];
      if (ids is! List || ids.isEmpty) throw const FlowOpError('setStatus: no ids');
      if (status is! String || !statuses.containsKey(status)) throw FlowOpError('setStatus: no status "$status"');
      final expect = a['expect'];
      if (a.containsKey('expect') && expect is! String && expect is! Map) {
        throw const FlowOpError('setStatus: "expect" is not a status id or an object');
      }
      for (final id in ids) {
        final f = items[id];
        if (f == null) throw FlowOpError('setStatus: no item "$id"');
        if (a.containsKey('expect')) {
          final want = expect is Map ? expect[id] : expect;
          if (want == null) throw FlowOpError('setStatus: "expect" has no value for item "$id"');
          if (f['status'] != want) {
            throw FlowOpError('setStatus: item "$id" has status ${jsonEncode(f['status'])}, not the expected ${jsonEncode(want)}');
          }
        }
        f['status'] = status;
      }
    case 'setDates':
      final id = _idOf(op, a, items, 'item');
      final f = items[id]!;
      _checkExpect(op, id, f, a);
      for (final k in const ['start', 'end']) {
        if (a.containsKey(k)) _setField(f, k, _itemValue(w, op, id, k, a[k]));
      }
      _checkDates(op, f);
    case 'move':
      final id = _idOf(op, a, items, 'item');
      final f = items[id]!;
      _checkExpect(op, id, f, a);
      if (a.containsKey('parent')) _setField(f, 'parent', _itemValue(w, op, id, 'parent', a['parent']));
      if (a.containsKey('group')) _setField(f, 'group', _itemValue(w, op, id, 'group', a['group']));
      if (a.containsKey('after')) {
        final parent = f['parent'] is String ? f['parent'] as String : null;
        f['order'] = _placeAmong(op, _siblingsOf(w, parent, except: id), a);
      }
    case 'addLink':
      final id = _idFor(op, a, links);
      final f = <String, Object?>{'id': id};
      for (final k in const ['from', 'to']) {
        final v = a[k];
        if (v is! String || !items.containsKey(v)) throw FlowOpError('addLink: no item "$v"');
        f[k] = v;
      }
      if (f['from'] == f['to']) throw const FlowOpError('addLink: an item can\'t link to itself');
      final kind = a['kind'];
      if (kind is! String || !FlowLinkKind.all.contains(kind)) throw FlowOpError('addLink: unknown kind "$kind"');
      f['kind'] = kind;
      if (a['label'] != null) f['label'] = _text(op, 'label', a['label'], FlowLimits.label);
      links[id] = f;
    case 'updateLink':
      final id = _idOf(op, a, links, 'link');
      final fields = _fieldsArg(op, a, _linkFields);
      final f = links[id]!;
      for (final e in fields.entries) {
        final v = e.value;
        switch (e.key) {
          case 'from' || 'to':
            if (v is! String || !items.containsKey(v)) throw FlowOpError('updateLink: no item "$v"');
            f[e.key] = v;
          case 'kind':
            if (v is! String || !FlowLinkKind.all.contains(v)) throw FlowOpError('updateLink: unknown kind "$v"');
            f['kind'] = v;
          case 'label':
            _setField(f, 'label', v == null ? null : _text(op, 'label', v, FlowLimits.label));
        }
      }
      if (f['from'] == f['to']) throw const FlowOpError('updateLink: an item can\'t link to itself');
    case 'removeLink':
      links.remove(_idOf(op, a, links, 'link'));
    case 'addStatus':
      final id = _idFor(op, a, statuses);
      final f = <String, Object?>{'id': id, 'label': _text(op, 'label', a['label'] ?? 'Status', FlowLimits.label)};
      _statusExtras(op, f, a);
      f['order'] = _placeAmong(op, statuses.values.toList(), a);
      statuses[id] = f;
    case 'updateStatus':
      final id = _idOf(op, a, statuses, 'status');
      final fields = _fieldsArg(op, a, _statusFields);
      final f = statuses[id]!;
      if (fields.containsKey('label')) f['label'] = _text(op, 'label', fields['label'], FlowLimits.label);
      _statusExtras(op, f, fields);
    case 'removeStatus':
      final id = _idOf(op, a, statuses, 'status');
      final to = a['reassignTo'];
      if (to is! String || to == id || !statuses.containsKey(to)) {
        throw FlowOpError('removeStatus: no other status "$to" to reassign to');
      }
      statuses.remove(id);
      for (final f in items.values) {
        if (f['status'] == id) f['status'] = to;
      }
    case 'addGroup':
      final id = _idFor(op, a, groups);
      final f = <String, Object?>{'id': id, 'name': _text(op, 'name', a['name'] ?? '', FlowLimits.title)};
      f['order'] = _placeAmong(op, groups.values.toList(), a);
      groups[id] = f;
    case 'updateGroup':
      final id = _idOf(op, a, groups, 'group');
      final fields = _fieldsArg(op, a, _groupFields);
      if (fields.containsKey('name')) groups[id]!['name'] = _text(op, 'name', fields['name'], FlowLimits.title);
    case 'removeGroup':
      final id = _idOf(op, a, groups, 'group');
      groups.remove(id);
      for (final f in items.values) {
        if (f['group'] == id) f.remove('group');
      }
    case 'setDirection':
      final d = a['direction'];
      if (d is! String || !FlowDirection.values.any((v) => v.value == d)) {
        throw FlowOpError('setDirection: "direction" is "auto", "lr" or "tb"');
      }
      _checkTopExpect(op, w, a, 'direction', FlowDirection.auto.value);
      w.top['direction'] = d;
    case 'setLayout':
      final m = a['layout'];
      if (m is! String || !FlowLayoutMode.values.any((v) => v.value == m)) {
        throw FlowOpError('setLayout: "layout" is "auto" or "manual"');
      }
      _checkTopExpect(op, w, a, 'layout', FlowLayoutMode.manual.value);
      w.top['layout'] = m;
    case 'setTracker':
      _setTracker(w, a);
    case 'setBrief':
      if (w.top[flowTrackerKey] is! Map) throw const FlowOpError('setBrief: this flow box is not a tracker');
      final id = _idOf(op, a, items, 'item');
      final f = items[id]!;
      _checkExpect(op, id, f, a);
      final brief = <String, Object?>{if (f['brief'] is Map) ...(f['brief']! as Map).cast<String, Object?>()};
      for (final k in const ['goal', 'outcome', 'exit', 'size', 'decision']) {
        if (!a.containsKey(k)) continue;
        final v = a[k];
        if (v == null) {
          brief.remove(k);
          continue;
        }
        switch (k) {
          case 'size':
            if (v is! String || !flowBriefSizes.contains(v)) throw const FlowOpError('setBrief: "size" is S, M or L');
          case 'decision':
            if (v is! String || !flowBriefDecisions.contains(v)) {
              throw const FlowOpError('setBrief: "decision" is open, now, later or cut');
            }
          default:
            _text(op, k, v, FlowLimits.title * 4);
        }
        brief[k] = v;
      }
      f['brief'] = brief;
    case 'writeReview':
      if (w.top[flowTrackerKey] is! Map) throw const FlowOpError('writeReview: this flow box is not a tracker');
      final at = a['at'], by = a['by'];
      if (at is! int || at < 0 || by is! String) {
        throw const FlowOpError('writeReview: Noted adds the time and who wrote it');
      }
      w.top[flowReviewKey] = {'at': at, 'by': _text(op, 'by', by, FlowLimits.owner), 'text': _text(op, 'text', a['text'], FlowLimits.notes)};
    case 'propose':
      throw const FlowOpError('propose: a proposal is filed by Noted, alone in its call; it is never applied as an op');
    default:
      throw FlowOpError('unknown op "$op"');
  }
}

// Makes the box a tracker: the mark, an Inbox and a Triage when it has none,
// and the Cut status when it has none. An id the op names is used (a proposal
// has them fixed when filed); else 'inbox', 'triage' and 'cut', or a new id
// when those are taken.
void _setTracker(_Work w, Map<String, Object?> a) {
  final mark = w.top[flowTrackerKey];
  if (mark is Map) {
    final v = mark['v'];
    if (v is! int || v > flowTrackerVersion) {
      throw const FlowOpError('setTracker: this tracker was made by a newer version of Noted');
    }
  } else {
    w.top[flowTrackerKey] = <String, Object?>{'v': flowTrackerVersion};
  }
  final items = w.of(FlowKind.item), statuses = w.of(FlowKind.status);
  String idFor(String key, String preferred, Map<String, Object?> taken) {
    final given = a[key];
    if (given != null) {
      if (given is! String || !isValidFlowId(given)) throw FlowOpError('setTracker: "$given" is not a valid id');
      if (taken.containsKey(given)) throw FlowOpError('setTracker: the id "$given" is in use');
      return given;
    }
    return taken.containsKey(preferred) ? _newIdIn(taken) : preferred;
  }

  String? after;
  for (final (kind, key, title) in const [
    (FlowItemKind.inbox, 'inbox', 'Inbox'),
    (FlowItemKind.triage, 'triage', 'Triage'),
  ]) {
    final have = items.values.where((f) => f['kind'] == kind).toList()..sort((x, y) => _orderOf(x).compareTo(_orderOf(y)));
    if (have.isNotEmpty) {
      after = have.first['id'] as String;
      continue;
    }
    final id = idFor(key, key, items);
    final first = statuses.values.toList()..sort((x, y) => _orderOf(x).compareTo(_orderOf(y)));
    if (first.isEmpty) throw const FlowOpError('setTracker: the flow has no statuses');
    items[id] = {
      'id': id,
      'title': title,
      'status': first.first['id'],
      'order': _placeAmong('setTracker', _siblingsOf(w, null), {'after': after}),
      'kind': kind,
    };
    after = id;
  }
  final hasCut = statuses.values.any((f) => f['id'] == 'cut' || (f['label'] is String && (f['label']! as String).trim().toLowerCase() == 'cut'));
  if (!hasCut) {
    final id = idFor('cut', 'cut', statuses);
    statuses[id] = {'id': id, 'label': 'Cut', 'done': true, 'order': _placeAmong('setTracker', statuses.values.toList(), const {})};
  }
}

// Refuses [op] when its `expect` isn't the value of top-level [key] now
// ([absent] when none is stored).
void _checkTopExpect(String op, _Work w, Map<String, Object?> a, String key, String absent) {
  if (!a.containsKey('expect')) return;
  final now = w.top[key] is String ? w.top[key] : absent;
  if (a['expect'] != now) {
    throw FlowOpError('$op: $key is ${jsonEncode(now)}, not the expected ${jsonEncode(a['expect'])}');
  }
}

/// The item fields an `expect` may name.
const Set<String> flowExpectFields = {..._itemFields, 'order', 'brief'};

// Refuses [op] on item [id] (fields [f]) when its `expect` names a value the
// item doesn't hold now.
void _checkExpect(String op, String id, Map<String, Object?> f, Map<String, Object?> a) {
  if (!a.containsKey('expect')) return;
  final expect = a['expect'];
  if (expect is! Map) throw FlowOpError('$op: "expect" is not an object');
  for (final e in expect.entries) {
    final k = '${e.key}';
    if (!flowExpectFields.contains(k)) throw FlowOpError('$op: "expect" can\'t hold "$k"');
    if (!flowJsonEquals(f[k], e.value)) {
      throw FlowOpError('$op: item "$id" has $k ${jsonEncode(f[k])}, not the expected ${jsonEncode(e.value)}');
    }
  }
}

void _statusExtras(String op, Map<String, Object?> f, Map<String, Object?> a) {
  if (a.containsKey('color')) {
    final c = a['color'];
    if (c != null && parseFlowColor(c) == null) throw FlowOpError('$op: "color" is not #AARRGGBB');
    _setField(f, 'color', c);
  }
  if (a.containsKey('done')) {
    final d = a['done'];
    if (d != null && d is! bool) throw FlowOpError('$op: "done" is not true or false');
    _setField(f, 'done', d == true ? true : null);
  }
}

/// Whether [ancestor] is [id] or one of its ancestors through `parent`
/// (stopping at loops).
bool flowIsAncestor(FlowData data, String ancestor, String id) =>
    ancestor == id || flowDescendants(data, ancestor).contains(id);
