// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../link_filter.dart';
import 'flow_data.dart';
import 'flow_proposals.dart';
import 'flow_rollup.dart';
import 'flow_tracker.dart';
import 'flow_tree.dart';

export '../link_filter.dart' show filterMarkdownLinks;

/// Whether the depends link from [a] to [b] is violated: with
/// `x = a.end ?? a.start` and `y = b.start ?? b.end`, no check when either is
/// missing; a bar [a] (both dates) is violated when `y <= x`; a milestone [a]
/// (one date) when `y < x`, so [b] may start on the milestone's day.
bool flowLinkViolated(FlowItem a, FlowItem b) {
  final aStart = a.startDay, aEnd = a.endDay;
  final x = aEnd ?? aStart;
  final y = b.startDay ?? b.endDay;
  if (x == null || y == null) return false;
  final bar = aStart != null && aEnd != null;
  return bar ? y <= x : y < x;
}

/// The depends links of [data] that are violated, by link id.
Set<String> flowViolatedLinks(FlowData data) {
  final out = <String>{};
  for (final l in data.links) {
    if (l.shownKind != FlowLinkKind.depends) continue;
    final a = data.itemsById[l.from];
    final b = data.itemsById[l.to];
    if (a != null && b != null && flowLinkViolated(a, b)) out.add(l.id);
  }
  return out;
}

/// How many items have each status, by status id, in status order. An item
/// whose status is unknown counts as the first status.
Map<String, int> flowStatusCounts(FlowData data) {
  final counts = <String, int>{for (final s in data.statuses) s.id: 0};
  for (final i in data.items) {
    final s = data.statusOf(i);
    if (s != null) counts[s.id] = counts[s.id]! + 1;
  }
  return counts;
}

/// The summary line: "12 items: 5 done, 4 in progress, 1 blocked, 2 not
/// started". Done statuses first, then the others in status order; statuses
/// no item has are left out.
String flowSummaryLine(FlowData data) {
  final n = data.items.length;
  final head = '$n ${n == 1 ? 'item' : 'items'}';
  final counts = flowStatusCounts(data);
  final ordered = [
    for (final s in data.statuses)
      if (s.done) s,
    for (final s in data.statuses)
      if (!s.done) s,
  ];
  final parts = [
    for (final s in ordered)
      if (counts[s.id]! > 0) '${counts[s.id]} ${s.label.toLowerCase()}',
  ];
  return parts.isEmpty ? head : '$head: ${parts.join(', ')}';
}

/// [text] on one line: each line break written as `⏎`.
String flowOneLine(String text) => text.replaceAll('\r\n', '⏎').replaceAll('\n', '⏎').replaceAll('\r', '⏎');

String _json(Object? v) => jsonEncode(v);

String _unknown(FlowRecord r) => [
  for (final e in r.unknownFields) ' · ${e.key}: ${flowOneLine(_json(e.value))}',
].join();

/// The text of the link kind, as read after the arrow.
String _kindText(FlowLink l) => switch (l.linkKind) {
  FlowLinkKind.depends => 'depends on',
  FlowLinkKind.leads => 'leads to',
  FlowLinkKind.reports => 'reports to',
  FlowLinkKind.label => 'label',
  final k => k ?? 'no kind',
};

