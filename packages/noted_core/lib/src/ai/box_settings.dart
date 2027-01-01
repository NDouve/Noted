// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../format/flow/flow_data.dart' show flowTypeId;
import '../json/raw_json.dart';
import '../model/box_types.dart' show isEncryptedBox;
import '../model/ids.dart';
import '../model/page.dart';
import '../steward/steward_rules.dart' show stewardBoxTypeId;
import 'ai_access_read.dart' show AiWriterPermission;
import 'ai_box.dart' show aiBoxTypeId;
import 'ai_code.dart';
import 'ai_code_format.dart';

// A box's settings, configuration and permissions, stored in its own data
// record so they reach every machine (0239): the `settings` object beside
// `document` in note and AI box records.
//
// ```
// {"v":1,
//  "owner":{"kind":"steward","code":"<id>"}?,
//  "access":{"codes":[{id, role, label, hash, created, expires?, box, page}],
//            "revoked":["<id>"],
//            "writerPermission":"append|edit|full",
//            "askBeforeWrite":true, "closedWrites":true}?,
//  "steward":{"access":{"<code id>":"read|write|organize"},
//             "autoCommit":["<code id>"] (legacy: write), "text":"<sha256>",
//             "replaceOthers":{"<steward id>":true}?}?}
// ```
//
// Pure Dart with no file access: the app, the box codecs and the MCP server
// share it. `v` is read before anything inside the object: a value this build
// doesn't know grants nothing and is passed through as it is.

/// The key of the settings object in a box's data record.
const String boxSettingsKey = 'settings';

/// The version of the settings object this build reads and writes.
const int boxSettingsVersion = 1;

/// The key in `settings.steward` of the stewards that may replace text they
/// didn't write ([BoxSettings.replacesOthers]).
const String stewardReplaceOthersKey = 'replaceOthers';

/// Whether [settings] is a settings object this build reads: a JSON object
/// whose `v` is [boxSettingsVersion]. Anything else (absent, another shape, an
/// unknown `v`) grants nothing.
bool isKnownBoxSettings(Object? settings) => settings is Map && settings['v'] == boxSettingsVersion;

Map<String, Object?> _map(Object? v) => v is Map ? {for (final e in v.entries) '${e.key}': e.value} : <String, Object?>{};

List<String> _strings(Object? v) => [
  if (v is List)
    for (final e in v)
      if (e is String) e,
];

DateTime? _time(Object? v) => v is String ? DateTime.tryParse(v)?.toUtc() : null;

/// One code in `settings.access.codes`: what travels with the box (the key's
/// hash, never the key). It grants only in the record of box [box] on page
/// [page]; any other copy holds it inert.
final class BoxSettingsCode {
  const BoxSettingsCode._(this.json);

  /// The entry as stored (unknown fields included).
  final Map<String, Object?> json;

  String get id => json['id']! as String;
  String get roleName => json['role'] is String ? json['role']! as String : '';
  String get label => json['label'] is String ? json['label']! as String : '';
  String get hash => json['hash']! as String;
  String get box => json['box']! as String;
  String get page => json['page']! as String;

  AiCodeRole? get role => AiCodeRole.fromWire(roleName);

  /// The entry for a new code.
  static Map<String, Object?> entry({
    required String id,
    required AiCodeRole role,
    required String label,
    required String hash,
    required DateTime created,
    DateTime? expires,
    required String box,
    required String page,
  }) => {
    'id': id,
    'role': role.wire,
    'label': label,
    'hash': hash,
    'created': created.toUtc().toIso8601String(),
    if (expires != null) 'expires': expires.toUtc().toIso8601String(),
    'box': box,
    'page': page,
  };

  /// Reads an entry, or null if it lacks a valid id, a hash, a box or a page.
  static BoxSettingsCode? fromJson(Object? json) {
    if (json is! Map) return null;
    final m = _map(json);
    final id = m['id'];
    if (id is! String || !isAiCodeId(id)) return null;
    if (m['hash'] is! String || m['box'] is! String || m['page'] is! String) return null;
    return BoxSettingsCode._(m);
  }

  /// Whether this code grants in the record of box [box] on page [page].
  bool boundTo({required String box, required String page}) => this.box == box && this.page == page;

  /// The code as an [AiCode]: its target is its own box (with the page it was
  /// issued on), and its approval and last use come from this machine's
  /// [local] row (approval never syncs, 0115). [revoked] marks it revoked (a
  /// tombstone over the box or its conflict versions). Its `extra` says it
  /// lives in the document ([aiCodeInDocumentKey]) and, when it isn't bound to
  /// the record it was read from, that it is a copy ([aiCodeCopiedKey]).
  AiCode toAiCode({AiLocalRow? local, bool revoked = false, bool copied = false}) {
    final created = json['created'];
    final expires = json['expires'];
    return AiCode(
      id: id,
      target: AiCodeTarget.box(box, page: page),
      roleName: roleName,
      label: label,
      hash: hash,
      created: _time(created) ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      expires: _time(expires),
      approved: local?.approved,
      lastUsed: local?.lastUsed,
      revoked: revoked ? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true) : null,
      extra: {aiCodeInDocumentKey: true, if (copied) aiCodeCopiedKey: true},
      rawTimes: {
        if (created != null && _time(created) == null) 'created': created,
        if (expires != null && _time(expires) == null) 'expires': expires,
      },
    );
  }
}

/// The key, in [AiCode.extra] of a code built from a box's settings, that says
/// it lives in the document (not in `ai-access.json`). Never written to a file.
const String aiCodeInDocumentKey = 'inDocument';

/// The key, in [AiCode.extra] of a code built from a box's settings, that says
/// the record it was read from is a copy: the code is inert there.
const String aiCodeCopiedKey = 'copied';

/// Whether [code] was built from a box's settings ([BoxSettingsCode.toAiCode]).
bool isDocumentCode(AiCode code) => code.extra[aiCodeInDocumentKey] == true;

/// Whether [code], an older build's entry in `ai-access.json`, was merged into
/// its box's settings: only its local fields count from then on.
bool isMovedToDocument(AiCode code) => code.extra['movedToDocument'] == true;

/// A code found in the settings of an AI box on a page.
final class DocCodeHit {
  const DocCodeHit({
    required this.pageId,
    required this.box,
    required this.code,
    required this.access,
    required this.revoked,
  });

  final String pageId;

  /// The AI box record whose settings list the code.
  final BoxRecord box;
  final BoxSettingsCode code;

  /// That box's `settings.access`.
  final AiAccessSettings access;

  /// The tombstones of the box and of every version recorded in its conflicts,
  /// at any depth.
  final Set<String> revoked;

  /// Whether the code grants here: this record is its own box on its own page
  /// (B5). Any other copy holds it inert.
  bool get bound => code.boundTo(box: box.id, page: pageId);

  bool get isRevoked => revoked.contains(code.id);

  /// Whether the code grants nothing: it is revoked, or a version recorded in
  /// the box's conflicts, at any depth, has a field twice, so a revocation in it
  /// can't be seen.
  /// The second may pass, so what is told or kept of the code asks [isRevoked].
  bool get isRefused => isRevoked || box.hasRepeatingConflict;

  /// The code as an [AiCode] with this machine's [local] row; revoked when it
  /// [isRefused].
  AiCode toAiCode(AiLocalRow? local) => code.toAiCode(local: local, revoked: isRefused, copied: !bound);
}

/// Whether [box] refuses the code [id], listed in its settings or not: a
/// tombstone in the box or in a version recorded in its conflicts at any depth,
/// or a version recorded there with a field twice, whose tombstones can't be
/// told.
bool boxRefusesCode(BoxRecord box, String id, Object? Function(BoxRecord box) settingsOf) =>
    box.hasRepeatingConflict || revokedOver(settingsVersions(box, settingsOf)).contains(id);

/// The settings of [box] as stored, through [settingsOf], and of every version
/// recorded in its conflicts at any depth. Only the first may grant.
Iterable<Object?> settingsVersions(BoxRecord box, Object? Function(BoxRecord box) settingsOf) sync* {
  yield settingsOf(box);
  for (final c in box.conflictsAtEveryDepth) {
    final raw = c.node;
    if (raw == null) continue;
    final CanvasNode other;
    try {
      other = readNode(raw, fallbackId: box.id);
    } on Object {
      continue;
    }
    if (other is BoxRecord && other.typeId == box.typeId) yield settingsOf(other);
  }
}

