// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../ai/ai_code_format.dart' show aiKeyHash;
import '../ai/box_settings.dart';
import '../binder/binder.dart';
import '../json/raw_json.dart';
import '../model/box_types.dart';
import '../model/page.dart';
import 'steward_rules.dart';

// The steward's settings in the binder file (curator stage 1, 0239 amended):
// the `steward` member of `noted-binder.json`. Only the app writes it, through
// the binder store's change path; the MCP server reads it.
//
// ```
// "steward":{"id","rules":{"document":{...}},"codes":[...],"revoked":[...],
//  "closedWrites":false,"defaultLevel":"read",
//  "curation":{"stage":null,"stageClose":"user","layout":"free","rollover":"steward"},
//  "inbox":{"page","box"},
//  "migratedFrom":{"box","rulesHash","closedWrites","retired"}}
// ```

/// The binder file's member that holds the steward's settings.
const String stewardMemberKey = 'steward';

Map<String, Object?> _map(Object? v) => v is Map
    ? {for (final e in v.entries) '${e.key}': e.value}
    : <String, Object?>{};

/// The `steward` member of a binder file.
extension BinderSteward on Binder {
  /// Whether the file has a `steward` member (readable or not).
  bool get hasStewardMember => fields.containsKey(stewardMemberKey);

  /// The member as JSON, or null when absent or not an object.
  Map<String, Object?>? get stewardJson {
    final raw = fields[stewardMemberKey];
    if (raw == null) return null;
    try {
      final v = raw.decode();
      return v is Map ? _map(v) : null;
    } on FormatException {
      return null;
    }
  }

  /// The member read as settings, or null when absent or unreadable.
  StewardSettings? get steward => StewardSettings.tryRead(stewardJson);

  /// A copy whose `steward` member is [json]. Every other field is kept as
  /// written.
  Binder withSteward(Map<String, Object?> json) {
    final raw = RawJson.encode(json);
    if (fields[stewardMemberKey] == raw) return this;
    return Binder.tryRead(fields.set(stewardMemberKey, raw))!;
  }
}

/// The SHA-256 (lowercase hex) of a rules document's canonical JSON
/// (`migratedFrom.rulesHash`).
String stewardRulesHash(Map<String, Object?> rules) =>
    aiKeyHash(stewardCanonicalJson(rules));

/// Where the settings came from: the steward box they were migrated from.
final class StewardMigratedFrom {
  const StewardMigratedFrom(this.json);

  final Map<String, Object?> json;

  static StewardMigratedFrom? tryRead(Object? json) {
    if (json is! Map || json['box'] is! String) return null;
    return StewardMigratedFrom(_map(json));
  }

  /// The id of the migrated box.
  String get box => json['box']! as String;

  /// The hash of the box's rules at the last merge.
  String? get rulesHash =>
      json['rulesHash'] is String ? json['rulesHash']! as String : null;

  /// The box's closed-writes switch at the last merge or mirror.
  bool get closedWrites => json['closedWrites'] == true;

  /// The box was deleted or moved out of the binder by this build (rule 4).
  bool get retired => json['retired'] == true;

  StewardMigratedFrom withClosedWrites(bool v) =>
      StewardMigratedFrom({...json, 'closedWrites': v});
  StewardMigratedFrom withRetired(bool v) =>
      StewardMigratedFrom({...json, 'retired': v});
}

/// The curation settings (`steward.curation`). Unknown keys are kept.
final class StewardCuration {
  const StewardCuration(this.json);

  final Map<String, Object?> json;

  /// The active stage, or null.
  String? get stage =>
      json['stage'] is String ? json['stage']! as String : null;

  /// Who may close a stage: `user` or `steward`.
  String get stageClose => json['stageClose'] == 'steward' ? 'steward' : 'user';

  /// The layout mode: `free` or `managed`.
  String get layout => json['layout'] == 'managed' ? 'managed' : 'free';

  /// The default rollover: `steward`, `size` or `off`.
  String get rollover => switch (json['rollover']) {
    'size' => 'size',
    'off' => 'off',
    _ => 'steward',
  };
}

/// The steward's settings in the binder file.
final class StewardSettings {
  const StewardSettings(this.json);

