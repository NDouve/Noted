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

/// One sentence for each op of [ops] (the ops of a proposal), against [box].
/// The ops are followed as approval runs them: before an op is worded, the
/// names are taken from the box as the ops before it leave it, each applied by
/// the core's own [applyFlowOps]. Once an op doesn't apply, the ones after it
/// are shown as raw text, since what they name is no longer known.
List<String> trackerOpSentences(List<Object?> ops, FlowData box) {
  final out = <String>[];
  FlowData? state = box;
  for (final o in ops) {
    if (o is! Map) {
      out.add('Not a change: ${_plain(o)}');
      state = null;
      continue;
    }
    final a = {for (final e in o.entries) '${e.key}': e.value};
    if (state == null) {
      out.add('Not checked against the box (an earlier change does not apply): ${_plain(a)}');
      continue;
    }
    try {
      out.add(_Words(state).one(a));
    } on Object {
      out.add('Unreadable change: ${_plain(a)}');
    }
    state = _advance(state, a);
  }
  return out;
}

// [state] after the op [a], applied by the core as approval applies it (a
// `writeReview` stamped); null when it doesn't apply.
FlowData? _advance(FlowData state, Map<String, Object?> a) {
  try {
    var op = FlowWireOp.fromJson(a);
    if (op.op == 'writeReview') {
      op = FlowWireOp('writeReview', {'text': op.args['text'], 'at': 0, 'by': ''});
    }
    final r = applyFlowOps(state, [op]);
    return r is FlowOpsApplied ? r.data : null;
  } on Object {
    return null;
  }
}

/// The words for the ids of one state of the box (the box as the ops before
/// the one being worded leave it).
final class _Words {
  _Words(this.d);

  final FlowData d;

  String titleOf(String id) => d.itemsById[id]?.title ?? '';

  // The shown form of each item's title, built when a twin is looked for.
  late final Map<String, List<String>> _byShown = () {
    final m = <String, List<String>>{};
    for (final i in d.items) {
      (m[trackerQuoted(i.title)] ??= []).add(i.id);
    }
    return m;
  }();

  // The item [id] as it is shown; with another item of the same displayed title,
  // where it is, and its id when its parent looks the same too.
  String item(Object? id) {
    if (id is! String) return _plain(id);
    final i = d.itemsById[id];
    if (i == null) return 'item ${trackerQuoted(id)}';
    final base = trackerQuoted(i.title);
    final same = _byShown[base] ?? const <String>[];
    if (same.length < 2) return base;
    String underOf(String o) {
      final p = d.itemsById[o]?.parent;
      final pi = p == null ? null : d.itemsById[p];
      return pi == null ? 'top level' : 'under ${trackerQuoted(pi.title)}';
    }

    final under = underOf(id);
    final twins = same.where((o) => underOf(o) == under).length;
    return '$base (${twins > 1 ? '$under, id ${trackerQuoted(id)}' : under})';
  }

  // A status as it is shown; with another status of the same displayed name,
  // whether it counts as done, and its id when that is equal too.
  String status(Object? id) {
    if (id is! String) return _plain(id);
    final s = d.statusesById[id];
    if (s == null) return 'status ${trackerQuoted(id)}';
    final base = trackerQuoted(s.label);
    final same = [
      for (final o in d.statuses)
        if (trackerQuoted(o.label) == base) o,
    ];
    if (same.length < 2) return base;
    final kind = s.done ? 'counts as done' : 'does not count as done';
    final alike = same.where((o) => o.done == s.done).length;
    return '$base ($kind${alike > 1 ? ', id ${trackerQuoted(id)}' : ''})';
  }

  // A lane as it is shown; with another lane of the same displayed name, its
  // place (the lanes' places differ).
  String lane(Object? id) {
    if (id is! String) return _plain(id);
    final g = d.groupsById[id];
    if (g == null) return 'lane ${trackerQuoted(id)}';
    final base = trackerQuoted(g.name);
    final same = [
      for (final o in d.groups)
        if (trackerQuoted(o.name) == base) o,
    ];
    if (same.length < 2) return base;
    return '$base (lane ${d.groups.indexOf(g) + 1} of ${d.groups.length})';
  }

  // A link by the items it joins.
  String link(Object? id) {
    if (id is! String) return _plain(id);
    final l = d.links.where((x) => x.id == id).firstOrNull;
    return l == null ? 'link ${trackerQuoted(id)}' : '${item(l.from)} → ${item(l.to)}';
  }

  // The id a steward gave what an op adds: shown only when another of the same
  // kind reads the same ([twin]), where it is the last way to tell them apart,
  // or when it is no text (shown raw).
  String _idIf(Object? id, bool twin) => id == null || (id is String && !twin) ? '' : ' (id ${raw(id)})';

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
            ? 'Add ${trackerQuoted(title)}'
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
            '$head$where$after${parts.isEmpty && noStatus.isEmpty ? '' : ': ${[...parts, ...noStatus].join(', ')}'}${_idIf(id, title is String && (_byShown[trackerQuoted(title)]?.isNotEmpty ?? false))}';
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
            'Link ${item(a['from'])} → ${item(a['to'])} ($kindWords)${label == null ? '' : ', labelled ${raw(label)}'}${_idIf(id, d.links.any((l) => l.from == a['from'] && l.to == a['to']))}';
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
            'Add ${label is String ? 'the status ${trackerQuoted(label)}' : 'a status'}${parts.isEmpty ? '' : ': ${parts.join(', ')}'}${_idIf(id, label is String && d.statuses.any((s) => trackerQuoted(s.label) == trackerQuoted(label)))}';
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
            'Add ${name is String ? 'the lane ${trackerQuoted(name)}' : 'a lane'}${a.containsKey('after') ? ', ${a['after'] == null ? 'first' : 'after ${lane(a['after'])}'}' : ''}${_idIf(id, name is String && d.groups.any((g) => trackerQuoted(g.name) == trackerQuoted(name)))}';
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
        return 'Make this box a tracker: adds an Inbox, a Triage and a Cut status where missing';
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
  var state = box;
  for (final o in p.ops ?? const <Object?>[]) {
    if (o is! Map) break;
    final a = {for (final e in o.entries) '${e.key}': e.value};
    final reason = _Words(state).misfit(a);
    if (reason != null) return reason;
    final next = _advance(state, a); // the ops are followed in order
    if (next == null) break;
    state = next;
  }
  return 'the box has changed since';
}
