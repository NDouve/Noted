// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The approval question's sentences (task 7, round 4): what a proposal's ops
// do, in plain words, for the user who agrees to them. Used by the app's UI
// only; `describeTrackerOps` (noted_core) stays as it is for what an AI reads.
//
// What the user agrees to is shown whole: every field of every op, nothing cut
// and nothing left out. A quoted text can't imitate another line (quotes, line
// breaks and direction characters are escaped), an item whose title another
// item has is told apart (R-2), a status left out of an added item is named,
// and an op or field this build has no words for is shown as the raw text.

import 'dart:convert';

import 'package:noted_core/noted_core.dart';

import 'tracker_support.dart' show flowPriorityLabels, flowTypeTitles;

/// Text from a proposal as plain text in quotes, on one line: a quote, a line
/// break or a direction character can't make it look like something else.
String trackerQuoted(String s) =>
    '"${flowShowInvisible(s.replaceAll('\\', r'\\').replaceAll('"', r'\"').replaceAll(RegExp(r'\r\n|[\n\r\v\f\u0085\u2028\u2029]'), '⏎').replaceAll(RegExp(r'[\u202A-\u202E\u2066-\u2069]'), '\uFFFD'))}"';

String _plain(Object? v) =>
    jsonEncode(v)
        .replaceAll(RegExp(r'[\u0085\u2028\u2029]'), '⏎')
        .replaceAll(RegExp(r'[\u202A-\u202E\u2066-\u2069]'), '\uFFFD');

const Map<String, String> _linkKindWords = {
  'depends': 'depends on',
  'leads': 'leads to',
  'reports': 'reports to',
  'label': 'label',
};

/// How many times the sentences and reasons were worded (a test seam: they are
/// worded once for a question, not on each rebuild).
int trackerWordsRunsForTest = 0;

/// One sentence for each op of [ops] (the ops of a proposal), against [box].
/// The ops are followed as approval runs them: before an op is worded, the
/// names are taken from the box as the ops before it leave it, each applied by
/// the core's own [applyFlowOps]. Once an op doesn't apply, the ones after it
/// are shown as raw text, since what they name is no longer known.
///
/// Things that read the same are told apart in words: the one the proposal adds
/// is "the new" one, the one that was in the box "the existing" one; the id only
/// between two that are both new or both existing and still equal. All lines are
/// worded first; the line that adds a thing a later line calls by such a mark
/// carries the same mark.
List<String> trackerOpSentences(List<Object?> ops, FlowData box) {
  trackerWordsRunsForTest++;
  // The box before each op (null: not known), and each op as a map.
  final states = <FlowData?>[];
  final maps = <Map<String, Object?>?>[];
  FlowData? state = box;
  var skipTo = -1; // ops up to this index went through one joint apply
  FlowData? joint;
  // A size limit stopped the step by step and no joint apply followed: the ops
  // from there can't be followed, and the lines say so (U-2).
  var full = false;
  final tooFull = <int>{};
  for (var n = 0; n < ops.length; n++) {
    final o = ops[n];
    if (o is! Map) {
      states.add(null);
      maps.add(null);
      state = null;
      continue;
    }
    final a = {for (final e in o.entries) '${e.key}': e.value};
    maps.add(a);
    if (state == null || n <= skipTo) {
      states.add(null);
      if (full || n <= skipTo) tooFull.add(n);
      if (n == skipTo) state = joint;
      continue;
    }
    states.add(state);
    final (next, limit) = _advance(state, a);
    state = next;
    if (next == null && limit) {
      // Approve applies all the ops at once and checks the box's size at the end:
      // an op that only passes through a size over the limit is judged so too.
      joint = null;
      for (var k = n + 1; k < ops.length; k++) {
        joint = _advanceAll(states[n]!, [for (var j = n; j <= k; j++) ops[j]]);
        if (joint != null) {
          skipTo = k;
          break;
        }
      }
      if (joint == null) full = true;
    }
  }
  // What the names were at any point of the proposal: two things that carry one
  // name at different times read the same in two lines, so they count as twins.
  final ever = _Ever(box, [for (final s in states) ?s]);
  final marks = _Marks(box);
  final out = <String>[
    for (var n = 0; n < ops.length; n++)
      if (maps[n] == null)
        'Not a change: ${_plain(ops[n])}'
      else if (states[n] == null)
        if (tooFull.contains(n))
          'Shown as sent: the box is too full to follow this step by step: ${flowShowInvisible(_plain(maps[n]))}'
        else
          'Not checked against the box (an earlier change does not apply): ${_plain(maps[n])}'
      else
        _word(() => _Words(states[n]!, marks, ever).one(maps[n]!), maps[n]!),
  ];
  // Second pass: the lines that add what a line calls by a mark carry the mark.
  for (var n = 0; n < ops.length; n++) {
    final a = maps[n];
    final s = states[n];
    if (a == null || s == null) continue;
    final op = a['op'];
    if (op != 'addItem' && op != 'addStatus' && op != 'addGroup' && op != 'addLink' && op != 'setTracker') continue;
    try {
      out[n] = _Words(s, marks, ever, adding: true).one(a);
    } on Object {
      // The first wording stays.
    }
  }
  return out;
}