  /// New settings for a binder that never had a steward box: empty rules, no
  /// codes, closed writes off, the default level Read.
  factory StewardSettings.fresh(String id) => StewardSettings({
    'id': id,
    ...StewardBoxData.empty().json,
    'defaultLevel': 'read',
  });

  /// Reads [json], or null when it isn't an object with an id and a rules
  /// document.
  static StewardSettings? tryRead(Object? json) {
    if (json is! Map || json['id'] is! String) return null;
    final rules = json['rules'];
    if (rules is! Map || rules['document'] is! Map) return null;
    return StewardSettings(_map(json));
  }

  final Map<String, Object?> json;

  /// The record id the codes are bound to (the migrated box's id).
  String get id => json['id']! as String;

  /// The rules, codes, tombstones and closed-writes switch, read as a steward
  /// box's data (the same keys and meaning).
  StewardBoxData get data => StewardBoxData(json);

  /// The level written into note and flow boxes by "Apply to existing
  /// boxes". Never read when a code is verified.
  StewardLevel get defaultLevel =>
      json['defaultLevel'] == 'write' ? StewardLevel.write : StewardLevel.read;

  StewardCuration get curation => StewardCuration(_map(json['curation']));

  /// The inbox box the settings name, or null.
  ({String page, String box})? get inbox {
    final i = json['inbox'];
    if (i is! Map || i['page'] is! String || i['box'] is! String) return null;
    return (page: i['page']! as String, box: i['box']! as String);
  }

  StewardMigratedFrom? get migratedFrom =>
      StewardMigratedFrom.tryRead(json['migratedFrom']);

  StewardSettings _with(String key, Object? value) =>
      StewardSettings({...json, key: value});

  StewardSettings withData(StewardBoxData d) => StewardSettings({
    ...json,
    'rules': d.json['rules'],
    'codes': d.json['codes'] ?? <Object?>[],
    'revoked': d.json['revoked'] ?? <Object?>[],
    'closedWrites': d.closedWrites,
  });

  StewardSettings withRules(Map<String, Object?> rules) =>
      _with('rules', rules);
  StewardSettings withCode(Map<String, Object?> entry) =>
      withData(data.withCode(entry));
  StewardSettings withRevoked(Iterable<String> ids) =>
      withData(data.withRevoked(ids));
  StewardSettings withClosedWrites(bool v) => _with('closedWrites', v);
  StewardSettings withDefaultLevel(StewardLevel l) =>
      _with('defaultLevel', l == StewardLevel.write ? 'write' : 'read');
  StewardSettings withCuration(String key, Object? value) =>
      _with('curation', {...curation.json, key: value});
  StewardSettings withInbox(String page, String box) =>
      _with('inbox', {'page': page, 'box': box});
  StewardSettings withMigratedFrom(StewardMigratedFrom m) =>
      _with('migratedFrom', m.json);

  /// The ids of the codes entered here (live or tombstoned) and bound to this
  /// steward in binder [binderId].
  Set<String> heldCodes(String binderId) => {
    for (final c in data.codes)
      if (c.boundTo(box: id, binder: binderId)) c.id,
  };

  /// Whether a code bound to this steward in [binderId] is live.
  bool hasLiveCode(String binderId) =>
      heldCodes(binderId).any((c) => !data.revoked.contains(c));

  /// This steward as ownership and levels see it (task 4b).
  StewardRef ref(String binderId) {
    final held = heldCodes(binderId);
    return StewardRef(id: id, held: held, live: held.difference(data.revoked));
  }

  /// The settings of a new steward that takes over after the last live code
  /// was revoked (task 4b): a fresh [newId], `migratedFrom` removed (the old
  /// box and its codes are foreign now), everything else kept: the rules, the
  /// tombstones, closed writes, the default level, the curation and the inbox.
  /// The old codes stay as entries, bound to the old id and revoked.
  StewardSettings endedFor(String newId) {
    final j = {...json, 'id': newId}..remove('migratedFrom');
    return StewardSettings(j);
  }

  /// The settings with [revoked] added and, when [closedOff], closed writes
  /// off: a restriction never loosens anything.
  StewardSettings restricted({
    Iterable<String> revoked = const [],
    bool closedOff = false,
  }) {
    var s = this;
    if (revoked.any((r) => !data.revoked.contains(r))) {
      s = s.withRevoked(revoked);
    }
    if (closedOff && data.closedWrites) s = s.withClosedWrites(false);
    return s;
  }

