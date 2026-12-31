// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'closed_access.dart';

/// Whether a refused code is one this build can't use because of something
/// newer. It decides who may be told to update, so it says yes only for the
/// holder of a key: a record with the code's id and a readable hash that the
/// key matches, revoked nowhere and not expired. It reads and writes nothing
/// else than a call with a code does, and never decodes an encrypted box, a box
/// of another data version or one its page disallows.
extension NewerRecords on ClosedAccess {
  Future<bool> provenNewer(String token) async {
    final parsed = parseAiToken(token);
    if (parsed == null) return false;
    final id = parsed.id;
    final now = _clock();
    var newer = false;
    var refused = false;
    // Whether [e] is a record of this key.
    bool mine(Object? e) => e is Map && e['id'] == id && e['hash'] is String && aiKeyMatches(parsed.key, e['hash'] as String);
    // A record of this key, [unknown] when something in it is newer.
    void proven(Map<Object?, Object?> e, bool unknown) {
      final expires = e['expires'];
      final until = expires is String ? DateTime.tryParse(expires) : null;
      if (e['revoked'] != null || (expires != null && (until == null || !now.isBefore(until)))) refused = true;
      newer = newer || unknown;
    }

    // ---- ai-access.json ----
    // The box an older build's entry is for, when its tombstones must be seen.
    String? legacyBox;
    final file = File('${dataDir.path}${Platform.pathSeparator}$aiAccessFileName');
    if (await file.exists()) {
      final Object? codes;
      try {
        final bytes = await (await LockIdentity.of(dataDir)).readBytes(file.path);
        if (bytes == null) return false;
        codes = parseAiAccessJson(utf8.decode(bytes))['codes'];
      } on Object {
        return false; // what it revokes can't be told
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
        if (n.id == legacyBox && (!allowed || _aiBoxJson(n) == null)) return false;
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
          if (n.hasRepeatingConflict) return false;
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
          if ((revoked != null && revoked is! List) || copies.any((c) => c.binder == null)) return false;
          proven(m, StewardSettings.tryRead(json) == null || StewardCode.fromJson(m) == null);
        }
      }
    }

    // ---- steward boxes ----
    for (final b in _stewardBoxes(library)) {
      final data = b.data;
      if (data == null) continue;
      if (data.revoked.contains(id)) refused = true;
      final binder = b.page.location.binder!.id;
      if (inFile.contains(binder)) continue; // foreign
      final codes = data.json['codes'];
      for (final e in codes is List ? codes : const <Object?>[]) {
        if (!mine(e)) continue;
        final m = e as Map;
        if ((m['binder'] is String && m['binder'] != binder) || (m['box'] is String && m['box'] != b.box.id)) continue;
        proven(m, StewardCode.fromJson(m) == null);
      }
    }
    return newer && !refused;
  }
}