String _word(String Function() f, Map<String, Object?> a) {
  try {
    return f();
  } on Object {
    return 'Unreadable change: ${_plain(a)}';
  }
}

/// The names things carried in any state of a proposal: for each displayed name,
/// the ids that had it, and the last copy known of each item, status and lane
/// (for one that is not in the state being worded).
final class _Ever {
  _Ever(FlowData box, List<FlowData> states) {
    final cache = <String, String>{};
    String shown(String s) => cache[s] ??= trackerQuoted(s);
    void add(FlowData d) {
      for (final i in d.items) {
        (items[shown(i.title)] ??= <String>{}).add(i.id);
        knownItems[i.id] = i;
      }
      for (final s in d.statuses) {
        (statuses[shown(s.label)] ??= <String>{}).add(s.id);
        knownStatuses[s.id] = s;
      }
      for (final g in d.groups) {
        (groups[shown(g.name)] ??= <String>{}).add(g.id);
      }
    }

    add(box);
    for (final s in states) {
      add(s);
    }
  }

  final Map<String, Set<String>> items = {}, statuses = {}, groups = {};
  final Map<String, FlowItem> knownItems = {};
  final Map<String, FlowStatus> knownStatuses = {};
}

// [state] after the op [a], applied by the core as approval applies it (a
// `writeReview` stamped), or null when it doesn't apply; [limit] says the
// refusal was one of the box's size limits.
(FlowData?, bool) _advance(FlowData state, Map<String, Object?> a) {
  try {
    var op = FlowWireOp.fromJson(a);
    if (op.op == 'writeReview') {
      op = FlowWireOp('writeReview', {'text': op.args['text'], 'at': 0, 'by': ''});
    }
    final r = applyFlowOps(state, [op]);
    if (r is FlowOpsApplied) return (r.data, false);
    return (null, r is FlowOpError && r.message.contains('at most'));
  } on Object {
    return (null, false);
  }
}

// [state] after all of [ops] at once, as Approve applies them (the limits are
// checked at the end); null when they don't apply.
FlowData? _advanceAll(FlowData state, List<Object?> ops) {
  try {
    final wire = [
      for (final o in ops)
        if (o is Map) FlowWireOp.fromJson({for (final e in o.entries) '${e.key}': e.value}),
    ];
    final r = applyFlowOps(state, [
      for (final op in wire)
        if (op.op == 'writeReview') FlowWireOp('writeReview', {'text': op.args['text'], 'at': 0, 'by': ''}) else op,
    ]);
    return r is FlowOpsApplied ? r.data : null;
  } on Object {
    return null;
  }
}

/// What the lines of one proposal share: what was in the box before (so a thing
/// is "new" when the proposal adds it), and which things a line calls by a mark.
final class _Marks {
  _Marks(FlowData box)
    : items = {for (final i in box.items) i.id},
      statuses = {for (final s in box.statuses) s.id},
      groups = {for (final g in box.groups) g.id},
      links = {for (final l in box.links) l.id};

  final Set<String> items, statuses, groups, links;

  /// Keys (`i:id`, `s:id`, `g:id`, `l:id`) of the new things a line calls "the
  /// new …", and of those a line shows by id.
  final Set<String> usedNew = {};
  final Set<String> usedId = {};
}

/// The words for the ids of one state of the box (the box as the ops before
/// the one being worded leave it). With [adding] the line is the one that adds a
/// thing: it carries the marks the other lines use.
final class _Words {
  _Words(this.d, this.m, this.ever, {this.adding = false});

  final FlowData d;
  final _Marks m;
  final _Ever ever;
  final bool adding;