/// The line of [item] (without indentation): status, title, owner, dates,
/// progress and lane, each shown only when set.
String flowItemLine(FlowData data, FlowItem item) {
  final status = data.statusesById[item.status];
  final b = StringBuffer('[${status?.label ?? item.status ?? data.statusOf(item)?.label ?? ''}] ');
  b.write(flowOneLine(item.title));
  if (item.type != null) b.write(' · ${item.type}');
  if (item.priority != null) b.write(' · ${item.priority}');
  if (item.owner != null) b.write(' · owner ${flowOneLine(item.owner!)}');
  final s = item.start, e = item.end;
  if (s != null || e != null) {
    b.write(' · ');
    if (s != null && e != null) {
      b.write('${flowOneLine(s)} → ${flowOneLine(e)}');
      if (item.datesReversed) b.write(' (dates reversed)');
    } else {
      b.write('milestone ${flowOneLine((s ?? e)!)}');
    }
  }
  final p = item.fields['progress'];
  if (p != null) b.write(' · ${p is int ? '$p%' : 'progress ${_json(p)}'}');
  final g = item.group;
  if (g != null) {
    final group = data.groupsById[g];
    b.write(group != null ? ' · lane ${flowOneLine(group.name)}' : ' · lane $g (missing)');
  }
  final parent = item.parent;
  if (parent != null && !data.itemsById.containsKey(parent)) b.write(' · parent $parent (missing)');
  return b.toString();
}

/// The `Roadmap:` lines of the snapshot, or null when no top-level item has
/// children: one line per phase of [flowRollup], "- Steward: 4 of 7 done ·
/// current".
List<String>? flowRoadmapLines(FlowData data) {
  final phases = flowRollup(data);
  if (!phases.any((p) => p.rows.isNotEmpty)) return null;
  return [
    for (final p in phases)
      '- ${flowOneLine(p.item.title)}: ${p.doneText}'
          '${p.state == FlowPhaseState.done ? ' · done' : p.current ? ' · current' : ''}',
  ];
}

/// The full-fidelity text snapshot (0035): every field that can make a merge
/// conflict appears, so two different versions always show two different
/// texts. Presentation fields (`pos`, `order`, `color` of items, `shape`,
/// `view`, `zoom`) are left out. Line breaks inside a field are written as
/// `⏎`.
///
/// In order: the summary line; `Roadmap:` when a top-level item has
/// children ([flowRoadmapLines], derived from the items below); `Statuses:`; `Lanes:`; the items through
/// [flowTree], lane by lane, each followed by its notes and unknown keys as
/// indented lines; `Links:`; then any unknown top-level keys except
/// `settings` (the host's, never shown). Each content
/// character appears once, plus bounded framing per item and per link.
String flowSnapshot(FlowData data) => _snapshot(data);

