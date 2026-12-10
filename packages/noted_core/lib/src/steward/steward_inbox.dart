// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../ai/ai_code_format.dart' show aiKeyHash;
import '../format/note_markdown_import.dart' show markdownToNoteBlocks;
import 'steward_rules.dart';

// The steward's inbox box (0239): tagged entries, each made by one code or by
// the user for one code.
//
// ```
// {"entries":[{"id","text","type","commitment","by":{...},"to"?,"reason",
//              "source","created","status","filed"?:{"page","box"?},
//              "filing"?:{"page","box"},"route"?:{"page","box"?},
//              "deferUntil"?,"outcome"?}]}
// ```
//
// `filing`, `route`, `deferUntil` and `outcome` are set from Binder settings
// (curator stage 1); an older build keeps them on entries it doesn't rewrite.

/// The data version of the inbox box this build reads and writes.
const int stewardInboxVersion = 1;

/// The most the open entries of an inbox may hold, encoded (N13).
const int stewardInboxMaxBytes = 2 * 1024 * 1024;

/// The longest text of one entry.
const int stewardEntryMaxChars = 20000;

/// What the steward is told when the inbox is over [stewardInboxMaxBytes].
const String stewardInboxFullText = 'The inbox is full: file or dismiss entries in Noted.';

/// The entry types this build names. Other values are kept as written.
const List<String> stewardEntryTypes = [
  'decision',
  'roadmap',
  'theorycraft',
  'question',
  'run_log',
  'finding',
  'reference',
  'delete_request',
];

/// The commitment levels this build names.
const List<String> stewardCommitments = ['decided', 'planned', 'considering', 'none'];

Map<String, Object?> _map(Object? v) => v is Map ? {for (final e in v.entries) '${e.key}': e.value} : <String, Object?>{};

/// One inbox entry.
final class StewardEntry {
  const StewardEntry(this.json);

  final Map<String, Object?> json;

  String get id => '${json['id']}';
  String get text => json['text'] is String ? json['text']! as String : '';
  String get type => json['type'] is String ? json['type']! as String : '';
  String get status => json['status'] is String ? json['status']! as String : 'open';

  /// The code that made the entry (`by.kind` is `steward`), or null.
  String? get byCode {
    final by = json['by'];
    return by is Map && by['kind'] == 'steward' && by['code'] is String ? by['code']! as String : null;
  }

  /// The code a user entry is for, or null.
  String? get to => json['to'] is String ? json['to']! as String : null;

  /// Whether [code]'s steward sees and may update this entry (B9).
  bool isFor(String code) => byCode == code || to == code;

  /// Where it was filed: `{page, box?}`, or null.
  ({String page, String? box})? get filed {
    final f = json['filed'];
    if (f is! Map || f['page'] is! String) return null;
    return (page: f['page']! as String, box: f['box'] is String ? f['box']! as String : null);
  }

  /// The target a File in progress finishes into: `{page, box}`, or null.
  ({String page, String box})? get filing {
    final f = json['filing'];
    if (f is! Map || f['page'] is! String || f['box'] is! String) return null;
    return (page: f['page']! as String, box: f['box']! as String);
  }

  /// Where the user routed the entry: `{page, box?}`, or null.
  ({String page, String? box})? get route {
    final r = json['route'];
    if (r is! Map || r['page'] is! String) return null;
    return (page: r['page']! as String, box: r['box'] is String ? r['box']! as String : null);
  }

  /// Until when the entry is hidden from the badge, or null.
  DateTime? get deferUntil => json['deferUntil'] is String ? DateTime.tryParse(json['deferUntil']! as String)?.toUtc() : null;

  /// How a dismissed entry ended (`handled`), or null.
  String? get outcome => json['outcome'] is String ? json['outcome']! as String : null;

  /// Open and not deferred past [now]: what the badge counts.
  bool isOpenAt(DateTime now) {
    if (status != 'open') return false;
    final until = deferUntil;
    return until == null || !until.isAfter(now.toUtc());
  }

  /// The entry's title: its first heading, else its first non-empty line.
  String get title {
    final lines = text.split(RegExp(r'\r?\n')).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    for (final l in lines) {
      final h = RegExp(r'^#{1,6}\s+(.*)$').firstMatch(l);
      if (h != null && h.group(1)!.trim().isNotEmpty) return h.group(1)!.trim();
    }
    return lines.isEmpty ? '' : lines.first;
  }

  /// A new entry made by the steward of [code].
  static Map<String, Object?> bySteward({
    required String id,
    required String code,
    required String label,
    required String text,
    required String type,
    required String commitment,
    required String reason,
    required String source,
    required DateTime created,
  }) => {
    'id': id,
    'text': text,
    'type': type,
    'commitment': commitment,
    'by': {'kind': 'steward', 'code': code, 'label': label},
    'reason': reason,
    'source': source,
    'created': created.toUtc().toIso8601String(),
    'status': 'open',
  };
}

int _rank(Object? status) => switch (status) {
  'filed' => 2,
  'dismissed' => 1,
  _ => 0,
};