  String titleOf(String id) => d.itemsById[id]?.title ?? '';

  // The item [id] now, or as last known when it is not in this state.
  FlowItem? _item(String id) => d.itemsById[id] ?? ever.knownItems[id];

  // `the new ` or `the existing ` for [id] among [same] (the ones that read the
  // same) when some are new and some existing, else nothing; and the ones of the
  // same origin.
  (String, List<String>) _origin(String kind, Set<String> was, String id, Iterable<String> same) {
    final isNew = !was.contains(id);
    final mixed = same.any((x) => !was.contains(x)) && same.any(was.contains);
    if (!mixed) return ('', same.toList());
    if (isNew) m.usedNew.add('$kind:$id');
    return (isNew ? 'the new ' : 'the existing ', [for (final x in same) if (was.contains(x) != isNew) x]);
  }

  // The item [id] as it is shown; with another item that has had the same
  // displayed title at any time, whether it is new or was there, where it is,
  // and its id when that is equal too.
  String item(Object? id) {
    if (id is! String) return _plain(id);
    final i = d.itemsById[id];
    if (i == null) return 'item ${trackerQuoted(id)}';
    final base = trackerQuoted(i.title);
    final same = ever.items[base] ?? const <String>{};
    if (same.length < 2) return base;
    final (prefix, group) = _origin('i', m.items, id, same);
    if (group.length < 2) return '$prefix$base';
    String underOf(String o) {
      final p = _item(o)?.parent;
      final pi = p == null ? null : _item(p);
      return pi == null ? 'top level' : 'under ${trackerQuoted(pi.title)}';
    }

    final under = underOf(id);
    final twins = group.where((o) => underOf(o) == under).length;
    if (twins > 1) m.usedId.add('i:$id');
    return '$prefix$base (${twins > 1 ? '$under, id ${trackerQuoted(id)}' : under})';
  }

  // A status as it is shown; with another status that has had the same
  // displayed name, whether it is new or was there, whether it counts as done,
  // and its id when that is equal too.
  String status(Object? id) {
    if (id is! String) return _plain(id);
    final s = d.statusesById[id];
    if (s == null) return 'status ${trackerQuoted(id)}';
    final base = trackerQuoted(s.label);
    final same = ever.statuses[base] ?? const <String>{};
    if (same.length < 2) return base;
    final (prefix, group) = _origin('s', m.statuses, id, same);
    if (group.length < 2) return '$prefix$base';
    final kind = s.done ? 'counts as done' : 'does not count as done';
    final alike = group.where((o) => (d.statusesById[o] ?? ever.knownStatuses[o])?.done == s.done).length;
    if (alike > 1) m.usedId.add('s:$id');
    return '$prefix$base ($kind${alike > 1 ? ', id ${trackerQuoted(id)}' : ''})';
  }

  // A lane as it is shown; with another lane that has had the same displayed
  // name, whether it is new or was there, else its place (the lanes' places
  // differ).
  String lane(Object? id) {
    if (id is! String) return _plain(id);
    final g = d.groupsById[id];
    if (g == null) return 'lane ${trackerQuoted(id)}';
    final base = trackerQuoted(g.name);
    final same = ever.groups[base] ?? const <String>{};
    if (same.length < 2) return base;
    final (prefix, group) = _origin('g', m.groups, id, same);
    if (group.length < 2) return '$prefix$base';
    return '$prefix$base (lane ${d.groups.indexOf(g) + 1} of ${d.groups.length})';
  }

  String _kindWords(FlowLink l) {
    final k = l.linkKind;
    final words = k == null ? 'depends on' : (_linkKindWords[k] ?? raw(k));
    final label = l.label;
    return '$words${label == null ? '' : ', labelled ${raw(label)}'}';
  }

  // A link by the items it joins; with another link between the same two, its
  // kind and label, then whether it is new or was there, then its id.
  String link(Object? id) {
    if (id is! String) return _plain(id);
    final l = d.links.where((x) => x.id == id).firstOrNull;
    if (l == null) return 'link ${trackerQuoted(id)}';
    final base = '${item(l.from)} → ${item(l.to)}';
    final same = [for (final o in d.links) if (o.from == l.from && o.to == l.to) o];
    if (same.length < 2) return base;
    final alike = [for (final o in same) if (_kindWords(o) == _kindWords(l)) o.id];
    if (alike.length < 2) return '$base (${_kindWords(l)})';
    final (prefix, group) = _origin('l', m.links, id, alike);
    final tag = prefix.isEmpty ? '' : (prefix == 'the new ' ? ', the new one' : ', the existing one');
    if (group.length < 2) return '$base (${_kindWords(l)}$tag)';
    m.usedId.add('l:$id');
    return '$base (${_kindWords(l)}$tag, id ${trackerQuoted(id)})';
  }