/// The places on [page] whose AI boxes list the code [id] in their settings.
/// [settingsOf] gives a box's settings as stored, or null for a box it doesn't
/// decode (a type the page disallows, a module that is off, another data
/// version, an encrypted box); only AI boxes are asked. A settings object of an
/// unknown version lists nothing.
List<DocCodeHit> findDocCode(NotedPage page, String id, Object? Function(BoxRecord box) settingsOf) {
  final out = <DocCodeHit>[];
  for (final n in page.nodes) {
    if (n is! BoxRecord || n.typeId != aiBoxTypeId) continue;
    // A sealed box's codes are inert ([grantingSettings]).
    final access = BoxSettings.read(grantingSettings(n, settingsOf(n)))?.access;
    final code = access?.code(id);
    if (access == null || code == null) continue;
    out.add(
      DocCodeHit(
        pageId: page.id,
        box: n,
        code: code,
        access: access,
        revoked: revokedOver(settingsVersions(n, settingsOf)),
      ),
    );
  }
  return out;
}

/// `settings.access`: an AI box's codes, tombstones and Writer settings.
final class AiAccessSettings {
  const AiAccessSettings(this.json);

  final Map<String, Object?> json;

  /// The codes this build can read, in stored order.
  List<BoxSettingsCode> get codes => [
    if (json['codes'] is List)
      for (final e in json['codes']! as List) ?BoxSettingsCode.fromJson(e),
  ];

  BoxSettingsCode? code(String id) {
    for (final c in codes) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// The ids of the revoked codes (tombstones; never dropped).
  Set<String> get revoked => _strings(json['revoked']).toSet();

  AiWriterPermission get writerPermission => AiWriterPermission.fromWire(json['writerPermission']);

  bool get askBeforeWrite => json['askBeforeWrite'] == true;

  /// The stored closed-writes switch, whatever [askBeforeWrite] says.
  bool get closedWritesSwitch => json['closedWrites'] == true;

  /// Whether the box takes writes while Noted is closed: the switch, and never
  /// while it asks before each write (0117).
  bool get closedWrites => closedWritesSwitch && !askBeforeWrite;
}

/// What a steward may do in a box (the maintainer, 2026-12-07): read it;
/// write (add and change content); or organize (write, plus reorder and
/// restructure inside the box and move or resize it on its page). A steward
/// never deletes at any level: deletes stay delete requests in the inbox.
enum StewardLevel {
  read('read', 'Read'),
  write('write', 'Write'),
  organize('organize', 'Organize');

  const StewardLevel(this.wire, this.label);

  final String wire;
  final String label;

  /// The level named [wire], or null.
  static StewardLevel? fromWire(Object? wire) {
    for (final l in values) {
      if (l.wire == wire) return l;
    }
    return null;
  }

  /// Whether this level allows what [other] does.
  bool covers(StewardLevel other) => index >= other.index;

  /// The lower of [a] and [b].
  static StewardLevel lower(StewardLevel a, StewardLevel b) => a.index <= b.index ? a : b;
}

/// A box's `settings` object, read only when its `v` is known.
final class BoxSettings {
  const BoxSettings._(this.json);

  /// The settings of [settings], or null when it is absent or not a known
  /// version (then it grants nothing).
  static BoxSettings? read(Object? settings) => isKnownBoxSettings(settings) ? BoxSettings._(_map(settings)) : null;

  final Map<String, Object?> json;

  /// `access`, or null when the box has none (an AI box not migrated yet, or
  /// a note box).
  AiAccessSettings? get access => json['access'] is Map ? AiAccessSettings(_map(json['access'])) : null;

  /// The code that owns the box (`owner.kind` is `steward`), or null: the box
  /// belongs to the user (an absent `owner`, or one this build can't read).
  String? get ownerCode {
    final o = json['owner'];
    if (o is! Map || o['kind'] != 'steward') return null;
    final c = o['code'];
    return c is String ? c : null;
  }

  Map<String, Object?> get _steward => _map(json['steward']);

  /// The legacy auto-commit list (`steward.autoCommit`): each code in it has
  /// [StewardLevel.write] unless `steward.access` names it.
  List<String> get autoCommit => _strings(_steward['autoCommit']);

  /// The levels stored per Organize code (`steward.access`); a value this
  /// build doesn't know reads as [StewardLevel.read].
  Map<String, StewardLevel> get stewardAccess => {
    for (final e in _map(_steward['access']).entries) e.key: StewardLevel.fromWire(e.value) ?? StewardLevel.read,
  };

  /// What the steward of [code] may do in this box: its `steward.access`
  /// entry; else organize in a box it owns (made); else write when the legacy
  /// auto-commit names it; else read.
  StewardLevel stewardLevel(String code) {
    final stored = stewardAccess[code];
    if (stored != null) return stored;
    if (ownerCode == code) return StewardLevel.organize;
    if (autoCommit.contains(code)) return StewardLevel.write;
    return StewardLevel.read;
  }

  /// The steward that owns the box (`owner.steward`, task 4b), or null: an
  /// owner in the old form names only a code ([ownerCode]).
  String? get ownerStewardId {
    final o = json['owner'];
    if (o is! Map || o['kind'] != 'steward') return null;
    final s = o['steward'];
    return s is String && s.isNotEmpty ? s : null;
  }

  /// Whether the steward [s] owns the box: `owner.steward` is its id, or
  /// `owner.code` is a code it holds (live or tombstoned, the old form). Read
  /// time only, nothing is written back (task 4b).
  bool ownedBy(StewardRef s) {
    final id = ownerStewardId;
    if (id != null && id == s.id) return true;
    final c = ownerCode;
    return c != null && s.held.contains(c);
  }

  /// What the steward [s] may do in this box (`steward.access`, 0244, 0246):
  /// the lowest of the entries under its id and under the codes it holds; with
  /// none, organize in a box it owns, else write when a code it holds is in the
  /// legacy auto-commit list, else read.
  StewardLevel levelFor(StewardRef s) {
    final access = _map(_steward['access']);
    StewardLevel? lowest;
    for (final k in s.keys) {
      if (!access.containsKey(k)) continue;
      final l = StewardLevel.fromWire(access[k]) ?? StewardLevel.read;
      lowest = lowest == null ? l : StewardLevel.lower(lowest, l);
    }
    if (lowest != null) return lowest;
    if (ownedBy(s)) return StewardLevel.organize;
    final auto = autoCommit;
    if (s.held.any(auto.contains)) return StewardLevel.write;
    return StewardLevel.read;
  }

  /// Whether a level is stored for the steward [s] (an entry under its id or
  /// one of its codes): then the owner no longer implies Organize.
  bool storesLevelFor(StewardRef s) {
    final access = _map(_steward['access']);
    return s.keys.any(access.containsKey);
  }

  /// Whether the user allowed the steward [s] to replace text it didn't write
  /// in this box (`steward.replaceOthers`): exactly `true` under its id (a code
  /// without a steward: under the code). It adds to the box's level, it never
  /// stands in for one.
  bool replacesOthers(StewardRef s) {
    final on = _map(_steward[stewardReplaceOthersKey]);
    if (s.id.isNotEmpty) return on[s.id] == true;
    return s.held.any((c) => on[c] == true);
  }

  /// Every steward id (or code) this box holds that right for, known here or not.
  Set<String> get replacesOthersKeys => {
    for (final e in _map(_steward[stewardReplaceOthersKey]).entries)
      if (e.value == true) e.key,
  };

  /// The SHA-256 of the box's document as its owning code last wrote it. It says
  /// what was written, never by whom: see [textIsOf].
  String? get stewardText {
    final t = _steward['text'];
    return t is String ? t : null;
  }

  /// Whether [stewardText] is a mark of the steward [s]: only the steward that
  /// owns the box leaves one. The owner's stable id decides; only where one of
  /// the two has none does the owner's code, when [s] holds it. An owner that
  /// can't be told (none, or a code [s] doesn't hold) is never [s].
  bool textIsOf(StewardRef s) {
    if (stewardText == null) return false;
    final id = ownerStewardId;
    if (id != null && s.id.isNotEmpty) return id == s.id;
    final c = ownerCode;
    return c != null && s.held.contains(c);
  }
}

/// A binder's steward as ownership and levels see it (task 4b): its id
/// (`steward.id`), every code it holds (live or tombstoned, from the code
/// entries bound to it, never from a bare id in `revoked`) and the live ones.
/// Every right ownership or a level grants is evaluated for the steward a code
/// belongs to, never for the code.
final class StewardRef {
  const StewardRef({required this.id, this.held = const {}, this.live = const {}});

  /// The steward of a code alone, as before task 4b: no id, only that code.
  /// For callers that don't know the steward (and tests of the old form).
  factory StewardRef.forCode(String code) => StewardRef(id: '', held: {code}, live: {code});