// [flowSnapshot], with [sentences] the links of a known kind as an AI reads
// them (`B depends on A`). What is saved and exported keeps the arrows.
String _snapshot(FlowData data, {bool sentences = false}) {
  final b = StringBuffer(flowSummaryLine(data));
  final roadmap = flowRoadmapLines(data);
  if (roadmap != null) b.write('\nRoadmap:\n${roadmap.join('\n')}');
  if (data.statuses.isNotEmpty) {
    b.write('\nStatuses: ');
    b.write([
      for (final s in data.statuses)
        [
          flowOneLine(s.label),
          if (s.fields['color'] != null) ' (${flowOneLine('${s.fields['color']}')})',
          if (s.fields['done'] != null) s.done ? ' (done)' : ' (done: ${_json(s.fields['done'])})',
          _unknown(s),
        ].join(),
    ].join(', '));
  }
  if (data.groups.isNotEmpty) {
    b.write('\nLanes: ');
    b.write([for (final g in data.groups) '${flowOneLine(g.name)}${_unknown(g)}'].join(', '));
  }
  final lanes = flowTree(data);
  for (final lane in lanes) {
    if (lanes.length > 1 || lane.group != null) {
      b.write('\n${lane.group == null ? 'No lane' : 'Lane ${flowOneLine(lane.group!.name)}'}:');
    }
    for (final row in lane.rows) {
      final indent = '  ' * row.depth;
      b.write('\n$indent- ${flowItemLine(data, row.item)}');
      if (row.loop) b.write(' · loop');
      final notes = row.item.fields['notes'];
      if (notes != null) b.write('\n$indent  ${notes is String ? flowOneLine(notes) : _json(notes)}');
      for (final e in row.item.unknownFields) {
        b.write('\n$indent  ${e.key}: ${flowOneLine(_json(e.value))}');
      }
      // The tracker's fields (a Type or Priority this build doesn't know too).
      for (final k in const ['kind', 'state', 'exit', 'exitConfirmed', 'cap', 'suggestedPhase', 'brief']) {
        final v = row.item.fields[k];
        if (v != null) b.write('\n$indent  $k: ${flowOneLine(_json(v))}');
      }
      for (final k in const ['type', 'priority']) {
        final v = row.item.fields[k];
        if (v != null && (k == 'type' ? row.item.type : row.item.priority) == null) {
          b.write('\n$indent  $k: ${flowOneLine(_json(v))}');
        }
      }
      // A known field holding a value of the wrong type still shows.
      for (final k in const ['title', 'status', 'owner', 'start', 'end', 'parent', 'group']) {
        final v = row.item.fields[k];
        if (v != null && v is! String) b.write('\n$indent  $k: ${_json(v)}');
      }
    }
  }
  if (data.links.isNotEmpty) {
    final violated = flowViolatedLinks(data);
    // A link names its items by title, cut to 24 characters so the snapshot
    // stays bounded; a cut title two items share gets the item's place in
    // the tree (#n), so a change of either end always shows.
    final place = <String, int>{};
    for (final lane in lanes) {
      for (final row in lane.rows) {
        place[row.item.id] = place.length + 1;
      }
    }
    String short(FlowItem i) {
      final t = flowOneLine(i.title);
      return t.length <= 24 ? t : '${t.substring(0, 24)}…';
    }

    final shown = <String, int>{};
    for (final i in data.items) {
      shown.update(short(i), (n) => n + 1, ifAbsent: () => 1);
    }
    b.write('\nLinks:');
    for (final l in data.links) {
      String end(String? id) {
        final i = data.itemsById[id];
        if (i == null) return '${id ?? '?'} (missing)';
        final t = short(i);
        return shown[t]! > 1 ? '$t #${place[i.id]}' : t;
      }

      final from = end(l.from), to = end(l.to);
      final sentence = !sentences
          ? null
          : switch (l.linkKind) {
              FlowLinkKind.depends => '$to depends on $from',
              // A reports link goes from the subordinate to the manager.
              FlowLinkKind.leads || FlowLinkKind.reports => '$from ${_kindText(l)} $to',
              _ => null,
            };
      b.write('\n- ${sentence ?? '$from → $to (${flowOneLine(_kindText(l))})'}');
      if (l.label != null) b.write(' · ${flowOneLine(l.label!)}');
      if (violated.contains(l.id)) b.write(' · violated');
      b.write(_unknown(l));
    }
  }
  if (data.top.containsKey('layout') || data.top.containsKey('direction')) b.write('\n${flowLayoutLine(data)}');
  for (final e in data.top.entries) {
    if (e.key == 'view' || e.key == 'zoom' || e.key == 'layout' || e.key == 'direction' || e.key == flowSettingsKey) continue;
    b.write('\n${e.key}: ${flowOneLine(_json(e.value))}');
  }
  return b.toString();
}

/// "Layout: auto · direction: auto": how the Flowchart is placed. Noted places
/// an Auto box; a steward sends no positions to it.
String flowLayoutLine(FlowData data) => 'Layout: ${data.layoutMode.value} · direction: ${data.direction.value}';

final RegExp _bareNoted = RegExp(r'noted:[^\s)\]]+');
final RegExp _bareNotedAnyCase = RegExp(r'noted:[^\s)\]]+', caseSensitive: false);