  // The mark the line that adds [id] of [kind] (`i`, `s`, `g`, `l`) carries, once
  // every line is worded: ` the new` before the name when a line calls it so, and
  // ` (id "…")` when a line shows its id. Nothing in the first wording.
  String _newWord(String kind, Object? id) => adding && id is String && m.usedNew.contains('$kind:$id') ? 'the new ' : '';
  String _idIf(String kind, Object? id) {
    if (id == null) return '';
    if (id is! String) return ' (id ${raw(id)})';
    return adding && m.usedId.contains('$kind:$id') ? ' (id ${raw(id)})' : '';
  }

  String raw(Object? v) => v is String ? trackerQuoted(v) : _plain(v);

  // The words for a value of item field [key].
  String itemValue(String key, Object? v) {
    if (v == null) return key == 'parent' ? 'the top level' : 'none';
    switch (key) {
      case 'parent' || 'suggestedPhase':
        return item(v);
      case 'status':
        return status(v);
      case 'group':
        return lane(v);
      case 'type':
        return v is String && flowTypeTitles.containsKey(v)
            ? flowTypeTitles[v]!
            : raw(v);
      case 'priority':
        return v is String && flowPriorityLabels.containsKey(v)
            ? flowPriorityLabels[v]!
            : raw(v);
    }
    return raw(v);
  }

  static const Map<String, String> _itemLabels = {
    'title': 'Title',
    'notes': 'Notes',
    'status': 'Status',
    'owner': 'Owner',
    'start': 'Start',
    'end': 'End',
    'progress': 'Progress',
    'parent': 'Parent',
    'group': 'Lane',
    'color': 'Color',
    'shape': 'Shape',
    'pos': 'Position',
    'pin': 'Pinned',
    'kind': 'Kind',
    'state': 'State',
    'exit': 'Exit line',
    'exitConfirmed': 'Exit line confirmed',
    'cap': 'Cap',
    'type': 'Type',
    'priority': 'Priority',
    'suggestedPhase': 'Suggested phase',
  };

  String itemFieldLabel(String key) => _itemLabels[key] ?? trackerQuoted(key);

  // `Type Feature, Priority P2` for the item fields of an added item.
  List<String> itemFieldParts(Map<String, Object?> a, Set<String> skip) => [
    for (final e in a.entries)
      if (!skip.contains(e.key))
        '${itemFieldLabel(e.key)} ${itemValue(e.key, e.value)}',
  ];

  // The `expect` guard: what the item must have now for the op to be applied.
  String guard(String op, Object? e) {
    if (e == null) return '';
    String entries() {
      if (e is Map) {
        return [
          for (final x in e.entries)
            switch (op) {
              'setStatus' => '${item('${x.key}')} is ${status(x.value)}',
              'setBrief' => '${trackerQuoted('${x.key}')} is ${raw(x.value)}',
              _ =>
                '${itemFieldLabel('${x.key}')} is ${itemValue('${x.key}', x.value)}',
            },
        ].join(', ');
      }
      return op == 'setStatus' ? 'status is ${status(e)}' : raw(e);
    }

    return ' (only if ${entries()} now)';
  }