  /// `steward.id` (the migrated box's id); empty for [StewardRef.forCode].
  final String id;

  /// Every code id the steward holds.
  final Set<String> held;

  /// The held codes that aren't revoked.
  final Set<String> live;

  /// The keys of `steward.access` that mean this steward: its id and the codes
  /// it holds.
  Set<String> get keys => {if (id.isNotEmpty) id, ...held};
}

/// [settings] (absent or of a known version) with its `access` changed by
/// [change]. Throws a [StateError] for a settings object this build doesn't
/// read: callers gate on [isKnownBoxSettings] first.
Map<String, Object?> boxSettingsWithAccess(
  Object? settings,
  Map<String, Object?> Function(Map<String, Object?> access) change,
) {
  final s = _base(settings);
  s['access'] = change(_map(s['access']));
  return s;
}

/// [settings] (absent or of a known version) with [change] applied to a copy
/// of the whole object. Throws a [StateError] for an unknown version.
Map<String, Object?> boxSettingsWith(Object? settings, void Function(Map<String, Object?> s) change) {
  final s = _base(settings);
  change(s);
  s['v'] = boxSettingsVersion;
  return s;
}

Map<String, Object?> _base(Object? settings) {
  if (settings != null && !isKnownBoxSettings(settings)) {
    throw StateError('settings of version ${settings is Map ? settings['v'] : '?'} are not read by this build');
  }
  return {'v': boxSettingsVersion, ..._map(settings)};
}

/// [settings] (absent or of a known version) with the steward level of
/// [code] set to [level] in `steward.access`; a legacy auto-commit entry for
/// [code] is dropped (its level is now stored). Read in a box [code] doesn't
/// own removes the entry (read is the default); any other level is stored, so
/// a level the user sets is always an entry (an owner's Organize too, which
/// another machine then asks to confirm, 0244).
/// Throws a [StateError] for an unknown version.
Map<String, Object?> boxSettingsWithStewardLevel(Object? settings, String code, StewardLevel level) =>
    boxSettingsWith(settings, (s) {
      final owned = BoxSettings.read({...s, 'v': boxSettingsVersion})?.ownerCode == code;
      final st = _map(s['steward']);
      final auto = [
        for (final c in _strings(st['autoCommit']))
          if (c != code) c,
      ];
      if (auto.isEmpty) {
        st.remove('autoCommit');
      } else {
        st['autoCommit'] = auto;
      }
      final access = _map(st['access']);
      if (level == StewardLevel.read && !owned) {
        access.remove(code);
      } else {
        access[code] = level.wire;
      }
      if (access.isEmpty) {
        st.remove('access');
      } else {
        st['access'] = access;
      }
      if (st.isEmpty) {
        s.remove('steward');
      } else {
        s['steward'] = st;
      }
    });

/// [settings] (absent or of a known version) with the level of the steward [s]
/// set to [level] (task 4b, the one write rule): the same value under every key
/// that takes part in its effective level, so a raise reaches every alias and
/// an older build that reads code keys only sees the new value. The keys are
/// the steward's id, every held code that has an entry (tombstoned ones too;
/// writing doesn't reactivate them), every live code and the owner's code when
/// [s] owns the box. Every held code leaves the legacy auto-commit list. No
/// entry is ever removed: Read in a box [s] doesn't own sets only the entries
/// there are (none: nothing is stored, read is the default).
/// Throws a [StateError] for an unknown version.
Map<String, Object?> boxSettingsWithStewardLevelFor(Object? settings, StewardRef s, StewardLevel level) =>
    boxSettingsWith(settings, (m) {
      final owned = BoxSettings.read({...m, 'v': boxSettingsVersion})?.ownedBy(s) ?? false;
      final ownerCode = BoxSettings.read({...m, 'v': boxSettingsVersion})?.ownerCode;
      final st = _map(m['steward']);
      final auto = [
        for (final c in _strings(st['autoCommit']))
          if (!s.held.contains(c)) c,
      ];
      if (auto.isEmpty) {
        st.remove('autoCommit');
      } else {
        st['autoCommit'] = auto;
      }
      final access = _map(st['access']);
      final present = {for (final k in s.keys) if (access.containsKey(k)) k};
      final keys = level == StewardLevel.read && !owned
          ? present
          : {
              ...present,
              if (s.id.isNotEmpty) s.id,
              ...s.live,
              if (owned && ownerCode != null) ownerCode,
            };
      for (final k in keys) {
        access[k] = level.wire;
      }
      if (access.isEmpty) {
        st.remove('access');
      } else {
        st['access'] = access;
      }
      if (st.isEmpty) {
        m.remove('steward');
      } else {
        m['steward'] = st;
      }
    });

/// [settings] (absent or of a known version) with the right of the steward [s]
/// to replace text it didn't write switched [on] or off
/// ([BoxSettings.replacesOthers]). Off removes every entry of the steward.
/// Only the user's own switch in Noted calls it. Throws a [StateError] for an
/// unknown version, and for a steward without an id or a code.
Map<String, Object?> boxSettingsWithReplaceOthers(Object? settings, StewardRef s, {required bool on}) =>
    boxSettingsWith(settings, (m) {
      final st = _map(m['steward']);
      final map = _map(st[stewardReplaceOthersKey]);
      s.keys.forEach(map.remove);
      if (on) map[s.id.isNotEmpty ? s.id : s.held.first] = true;
      if (map.isEmpty) {
        st.remove(stewardReplaceOthersKey);
      } else {
        st[stewardReplaceOthersKey] = map;
      }
      if (st.isEmpty) {
        m.remove('steward');
      } else {
        m['steward'] = st;
      }
    });

/// [settings] with the owner set to the steward [s] made of the code [code]
/// (task 4b, reassign): `{"kind":"steward","steward":"<id>","code":"<code>"}`,
/// and Organize written by [boxSettingsWithStewardLevelFor]. The explicit level
/// makes other machines and older builds confirm it before using it (0244). The
/// text mark of another steward goes: the text stays that steward's.
Map<String, Object?> boxSettingsReassigned(Object? settings, StewardRef s, String code) {
  final keeps = BoxSettings.read(settings)?.textIsOf(s) ?? false;
  final owned = boxSettingsWith(settings, (m) {
    m['owner'] = {'kind': 'steward', 'steward': s.id, 'code': code};
    if (keeps || m['steward'] is! Map) return;
    m['steward'] = _map(m['steward'])..remove('text');
  });
  return boxSettingsWithStewardLevelFor(owned, s, StewardLevel.organize);
}

/// [settings] with the code [entry] added (or replacing one with its id).
Map<String, Object?> boxSettingsAddCode(Object? settings, Map<String, Object?> entry) =>
    boxSettingsWithAccess(settings, (a) {
      final list = [
        if (a['codes'] is List)
          for (final e in a['codes']! as List)
            if (!(e is Map && e['id'] == entry['id'])) e,
        entry,
      ];
      return {...a, 'codes': list};
    });

/// [settings] with the codes [ids] tombstoned. The code entries stay, so the
/// panel can show their history; the tombstone is what refuses them.
Map<String, Object?> boxSettingsRevoke(Object? settings, Iterable<String> ids) =>
    boxSettingsWithAccess(settings, (a) {
      final revoked = _strings(a['revoked']);
      for (final id in ids) {
        if (!revoked.contains(id)) revoked.add(id);
      }
      return {...a, 'revoked': revoked};
    });

/// [settings] with the access scalar [key] set to [value]; null (or the
/// default) removes it.
Map<String, Object?> boxSettingsSetAccess(Object? settings, String key, Object? value) =>
    boxSettingsWithAccess(settings, (a) {
      final next = {...a};
      if (value == null || value == false || (key == 'writerPermission' && value == AiWriterPermission.append.wire)) {
        next.remove(key);
      } else {
        next[key] = value;
      }
      return next;
    });

/// The settings a copy of a box keeps (keep-both, a template, a future box
/// copy and paste): no codes, no owner, no auto-commit, no steward text, no
/// right to replace others' text; the tombstones and the scalars stay. A settings object this build doesn't read
/// is dropped (the copy loses grants, the safe direction). Null: none.
Object? boxSettingsForCopy(Object? settings) {
  if (settings == null || !isKnownBoxSettings(settings)) return null;
  final s = _map(settings)..remove('owner');
  if (s['access'] is Map) s['access'] = _map(s['access'])..remove('codes');
  if (s['steward'] is Map) {
    final st = _map(s['steward'])
      ..remove('autoCommit')
      ..remove('access')
      ..remove('text')
      ..remove(stewardReplaceOthersKey);
    if (st.isEmpty) {
      s.remove('steward');
    } else {
      s['steward'] = st;
    }
  }
  return s;
}

/// [data], the stored JSON of a box whose `settings` member is core-owned
/// ([rawBoxForCopy] says which), with that member made what a copy keeps
/// ([boxSettingsForCopy]). Only that member changes: every other byte of the
/// data stays as it was (invariant 2). The member is the top-level `settings`
/// object (0239); a `settings` that isn't a settings-shaped object (a map with
/// a `v`) is left alone; one of a version this build doesn't read is dropped,
/// as [boxSettingsForCopy] drops it. A key written twice is edited at every
/// occurrence (a reader takes the last one). Returns [data] itself when
/// nothing changes.
RawJson rawBoxDataForCopy(RawJson data, {bool dropRollover = false}) {
  if (!data.isObject) return data;
  final text = data.text;
  final List<(String, int, int)> spans;
  try {
    spans = JsonSpanReader.objectEntrySpans(text);
  } on FormatException {
    return data;
  }
  // One pass, from the last member to the first. An edit only touches the
  // bytes from the end of the member before it (a dropped member takes one
  // comma, its own trailing one or the one before it), so the spans of the
  // earlier members still hold; each edit is worked out on the text as the
  // later ones left it, so a dropped member next to another finds the comma
  // the other has already taken.
  var out = text;
  for (var i = spans.length - 1; i >= 0; i--) {
    if (spans[i].$1 != boxSettingsKey) continue;
    final edit = _copyEdit(out, spans[i].$2, spans[i].$3, dropRollover);
    if (edit != null) out = out.replaceRange(edit.$1, edit.$2, edit.$3);
  }
  return out == text ? data : RawJson.trusted(out);
}

// The edit `(from, to, replacement)` that makes the settings value at
// [start]..[end] of [text] what a copy keeps, or null for none.
(int, int, String)? _copyEdit(String text, int start, int end, bool dropRollover) {
  final Object? value;
  try {
    value = jsonDecode(text.substring(start, end));
  } on FormatException {
    return null;
  }
  if (value is! Map || !value.containsKey('v')) return null;
  final copy = boxSettingsForCopy(value);
  // The archive copy of a rollover (task 8) keeps no rollover setting.
  if (copy is Map && dropRollover) copy.remove('rollover');
  if (copy != null) {
    try {
      final encoded = jsonEncode(copy);
      if (encoded == jsonEncode(value)) return null;
      return (start, end, encoded);
    } on JsonUnsupportedObjectError {
      // A number that reads as infinity can't be written back: dropped.
    }
  }
  // Dropped: the member goes with its key and one comma. A key written with
  // escapes isn't found by its text; the value becomes null then.
  final keyText = jsonEncode(boxSettingsKey);
  final k = text.lastIndexOf(keyText, start);
  if (k < 0 || text.substring(k + keyText.length, start).trim() != ':') return (start, end, 'null');
  var from = k;
  var to = end;
  var j = to;
  while (j < text.length && _isJsonSpace(text.codeUnitAt(j))) {
    j++;
  }
  if (j < text.length && text[j] == ',') {
    to = j + 1;
    while (to < text.length && _isJsonSpace(text.codeUnitAt(to))) {
      to++;
    }
  } else {
    var b = from;
    while (b > 0 && _isJsonSpace(text.codeUnitAt(b - 1))) {
      b--;
    }
    if (b > 0 && text[b - 1] == ',') from = b - 1;
  }
  return (from, to, '');
}

bool _isJsonSpace(int c) => c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D;

/// The types whose data holds a core-owned top-level `settings` object at data
/// version 1 (file-format 4.1.1): note and AI boxes (beside `document`, in the
/// top level of their data) and flow boxes. Any other type's `settings` is its
/// module's own, and another data version's layout isn't known here
/// (invariant 2).
const Set<String> _coreSettingsTypes = {'noted.note', aiBoxTypeId, flowTypeId};

/// [box] as a copy of it keeps it when it isn't decoded here (a type the page
/// disallows, or data that doesn't read): a note, AI or flow box at data
/// version 1 gets its data's settings made inert ([rawBoxDataForCopy]), its
/// content revision renewed when they changed; its snapshot, version, header
/// and stamps are as they were. Every other box (another type, another data
/// version, one marked encrypted) is returned as it is, byte for byte: the
/// core never parses, rewrites or drops what it doesn't own (invariant 2), nor
/// reads what is encrypted (0313). Returns [box] when nothing changes.
BoxRecord rawBoxForCopy(BoxRecord box) {
  final data = box.data;
  if (data == null || box.dataVersion != 1 || !_coreSettingsTypes.contains(box.typeId) || isEncryptedBox(box)) {
    return box;
  }
  final next = rawBoxDataForCopy(data);
  if (identical(next, data)) return box;
  return box.withContent(
    data: next,
    dataVersion: box.dataVersion,
    snapshotText: box.snapshotText,
    picture: box.rawPicture,
    newRev: newId(),
    device: box.device,
    at: box.editedAt,
  );
}

/// [page] without any right to replace others' text
/// (`steward.replaceOthers`), for a copy that keeps all the rest (*Save a copy
/// elsewhere*): box ids, seals, codes, owner and levels, a tracker's review
/// and applied proposals. The right goes from the settings of every box
/// [rawBoxForCopy] would change, and from the versions recorded on a box at
/// any depth, so settling a conflict in the copy doesn't bring it back. Only
/// that member is cut; nothing is decoded by a module. A changed version gets
/// a new `rev`.
///
/// Untouched, byte for byte: any other type or data version, an encrypted box,
/// data or settings this build can't read, a box whose recorded versions don't
/// all read ([conflictsAllReadable]; its own settings are cleaned), and the
/// content of a sealed record, where the right grants nothing (0255).
NotedPage withoutReplaceRight(NotedPage page) {
  var out = page;
  for (final n in page.nodes) {
    if (n is! BoxRecord) continue;
    final b = _boxWithoutRight(n, conflictsAllReadable(n));
    if (!identical(b, n)) out = out.replaceNode(b);
  }
  return out;
}

BoxRecord _boxWithoutRight(BoxRecord box, bool versions) {
  var b = box;
  final data = box.data;
  if (data != null && data.isObject && box.dataVersion == 1 && _coreSettingsTypes.contains(box.typeId) && !isEncryptedBox(box) && !box.isSealed) {
    final next = _dataWithoutRight(data.text);
    if (next != data.text) {
      b = b.withContent(
        data: RawJson.trusted(next),
        dataVersion: b.dataVersion,
        snapshotText: b.snapshotText,
        newRev: newId(),
        device: b.device,
        at: b.editedAt,
      );
    }
  }
  if (!versions || !box.isConflicted) return b;
  final records = box.conflicts;
  final clean = [for (final k in records) _recordWithoutRight(k)];
  return clean.indexed.every((e) => identical(e.$2, records[e.$1])) ? b : b.withConflicts(clean);
}

BoxConflict _recordWithoutRight(BoxConflict k) {
  final node = k.node;
  final box = node == null ? null : readNode(node, fallbackId: '');
  if (box is! BoxRecord) return k;
  final clean = _boxWithoutRight(box, true);
  if (identical(clean, box)) return k;
  final text = _withMember(k.raw.text, 'node', (_) => clean.toRaw().text);
  return BoxConflict.tryRead(RawJson.trusted(text))!;
}

String _dataWithoutRight(String data) {
  try {
    return _withMember(data, boxSettingsKey, (settings) {
      if (!isKnownBoxSettings(jsonDecode(settings))) return settings;
      return _withMember(settings, 'steward', (steward) {
        if (!RawJson.trusted(steward).isObject) return steward;
        return utf8.decode(removeTopLevelMembers(utf8.encode(steward), const [stewardReplaceOthersKey]));
      });
    });
  } on FormatException {
    return data;
  }
}

// The JSON object [text] with [change] made to the text of each member [key]
// (one written twice is changed at both places); every other byte stays.
String _withMember(String text, String key, String Function(String value) change) {
  var out = text;
  for (final (name, start, end) in JsonSpanReader.objectEntrySpans(text).reversed) {
    if (name == key) out = out.replaceRange(start, end, change(text.substring(start, end)));
  }
  return out;
}

/// Whether a box of [typeId] may hold settings the core reads (codes and their
/// tombstones), as far as is known without its module.
bool mayHoldBoxSettings(String typeId) => typeId == stewardBoxTypeId || _coreSettingsTypes.contains(typeId);

/// [settings] with what the settings [version] of another version take back:
/// its tombstones and, with [closedWrites] (a steward's, where a recorded
/// version counts), closed writes off. Nothing else of it, so no code or level
/// is granted. [replaceOthers]: also every right to replace others' text that
/// [version] doesn't have on; only for a version the user settles now, since
/// they may switch it on again. [settings] itself when it has them all; [ok]
/// false: one of the two is a settings object this build can't read, so it
/// isn't known.
BoxSettingsMerge withRestrictionsOf(Object? settings, Object? version, {bool closedWrites = false, bool replaceOthers = false}) {
  final r = _withRevoked(settings, version, closedWrites: closedWrites);
  if (!r.ok || !replaceOthers) return r;
  final rights = _map(_map(_map(r.value)['steward'])[stewardReplaceOthersKey]);
  final theirs = _map(_map(_map(version)['steward'])[stewardReplaceOthersKey]);
  final gone = {for (final k in rights.keys) if (theirs[k] != true) k};
  if (gone.isEmpty) return r;
  if (!isKnownBoxSettings(r.value)) return (ok: false, value: null);
  final left = {for (final e in rights.entries) if (!gone.contains(e.key)) e.key: e.value};
  final steward = {..._map(_map(r.value)['steward'])}..remove(stewardReplaceOthersKey);
  if (left.isNotEmpty) steward[stewardReplaceOthersKey] = left;
  final out = {..._map(r.value)}..remove('steward');
  if (steward.isNotEmpty) out['steward'] = steward;
  return (ok: true, value: out);
}

// The tombstones and closed writes of [withRestrictionsOf].
BoxSettingsMerge _withRevoked(Object? settings, Object? version, {required bool closedWrites}) {
  if (version != null && !isKnownBoxSettings(version)) return (ok: false, value: null);
  final from = _map(_map(version)['access']);
  final known = settings == null || isKnownBoxSettings(settings);
  final access = known ? _map(_map(settings)['access']) : const <String, Object?>{};
  final revoked = _strings(access['revoked']);
  final more = {..._strings(from['revoked'])}.difference(revoked.toSet());
  final off = closedWrites && from['closedWrites'] != true && (!known || access['closedWrites'] == true);
  if (more.isEmpty && !off) return (ok: true, value: settings);
  if (!known) return (ok: false, value: null);
  return (
    ok: true,
    value: {
      if (settings == null) 'v': boxSettingsVersion,
      ..._map(settings),
      'access': {
        if (!access.containsKey('codes')) 'codes': const <Object?>[],
        ...access,
        if (more.isNotEmpty) 'revoked': [...revoked, ...more],
        if (off) 'closedWrites': false,
      },
    },
  );
}

/// The union of the tombstones of every known settings object in [versions]
/// (a box and the versions recorded in its conflicts). A revocation on any of
/// them refuses the code.
Set<String> revokedOver(Iterable<Object?> versions) => {
  for (final v in versions) ...?BoxSettings.read(v)?.access?.revoked,
};

// ---------------------------------------------------------------------------
// The approval of a code on this machine (local, never synced, 0115)

/// The Writer settings a code was approved under on this machine. A synced
/// change that loosens any of them asks again before the next write (B8).
final class AiGrantedUnder {
  const AiGrantedUnder({
    required this.writerPermission,
    required this.closedWrites,
    required this.askBeforeWrite,
  });