/// The inbox box's data.
final class StewardInboxData {
  const StewardInboxData(this.json);

  factory StewardInboxData.empty() => const StewardInboxData({'entries': <Object?>[]});

  /// Reads stored data; throws a [FormatException] if it isn't an object
  /// with an entries list.
  factory StewardInboxData.decode(Object? json) {
    if (json is! Map || json['entries'] is! List) throw const FormatException('not a steward inbox');
    return StewardInboxData(_map(json));
  }

  final Map<String, Object?> json;

  List<StewardEntry> get entries => [
    for (final e in json['entries']! as List)
      if (e is Map && e['id'] != null) StewardEntry(_map(e)),
  ];

  StewardEntry? findEntry(String id) {
    for (final e in entries) {
      if (e.id == id) return e;
    }
    return null;
  }

  /// The entries [code]'s steward sees (B9), optionally only those with
  /// [status].
  List<StewardEntry> entriesFor(String code, {String? status}) => [
    for (final e in entries)
      if (e.isFor(code) && (status == null || e.status == status)) e,
  ];

  /// The data with [entry] added at the end, or replacing the one with its id.
  StewardInboxData withEntry(Map<String, Object?> entry) => StewardInboxData({
    ...json,
    'entries': [
      for (final e in json['entries']! as List)
        if (!(e is Map && '${e['id']}' == '${entry['id']}')) e,
      entry,
    ],
  });

  /// The data with entry [id] set to [status] (`filed` with [filed], or
  /// `dismissed`). Status only moves forward: `filed` > `dismissed` > `open`.
  StewardInboxData withStatus(String id, String status, {({String page, String? box})? filed}) {
    final list = [
      for (final e in json['entries']! as List)
        if (e is Map && '${e['id']}' == id && _rank(status) >= _rank(e['status']))
          {
            ..._map(e),
            'status': status,
            if (filed != null) 'filed': {'page': filed.page, 'box': ?filed.box},
          }
        else
          e,
    ];
    return StewardInboxData({...json, 'entries': list});
  }

  StewardInboxData _change(String id, Map<String, Object?> Function(Map<String, Object?> e) change) => StewardInboxData({
    ...json,
    'entries': [
      for (final e in json['entries']! as List)
        if (e is Map && '${e['id']}' == id) change(_map(e)) else e,
    ],
  });

  /// File step (i): entry [id] will be filed into box [box] on page [page].
  StewardInboxData withFiling(String id, String page, String box) => _change(id, (e) => {
    ...e,
    'filing': {'page': page, 'box': box},
  });

  /// Entry [id] without its `filing` (the target is gone; the user picks again).
  StewardInboxData withoutFiling(String id) => _change(id, (e) => {...e}..remove('filing'));

  /// File step (iii): entry [id] filed into [box] on [page]; `filing` goes.
  StewardInboxData finishFiled(String id, String page, String? box) =>
      withStatus(id, 'filed', filed: (page: page, box: box))._change(id, (e) => {...e}..remove('filing'));

  /// Route: entry [id] routed to page [page] (and box [box]); it stays open.
  StewardInboxData withRoute(String id, String page, {String? box}) => _change(id, (e) => {
    ...e,
    'route': {'page': page, 'box': ?box},
  });

  /// Defer: entry [id] hidden from the badge until [until].
  StewardInboxData withDefer(String id, DateTime until) =>
      _change(id, (e) => {...e, 'deferUntil': until.toUtc().toIso8601String()});

  /// Mark handled: entry [id] dismissed, with the outcome `handled`.
  StewardInboxData markHandled(String id) =>
      withStatus(id, 'dismissed')._change(id, (e) => e['status'] == 'dismissed' ? {...e, 'outcome': 'handled'} : e);

  /// The open entries not deferred past [now]: the badge's count.
  int openCountAt(DateTime now) => entries.where((e) => e.isOpenAt(now)).length;

  /// The encoded size of the whole inbox.
  int get encodedBytes => utf8.encode(jsonEncode(json)).length;

  /// The encoded size of the open entries: the steward's backlog, which the
  /// cap ([stewardInboxMaxBytes]) limits when an entry is added. Filed and
  /// dismissed entries keep their history and don't count (a known limit: that
  /// history grows without bound). A status change is never refused for size.
  int get openBytes => utf8.encode(jsonEncode([for (final e in entries) if (e.status == 'open') e.json])).length;
}