  bool equals(StewardSettings other) => stewardJsonEquals(json, other.json);
}

/// Whether the steward box [box], or a version recorded in its conflicts at
/// any depth, is marked encrypted ([isEncryptedBox]). None of its data is then
/// decoded, here or by a codec, and it authorizes nothing. Only headers are
/// read, those of a node Noted doesn't own too: the versions inside one are
/// reached all the same ([BoxRecord.conflictsAtEveryDepth]).
bool stewardBoxIsEncrypted(BoxRecord box) =>
    isEncryptedBox(box) || _recordsEncrypted(box.noted['conflicts']);

bool _recordsEncrypted(RawJson? conflicts) {
  for (final entry in _itemsOf(conflicts)) {
    for (final node in _membersOf(entry, 'node')) {
      for (final noted in _membersOf(node, 'noted')) {
        if (_membersOf(noted, 'encrypted').isNotEmpty ||
            _membersOf(noted, 'cipher').isNotEmpty ||
            _membersOf(noted, 'type').any((t) => '${t.decode()}'.contains('encrypt')) ||
            _membersOf(noted, 'conflicts').any(_recordsEncrypted)) {
          return true;
        }
      }
    }
  }
  return false;
}

// The items of the array [raw]; none when it isn't one, or doesn't read or is
// too deep ([BoxRecord.hasRepeatingConflict] tells).
List<RawJson> _itemsOf(RawJson? raw) {
  if (raw == null || !raw.isArray) return const [];
  try {
    return JsonSpanReader.readArray(raw.text);
  } on FormatException {
    return const [];
  }
}

// Every member [name] of the object [raw], one written twice too; none as in
// [_itemsOf].
List<RawJson> _membersOf(RawJson raw, String name) {
  if (!raw.isObject) return const [];
  try {
    return [
      for (final (k, v) in RawObject.parse(raw.text).entries)
        if (k == name) v,
    ];
  } on FormatException {
    return const [];
  }
}

/// The decoded versions of the steward box [box]: its data, then each version
/// recorded in its conflicts at any depth, each before those inside it, at the
/// data version this build reads. A recorded version only ever restricts. One
/// that doesn't decode is left out, and every version of a box that
/// [stewardBoxIsEncrypted]; [StewardBoxVersions.unreadable] says one
/// was.
typedef StewardBoxVersions = ({List<StewardBoxData> versions, bool unreadable});

/// See [StewardBoxVersions]. Only for a box whose type its page allows (the
/// caller gates first, rule 6).
StewardBoxVersions stewardBoxVersionsOf(BoxRecord box) {
  if (stewardBoxIsEncrypted(box)) return (versions: const [], unreadable: true);
  final out = <StewardBoxData>[];
  // A record with a field twice is refused, so it isn't among the conflicts;
  // one deeper than is read counts the same.
  var bad = box.hasRepeatingConflict;
  StewardBoxData? decode(BoxRecord b) {
    if (b.typeId != stewardBoxTypeId || b.dataVersion != stewardBoxVersion) {
      return null;
    }
    final raw = b.data;
    if (raw == null) return null;
    try {
      return StewardBoxData.decode(raw.decode());
    } on Object {
      return null;
    }
  }

  final main = decode(box);
  if (main == null) {
    bad = true;
  } else {
    out.add(main);
  }
  for (final c in box.conflictsAtEveryDepth) {
    final raw = c.node;
    if (raw == null) continue;
    try {
      final other = readNode(raw, fallbackId: box.id);
      if (other is! BoxRecord) continue;
      final d = decode(other);
      if (d == null) {
        bad = true;
      } else {
        out.add(d);
      }
    } on Object {
      bad = true;
    }
  }
  return (versions: out, unreadable: bad);
}

/// What the migrated box contributes (rule 3): every tombstone of every
/// version, and closed writes off when any version has them off while
/// [baselineClosedWrites] (`migratedFrom.closedWrites`) is on.
({Set<String> revoked, bool closedOff}) stewardBoxRestrictions(
  Iterable<StewardBoxData> versions, {
  required bool baselineClosedWrites,
}) {
  final revoked = <String>{};
  var off = false;
  for (final v in versions) {
    revoked.addAll(v.revoked);
    if (baselineClosedWrites && !v.closedWrites) off = true;
  }
  return (revoked: revoked, closedOff: off);
}

