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
    '"${s.replaceAll('\\', r'\\').replaceAll('"', r'\"').replaceAll(RegExp(r'\r\n|[\n\r\v\f\u0085\u2028\u2029]'), '⏎').replaceAll(RegExp(r'[\u202A-\u202E\u2066-\u2069]'), '\uFFFD')}"';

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
/// The ops are followed in order: a title, a parent or an added item counts
/// from its line on.
List<String> trackerOpSentences(List<Object?> ops, FlowData box) =>
    _Words(box).sentences(ops);

final class _Words {
  _Words(FlowData box) {
    for (final i in box.items) {
      items[i.id] = {...i.fields};
    }
    for (final s in box.statuses) {
      statuses[s.id] = s.label;
    }
    for (final g in box.groups) {
      groups[g.id] = g.name;
    }
    for (final l in box.links) {
      links[l.id] = '${l.from} → ${l.to}';
    }
    firstStatus = box.statuses.isEmpty ? null : box.statuses.first.label;
  }

  final Map<String, Map<String, Object?>> items = {};
  final Map<String, String> statuses = {};
  final Map<String, String> groups = {};
  final Map<String, String> links = {};
  String? firstStatus;

  String titleOf(String id) => '${items[id]?['title'] ?? ''}';

  // The item [id] as it is shown; with another item of the same displayed title,
  // where it is, and its id when its parent looks the same too.
  String item(Object? id) {
    if (id is! String) return _plain(id);
    final f = items[id];
    if (f == null) return 'item ${trackerQuoted(id)}';
    final base = trackerQuoted(titleOf(id));
    final same = [
      for (final e in items.keys)
        if (trackerQuoted(titleOf(e)) == base) e,
    ];
    if (same.length < 2) return base;
    String underOf(String o) {
      final p = items[o]?['parent'];
      return p is String && items.containsKey(p)
          ? 'under ${trackerQuoted(titleOf(p))}'
          : 'top level';
    }

    final under = underOf(id);
    final twins = same.where((o) => underOf(o) == under).length;
    return '$base (${twins > 1 ? '$under, id ${trackerQuoted(id)}' : under})';
  }

  String status(Object? id) {
    if (id is! String) return _plain(id);
    final l = statuses[id];
    return l == null ? 'status ${trackerQuoted(id)}' : trackerQuoted(l);
  }

  String lane(Object? id) {
    if (id is! String) return _plain(id);
    final l = groups[id];
    return l == null ? 'lane ${trackerQuoted(id)}' : trackerQuoted(l);
  }

  String link(Object? id) {
    if (id is! String) return _plain(id);
    final l = links[id];
    return l == null ? 'link ${trackerQuoted(id)}' : trackerQuoted(l);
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
      if (!items.containsKey(id)) return 'An item it changes is no longer in the box';
    }
    final expect = a['expect'];
    if (expect == null) return null;
    String field(String id, String k, Object? want) {
      final now = items[id]?[k];
      final name = item(id);
      if (k == 'parent') {
        final there = now is String && items.containsKey(now) ? item(now) : 'the top level';
        final was = want is String && items.containsKey(want) ? item(want) : 'the top level';
        return '$name has moved: it is in $there, not in $was';
      }
      if (k == 'order') return '$name has been moved within its list';
      return '$name: ${itemFieldLabel(k)} is ${itemValue(k, now)} now, not ${itemValue(k, want)}';
    }