/// [text] with each link passed through [linkTarget]: a markdown link whose
/// target is refused keeps only its text, and a bare refused `noted:` address
/// is cut, with [anyCase] also one whose scheme isn't in lower case. Null
/// [linkTarget] keeps every link.
String _filterLinks(String text, String? Function(String href)? linkTarget, bool anyCase) {
  if (linkTarget == null) return text;
  return filterMarkdownLinks(text, linkTarget)
      .replaceAllMapped(anyCase ? _bareNotedAnyCase : _bareNoted, (m) => linkTarget(m.group(0)!) ?? '');
}

/// [data] with the links in the texts an AI reads filtered: notes, an exit line and
/// a brief of each item, and the tracker's review. [linkTarget] and [anyCase] are as
/// for [flowAiText].
FlowData flowWithLinks(FlowData data, String? Function(String href) linkTarget, {bool anyCase = false}) {
  String f(String s) => _filterLinks(s, linkTarget, anyCase);
  Object? filtered(Object? v) => v is String
      ? f(v)
      : v is Map
      ? {for (final e in v.entries) e.key: filtered(e.value)}
      : v;
  final shown = data.withRecords(FlowKind.item, [
    for (final i in data.items)
      // Notes, an exit line and a brief carry text a hidden page's link could be in.
      i.withFields({
        if (i.notes != null) 'notes': f(i.notes!),
        if (i.fields['exit'] is String) 'exit': f(i.fields['exit']! as String),
        if (i.fields['brief'] is Map) 'brief': filtered(i.fields['brief']),
      }),
  ]);
  final review = shown.top[flowReviewKey];
  if (review is! Map || review['text'] is! String) return shown;
  return shown.withTop({flowReviewKey: {...review, 'text': f(review['text']! as String)}});
}

/// What an AI reads of a flow box: the snapshot, with its links as sentences,
/// then the canonical data in a fenced `json` block, both without `settings`.
/// The fence is one backtick longer than the longest run
/// of backticks in the data, and at least three. Links in notes go through
/// [linkTarget] in both parts (the MCP server's filter; none in the app). With
/// [anyCase] a bare address goes through it whatever the case of its scheme, as
/// `parseNotedLink` reads it (a remote connection's reads).
///
/// A tracker adds, between the snapshot and the data, [flowTrackerText]: its
/// structure, [proposals] with their derived state, and the checks.
String flowAiText(
  FlowData data, {
  String? Function(String href)? linkTarget,
  bool anyCase = false,
  List<TrackerProposalView> proposals = const [],
}) {
  var shown = data.top.containsKey(flowSettingsKey) ? data.withTop(const {flowSettingsKey: null}) : data;
  if (linkTarget != null) shown = flowWithLinks(shown, linkTarget, anyCase: anyCase);
  final json = const JsonEncoder.withIndent('  ').convert(shown.toJson());
  var longest = 0;
  for (final m in RegExp('`+').allMatches(json)) {
    if (m.group(0)!.length > longest) longest = m.group(0)!.length;
  }
  final fence = '`' * (longest + 1 < 3 ? 3 : longest + 1);
  var snapshot = _snapshot(shown, sentences: true);
  // Always says how the Flowchart is placed, even for a box with no stored key.
  if (!shown.top.containsKey('layout') && !shown.top.containsKey('direction')) snapshot += '\n${flowLayoutLine(shown)}';
  // Whether an exit line is confirmed is worked out from the saved data: the
  // text shown may be filtered, and its hash then differs.
  final confirmed = {for (final p in data.phases) if (p.exitConfirmed) p.id};
  final tracker = flowTrackerText(shown, proposals: proposals, linkTarget: linkTarget, anyCase: anyCase, confirmedPhases: confirmed);
  return '$snapshot\n\n${tracker == null ? '' : '$tracker\n\n'}${fence}json\n$json\n$fence';
}

// How many phases, briefs and checks, and proposals, the tracker section lists.
const int _textRows = 30;
const int _textProposals = 20;

String _cut(String s, int n) => s.length <= n ? s : '${s.substring(0, n)}…';

