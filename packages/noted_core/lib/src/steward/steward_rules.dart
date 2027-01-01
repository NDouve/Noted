// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../ai/ai_code.dart';
import '../ai/ai_code_format.dart';
import '../ai/box_settings.dart' show AiLocalRow, StewardLevel, StewardRef;
import '../format/note_markdown.dart' show noteToMarkdown;

// The steward box (0239, 0241): a binder's one steward box holds the user's
// rules for the steward, its Organize codes (the key's hash only) and the
// closed-writes switch. Pure Dart: the app, the steward box module and the
// MCP server share it.
//
// ```
// {"rules":{"document":{...}}, "codes":[{id, label, hash, created, expires?, binder, box}],
//  "revoked":["<id>"], "closedWrites":false}
// ```

/// The type id of the steward box.
const String stewardBoxTypeId = 'noted.steward';

/// The type id of the steward's inbox box.
const String stewardInboxTypeId = 'noted.steward.inbox';

/// The data version of the steward box this build reads and writes.
const int stewardBoxVersion = 1;

/// The role name of an Organize code ([AiCodeRole.organize]).
const String stewardRoleName = 'organize';

Map<String, Object?> _map(Object? v) => v is Map ? {for (final e in v.entries) '${e.key}': e.value} : <String, Object?>{};

List<String> _strings(Object? v) => [
  if (v is List)
    for (final e in v)
      if (e is String) e,
];

DateTime? _time(Object? v) => v is String ? DateTime.tryParse(v)?.toUtc() : null;