  /// What a missing record means: the narrowest settings, so any looser one
  /// asks again.
  static const AiGrantedUnder narrowest = AiGrantedUnder(
    writerPermission: AiWriterPermission.append,
    closedWrites: false,
    askBeforeWrite: true,
  );

  /// The settings of [access] as they are now (absent `access`: the defaults).
  factory AiGrantedUnder.of(AiAccessSettings? access) => AiGrantedUnder(
    writerPermission: access?.writerPermission ?? AiWriterPermission.append,
    closedWrites: access?.closedWritesSwitch ?? false,
    askBeforeWrite: access?.askBeforeWrite ?? false,
  );

  final AiWriterPermission writerPermission;
  final bool closedWrites;
  final bool askBeforeWrite;

  static AiGrantedUnder? fromJson(Object? json) {
    if (json is! Map) return null;
    return AiGrantedUnder(
      writerPermission: AiWriterPermission.fromWire(json['writerPermission']),
      closedWrites: json['closedWrites'] == true,
      askBeforeWrite: json['askBeforeWrite'] == true,
    );
  }

  Map<String, Object?> toJson() => {
    'writerPermission': writerPermission.wire,
    'closedWrites': closedWrites,
    'askBeforeWrite': askBeforeWrite,
  };

  /// Whether [now] is looser than these: a higher Writer permission, closed
  /// writes turned on, or ask-before turned off.
  bool loosenedBy(AiGrantedUnder now) =>
      now.writerPermission.index > writerPermission.index ||
      (now.closedWrites && !closedWrites) ||
      (!now.askBeforeWrite && askBeforeWrite);
}

/// This machine's row for a code in `ai-access.json`: its approval, the
/// user's last answer, its last use and what it was approved under. For a
/// code that lives in a box's settings, this is all that stays local (B7).
///
/// A row is either a code entry of an older build (it has a hash and a
/// target; once its box has migrated it is marked [movedToDocument] and only
/// its local fields count), or a local-only row (`"local": true`, no hash), which
/// older builds skip.
final class AiLocalRow {
  const AiLocalRow({
    required this.id,
    this.approved,
    this.answered,
    this.lastUsed,
    this.grantedUnder,
    this.movedToDocument = false,
    this.box,
    this.page,
  });