/// The tracker section of the AI text, or null for a box that is not a
/// tracker: sections and phases (state, open items against the cap, exit line
/// and whether it is confirmed, dates), the [proposals] (open ones and those
/// decided lately, each with its derived state and the changes it holds, as
/// plain text) and the checks. [confirmedPhases], when given, are the phases
/// whose exit line is confirmed in the saved data (the default is read from [data]).
String? flowTrackerText(
  FlowData data, {
  List<TrackerProposalView> proposals = const [],
  String? Function(String href)? linkTarget,
  bool anyCase = false,
  Set<String>? confirmedPhases,
}) {
  String one(String s) => flowOneLine(_filterLinks(s, linkTarget, anyCase));
  void writeProposals(StringBuffer b) {
    b.write('\nProposals (${proposals.length}):');
    for (final v in proposals.take(_textProposals)) {
      final p = v.proposal;
      final why = v.state.why == null ? '' : ': ${one(v.state.why!)}';
      b.write('\n- ${p.id} · ${v.state.status.word}$why · by ${_cut(one(p.by?.label ?? ''), 80)} · ${_cut(one(p.reason ?? ''), 300)}');
      for (final line in describeTrackerOps(p.ops ?? const [], box: data, capped: true, maxLines: 8)) {
        b.write('\n    - ${one(line)}');
      }
    }
    if (proposals.length > _textProposals) b.write('\nand ${proposals.length - _textProposals} more proposals');
  }

  if (!data.isTracker) {
    // An ordinary box has a section only for proposals (the first may make it a tracker).
    if (proposals.isEmpty) return null;
    final b = StringBuffer();
    writeProposals(b);
    return b.toString().substring(1);
  }
  final b = StringBuffer('Tracker (v${data.trackerVersion ?? '?'}):');
  for (final s in [...data.itemsOfKind(FlowItemKind.inbox), ...data.itemsOfKind(FlowItemKind.triage)]) {
    final n = data.itemsUnder(s.id).where((i) => !i.isBrief).length;
    b.write('\n- ${s.trackerKind == FlowItemKind.inbox ? 'Inbox' : 'Triage'} "${flowOneLine(s.title)}": $n ${n == 1 ? 'item' : 'items'}');
  }
  for (final p in data.phases.take(_textRows)) {
    final open = data.itemsUnder(p.id).where((i) => !i.isBrief && !data.isClosed(i)).length;
    b.write('\n- Phase "${flowOneLine(p.title)}" · ${p.trackerState ?? 'no state'} · $open open of cap ${p.cap}');
    b.write(p.exit.isEmpty ? ' · no exit line' : ' · exit "${flowOneLine(p.exit)}" (${(confirmedPhases?.contains(p.id) ?? p.exitConfirmed) ? 'confirmed' : 'not confirmed'})');
    if (p.start != null || p.end != null) b.write(' · ${p.start ?? '?'} → ${p.end ?? '?'}');
  }
  if (data.phases.length > _textRows) b.write('\nand ${data.phases.length - _textRows} more phases');
  final briefs = [for (final i in data.items) if (i.isBrief) i];
  for (final i in briefs.take(_textRows)) {
    b.write('\n- Brief "${one(i.title)}" · decision ${i.briefDecision}');
  }
  if (briefs.length > _textRows) b.write('\nand ${briefs.length - _textRows} more briefs');
  final review = data.trackerReview;
  if (review != null) b.write('\nLast review (${review.at}, ${one(review.by)}): ${_cut(one(review.text), 500)}');
  if (proposals.isNotEmpty) writeProposals(b);
  final checks = flowTrackerChecks(data);
  if (checks.isNotEmpty) {
    b.write('\nChecks (${checks.length}):');
    for (final c in checks.take(_textRows)) {
      b.write('\n- ${_cut(flowOneLine(c.message), 300)}');
    }
    if (checks.length > _textRows) b.write('\nand ${checks.length - _textRows} more checks');
  }
  return b.toString();
}