/// Deep equality of two JSON values (maps compared by key, not order).
bool stewardJsonEquals(Object? a, Object? b) {
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (!b.containsKey(e.key) || !stewardJsonEquals(e.value, b[e.key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!stewardJsonEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// A canonical JSON text (sorted keys), the same on every machine.
String stewardCanonicalJson(Object? v) {
  Object? sort(Object? x) {
    if (x is Map) {
      final keys = [for (final k in x.keys) '$k']..sort();
      return {for (final k in keys) k: sort(x[k])};
    }
    if (x is List) return [for (final e in x) sort(e)];
    return x;
  }

  return jsonEncode(sort(v));
}

/// One Organize code in the steward box. It grants only in the record whose
/// own id is [box] and in a binder whose `binderId` is [binder] (B5).
final class StewardCode {
  const StewardCode._(this.json);

  final Map<String, Object?> json;

  String get id => json['id']! as String;
  String get label => json['label'] is String ? json['label']! as String : '';
  String get hash => json['hash']! as String;
  String get binder => json['binder']! as String;
  String get box => json['box']! as String;

  static StewardCode? fromJson(Object? json) {
    if (json is! Map) return null;
    final m = _map(json);
    final id = m['id'];
    if (id is! String || !isAiCodeId(id)) return null;
    if (m['hash'] is! String || m['binder'] is! String || m['box'] is! String) return null;
    return StewardCode._(m);
  }

  /// The entry for a new code.
  static Map<String, Object?> entry({
    required String id,
    required String label,
    required String hash,
    required DateTime created,
    DateTime? expires,
    required String binder,
    required String box,
  }) => {
    'id': id,
    'label': label,
    'hash': hash,
    'created': created.toUtc().toIso8601String(),
    if (expires != null) 'expires': expires.toUtc().toIso8601String(),
    'binder': binder,
    'box': box,
  };

  bool boundTo({required String box, required String binder}) => this.box == box && this.binder == binder;

  /// The code as an [AiCode]: an Organize code on its binder, with this
  /// machine's approval and last use from [local].
  AiCode toAiCode({AiLocalRow? local, bool revoked = false}) {
    final created = json['created'];
    final expires = json['expires'];
    return AiCode(
      id: id,
      target: AiCodeTarget.binder(binder),
      roleName: stewardRoleName,
      label: label,
      hash: hash,
      created: _time(created) ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      expires: _time(expires),
      approved: local?.approved,
      lastUsed: local?.lastUsed,
      revoked: revoked ? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true) : null,
      extra: {'stewardBox': box},
      rawTimes: {
        if (created != null && _time(created) == null) 'created': created,
        if (expires != null && _time(expires) == null) 'expires': expires,
      },
    );
  }
}

/// The steward box's data.
final class StewardBoxData {
  const StewardBoxData(this.json);

  /// A new steward box: empty rules, no codes, closed writes off (0241).
  factory StewardBoxData.empty() => const StewardBoxData({
    'rules': {
      'document': {
        'type': 'page',
        'children': [
          {
            'type': 'paragraph',
            'data': {'delta': <Object?>[]},
          },
        ],
      },
    },
    'codes': <Object?>[],
    'revoked': <Object?>[],
    'closedWrites': false,
  });

  /// Reads stored data; throws a [FormatException] if it isn't an object
  /// with a rules document.
  factory StewardBoxData.decode(Object? json) {
    if (json is! Map) throw const FormatException('not a steward box');
    final m = _map(json);
    final rules = m['rules'];
    if (rules is! Map || rules['document'] is! Map) throw const FormatException('the steward box has no rules');
    return StewardBoxData(m);
  }

  final Map<String, Object?> json;

  /// The rules as a note document (`{"document": {...}}`).
  Map<String, Object?> get rules => _map(json['rules']);

  List<StewardCode> get codes => [
    if (json['codes'] is List)
      for (final e in json['codes']! as List) ?StewardCode.fromJson(e),
  ];

  StewardCode? code(String id) {
    for (final c in codes) {
      if (c.id == id) return c;
    }
    return null;
  }

  Set<String> get revoked => _strings(json['revoked']).toSet();

  bool get closedWrites => json['closedWrites'] == true;

  StewardBoxData withRules(Map<String, Object?> rules) => StewardBoxData({...json, 'rules': rules});

  StewardBoxData withCode(Map<String, Object?> entry) => StewardBoxData({
    ...json,
    'codes': [
      if (json['codes'] is List)
        for (final e in json['codes']! as List)
          if (!(e is Map && e['id'] == entry['id'])) e,
      entry,
    ],
  });

  StewardBoxData withRevoked(Iterable<String> ids) {
    final r = _strings(json['revoked']);
    for (final id in ids) {
      if (!r.contains(id)) r.add(id);
    }
    return StewardBoxData({...json, 'revoked': r});
  }

  StewardBoxData withClosedWrites(bool value) => StewardBoxData({...json, 'closedWrites': value});

  /// The copy a template or keep-both keeps: no codes, tombstones kept, closed
  /// writes off.
  StewardBoxData forCopy() => StewardBoxData({...json, 'codes': <Object?>[], 'closedWrites': false});
}

const Object _absent = Object();

Object? _get(Map<String, Object?> m, String k) => m.containsKey(k) ? m[k] : _absent;

Object? _three(Object? b, Object? m, Object? t, Object? Function(Object? m, Object? t) both) {
  if (stewardJsonEquals(m, t)) return m;
  if (stewardJsonEquals(b, m)) return t;
  if (stewardJsonEquals(b, t)) return m;
  return both(m, t);
}

Object? _lower(Object? a, Object? b) => stewardCanonicalJson(a).compareTo(stewardCanonicalJson(b)) <= 0 ? a : b;

// A code entry both sides changed (N8): a removal wins; entries that disagree
// on their binding or key are dropped; else the earlier expiry.
Object? _restrictive(Object? a, Object? b) {
  if (identical(a, _absent) || identical(b, _absent) || a is! Map || b is! Map) return _absent;
  for (final k in const ['box', 'binder', 'hash']) {
    if (a[k] != b[k]) return _absent;
  }
  DateTime? exp(Map<Object?, Object?> m) => m['expires'] is String ? DateTime.tryParse(m['expires']! as String) : null;
  final ea = exp(a), eb = exp(b);
  if (ea != null && (eb == null || ea.isBefore(eb))) return a;
  if (eb != null && (ea == null || eb.isBefore(ea))) return b;
  return _lower(a, b);
}

/// A three-way set of strings: an addition from either side is kept, a
/// removal from either side wins.
List<String> stewardSet3(List<String> b, List<String> m, List<String> t) {
  final removed = {...b.where((x) => !m.contains(x)), ...b.where((x) => !t.contains(x))};
  final out = <String>[];
  for (final x in [...m, ...t]) {
    if (!removed.contains(x) && !out.contains(x)) out.add(x);
  }
  return out;
}

/// Merges three versions of a steward box (N1): codes and tombstones as
/// three-way sets (a revocation from either side wins; tombstones are never
/// dropped); `closedWrites` from the side that changed it, false when both
/// did; the rules through [mergeRules] (a note document merge; null is a
/// conflict, and so is the result); other keys from the side that changed
/// them, a tie broken the same way on every machine. Null: a conflict.
StewardBoxData? mergeStewardBox(
  StewardBoxData base,
  StewardBoxData mine,
  StewardBoxData theirs,
  Map<String, Object?>? Function(Map<String, Object?> base, Map<String, Object?> mine, Map<String, Object?> theirs) mergeRules,
) {
  final b = base.json, m = mine.json, t = theirs.json;
  final rules = mergeRules(base.rules, mine.rules, theirs.rules);
  if (rules == null) return null;
  final out = <String, Object?>{'rules': rules};
  Map<String, Map<String, Object?>> byId(Map<String, Object?> d) => {
    if (d['codes'] is List)
      for (final e in d['codes']! as List)
        if (e is Map && e['id'] is String) e['id']! as String: _map(e),
  };
  final bc = byId(b), mc = byId(m), tc = byId(t);
  out['codes'] = [
    for (final id in stewardSet3(bc.keys.toList(), mc.keys.toList(), tc.keys.toList()))
      _three(bc[id] ?? _absent, mc[id] ?? _absent, tc[id] ?? _absent, _restrictive),
  ].where((e) => !identical(e, _absent)).toList();
  final revoked = <String>[];
  for (final x in [..._strings(m['revoked']), ..._strings(t['revoked']), ..._strings(b['revoked'])]) {
    if (!revoked.contains(x)) revoked.add(x);
  }
  out['revoked'] = revoked;
  out['closedWrites'] = _three(_get(b, 'closedWrites'), _get(m, 'closedWrites'), _get(t, 'closedWrites'), (_, _) => false);
  if (identical(out['closedWrites'], _absent)) out['closedWrites'] = false;
  for (final k in {...m.keys, ...t.keys, ...b.keys}) {
    if (const {'rules', 'codes', 'revoked', 'closedWrites'}.contains(k)) continue;
    final v = _three(_get(b, k), _get(m, k), _get(t, k), _lower);
    if (!identical(v, _absent)) out[k] = v;
  }
  return StewardBoxData(out);
}

/// What an Organize code's approval on this machine records (B7, B8):
/// `stewardApprovals` rows in `ai-access.json`.
final class StewardApproval {
  const StewardApproval._(this.json);

  final Map<String, Object?> json;

  static StewardApproval? fromJson(Object? json) {
    if (json is! Map) return null;
    final m = _map(json);
    if (m['code'] is! String) return null;
    return StewardApproval._(m);
  }

  String get code => json['code']! as String;
  String? get binder => json['binder'] is String ? json['binder']! as String : null;
  String? get box => json['box'] is String ? json['box']! as String : null;
  DateTime? get approved => _time(json['approved']);
  DateTime? get answered => _time(json['answered']);
  DateTime? get lastUsed => _time(json['lastUsed']);
  bool get isApproved => approved != null;

  /// The steward box's closed-writes switch when the code was approved (or
  /// last confirmed); a missing record counts as off.
  bool get grantedClosedWrites {
    final g = json['grantedUnder'];
    return g is Map && g['closedWrites'] == true;
  }

  /// The note boxes whose auto-commit for this code was confirmed here.
  Set<(String page, String box)> get autoCommitConfirmed => {
    if (json['autoCommitConfirmed'] is List)
      for (final e in json['autoCommitConfirmed']! as List)
        if (e is Map && e['page'] is String && e['box'] is String) (e['page']! as String, e['box']! as String),
  };

  /// The steward level of box [box] on page [page] confirmed for this code on
  /// this machine (`levelsConfirmed`; a legacy confirmed auto-commit is
  /// write): a level the box's settings give above it was loosened elsewhere
  /// and is asked about before it is used. Read when none.
  StewardLevel confirmedLevel(String page, String box) {
    final rows = json['levelsConfirmed'];
    if (rows is List) {
      for (final e in rows) {
        if (e is Map && e['page'] == page && e['box'] == box) {
          return StewardLevel.fromWire(e['level']) ?? StewardLevel.read;
        }
      }
    }
    return autoCommitConfirmed.contains((page, box)) ? StewardLevel.write : StewardLevel.read;
  }

  /// The level of box [box] on page [page] this code's row names, or null when
  /// the row has no entry for it (a legacy confirmed auto-commit is write).
  StewardLevel? namedLevel(String page, String box) {
    final rows = json['levelsConfirmed'];
    if (rows is List) {
      for (final e in rows) {
        if (e is Map && e['page'] == page && e['box'] == box) {
          return StewardLevel.fromWire(e['level']) ?? StewardLevel.read;
        }
      }
    }
    return autoCommitConfirmed.contains((page, box)) ? StewardLevel.write : null;
  }

  /// As this machine knows it, as an [AiLocalRow] for [StewardCode.toAiCode].
  AiLocalRow get asLocalRow => AiLocalRow(id: code, approved: approved, answered: answered, lastUsed: lastUsed);
}

/// The steward of binder [binderId] whose id is [stewardId] with the codes of
/// [data] (task 4b): every code entry bound to it, live or tombstoned, and the
/// live ones. A bare id in `revoked` is a restriction only and never makes a
/// code held.
StewardRef stewardRefOf(StewardBoxData data, {required String stewardId, required String binderId}) {
  final held = <String>{};
  for (final c in data.codes) {
    if (c.boundTo(box: stewardId, binder: binderId)) held.add(c.id);
  }
  return StewardRef(id: stewardId, held: held, live: held.difference(data.revoked));
}

/// What this machine confirmed for the steward [stewardId] of binder
/// [binderId] in box [box] on page [page] (0244, task 4b): the steward's entry
/// in `stewardLevelsConfirmed` when there is one, else the lowest among the
/// rows of its held codes that name the box ([StewardApproval.namedLevel]),
/// else read. [steward] is the steward's held codes.
StewardLevel stewardConfirmedLevelOf(
  Map<String, Object?> aiAccessJson,
  StewardRef steward, {
  required String binderId,
  required String page,
  required String box,
}) {
  final rows = aiAccessJson['stewardLevelsConfirmed'];
  if (rows is List) {
    for (final e in rows) {
      if (e is Map && e['binder'] == binderId && e['steward'] == steward.id && e['page'] == page && e['box'] == box) {
        return StewardLevel.fromWire(e['level']) ?? StewardLevel.read;
      }
    }
  }
  StewardLevel? lowest;
  for (final a in stewardApprovalsOf(aiAccessJson)) {
    if (!steward.held.contains(a.code)) continue;
    final l = a.namedLevel(page, box);
    if (l != null) lowest = lowest == null ? l : StewardLevel.lower(lowest, l);
  }
  return lowest ?? StewardLevel.read;
}

/// Whether this machine confirmed that the steward [steward] of binder
/// [binderId] may replace text it didn't write in box [box] on page [page]
/// (`stewardReplaceConfirmed`, rows `{binder, steward, page, box}`): switched on
/// in this app, or allowed when asked after it was switched on elsewhere.
bool stewardReplaceConfirmedOf(
  Map<String, Object?> aiAccessJson,
  StewardRef steward, {
  required String binderId,
  required String page,
  required String box,
}) {
  final rows = aiAccessJson['stewardReplaceConfirmed'];
  return rows is List &&
      rows.any((e) => e is Map && e['binder'] == binderId && e['steward'] == steward.id && e['page'] == page && e['box'] == box);
}

/// The steward approvals in the JSON of `ai-access.json` (read only).
List<StewardApproval> stewardApprovalsOf(Map<String, Object?> aiAccessJson) => [
  if (aiAccessJson['stewardApprovals'] is List)
    for (final e in aiAccessJson['stewardApprovals']! as List) ?StewardApproval.fromJson(e),
];

/// The steward box's text snapshot: the rules, then one line per live code
/// (its label only, never a hash).
String stewardBoxSnapshot(StewardBoxData data) {
  final rules = noteToMarkdown(data.rules).trim();
  final codes = [
    for (final c in data.codes)
      if (!data.revoked.contains(c.id)) 'Steward: ${c.label}',
  ];
  return [if (rules.isNotEmpty) rules, ...codes].join('\n');
}