  // The first thing about op [a] that the box (as followed so far) no longer
  // meets, in words; null when there is nothing to say.
  String? misfit(Map<String, Object?> a) {
    final op = a['op'];
    final ids = <String>[
      if (op == 'setStatus' && a['ids'] is List) ...(a['ids']! as List).whereType<String>(),
      if (op != 'setStatus' && a['id'] is String && const {'updateItem', 'removeItem', 'move', 'setDates', 'setBrief'}.contains(op)) a['id']! as String,
    ];
    for (final id in ids) {
      if (!d.itemsById.containsKey(id)) return 'An item it changes is no longer in the box';
    }
    final expect = a['expect'];
    if (expect == null) return null;
    String field(String id, String k, Object? want) {
      final now = d.itemsById[id]?.fields[k];
      final name = item(id);
      if (k == 'parent') {
        final there = now is String && d.itemsById.containsKey(now) ? item(now) : 'the top level';
        final was = want is String && d.itemsById.containsKey(want) ? item(want) : 'the top level';
        return '$name has moved: it is in $there, not in $was';
      }
      if (k == 'order') return '$name has been moved within its list';
      return '$name: ${itemFieldLabel(k)} is ${itemValue(k, now)} now, not ${itemValue(k, want)}';
    }

    bool differs(Object? x, Object? y) => jsonEncode(x) != jsonEncode(y);
    if (op == 'setStatus') {
      for (final id in ids) {
        final want = expect is Map ? expect[id] : expect;
        if (want != null && differs(d.itemsById[id]?.fields['status'], want)) {
          return '${item(id)}: Status is ${itemValue('status', d.itemsById[id]?.fields['status'])} now, not ${itemValue('status', want)}';
        }
      }
      return null;
    }
    if (expect is Map && ids.length == 1) {
      for (final e in expect.entries) {
        final k = '${e.key}';
        if (differs(d.itemsById[ids.single]?.fields[k], e.value)) return field(ids.single, k, e.value);
      }
    }
    return null;
  }

  String one(Map<String, Object?> a) {
    final op = a['op'];
    if (op is! String || !flowWireOps.containsKey(op)) {
      return 'Unknown change: ${_plain(a)}';
    }
    final known = flowWireOps[op]!;
    // A field this build has no words for: shown raw, never left out.
    final extra = [
      for (final e in a.entries)
        if (e.key != 'op' && !known.contains(e.key))
          '${trackerQuoted(e.key)} ${raw(e.value)}',
    ];
    final tail = extra.isEmpty ? '' : ' (other fields: ${extra.join(', ')})';
    return '${_sentence(op, a)}$tail';
  }