  final String id;
  final DateTime? approved;

  /// When the user last answered a question asked at startup about this code.
  final DateTime? answered;
  final DateTime? lastUsed;
  final AiGrantedUnder? grantedUnder;

  /// The older build's entry was merged into its box's settings; its own
  /// hash, target and settings no longer decide anything here.
  final bool movedToDocument;

  /// Where the code was last found (a lookup hint only).
  final String? box;
  final String? page;

  bool get isApproved => approved != null;

  static AiLocalRow? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    if (id is! String || !isAiCodeId(id)) return null;
    final target = json['target'];
    final box = json['box'] ?? (target is Map && target['kind'] == 'box' ? target['id'] : null);
    final page = json['page'] ?? (target is Map ? target['page'] : null);
    return AiLocalRow(
      id: id,
      approved: _time(json['approved']),
      answered: _time(json['answered'] ?? json['pendingAnswered']),
      lastUsed: _time(json['lastUsed']),
      grantedUnder: AiGrantedUnder.fromJson(json['grantedUnder']),
      movedToDocument: json['movedToDocument'] == true,
      box: box is String ? box : null,
      page: page is String ? page : null,
    );
  }
}

// ---------------------------------------------------------------------------
// Data records that hold `settings` beside their own keys

/// The settings in a box's data map, as stored (null: none).
Object? settingsOfData(Map<String, Object?> data) => data[boxSettingsKey];

/// [data] with [settings] as its settings (null removes them). Every other key
/// is kept.
Map<String, Object?> dataWithSettings(Map<String, Object?> data, Object? settings) {
  final next = <String, Object?>{...data};
  if (settings == null) {
    next.remove(boxSettingsKey);
  } else {
    next[boxSettingsKey] = settings;
  }
  return next;
}

/// Merges three versions of a data map whose `settings` merge by rule
/// ([mergeBoxSettings]) and whose other keys merge through [mergeRest] (given
/// the three maps without `settings`). Null: a conflict.
Map<String, Object?>? mergeDataWithSettings(
  Map<String, Object?> base,
  Map<String, Object?> mine,
  Map<String, Object?> theirs,
  Map<String, Object?>? Function(Map<String, Object?> base, Map<String, Object?> mine, Map<String, Object?> theirs) mergeRest,
) {
  final s = mergeBoxSettings(settingsOfData(base), settingsOfData(mine), settingsOfData(theirs));
  if (!s.ok) return null;
  final rest = mergeRest(
    dataWithSettings(base, null),
    dataWithSettings(mine, null),
    dataWithSettings(theirs, null),
  );
  if (rest == null) return null;
  return dataWithSettings(rest, s.value);
}

// ---------------------------------------------------------------------------
// Merges