/// Migration step 2: the `steward` member after migrating the steward box
/// [boxId] whose saved versions are [versions] (its data first), given the
/// member stored now ([existing], or null). A new member copies the box's id,
/// rules, codes, tombstones and closed-writes switch; an existing one takes
/// only the box's restrictions (rule 3). `migratedFrom` names the box; on an
/// existing member for the same box its rules hash and `retired` are kept,
/// and its closed-writes baseline follows the box once the box's restriction
/// is merged. Null: the result equals [existing], nothing to write.
Map<String, Object?>? stewardMigration({
  required Map<String, Object?>? existing,
  required String boxId,
  required List<StewardBoxData> versions,
}) {
  final box = versions.first;
  final current = StewardSettings.tryRead(existing);
  StewardSettings next;
  if (current == null) {
    next = StewardSettings({
      'id': boxId,
      'rules': box.json['rules'],
      'codes': box.json['codes'] is List ? box.json['codes'] : <Object?>[],
      'revoked': box.revoked.toList(),
      'closedWrites': box.closedWrites,
      'defaultLevel': 'read',
    });
    // Tombstones in conflict versions count too.
    next = next.restricted(
      revoked: stewardBoxRestrictions(
        versions,
        baselineClosedWrites: false,
      ).revoked,
    );
    next = next.withMigratedFrom(
      StewardMigratedFrom({
        'box': boxId,
        'rulesHash': stewardRulesHash(box.rules),
        'closedWrites': box.closedWrites,
        'retired': false,
      }),
    );
  } else {
    final from = current.migratedFrom;
    final same = from != null && from.box == boxId;
    final r = stewardBoxRestrictions(
      versions,
      baselineClosedWrites: same && from.closedWrites,
    );
    next = current.restricted(revoked: r.revoked, closedOff: r.closedOff);
    next = next.withMigratedFrom(
      same
          ? from.withClosedWrites(box.closedWrites)
          : StewardMigratedFrom({
              'box': boxId,
              'rulesHash': stewardRulesHash(box.rules),
              'closedWrites': box.closedWrites,
              'retired': false,
            }),
    );
  }
  if (current != null && current.equals(next)) return null;
  return next.json;
}

/// [boxSettingsWithDefaultLevel] for the steward [s] (task 4b): [level] is
/// written by the one write rule ([boxSettingsWithStewardLevelFor]) into a box
/// where no entry under any of its keys, no held code in the legacy list and no
/// ownership gives the steward a level. Null: nothing changes, or settings of
/// an unknown version.
Map<String, Object?>? boxSettingsWithDefaultLevelFor(
  Object? settings,
  StewardRef s,
  StewardLevel level,
) {
  if (settings != null && !isKnownBoxSettings(settings)) return null;
  final cur = BoxSettings.read(settings ?? {'v': boxSettingsVersion});
  if (cur == null || level == StewardLevel.read) return null;
  if (cur.storesLevelFor(s) ||
      cur.ownedBy(s) ||
      s.held.any(cur.autoCommit.contains)) {
    return null;
  }
  return boxSettingsWithStewardLevelFor(settings, s, level);
}

/// The box settings [settings] with [level] stored for each of [codes] that
/// stores no level there ("Apply to existing boxes"): a code with an entry in
/// `steward.access`, in the legacy auto-commit list or owning the box is left
/// as it is. Null: nothing changes, or settings of an unknown version.
Map<String, Object?>? boxSettingsWithDefaultLevel(
  Object? settings,
  Iterable<String> codes,
  StewardLevel level,
) {
  if (settings != null && !isKnownBoxSettings(settings)) return null;
  final s = BoxSettings.read(settings ?? {'v': boxSettingsVersion});
  if (s == null) return null;
  Object? out = settings;
  var changed = false;
  for (final code in codes) {
    if (s.stewardAccess.containsKey(code) ||
        s.autoCommit.contains(code) ||
        s.ownerCode == code) {
      continue;
    }
    if (level == StewardLevel.read) continue;
    out = boxSettingsWithStewardLevel(out, code, level);
    changed = true;
  }
  return changed ? out! as Map<String, Object?> : null;
}