  String _sentence(String op, Map<String, Object?> a) {
    switch (op) {
      case 'addItem':
        final id = a['id'];
        final parts = itemFieldParts(a, {
          'op',
          'id',
          'after',
          'title',
          'parent',
        });
        final title = a['title'];
        final head = title is String
            ? 'Add ${_newWord('i', id)}${trackerQuoted(title)}'
            : 'Add an item';
        final where = a.containsKey('parent')
            ? ' to ${a['parent'] == null ? 'the top level' : item(a['parent'])}'
            : '';
        final after = a.containsKey('after')
            ? ', ${a['after'] == null ? 'first' : 'after ${item(a['after'])}'}'
            : '';
        // A status left out is the box's first one: named.
        final noStatus = !a.containsKey('status') && d.statuses.isNotEmpty
            ? ['status ${status(d.statuses.first.id)}, the first']
            : <String>[];
        final text =
            '$head$where$after${parts.isEmpty && noStatus.isEmpty ? '' : ': ${[...parts, ...noStatus].join(', ')}'}${_idIf('i', id)}';
        return text;
      case 'updateItem':
        final id = a['id'];
        final f = a['fields'];
        final parts = <String>[];
        if (f is Map) {
          for (final e in f.entries) {
            final key = '${e.key}';
            final was = d.itemsById[id]?.fields[key];
            parts.add(
              '${itemFieldLabel(key)} ${d.itemsById[id] == null ? '' : '${itemValue(key, was)} → '}${itemValue(key, e.value)}',
            );
          }
        } else if (f != null) {
          parts.add('fields ${raw(f)}');
        }
        final text =
            'Change ${item(id)}${parts.isEmpty ? '' : ': ${parts.join(', ')}'}${guard(op, a['expect'])}';
        return text;
      case 'removeItem':
        return 'Remove ${item(a['id'])}';
      case 'setStatus':
        final ids = a['ids'];
        final names = ids is List ? ids.map(item).join(', ') : raw(ids);
        return 'Set the status of $names to ${status(a['status'])}${guard(op, a['expect'])}';
      case 'setDates':
        final id = a['id'];
        final parts = [
          if (a.containsKey('start'))
            'Start ${a['start'] == null ? 'cleared' : raw(a['start'])}',
          if (a.containsKey('end'))
            'End ${a['end'] == null ? 'cleared' : raw(a['end'])}',
        ];
        return 'Set the dates of ${item(id)}${parts.isEmpty ? '' : ': ${parts.join(', ')}'}${guard(op, a['expect'])}';
      case 'move':
        final id = a['id'];
        final parts = [
          if (a.containsKey('parent'))
            'to ${a['parent'] == null ? 'the top level' : item(a['parent'])}',
          if (a.containsKey('group'))
            a['group'] == null
                ? 'out of its lane'
                : 'into lane ${lane(a['group'])}',
          if (a.containsKey('after'))
            a['after'] == null ? 'first' : 'after ${item(a['after'])}',
        ];
        final text =
            'Move ${item(id)}${parts.isEmpty ? '' : ' ${parts.join(', ')}'}${guard(op, a['expect'])}';
        return text;
      case 'addLink':
        final kind = a['kind'];
        final kindWords = kind is String
            ? (_linkKindWords[kind] ?? raw(kind))
            : (kind == null ? 'depends on' : raw(kind));
        final label = a['label'];
        final id = a['id'];
        final text =
            'Link ${item(a['from'])} → ${item(a['to'])} ($kindWords${_newWord('l', id).isEmpty ? '' : ', the new one'})${label == null ? '' : ', labelled ${raw(label)}'}${_idIf('l', id)}';
        return text;
      case 'updateLink':
        final f = a['fields'];
        final parts = <String>[];
        if (f is Map) {
          for (final e in f.entries) {
            final key = '${e.key}';
            parts.add(switch (key) {
              'from' ||
              'to' => '${key == 'from' ? 'From' : 'To'} ${item(e.value)}',
              'kind' =>
                'Kind ${e.value is String ? (_linkKindWords[e.value] ?? raw(e.value)) : raw(e.value)}',
              'label' => 'Label ${e.value == null ? 'cleared' : raw(e.value)}',
              _ => '${trackerQuoted(key)} ${raw(e.value)}',
            });
          }
        } else if (f != null) {
          parts.add('fields ${raw(f)}');
        }
        return 'Change the link ${link(a['id'])}${parts.isEmpty ? '' : ': ${parts.join(', ')}'}';
      case 'removeLink':
        return 'Remove the link ${link(a['id'])}';
      case 'addStatus':
        final label = a['label'];
        final parts = [
          if (a.containsKey('color')) 'Color ${raw(a['color'])}',
          if (a.containsKey('done')) _done(a['done']),
          if (a.containsKey('after'))
            a['after'] == null ? 'first' : 'after ${status(a['after'])}',
        ];
        final id = a['id'];
        final text =
            'Add ${label is String ? 'the ${_newWord('s', id).isEmpty ? '' : 'new '}status ${trackerQuoted(label)}' : 'a status'}${parts.isEmpty ? '' : ': ${parts.join(', ')}'}${_idIf('s', id)}';
        return text;
      case 'updateStatus':
        final f = a['fields'];
        final parts = <String>[];
        if (f is Map) {
          for (final e in f.entries) {
            parts.add(switch ('${e.key}') {
              'label' => 'Name ${raw(e.value)}',
              'color' => 'Color ${raw(e.value)}',
              'done' => _done(e.value),
              _ => '${trackerQuoted('${e.key}')} ${raw(e.value)}',
            });
          }
        } else if (f != null) {
          parts.add('fields ${raw(f)}');
        }
        return 'Change the status ${status(a['id'])}${parts.isEmpty ? '' : ': ${parts.join(', ')}'}';
      case 'removeStatus':
        return 'Remove the status ${status(a['id'])}${a.containsKey('reassignTo') ? '; its items go to ${status(a['reassignTo'])}' : ''}';
      case 'addGroup':
        final name = a['name'];
        final id = a['id'];
        final text =
            'Add ${name is String ? 'the ${_newWord('g', id).isEmpty ? '' : 'new '}lane ${trackerQuoted(name)}' : 'a lane'}${a.containsKey('after') ? ', ${a['after'] == null ? 'first' : 'after ${lane(a['after'])}'}' : ''}${_idIf('g', id)}';
        return text;
      case 'updateGroup':
        final f = a['fields'];
        final parts = <String>[];
        if (f is Map) {
          for (final e in f.entries) {
            parts.add(
              '${'${e.key}' == 'name' ? 'Name' : trackerQuoted('${e.key}')} ${raw(e.value)}',
            );
          }
        } else if (f != null) {
          parts.add('fields ${raw(f)}');
        }
        return 'Change the lane ${lane(a['id'])}${parts.isEmpty ? '' : ': ${parts.join(', ')}'}';
      case 'removeGroup':
        return 'Remove the lane ${lane(a['id'])}';
      case 'setDirection':
        return 'Set the direction of the flowchart to ${raw(a['direction'])}${guard(op, a['expect'])}';
      case 'setLayout':
        return 'Set the layout to ${raw(a['layout'])}${guard(op, a['expect'])}';
      case 'setTracker':
        // The ids are the box's own bookkeeping: not shown.
        var marked = '';
        if (adding) {
          // The rows it adds that a later line calls by a mark carry it here.
          final after = _advance(d, a).$1;
          if (after != null) {
            final named = <String>[
              for (final i in after.items)
                if (!d.itemsById.containsKey(i.id) && (m.usedNew.contains('i:${i.id}') || m.usedId.contains('i:${i.id}')))
                  '${m.usedNew.contains('i:${i.id}') ? 'the new ' : ''}${trackerQuoted(i.title)}${m.usedId.contains('i:${i.id}') ? ' (id ${trackerQuoted(i.id)})' : ''}',
              for (final s in after.statuses)
                if (!d.statusesById.containsKey(s.id) && (m.usedNew.contains('s:${s.id}') || m.usedId.contains('s:${s.id}')))
                  'the ${m.usedNew.contains('s:${s.id}') ? 'new ' : ''}status ${trackerQuoted(s.label)}${m.usedId.contains('s:${s.id}') ? ' (id ${trackerQuoted(s.id)})' : ''}',
            ];
            if (named.isNotEmpty) marked = ' (named below: ${named.join('; ')})';
          }
        }
        return 'Make this box a tracker: adds an Inbox, a Triage and a Cut status where missing$marked';
      case 'setBrief':
        final parts = [
          for (final k in const ['goal', 'outcome', 'exit', 'size', 'decision'])
            if (a.containsKey(k))
              '${const {'goal': 'Goal', 'outcome': 'Outcome', 'exit': 'Exit line', 'size': 'Size', 'decision': 'Decision'}[k]} ${a[k] == null ? 'cleared' : raw(a[k])}',
        ];
        return 'Write the brief of ${item(a['id'])}${parts.isEmpty ? '' : ': ${parts.join(', ')}'}${guard(op, a['expect'])}';
      case 'writeReview':
        final sent = [
          if (a.containsKey('at')) 'time ${raw(a['at'])}',
          if (a.containsKey('by')) 'author ${raw(a['by'])}',
        ];
        return 'Write the review ${raw(a['text'])}${sent.isEmpty ? '' : ' (Noted sets the time and the author; sent ${sent.join(', ')} not used)'}';
      case 'propose':
        return 'A proposal inside a proposal: ${_plain(a)}';
    }
    return 'Unknown change: ${_plain(a)}';
  }
}