bool _eq(Object? a, Object? b) {
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (!b.containsKey(e.key) || !_eq(e.value, b[e.key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_eq(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

// A canonical text (sorted keys) to break a tie the same way on every machine.
String _canon(Object? v) {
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

// The canonical lower of two values. An absent side loses to a present one (an
// unknown key is data to keep, invariant 2), the same on every machine.
Object? _lower(Object? a, Object? b) {
  if (identical(a, _absent)) return b;
  if (identical(b, _absent)) return a;
  return _canon(a).compareTo(_canon(b)) <= 0 ? a : b;
}

/// Two versions of one code entry that both sides changed (N8): the more
/// restrictive one. Entries that disagree on what the code is bound to or its
/// key (`box`, `page`, `binder`, `hash`) are dropped (the code grants nothing);
/// otherwise the earlier expiry wins (none counts as latest), and a remaining
/// tie is broken the same way on every machine. An absent side (a removal)
/// wins.
Object? restrictiveCodeEntry(Object? a, Object? b) {
  if (identical(a, _absent) || identical(b, _absent)) return _absent;
  if (a is! Map || b is! Map) return _lower(a, b);
  for (final k in const ['box', 'page', 'binder', 'hash']) {
    if (a[k] != b[k]) return _absent;
  }
  DateTime? exp(Map<Object?, Object?> m) => m['expires'] is String ? DateTime.tryParse(m['expires']! as String) : null;
  final ea = exp(a), eb = exp(b);
  if (ea != null && (eb == null || ea.isBefore(eb))) return a;
  if (eb != null && (ea == null || eb.isBefore(ea))) return b;
  return _lower(a, b);
}

const Object _absent = Object();

Object? _get(Map<String, Object?> m, String k) => m.containsKey(k) ? m[k] : _absent;

void _put(Map<String, Object?> m, String k, Object? v) {
  if (identical(v, _absent)) {
    m.remove(k);
  } else {
    m[k] = v;
  }
}

// Three-way on one value: the side that changed it wins; both changed
// differently: [both] decides.
Object? _three(Object? b, Object? m, Object? t, Object? Function(Object? m, Object? t) both) {
  if (_eq(m, t)) return m;
  if (_eq(b, m)) return t;
  if (_eq(b, t)) return m;
  return both(m, t);
}

// The other keys of an object: three-way, a tie broken canonically.
void _others(Map<String, Object?> out, Map<String, Object?> b, Map<String, Object?> m, Map<String, Object?> t, Set<String> handled) {
  for (final k in ({...m.keys, ...t.keys, ...b.keys}.toList()..sort())) {
    if (handled.contains(k)) continue;
    _put(out, k, _three(_get(b, k), _get(m, k), _get(t, k), _lower));
  }
}

// A three-way set of strings: an addition from either side is kept, a removal
// from either side wins.
List<String> _set3(List<String> b, List<String> m, List<String> t) {
  final removed = {...b.where((x) => !m.contains(x)), ...b.where((x) => !t.contains(x))};
  final out = <String>[];
  for (final x in [...m, ...t]) {
    if (!removed.contains(x) && !out.contains(x)) out.add(x);
  }
  return out;
}

int _permRank(Object? v) => identical(v, _absent) ? 0 : AiWriterPermission.fromWire(v).index;

/// The outcome of a settings merge: [ok] false is a conflict (both sides
/// changed a settings object this build can't read); otherwise [value] is the
/// merged settings (null: none).
typedef BoxSettingsMerge = ({bool ok, Object? value});

/// Merges three versions of a box's settings (each null when absent) by rule,
/// never conflicting over a settings object this build reads (N1):
/// - codes and tombstones merge as three-way sets: an addition from either side
///   is kept, a removal or revocation from either side wins (tombstones are a
///   union and never dropped);
/// - `owner` takes the side that changed it, and becomes the user (absent) when
///   both changed it;
/// - each scalar takes the side that changed it; both changed differently: the
///   more restrictive value (ask-before on, closed writes off, the lower Writer
///   permission);
/// - a code's level merges on its effective value (a legacy `autoCommit`
///   entry reads as write, so it and `steward.access` are one setting): the
///   side that changed it wins, the more restrictive when both did;
/// - `steward.text` takes the side that changed it, and is removed when both
///   changed it (so a replace is refused) or the box went to another steward;
/// - each entry of `steward.replaceOthers` takes the side that switched it, and
///   is off when both did ([_mergeReplaceOthers]);
/// - other keys take the side that changed them; a tie is broken the same way
///   on every machine.
///
/// A settings object of an unknown version is passed through when only one
/// side changed; both sides changing one is a conflict.
BoxSettingsMerge mergeBoxSettings(Object? base, Object? mine, Object? theirs) {
  if (_eq(mine, theirs)) return (ok: true, value: mine);
  if (_eq(base, mine)) return (ok: true, value: theirs);
  if (_eq(base, theirs)) return (ok: true, value: mine);
  if ((mine != null && !isKnownBoxSettings(mine)) || (theirs != null && !isKnownBoxSettings(theirs))) {
    return (ok: false, value: null);
  }
  final b = isKnownBoxSettings(base) ? _map(base) : <String, Object?>{};
  final m = _map(mine), t = _map(theirs);
  final out = <String, Object?>{'v': boxSettingsVersion};
  _put(out, 'owner', _three(_get(b, 'owner'), _get(m, 'owner'), _get(t, 'owner'), (_, _) => _absent));
  if (m['access'] is Map || t['access'] is Map || b['access'] is Map) {
    out['access'] = _mergeAccess(_map(b['access']), _map(m['access']), _map(t['access']));
  }
  if (m['steward'] is Map || t['steward'] is Map || b['steward'] is Map) {
    final owners = (b: _ownerKeysOf(b['owner']), m: _ownerKeysOf(m['owner']), t: _ownerKeysOf(t['owner']), merged: _ownerKeysOf(out['owner']));
    final st = _mergeSteward(_map(b['steward']), _map(m['steward']), _map(t['steward']), owners);
    if (st.isNotEmpty) out['steward'] = st;
  }
  if (m.containsKey('rollover') || t.containsKey('rollover') || b.containsKey('rollover')) {
    _put(out, 'rollover', _mergeRollover(_get(b, 'rollover'), _get(m, 'rollover'), _get(t, 'rollover')));
  }
  _others(out, b, m, t, const {'v', 'owner', 'access', 'steward', 'rollover'});
  return (ok: true, value: out);
}

// The rank of a rollover mode: the side that rolls over less wins a merge
// (off < size < steward). An absent or unknown mode reads as off.
int _modeRank(Object? v) => switch (v) {
  'size' => 1,
  'steward' => 2,
  _ => 0,
};

// The later of two `rollover.last` values by `at`, a tie by id.
Object? _laterLast(Object? x, Object? y) {
  if (identical(x, _absent) || x is! Map) return y;
  if (identical(y, _absent) || y is! Map) return x;
  final ax = x['at'] is num ? (x['at'] as num) : -1, ay = y['at'] is num ? (y['at'] as num) : -1;
  if (ax != ay) return ax > ay ? x : y;
  return '${x['id']}'.compareTo('${y['id']}') >= 0 ? x : y;
}

// Task 8: the `rollover` setting merges per key. `mode` and `limitKb`: the side
// that changed it wins; when both did, the side that rolls over less (off <
// size < steward; the larger limit). `last` takes the later `at` (a tie by id).
// Other keys take the side that changed them; a tie is broken canonically.
Object? _mergeRollover(Object? b, Object? m, Object? t) {
  if (_eq(m, t)) return m;
  if (_eq(b, m)) return t;
  if (_eq(b, t)) return m;
  final bm = _map(b), mm = _map(m), tm = _map(t);
  final out = <String, Object?>{};
  _put(out, 'mode', _three(_get(bm, 'mode'), _get(mm, 'mode'), _get(tm, 'mode'), (x, y) => _modeRank(x) <= _modeRank(y) ? x : y));
  _put(
    out,
    'limitKb',
    _three(_get(bm, 'limitKb'), _get(mm, 'limitKb'), _get(tm, 'limitKb'), (x, y) {
      final nx = x is num ? x : 0, ny = y is num ? y : 0;
      return nx >= ny ? x : y;
    }),
  );
  _put(out, 'last', _three(_get(bm, 'last'), _get(mm, 'last'), _get(tm, 'last'), _laterLast));
  _others(out, bm, mm, tm, const {'mode', 'limitKb', 'last'});
  return out.isEmpty ? _absent : out;
}

Map<String, Object?> _mergeAccess(Map<String, Object?> b, Map<String, Object?> m, Map<String, Object?> t) {
  final out = <String, Object?>{};
  Map<String, Map<String, Object?>> byId(Map<String, Object?> a) => {
    if (a['codes'] is List)
      for (final e in a['codes']! as List)
        if (e is Map && e['id'] is String) e['id']! as String: _map(e),
  };
  final bc = byId(b), mc = byId(m), tc = byId(t);
  final ids = _set3(bc.keys.toList(), mc.keys.toList(), tc.keys.toList());
  out['codes'] = [
    for (final id in ids)
      _three(bc[id] ?? _absent, mc[id] ?? _absent, tc[id] ?? _absent, restrictiveCodeEntry),
  ].where((e) => !identical(e, _absent)).toList();
  final revoked = <String>[];
  for (final x in [..._strings(m['revoked']), ..._strings(t['revoked']), ..._strings(b['revoked'])]) {
    if (!revoked.contains(x)) revoked.add(x);
  }
  if (revoked.isNotEmpty || m.containsKey('revoked') || t.containsKey('revoked')) out['revoked'] = revoked;
  _put(
    out,
    'writerPermission',
    _three(_get(b, 'writerPermission'), _get(m, 'writerPermission'), _get(t, 'writerPermission'), (x, y) => _permRank(x) <= _permRank(y) ? x : y),
  );
  _put(
    out,
    'askBeforeWrite',
    _three(_get(b, 'askBeforeWrite'), _get(m, 'askBeforeWrite'), _get(t, 'askBeforeWrite'), (x, y) => x == true ? x : y),
  );
  _put(
    out,
    'closedWrites',
    _three(_get(b, 'closedWrites'), _get(m, 'closedWrites'), _get(t, 'closedWrites'), (x, y) => x == true ? y : x),
  );
  _others(out, b, m, t, const {'codes', 'revoked', 'writerPermission', 'askBeforeWrite', 'closedWrites'});
  return out;
}

// The keys a settings `owner` value names: the steward id and the code of a
// steward owner (see [BoxSettings.ownedBy]); empty for the user.
Set<String> _ownerKeysOf(Object? owner) {
  if (owner is! Map || owner['kind'] != 'steward') return const {};
  return {
    if (owner['steward'] is String && (owner['steward']! as String).isNotEmpty) owner['steward']! as String,
    if (owner['code'] is String) owner['code']! as String,
  };
}

// Whether the owner keys [x] and [y] name one owner (none: the user).
bool _sameOwner(Set<String> x, Set<String> y) => x.isEmpty && y.isEmpty || x.any(y.contains);

// The owner keys of the base, the two sides and the merged result.
typedef _Owners = ({Set<String> b, Set<String> m, Set<String> t, Set<String> merged});

Map<String, Object?> _mergeSteward(Map<String, Object?> b, Map<String, Object?> m, Map<String, Object?> t, _Owners owners) {
  final out = <String, Object?>{};
  _mergeLevels(out, b, m, t, true, owners);
  final text = _three(_get(b, 'text'), _get(m, 'text'), _get(t, 'text'), (_, _) => _absent);
  // A mark stays with the steward that left it: it goes where any version that
  // holds it has another owner than the merged one (a reassign on one side).
  final moved = [(b, owners.b), (m, owners.m), (t, owners.t)].any(
    (v) => _eq(_get(v.$1, 'text'), text) && !_sameOwner(v.$2, owners.merged),
  );
  _put(out, 'text', moved ? _absent : text);
  _mergeReplaceOthers(out, _map(b[stewardReplaceOthersKey]), m, t);
  _others(out, b, m, t, const {'autoCommit', 'access', 'text', stewardReplaceOthersKey});
  return out;
}

// `steward.replaceOthers` of the merged object, per steward: on only as `true`.
// Against the common version [b] the side that switched it wins; without one
// (null, the user settles a conflict) it is on only where both sides have it on.
// A value this build doesn't know is off and stays off: it is dropped where the
// sides differ, and stays where they don't.
void _mergeReplaceOthers(Map<String, Object?> out, Map<String, Object?>? b, Map<String, Object?> mine, Map<String, Object?> theirs) {
  if (_eq(_get(mine, stewardReplaceOthersKey), _get(theirs, stewardReplaceOthersKey))) {
    _put(out, stewardReplaceOthersKey, _get(mine, stewardReplaceOthersKey));
    return;
  }
  final m = _map(mine[stewardReplaceOthersKey]), t = _map(theirs[stewardReplaceOthersKey]);
  final merged = <String, Object?>{};
  for (final k in ({...m.keys, ...t.keys}.toList()..sort())) {
    if (_eq(_get(m, k), _get(t, k))) {
      merged[k] = m[k];
      continue;
    }
    final mineOn = m[k] == true, theirsOn = t[k] == true;
    final on = b == null
        ? mineOn && theirsOn
        : _three(b[k] == true, mineOn, theirsOn, (_, _) => false) == true;
    if (on) merged[k] = true;
  }
  if (merged.isNotEmpty) out[stewardReplaceOthersKey] = merged;
}

// What one version of a box gives the steward of [code] (the same rule as
// [BoxSettings.levelFor] for one key): its `access` entry; else organize when
// [owner] names it; else write when the legacy `autoCommit` names it; else read.
StewardLevel _effectiveLevel(Map<String, Object?> st, String code, Set<String> owner) {
  final access = _map(st['access']);
  if (access.containsKey(code)) return StewardLevel.fromWire(access[code]) ?? StewardLevel.read;
  if (owner.contains(code)) return StewardLevel.organize;
  return _strings(st['autoCommit']).contains(code) ? StewardLevel.write : StewardLevel.read;
}

// What one version of a box gives the group [g] of keys that mean one steward
// (task 4b): the lowest stored entry among them; else organize when [owner]
// names one; else write when the auto-commit list does; else read.
StewardLevel _groupLevel(Map<String, Object?> st, Set<String> g, Set<String> owner) {
  final access = _map(st['access']);
  StewardLevel? lowest;
  for (final k in g) {
    if (!access.containsKey(k)) continue;
    final l = StewardLevel.fromWire(access[k]) ?? StewardLevel.read;
    lowest = lowest == null ? l : _lowerLevel(lowest, l);
  }
  if (lowest != null) return lowest;
  if (owner.any(g.contains)) return StewardLevel.organize;
  final auto = _strings(st['autoCommit']);
  return g.any(auto.contains) ? StewardLevel.write : StewardLevel.read;
}

// The stored entries of [g] this build can't tell (a level string from a newer
// build), as a comparable text; null when there are none.
String? _groupUnknown(Map<String, Object?> st, Set<String> g) {
  final access = _map(st['access']);
  final parts = [
    for (final k in g.toList()..sort())
      if (access.containsKey(k) && StewardLevel.fromWire(access[k]) == null) '$k=${jsonEncode(access[k])}',
  ];
  return parts.isEmpty ? null : parts.join(',');
}

// A side's stored `access` value for [code] as JSON when it is a level string
// this build doesn't know (from a newer build), else null.
String? _unknownLevel(Map<String, Object?> st, String code) {
  final access = _map(st['access']);
  if (!access.containsKey(code) || StewardLevel.fromWire(access[code]) != null) return null;
  return jsonEncode(access[code]);
}

StewardLevel _lowerLevel(StewardLevel x, StewardLevel y) => x.index <= y.index ? x : y;

// Merges the level of every key that isn't in the steward group (see
// [_mergeLevels]) on each version's effective level (0244): a legacy
// `autoCommit` entry and an `access` entry are one setting. The side that
// changed it wins; both changed it: the more restrictive. [threeWay] false has
// no base (a differing level is the more restrictive). A write that neither
// side stores in `access` stays in `autoCommit`; any level above read is stored.
void _mergeKeyLevels(
  Map<String, Object?> out,
  Map<String, Object?> b,
  Map<String, Object?> m,
  Map<String, Object?> t,
  bool threeWay,
  Set<String> group,
  List<String> auto,
  Map<String, Object?> access,
) {
  const owner = <String>{};
  final codes = <String>{
    ..._strings(b['autoCommit']),
    ..._strings(m['autoCommit']),
    ..._strings(t['autoCommit']),
    ..._map(b['access']).keys,
    ..._map(m['access']).keys,
    ..._map(t['access']).keys,
  }.difference(group).toList()..sort();
  for (final k in codes) {
    final lb = _effectiveLevel(b, k, owner), lm = _effectiveLevel(m, k, owner), lt = _effectiveLevel(t, k, owner);
    // An unknown stored level compares by its raw value and is kept where it
    // is the unchanged or the agreed one; only differing values are reduced to
    // the enum (an unknown reads as read).
    final ub = _unknownLevel(b, k), um = _unknownLevel(m, k), ut = _unknownLevel(t, k);
    bool same(StewardLevel x, String? ux, StewardLevel y, String? uy) => ux != null || uy != null ? ux == uy : x == y;
    final StewardLevel r;
    String? raw;
    if (same(lm, um, lt, ut)) {
      r = lm;
      raw = um;
    } else if (threeWay && same(lb, ub, lm, um)) {
      r = lt;
      raw = ut;
    } else if (threeWay && same(lb, ub, lt, ut)) {
      r = lm;
      raw = um;
    } else {
      // Both changed it: the lower level. An unknown value reads as read and is
      // not kept, so it never wins over a known level (a newer build may rank
      // it higher than this build can tell).
      r = _lowerLevel(lm, lt);
      raw = null;
    }
    final stored = _map(m['access']).containsKey(k) || _map(t['access']).containsKey(k);
    if (raw != null) {
      access[k] = jsonDecode(raw);
    } else if (r == StewardLevel.write && !stored) {
      auto.add(k);
    } else if (r != StewardLevel.read) {
      access[k] = r.wire;
    }
  }
}

// Merges the levels of a steward's keys (task 4b). The group G is every value
// of `owner.steward` and `owner.code` in the base and the two sides: the keys
// that mean one steward. G merges as one setting on each version's effective
// level for G ([_groupLevel]): the side that changed it wins; both changed it:
// the lower. The result is written under every key of G that a side stored (an
// explicit Organize stays explicit, 0249; an old-form Read against an implied
// Organize stays Read), and under every key of G when it is below what the
// merged owner implies or above what it does not. A write nobody stored in
// `access` stays in `autoCommit`. Every other key merges per key
// ([_mergeKeyLevels]) and counts at read time by lowest. [threeWay] false has
// no base (a differing level is the lower).
void _mergeLevels(
  Map<String, Object?> out,
  Map<String, Object?> b,
  Map<String, Object?> m,
  Map<String, Object?> t,
  bool threeWay,
  _Owners owners,
) {
  final g = {...owners.b, ...owners.m, ...owners.t};
  final auto = <String>[];
  final access = <String, Object?>{};
  _mergeKeyLevels(out, b, m, t, threeWay, g, auto, access);
  if (g.isNotEmpty) {
    final lb = _groupLevel(b, g, owners.b), lm = _groupLevel(m, g, owners.m), lt = _groupLevel(t, g, owners.t);
    final ub = _groupUnknown(b, g), um = _groupUnknown(m, g), ut = _groupUnknown(t, g);
    bool same(StewardLevel x, String? ux, StewardLevel y, String? uy) => ux != null || uy != null ? ux == uy : x == y;
    final StewardLevel r;
    Map<String, Object?>? verbatim;
    Map<String, Object?> storedOf(Map<String, Object?> st) => {
      for (final e in _map(st['access']).entries)
        if (g.contains(e.key)) e.key: e.value,
    };
    if (same(lm, um, lt, ut)) {
      r = lm;
      if (um != null) verbatim = storedOf(m);
    } else if (threeWay && same(lb, ub, lm, um)) {
      r = lt;
      if (ut != null) verbatim = storedOf(t);
    } else if (threeWay && same(lb, ub, lt, ut)) {
      r = lm;
      if (um != null) verbatim = storedOf(m);
    } else {
      // Both changed it: the lower level. An unknown value reads as read and is
      // not kept, so it never wins over a known level.
      r = _lowerLevel(lm, lt);
    }
    final storedKeys = {...storedOf(m).keys, ...storedOf(t).keys};
    if (verbatim != null) {
      access.addAll(verbatim);
    } else {
      final implied = owners.merged.any(g.contains) ? StewardLevel.organize : StewardLevel.read;
      final inAuto = {..._strings(m['autoCommit']), ..._strings(t['autoCommit'])}.where(g.contains).toList()..sort();
      final Set<String> keys;
      if (r != implied) {
        keys = r == StewardLevel.write && storedKeys.isEmpty && implied == StewardLevel.read && inAuto.isNotEmpty ? const {} : g;
        if (keys.isEmpty) auto.addAll(inAuto);
      } else if (implied == StewardLevel.organize) {
        keys = storedKeys;
      } else {
        keys = const {};
      }
      for (final k in keys.toList()..sort()) {
        access[k] = r.wire;
      }
    }
  }
  if (auto.isNotEmpty) out['autoCommit'] = auto..sort();
  if (access.isNotEmpty) out['access'] = access;
}

/// Merges the settings of the two versions of a conflicted box when the user
/// settles it (keep mine, keep theirs, an accepted merge), with no base: codes
/// and tombstones are a union, `autoCommit` keeps only what both sides have,
/// and where the two differ the more restrictive value wins (an owner or a
/// steward text that differs is removed). [ok] false: one side is a settings
/// object this build can't read, so the kept record is left as it is.
BoxSettingsMerge mergeBoxSettingsTwoWay(Object? mine, Object? theirs) {
  if (_eq(mine, theirs)) return (ok: true, value: mine);
  if ((mine != null && !isKnownBoxSettings(mine)) || (theirs != null && !isKnownBoxSettings(theirs))) {
    return (ok: false, value: null);
  }
  final m = _map(mine), t = _map(theirs);
  // As a three-way merge in which both sides changed everything they differ
  // in, except the sets: codes and tombstones are unions, auto-commit an
  // intersection.
  Object? pick(Object? x, Object? y, Object? Function(Object? x, Object? y) both) => _eq(x, y) ? x : both(x, y);
  final out = <String, Object?>{'v': boxSettingsVersion};
  _put(out, 'owner', pick(_get(m, 'owner'), _get(t, 'owner'), (_, _) => _absent));
  if (m['access'] is Map || t['access'] is Map) {
    final ma = _map(m['access']), ta = _map(t['access']);
    final a = <String, Object?>{};
    final codes = <String, Object?>{};
    for (final list in [ma['codes'], ta['codes']]) {
      if (list is! List) continue;
      for (final e in list) {
        if (e is! Map || e['id'] is! String) continue;
        final id = e['id']! as String;
        codes[id] = codes.containsKey(id) ? pick(codes[id], _map(e), restrictiveCodeEntry) : _map(e);
      }
    }
    a['codes'] = codes.values.where((e) => !identical(e, _absent)).toList();
    final revoked = <String>[];
    for (final x in [..._strings(ma['revoked']), ..._strings(ta['revoked'])]) {
      if (!revoked.contains(x)) revoked.add(x);
    }
    if (revoked.isNotEmpty) a['revoked'] = revoked;
    _put(
      a,
      'writerPermission',
      pick(_get(ma, 'writerPermission'), _get(ta, 'writerPermission'), (x, y) => _permRank(x) <= _permRank(y) ? x : y),
    );
    _put(a, 'askBeforeWrite', pick(_get(ma, 'askBeforeWrite'), _get(ta, 'askBeforeWrite'), (x, y) => x == true ? x : y));
    _put(a, 'closedWrites', pick(_get(ma, 'closedWrites'), _get(ta, 'closedWrites'), (x, y) => x == true ? y : x));
    for (final k in ({...ma.keys, ...ta.keys}.toList()..sort())) {
      if (const {'codes', 'revoked', 'writerPermission', 'askBeforeWrite', 'closedWrites'}.contains(k)) continue;
      _put(a, k, pick(_get(ma, k), _get(ta, k), _lower));
    }
    out['access'] = a;
  }
  if (m['steward'] is Map || t['steward'] is Map) {
    final ms = _map(m['steward']), ts = _map(t['steward']);
    final s = <String, Object?>{};
    _mergeLevels(s, const {}, ms, ts, false, (b: const <String>{}, m: _ownerKeysOf(m['owner']), t: _ownerKeysOf(t['owner']), merged: _ownerKeysOf(out['owner'])));
    _put(s, 'text', pick(_get(ms, 'text'), _get(ts, 'text'), (_, _) => _absent));
    _mergeReplaceOthers(s, null, ms, ts);
    for (final k in ({...ms.keys, ...ts.keys}.toList()..sort())) {
      if (k == 'autoCommit' || k == 'access' || k == 'text' || k == stewardReplaceOthersKey) continue;
      _put(s, k, pick(_get(ms, k), _get(ts, k), _lower));
    }
    if (s.isNotEmpty) out['steward'] = s;
  }
  if (m.containsKey('rollover') || t.containsKey('rollover')) {
    _put(out, 'rollover', _mergeRollover(_absent, _get(m, 'rollover'), _get(t, 'rollover')));
  }
  for (final k in ({...m.keys, ...t.keys}.toList()..sort())) {
    if (const {'v', 'owner', 'access', 'steward', 'rollover'}.contains(k)) continue;
    _put(out, k, pick(_get(m, k), _get(t, k), _lower));
  }
  return (ok: true, value: out);
}