/// Merges three versions of an inbox (N2), the same on every machine:
/// entries are unioned by id; a status takes the furthest of the versions
/// (`filed` > `dismissed` > `open`); an entry whose text both sides changed
/// keeps the first side's under its id and the other's under
/// `<id>-<first 8 hex of sha256(its text)>`. Never a conflict.
StewardInboxData mergeStewardInbox(StewardInboxData base, StewardInboxData mine, StewardInboxData theirs) {
  final b = {for (final e in base.entries) e.id: e};
  final m = {for (final e in mine.entries) e.id: e};
  final t = {for (final e in theirs.entries) e.id: e};
  final out = <Map<String, Object?>>[];
  final ids = <String>[];
  for (final id in [...m.keys, ...t.keys, ...b.keys]) {
    if (!ids.contains(id)) ids.add(id);
  }
  // Which version is "first" for a split is decided canonically, so both
  // machines agree whichever is theirs.
  for (final id in ids) {
    final be = b[id], me = m[id], te = t[id];
    if (me == null && te == null) {
      // Gone on both sides would be a delete, which nothing does: keep base.
      if (be != null) out.add(be.json);
      continue;
    }
    if (me == null || te == null) {
      out.add((me ?? te)!.json);
      continue;
    }
    final status = _rank(me.json['status']) >= _rank(te.json['status']) ? me : te;
    final textChangedBoth = be != null && me.text != be.text && te.text != be.text && me.text != te.text;
    final textNewBoth = be == null && me.text != te.text;
    if (textChangedBoth || textNewBoth) {
      final first = stewardCanonicalJson(me.json).compareTo(stewardCanonicalJson(te.json)) <= 0 ? me : te;
      final second = identical(first, me) ? te : me;
      out.add(_withKeys({...first.json, 'status': status.json['status'], if (status.json['filed'] != null) 'filed': status.json['filed']}, be, me, te));
      final splitId = '$id-${aiKeyHash(second.text).substring(0, 8)}';
      if (!ids.contains(splitId)) out.add({...second.json, 'id': splitId});
      continue;
    }
    // One side's text (the one that changed it), the furthest status.
    final text = be != null && me.text == be.text ? te : me;
    out.add(
      _withKeys({
        ...text.json,
        'status': status.json['status'],
        if (status.json['filed'] != null) 'filed': status.json['filed'],
      }, be, me, te),
    );
  }
  return StewardInboxData({...mine.json, 'entries': out});
}

/// The entry keys Binder settings sets, merged per key, three-way.
const List<String> stewardEntryKeys = ['filing', 'route', 'deferUntil', 'outcome'];

const Object _absent = Object();

// [out] with each of [stewardEntryKeys] merged three-way from base [b], mine
// [m] and theirs [t]: the side that changed it wins; both changed it
// differently, the canonically lower value (the same on every machine), and a
// removal against a change removes it. A filed entry keeps no `filing`.
Map<String, Object?> _withKeys(Map<String, Object?> out, StewardEntry? b, StewardEntry? m, StewardEntry? t) {
  Object? get(StewardEntry? e, String k) => e != null && e.json.containsKey(k) ? e.json[k] : _absent;
  for (final k in stewardEntryKeys) {
    final bv = get(b, k), mv = get(m, k), tv = get(t, k);
    Object? v;
    if (stewardJsonEquals(mv, tv)) {
      v = mv;
    } else if (stewardJsonEquals(bv, mv)) {
      v = tv;
    } else if (stewardJsonEquals(bv, tv)) {
      v = mv;
    } else if (identical(mv, _absent) || identical(tv, _absent)) {
      v = _absent;
    } else {
      v = stewardCanonicalJson(mv).compareTo(stewardCanonicalJson(tv)) <= 0 ? mv : tv;
    }
    if (identical(v, _absent)) {
      out.remove(k);
    } else {
      out[k] = v;
    }
  }
  if (out['status'] == 'filed') out.remove('filing');
  return out;
}

/// The block attribute (in a note block's `data`) that marks the first block
/// filed from an inbox entry: `"stewardEntry":"<entry id>"`.
const String stewardEntryAttribute = 'stewardEntry';

/// The note blocks File appends for [entry]: its markdown as note blocks, the
/// first carrying [stewardEntryAttribute].
List<Map<String, Object?>> stewardEntryBlocks(StewardEntry entry) {
  final blocks = markdownToNoteBlocks(entry.text);
  if (blocks.isEmpty) {
    blocks.add({
      'type': 'paragraph',
      'data': {'delta': <Object?>[]},
    });
  }
  final first = blocks.first;
  final data = first['data'] is Map ? Map<String, Object?>.from(first['data']! as Map) : <String, Object?>{};
  data[stewardEntryAttribute] = entry.id;
  blocks[0] = {...first, 'data': data};
  return blocks;
}

/// Whether the note document [document] holds a block marked with entry
/// [entryId], at any depth.
bool noteDocumentHasEntry(Object? document, String entryId) {
  bool walk(Object? node) {
    if (node is! Map) return false;
    final data = node['data'];
    if (data is Map && data[stewardEntryAttribute] == entryId) return true;
    final kids = node['children'];
    if (kids is List) {
      for (final k in kids) {
        if (walk(k)) return true;
      }
    }
    return false;
  }

  return walk(document);
}

/// The inbox box's text snapshot: one line per open entry, its type and
/// text (the codec and the MCP server write the same).
String stewardInboxSnapshot(StewardInboxData data) => [
  for (final e in data.entries)
    if (e.status == 'open') '[${e.type}] ${e.text}',
].join('\n');