    bool differs(Object? x, Object? y) => jsonEncode(x) != jsonEncode(y);
    if (op == 'setStatus') {
      for (final id in ids) {
        final want = expect is Map ? expect[id] : expect;
        if (want != null && differs(items[id]?['status'], want)) {
          return '${item(id)}: Status is ${itemValue('status', items[id]?['status'])} now, not ${itemValue('status', want)}';
        }
      }
      return null;
    }
    if (expect is Map && ids.length == 1) {
      for (final e in expect.entries) {
        final k = '${e.key}';
        if (differs(items[ids.single]?[k], e.value)) return field(ids.single, k, e.value);
      }
    }
    return null;
  }

  List<String> sentences(List<Object?> ops) {
    final out = <String>[];
    for (final o in ops) {
      if (o is! Map) {
        out.add('Not a change: ${_plain(o)}');
        continue;
      }
      try {
        out.add(one({for (final e in o.entries) '${e.key}': e.value}));
      } on Object {
        out.add('Unreadable change: ${_plain(o)}');
      }
    }
    return out;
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
        final noStatus = !a.containsKey('status') && firstStatus != null
            ? ['status ${trackerQuoted(firstStatus!)}, the first']
            : <String>[];
        final text =
            '$head$where$after${parts.isEmpty && noStatus.isEmpty ? '' : ': ${[...parts, ...noStatus].join(', ')}'}${id == null ? '' : ' (id ${raw(id)})'}';
        if (id is String) {
          items[id] = {...a}..remove('op');
          items[id]!.remove('after');
        }
        return text;
      case 'updateItem':
        final id = a['id'];
        final f = a['fields'];
        final parts = <String>[];
        if (f is Map) {
          for (final e in f.entries) {
            final key = '${e.key}';
            final was = items[id]?[key];
            parts.add(
              '${itemFieldLabel(key)} ${items[id] == null ? '' : '${itemValue(key, was)} → '}${itemValue(key, e.value)}',
            );
          }
        } else if (f != null) {
          parts.add('fields ${raw(f)}');
        }
        final text =
            'Change ${item(id)}${parts.isEmpty ? '' : ': ${parts.join(', ')}'}${guard(op, a['expect'])}';
        if (id is String && f is Map && items[id] != null) {
          for (final e in f.entries) {
            if (e.value == null) {
              items[id]!.remove('${e.key}');
            } else {
              items[id]!['${e.key}'] = e.value;
            }
          }
        }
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
        if (id is String && items[id] != null && a.containsKey('parent')) {
          items[id]!['parent'] = a['parent'];
        }
        return text;
      case 'addLink':
        final kind = a['kind'];
        final kindWords = kind is String
            ? (_linkKindWords[kind] ?? raw(kind))
            : (kind == null ? 'depends on' : raw(kind));
        final label = a['label'];
        final id = a['id'];
        final text =
            'Link ${item(a['from'])} → ${item(a['to'])} ($kindWords)${label == null ? '' : ', labelled ${raw(label)}'}${id == null ? '' : ' (id ${raw(id)})'}';
        if (id is String) {
          links[id] = '${titleOfRef(a['from'])} → ${titleOfRef(a['to'])}';
        }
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
            'Add ${label is String ? 'the status ${trackerQuoted(label)}' : 'a status'}${parts.isEmpty ? '' : ': ${parts.join(', ')}'}${id == null ? '' : ' (id ${raw(id)})'}';
        if (id is String && label is String) statuses[id] = label;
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
            'Add ${name is String ? 'the lane ${trackerQuoted(name)}' : 'a lane'}${a.containsKey('after') ? ', ${a['after'] == null ? 'first' : 'after ${lane(a['after'])}'}' : ''}${id == null ? '' : ' (id ${raw(id)})'}';
        if (id is String && name is String) groups[id] = name;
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
        final parts = [
          if (a.containsKey('inbox')) 'Inbox item ${raw(a['inbox'])}',
          if (a.containsKey('triage')) 'Triage item ${raw(a['triage'])}',
          if (a.containsKey('cut')) 'Cut status ${raw(a['cut'])}',
        ];
        return 'Make this box a tracker: adds an Inbox, a Triage and a Cut status where missing${parts.isEmpty ? '' : ' (${parts.join(', ')})'}';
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

  String titleOfRef(Object? id) =>
      id is String && items.containsKey(id) ? titleOf(id) : '$id';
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
  final w = _Words(box);
  for (final o in p.ops ?? const <Object?>[]) {
    if (o is! Map) continue;
    final a = {for (final e in o.entries) '${e.key}': e.value};
    final reason = w.misfit(a);
    if (reason != null) return reason;
    try {
      w.one(a); // the ops are followed in order
    } on Object {
      // Not worded: the next op is judged on what is known.
    }
  }
  return 'the box has changed since';
}
