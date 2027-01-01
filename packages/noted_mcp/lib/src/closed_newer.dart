// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'closed_access.dart';

/// Where a token's key was found ([NewerRecords.keyProof]): an AI code's record
/// ([ai]), a steward's ([steward]), and whether something in one is newer than
/// this build.
typedef KeyProof = ({bool newer, bool ai, bool steward});

/// Who may be told that Noted must be updated: only the holder of a key.
extension NewerRecords on ClosedAccess {
  /// The records that hold the key of [token], approved or not; null without a
  /// record with its id and a hash its key matches, or when one is revoked or
  /// expired. It only chooses the text of a refusal: it grants, records and
  /// logs nothing. An encrypted box, one its page disallows or one of another
  /// data version is never decoded. A steward box of a newer version, or a
  /// newer version recorded in one, leaves what it revoked unknown: no steward
  /// code of its binder is proven (0211, 0331, 0332).
  Future<KeyProof?> keyProof(String token) async {
    final parsed = parseAiToken(token);
    if (parsed == null) return null;
    final id = parsed.id;
    final now = _clock();
    var newer = false;
    var ai = false;
    var steward = false;
    var refused = false;
    // The binders of the steward records that hold the key, and those with a
    // steward box or recorded version newer than this build.
    final stewardOf = <String>{};
    final unread = <String>{};
    // Whether [e] is a record of this key.
    bool mine(Object? e) => e is Map && e['id'] == id && e['hash'] is String && aiKeyMatches(parsed.key, e['hash'] as String);
    // A record of this key, [unknown] when something in it is newer.
    void proven(Map<Object?, Object?> e, bool unknown, {String? binder}) {
      final expires = e['expires'];
      final until = expires is String ? DateTime.tryParse(expires) : null;
      if (e['revoked'] != null || (expires != null && (until == null || !now.isBefore(until)))) refused = true;
      newer = newer || unknown;
      steward = steward || binder != null;
      ai = ai || binder == null;
      if (binder != null) stewardOf.add(binder);
    }

    // ---- ai-access.json ----
    // The box an older build's entry is for, when its tombstones must be seen.
    String? legacyBox;
    final file = File('${dataDir.path}${Platform.pathSeparator}$aiAccessFileName');
    if (await file.exists()) {
      final Object? codes;
      try {
        final bytes = await (await LockIdentity.of(dataDir)).readBytes(file.path);
        if (bytes == null) return null;
        codes = parseAiAccessJson(utf8.decode(bytes))['codes'];
      } on Object {
        return null; // what it revokes can't be told
      }
      for (final e in codes is List ? codes : const <Object?>[]) {
        if (e is! Map || e['id'] != id) continue;
        if (e['revoked'] != null) refused = true;
        // A moved entry keeps only this computer's fields: the box decides.
        if (e['movedToDocument'] == true || !mine(e)) continue;
        final target = e['target'];
        if (target is Map && target['kind'] == AiCodeTargetKind.box.wire) legacyBox = '${target['id']}';
        proven(e, AiCodeRole.fromWire(e['role']) == null || AiCode.fromJson(e)?.target.kind == null);
      }
    }

    final library = await NotedLibrary.load(dataDir);

    // ---- the settings of AI boxes ----
    for (final p in library.pages) {
      for (final n in p.page.nodes) {
        if (n is! BoxRecord || n.typeId != aiBoxTypeId) continue;
        final allowed = _typeAllowed(library, p, aiBoxTypeId);
        // Its tombstones can't be seen.
        if (n.id == legacyBox && (!allowed || _aiBoxJson(n) == null)) return null;
        if (!allowed) continue;
        final settings = _settingsOf(n);
        if (revokedOver(settingsVersions(n, _settingsOf)).contains(id)) refused = true;
        // A sealed box's codes are inert.
        final granting = grantingSettings(n, settings);
        if (granting is! Map || !isKnownBoxSettings(granting)) continue;
        final access = granting['access'];
        final codes = access is Map ? access['codes'] : null;
        for (final e in codes is List ? codes : const <Object?>[]) {
          if (!mine(e)) continue;
          final m = e as Map;
          // Bound to another record: a copy, which grants nothing.
          if ((m['box'] is String && m['box'] != n.id) || (m['page'] is String && m['page'] != p.id)) continue;
          if (n.hasRepeatingConflict) return null;
          proven(m, AiCodeRole.fromWire(m['role']) == null || BoxSettingsCode.fromJson(m) == null);
        }
      }
    }

    // ---- the steward in the binder file, and its copies ----
    final identity = await LockIdentity.of(dataDir);
    final first = <String>{};
    final inFile = <String>{};
    for (final l in library.binders) {
      final binder = l.binder!;
      final isFirst = first.add(binder.id);
      if (isFirst && binder.hasStewardMember) inFile.add(binder.id);
      final copies = await NotedLibrary.stewardCopies(identity, l.path);
      for (final b in [binder, for (final c in copies) ?c.binder]) {
        if (b.id != binder.id) continue;
        final json = b.stewardJson;
        final revoked = json?['revoked'];
        if (revoked is List && revoked.contains(id)) refused = true;
        // Only the first folder's file grants.
        if (json == null || !isFirst || !identical(b, binder)) continue;
        final codes = json['codes'];
        for (final e in codes is List ? codes : const <Object?>[]) {
          if (!mine(e)) continue;
          final m = e as Map;
          if ((m['binder'] is String && m['binder'] != b.id) || (m['box'] is String && json['id'] is String && m['box'] != json['id'])) continue;
          // Revocations in an unknown shape, or in a copy that can't be read.
          if ((revoked != null && revoked is! List) || copies.any((c) => c.binder == null)) return null;
          proven(m, StewardSettings.tryRead(json) == null || StewardCode.fromJson(m) == null, binder: b.id);
        }
      }
    }

    // ---- steward boxes ----
    for (final b in _stewardBoxes(library)) {
      final box = b.box;
      final binder = b.page.location.binder!.id;
      if (box.dataVersion > stewardBoxVersion) unread.add(binder);
      // Never an encrypted box, or one its page disallows.
      final open = !stewardBoxIsEncrypted(box) && _typeAllowed(library, b.page, stewardBoxTypeId);
      // A recorded other version's tombstones count. Its header tells its
      // version, whether or not the box may be decoded.
      for (final c in box.conflictsAtEveryDepth) {
        final raw = c.node;
        if (raw == null) continue;
        final CanvasNode other;
        try {
          other = readNode(raw, fallbackId: box.id);
        } on Object {
          continue;
        }
        if (other is! BoxRecord || other.typeId != stewardBoxTypeId) continue;
        if (other.dataVersion > stewardBoxVersion) unread.add(binder);
        final theirs = open ? _boxJson(other, stewardBoxTypeId, stewardBoxVersion) : null;
        final gone = theirs?['revoked'];
        if (gone is List && gone.contains(id)) refused = true;
      }
      final data = b.data?.json;
      if (data == null) continue;
      final revoked = data['revoked'];
      if (revoked is List && revoked.contains(id)) refused = true;
      if (inFile.contains(binder)) continue; // foreign
      final codes = data['codes'];
      for (final e in codes is List ? codes : const <Object?>[]) {
        if (!mine(e)) continue;
        final m = e as Map;
        if ((m['binder'] is String && m['binder'] != binder) || (m['box'] is String && m['box'] != box.id)) continue;
        // Its tombstones can't be told.
        if (box.hasRepeatingConflict || (revoked != null && revoked is! List)) return null;
        proven(m, StewardCode.fromJson(m) == null, binder: binder);
      }
    }
    return refused || stewardOf.any(unread.contains) || !(ai || steward) ? null : (newer: newer, ai: ai, steward: steward);
  }
}