String _done(Object? v) => v == true
    ? 'counts as done'
    : v == false
    ? 'does not count as done'
    : 'done ${_plain(v)}';

/// The state of a proposal in the words the Review panel and Binder settings
/// both use. [outOfDate] is [trackerOutOfDateReason], when the box is at hand.
String trackerStateWords(TrackerProposalState s, {String? outOfDate}) => switch (s.status) {
  TrackerProposalStatus.pending => 'Waiting for your decision',
  TrackerProposalStatus.outOfDate => 'Out of date: ${outOfDate ?? 'the box has changed since'}',
  TrackerProposalStatus.gone => 'The box is gone',
  TrackerProposalStatus.waiting => 'Waiting for the page',
  TrackerProposalStatus.applied => 'Applied',
  TrackerProposalStatus.rejected => 'Rejected',
};

/// Why [p] no longer fits [box], in plain words and without ids or op names:
/// the first guard (`expect`) of its ops that the box no longer meets, as
/// `"Make the list" has moved: it is in "Triage", not in "Inbox"` or
/// `"Fix crash": Priority is P1 now, not P2`; an item an op changes that is
/// gone from the box; else "the box has changed since".
String trackerOutOfDateReason(TrackerProposal p, FlowData box) {
  trackerWordsRunsForTest++;
  final marks = _Marks(box);
  final ever = _Ever(box, const []);
  var state = box;
  for (final o in p.ops ?? const <Object?>[]) {
    if (o is! Map) break;
    final a = {for (final e in o.entries) '${e.key}': e.value};
    final reason = _Words(state, marks, ever).misfit(a);
    if (reason != null) return reason;
    final (next, _) = _advance(state, a); // the ops are followed in order
    if (next == null) break;
    state = next;
  }
  return 'the box has changed since';
}
