// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../ai/ai_code_format.dart' show aiKeyHash;
import 'steward_rules.dart';

// The steward's inbox box (0239): tagged entries, each made by one code or by
// the user for one code.
//
// ```
// {"entries":[{"id","text","type","commitment","by":{...},"to"?,"reason",
//              "source","created","status","filed"?:{"page","box"?}}]}
// ```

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
      out.add({...first.json, 'status': status.json['status'], if (status.json['filed'] != null) 'filed': status.json['filed']});
      final splitId = '$id-${aiKeyHash(second.text).substring(0, 8)}';
      if (!ids.contains(splitId)) out.add({...second.json, 'id': splitId});
      continue;
    }
    // One side's text (the one that changed it), the furthest status.
    final text = be != null && me.text == be.text ? te : me;
    out.add({
      ...text.json,
      'status': status.json['status'],
      if (status.json['filed'] != null) 'filed': status.json['filed'],
    });
  }
  return StewardInboxData({...mine.json, 'entries': out});
}

/// The inbox box's text snapshot: one line per open entry, its type and
/// text (the codec and the MCP server write the same).
String stewardInboxSnapshot(StewardInboxData data) => [
  for (final e in data.entries)
    if (e.status == 'open') '[${e.type}] ${e.text}',
].join('\n');
