// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'ai_access_read.dart';
import 'ai_code.dart';
import 'ai_token.dart';
import '../steward/steward_rules.dart' show StewardApproval;
import 'box_settings.dart';
import 'locked_file.dart';

export 'ai_access_read.dart' show AiAccessUnreadable, aiAccessFileName, aiAccessFormat;
export 'locked_file.dart' show FileLockTimeout;

/// The contents of `ai-access.json`, edited in place.
///
/// ```json
/// {"format":1,
///  "codes":[{"id":"…","target":{"kind":"box","id":"…","page":"…"},
///            "role":"writer","label":"…","hash":"…","created":"ISO",
///            "lastUsed":"ISO|null","expires":"ISO|null","approved":"ISO|null",
///            "revoked":"ISO (only once revoked)",
///            "sessions":[…kept as written, no longer used…]}],
///  "boxes":{"<boxId>":{"askBeforeWrite":true,"writerPermission":"edit",
///                      "closedWrites":true}}}
/// ```
///
/// Fields this build doesn't know, at any of these levels, are kept when the
/// file is written back; so are code entries it can't read.
final class AiAccessDoc {
  AiAccessDoc._(this._json);

  /// A document with no codes: what a missing file means.
  factory AiAccessDoc.empty() => AiAccessDoc._({'format': aiAccessFormat, 'codes': <Object?>[]});

  /// Parses file text. Throws [AiAccessUnreadable] if it isn't a JSON object
  /// with `format` 1.
  factory AiAccessDoc.parse(String text) => AiAccessDoc._(parseAiAccessJson(text));

  final Map<String, Object?> _json;

  List<Object?> get _codeList {
    final v = _json['codes'];
    if (v is List<Object?>) return v;
    final fresh = <Object?>[...?(v as List?)];
    _json['codes'] = fresh;
    return fresh;
  }

  /// The codes this build can read, in file order.
  List<AiCode> get codes => [
    for (final e in _codeList) ?AiCode.fromJson(e),
  ];

  AiCode? code(String id) {
    for (final c in codes) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// Replaces the code with [c]'s id, in place, or adds it at the end.
  void put(AiCode c) {
    final list = _codeList;
    for (var i = 0; i < list.length; i++) {
      final e = list[i];
      if (e is Map && e['id'] == c.id) {
        list[i] = c.toJson();
        return;
      }
    }
    list.add(c.toJson());
  }

  /// Removes the code [id]. Returns whether there was one.
  bool remove(String id) {
    final before = _codeList.length;
    _codeList.removeWhere((e) => e is Map && e['id'] == id);
    return _codeList.length != before;
  }

  /// Marks the code [id] revoked at [now]. Returns whether there was a live
  /// one.
  bool revoke(String id, DateTime now) {
    final c = code(id);
    if (c == null || c.isRevoked) return false;
    put(c.copyWith(revoked: now.toUtc()));
    return true;
  }

  /// Issues a code (see [issueAiCode]), adding it to the document and
  /// retiring the box's old Writer. Returns the one-time code string and the
  /// record.
  AiIssuedCode issue({
    required AiCodeTarget target,
    required AiCodeRole role,
    required String label,
    DateTime? expires,
    DateTime? now,
  }) {
    final list = codes;
    final result = issueAiCode(list, target: target, role: role, label: label, expires: expires, now: now);
    // The retired Writers come back from the list marked revoked.
    for (final c in list) {
      if (result.retired.contains(c.id)) put(c);
    }
    put(result.record);
    return result;
  }

  /// Checks a code against this document.
  AiCodeVerdict verify(String code, DateTime now) => verifyAiCode(code, codes, now);

  /// This machine's row for the code [id] (see [AiLocalRow]), or null.
  AiLocalRow? localRow(String id) => _view.localRow(id);

  /// What the code [id] was approved under here for [boxId]: its row's record;
  /// for an older build's entry without one (not yet marked moved), this file's
  /// settings for the box; else the narrowest.
  AiGrantedUnder grantedUnderOf(String id, String boxId) =>
      localRow(id)?.grantedUnder ?? (code(id) != null ? legacyGrantedUnder(boxId) : AiGrantedUnder.narrowest);

  /// This machine's approval of the Organize code [code] (0239), or null.
  StewardApproval? stewardApproval(String code) => _view.stewardApproval(code);

  /// Every Organize code approval on this machine.
  List<StewardApproval> get stewardApprovals => _view.stewardApprovals;

  /// The level of box [box] on page [page] confirmed here for the steward
  /// [steward] of binder [binderId] (0244, task 4b).
  StewardLevel confirmedStewardLevel(StewardRef steward, {required String binderId, required String page, required String box}) =>
      _view.confirmedStewardLevel(steward, binderId: binderId, page: page, box: box);

  /// Whether replacing others' text in that box is confirmed here for the
  /// steward ([stewardReplaceConfirmedOf]).
  bool confirmedStewardReplace(StewardRef steward, {required String binderId, required String page, required String box}) =>
      _view.confirmedStewardReplace(steward, binderId: binderId, page: page, box: box);

  /// Changes this machine's row for the code [id]: an older build's entry in
  /// place (only its local fields should change), or a local-only row
  /// (`"local": true`, no hash, which older builds skip), added when there is
  /// none.
  void putLocal(String id, Map<String, Object?> Function(Map<String, Object?> row) change) {
    final list = _codeList;
    for (var i = 0; i < list.length; i++) {
      final e = list[i];
      if (e is Map && e['id'] == id) {
        list[i] = change({for (final x in e.entries) '${x.key}': x.value});
        return;
      }
    }
    list.add(change({'id': id, 'local': true}));
  }

  /// Removes the local-only row of the code [id]; an older build's entry is
  /// marked revoked instead, so its history stays. Returns whether there was
  /// a row.
  bool dropLocal(String id, DateTime now) {
    final row = localRow(id);
    if (row == null) return false;
    if (code(id) != null) {
      revoke(id, now);
      return true;
    }
    return remove(id);
  }

  AiAccessView get _view => AiAccessView.of(_json);

  Map<String, Object?>? _box(String boxId) {
    final boxes = _json['boxes'];
    if (boxes is! Map) return null;
    final b = boxes[boxId];
    return b is Map ? b.cast<String, Object?>() : null;
  }

  /// Whether every write to [boxId] asks the user first.
  bool askBeforeWrite(String boxId) => _view.askBeforeWrite(boxId);

  /// The Writer permission of [boxId] (append unless set).
  AiWriterPermission writerPermission(String boxId) => _view.writerPermission(boxId);

  /// [AiAccessView.legacyGrantedUnder].
  AiGrantedUnder legacyGrantedUnder(String boxId) => _view.legacyGrantedUnder(boxId);

  /// Whether [boxId] takes writes while Noted is closed (see
  /// [AiAccessView.closedWrites]: false whenever it asks before each write).
  bool closedWrites(String boxId) => _view.closedWrites(boxId);

  /// Sets [askBeforeWrite] for [boxId]. Other settings of the box are kept;
  /// turning it off removes the entry if nothing else is in it.
  void setAskBeforeWrite(String boxId, bool value) =>
      _setBoxKey(boxId, 'askBeforeWrite', value ? true : null);

  /// Sets the Writer permission of [boxId]. [AiWriterPermission.append], the
  /// default, removes the key.
  void setWriterPermission(String boxId, AiWriterPermission value) =>
      _setBoxKey(boxId, 'writerPermission', value == AiWriterPermission.append ? null : value.wire);

  /// Sets whether [boxId] takes writes while Noted is closed. The stored
  /// switch is kept even while [askBeforeWrite] is on (it has no effect
  /// then).
  void setClosedWrites(String boxId, bool value) =>
      _setBoxKey(boxId, 'closedWrites', value ? true : null);

  // Sets [key] of the box entry, or removes it for a null [value]; the entry
  // goes when nothing else is in it. Other keys are kept.
  void _setBoxKey(String boxId, String key, Object? value) {
    final boxes = <String, Object?>{
      if (_json['boxes'] is Map) for (final e in (_json['boxes']! as Map).entries) e.key as String: e.value,
    };
    final entry = <String, Object?>{...?_box(boxId)};
    if (value != null) {
      entry[key] = value;
    } else {
      entry.remove(key);
    }
    if (entry.isEmpty) {
      boxes.remove(boxId);
    } else {
      boxes[boxId] = entry;
    }
    if (boxes.isEmpty) {
      _json.remove('boxes');
    } else {
      _json['boxes'] = boxes;
    }
  }

  /// The file text.
  String encode() => '${const JsonEncoder.withIndent('  ').convert(_json)}\n';
}

/// Reads and modifies `ai-access.json`.
///
/// Every call reads the file again, so a revoke, or another Noted instance,
/// takes effect on the next request. A missing file means no codes; a file
/// that exists but can't be read ([AiAccessUnreadable]) means no code is
/// accepted and nothing is written.
final class AiAccessStore {
  const AiAccessStore(this.file);

  final File file;

  /// The current document. Throws [AiAccessUnreadable].
  AiAccessDoc read() {
    final String text;
    try {
      text = file.readAsStringSync();
    } on PathNotFoundException {
      return AiAccessDoc.empty();
    } on FileSystemException catch (e) {
      if (!file.existsSync()) return AiAccessDoc.empty();
      throw AiAccessUnreadable('cannot read: ${e.message}');
    } on FormatException catch (e) {
      throw AiAccessUnreadable('not valid text: ${e.message}');
    }
    return AiAccessDoc.parse(text);
  }

  /// Runs [change] on the current document and writes it back atomically
  /// (a temporary file renamed over the file). Throws [AiAccessUnreadable]
  /// without writing if the file can't be read.
  ///
  /// The read-modify-write holds an exclusive lock (`ai-access.json.lock`),
  /// so two Noted processes can't lose each other's change; the app's
  /// single-instance guard covers the common case. Throws [FileLockTimeout]
  /// (treat as busy) if the lock can't be taken in about two seconds.
  T update<T>(T Function(AiAccessDoc doc) change) => withFileLock(file, () {
    final doc = read();
    final result = change(doc);
    writeFileAtomically(file, doc.encode());
    return result;
  });

  /// The codes this build can read.
  List<AiCode> codes() => read().codes;

  /// This machine's approval of the Organize code [code] (0239), or null.
  StewardApproval? stewardApproval(String code) => read().stewardApproval(code);

  /// The level of box [box] on page [page] confirmed here for the steward
  /// [steward] of binder [binderId] (task 4b). Throws [AiAccessUnreadable].
  StewardLevel confirmedStewardLevel(StewardRef steward, {required String binderId, required String page, required String box}) =>
      read().confirmedStewardLevel(steward, binderId: binderId, page: page, box: box);

  /// Issues a code. See [AiAccessDoc.issue].
  AiIssuedCode issue({
    required AiCodeTarget target,
    required AiCodeRole role,
    required String label,
    DateTime? expires,
    DateTime? now,
  }) => update(
    (d) => d.issue(target: target, role: role, label: label, expires: expires, now: now),
  );

  /// Checks [code]. An unreadable file rejects every code
  /// ([AiCodeFailure.unreadable]).
  AiCodeVerdict verify(String code, {DateTime? now}) {
    try {
      return read().verify(code, now ?? DateTime.now());
    } on AiAccessUnreadable {
      return const AiCodeVerdict.rejected(AiCodeFailure.unreadable);
    }
  }

  /// Revokes the code [id]: it stays in the file marked `revoked` (so its
  /// history stays) until both the app's activity log and the MCP access log
  /// hold nothing for it, when the app removes it, and is rejected from then on. Returns whether there was a
  /// live one; revoking a revoked code keeps its first time.
  bool revoke(String id, {DateTime? now}) => update((d) => d.revoke(id, now ?? DateTime.now()));

  /// Notes that the code [id] was used at [now].
  void recordUse(String id, {DateTime? now}) => update((d) {
    final c = d.code(id);
    if (c != null) d.put(c.copyWith(lastUsed: (now ?? DateTime.now()).toUtc()));
  });

  /// Approves the code [id] (the user allowed it) at [now]. Approval is per
  /// code: it holds until the code is revoked or expires. An already
  /// approved code keeps its time.
  void approveCode(String id, {DateTime? now}) => update((d) {
    final c = d.code(id);
    if (c != null && !c.isApproved) d.put(c.copyWith(approved: (now ?? DateTime.now()).toUtc()));
  });

  /// Approves the code [id], which lives in the record of box [box] on page
  /// [page], on this machine (0115: approval never syncs), under the Writer
  /// settings [grantedUnder] (B8). An approved row keeps its first time; its
  /// [grantedUnder] is replaced.
  void approveLocal(
    String id, {
    required AiGrantedUnder grantedUnder,
    String? box,
    String? page,
    DateTime? now,
  }) => update(
    (d) => d.putLocal(id, (row) {
      final approved = row['approved'];
      return {
        ...row,
        if (approved is! String || DateTime.tryParse(approved) == null)
          'approved': (now ?? DateTime.now()).toUtc().toIso8601String(),
        'grantedUnder': grantedUnder.toJson(),
        'box': ?box,
        'page': ?page,
      };
    }),
  );

  /// Records what the code [id] is approved under now, after the user allowed
  /// a loosened setting (or loosened it in this app). Only an approved row
  /// changes.
  void setGrantedUnder(String id, AiGrantedUnder grantedUnder) => update((d) {
    if (d.localRow(id)?.isApproved != true) return;
    d.putLocal(id, (row) => {...row, 'grantedUnder': grantedUnder.toJson()});
  });

  /// Notes the use of the code [id] (a code that lives in a box's settings) at
  /// [now], and where it was found.
  void recordLocalUse(String id, {String? box, String? page, DateTime? now}) => update(
    (d) => d.putLocal(id, (row) => {
      ...row,
      'lastUsed': (now ?? DateTime.now()).toUtc().toIso8601String(),
      'box': ?box,
      'page': ?page,
    }),
  );

  /// Notes that the user answered a question asked at startup about the code
  /// [id] at [at].
  void markAnswered(String id, DateTime at) => update(
    (d) => d.putLocal(id, (row) => {...row, 'answered': at.toUtc().toIso8601String()}),
  );

  /// Drops this machine's row of the code [id] once its tombstone is in the
  /// box's settings (see [AiAccessDoc.dropLocal]).
  bool dropLocal(String id, {DateTime? now}) => update((d) => d.dropLocal(id, now ?? DateTime.now()));

  /// Marks the older build's entries [ids] as moved into their box's settings:
  /// from now on only their approval, answer, last use and [grantedUnder]
  /// count (B7). Each keeps its approval.
  void markMoved(Iterable<String> ids, AiGrantedUnder grantedUnder) => update((d) {
    for (final id in ids) {
      if (d.code(id) == null) continue;
      d.putLocal(id, (row) => {...row, 'movedToDocument': true, 'grantedUnder': grantedUnder.toJson()});
    }
  });

  // The `stewardApprovals` row of [code], changed by [change] (added when there
  // is none). Other rows and keys are kept.
  void _putSteward(AiAccessDoc d, String code, Map<String, Object?> Function(Map<String, Object?> row) change) {
    final rows = <Object?>[...?(d._json['stewardApprovals'] is List ? d._json['stewardApprovals']! as List : null)];
    for (var i = 0; i < rows.length; i++) {
      final e = rows[i];
      if (e is Map && e['code'] == code) {
        rows[i] = change({for (final x in e.entries) '${x.key}': x.value});
        d._json['stewardApprovals'] = rows;
        return;
      }
    }
    rows.add(change({'code': code}));
    d._json['stewardApprovals'] = rows;
  }

  /// Approves the Organize code [code] of the steward box [box] in binder
  /// [binder] on this machine (0115, B7), under the steward box's
  /// closed-writes switch as it is now (B8). An approved row keeps its first
  /// time.
  void approveSteward(String code, {required String binder, required String box, required bool closedWrites, DateTime? now}) =>
      update(
        (d) => _putSteward(d, code, (row) {
          final approved = row['approved'];
          return {
            ...row,
            'binder': binder,
            'box': box,
            if (approved is! String || DateTime.tryParse(approved) == null)
              'approved': (now ?? DateTime.now()).toUtc().toIso8601String(),
            'grantedUnder': {'closedWrites': closedWrites},
          };
        }),
      );

  /// Notes that the user answered a question asked at startup about the
  /// Organize code [code] at [at] (any answer), so old log entries aren't asked
  /// about again.
  void markStewardAnswered(String code, DateTime at) => update(
    (d) => _putSteward(d, code, (row) => {...row, 'answered': at.toUtc().toIso8601String()}),
  );

  /// Drops this machine's approval row of the Organize code [code], once its
  /// tombstone is saved in the steward box. Returns whether there was one.
  bool dropStewardApproval(String code) => update((d) {
    final rows = d._json['stewardApprovals'];
    if (rows is! List) return false;
    final kept = [
      for (final e in rows)
        if (!(e is Map && e['code'] == code)) e,
    ];
    if (kept.length == rows.length) return false;
    d._json['stewardApprovals'] = kept;
    return true;
  });

  /// Records that the auto-commit of note box [box] on page [page] for the
  /// Organize code [code] is confirmed on this machine (B8): turning it on in
  /// this app, or allowing it when asked.
  void confirmAutoCommit(String code, {required String page, required String box}) => update(
    (d) => _putSteward(d, code, (row) {
      final list = [
        if (row['autoCommitConfirmed'] is List)
          for (final e in row['autoCommitConfirmed']! as List)
            if (!(e is Map && e['page'] == page && e['box'] == box)) e,
        {'page': page, 'box': box},
      ];
      return {...row, 'autoCommitConfirmed': list};
    }),
  );

  /// Records that steward level [level] of box [box] on page [page] for the
  /// Organize code [code] is confirmed on this machine: set in this app, or
  /// allowed when asked after it was loosened elsewhere.
  void confirmStewardLevel(String code, {required String page, required String box, required StewardLevel level}) => update(
    (d) => _putSteward(d, code, (row) {
      final list = [
        if (row['levelsConfirmed'] is List)
          for (final e in row['levelsConfirmed']! as List)
            if (!(e is Map && e['page'] == page && e['box'] == box)) e,
        {'page': page, 'box': box, 'level': level.wire},
      ];
      return {...row, 'levelsConfirmed': list};
    }),
  );

  // The `stewardLevelsConfirmed` entry of ([binder], [steward], [page], [box])
  // set to [level] (added when there is none).
  void _putStewardLevel(AiAccessDoc d, String binder, String steward, String page, String box, StewardLevel level) {
    final rows = <Object?>[
      if (d._json['stewardLevelsConfirmed'] is List)
        for (final e in d._json['stewardLevelsConfirmed']! as List)
          if (!(e is Map && e['binder'] == binder && e['steward'] == steward && e['page'] == page && e['box'] == box)) e,
      {'binder': binder, 'steward': steward, 'page': page, 'box': box, 'level': level.wire},
    ];
    d._json['stewardLevelsConfirmed'] = rows;
  }

  /// Records that steward level [level] of box [box] on page [page] is
  /// confirmed on this machine for the steward [steward] of binder [binder]
  /// (task 4b): set in this app, or allowed when asked after it was loosened
  /// elsewhere. It supersedes every per-code row for the box; a local lowering
  /// writes it too, so a remote raise above it is asked about.
  void confirmStewardLevelFor({
    required String binder,
    required String steward,
    required String page,
    required String box,
    required StewardLevel level,
  }) => update((d) => _putStewardLevel(d, binder, steward, page, box, level));

  /// Records whether replacing others' text in box [box] on page [page] is
  /// confirmed on this machine for the steward [steward] of binder [binder]
  /// (`stewardReplaceConfirmed`): switched [on] in this app, or allowed when
  /// asked after it was switched on elsewhere. Off removes the row, so another
  /// computer switching it on again is asked about.
  void confirmStewardReplaceFor({
    required String binder,
    required String steward,
    required String page,
    required String box,
    required bool on,
  }) => update((d) {
    d._json['stewardReplaceConfirmed'] = <Object?>[
      if (d._json['stewardReplaceConfirmed'] is List)
        for (final e in d._json['stewardReplaceConfirmed']! as List)
          if (!(e is Map && e['binder'] == binder && e['steward'] == steward && e['page'] == page && e['box'] == box)) e,
      if (on) {'binder': binder, 'steward': steward, 'page': page, 'box': box},
    ];
  });

  /// Replace (task 4b): in one write, approves the new code [newCode] of the
  /// steward [steward] on this machine (as [approveSteward]), copies the
  /// confirmed levels of the steward's codes ([held], the old one included)
  /// into `stewardLevelsConfirmed` for every box with no entry (the lowest
  /// among the rows naming the box), and drops the old code's row
  /// ([oldCode]). A crash before it leaves the new code unapproved here: it
  /// asks once.
  void replaceStewardCode({
    required String oldCode,
    required String newCode,
    required String binder,
    required StewardRef steward,
    required bool closedWrites,
    DateTime? now,
  }) => update((d) {
    final rows = d.stewardApprovals;
    final boxes = <(String, String)>{};
    for (final a in rows) {
      if (!steward.held.contains(a.code)) continue;
      for (final e in [
        if (a.json['levelsConfirmed'] is List) ...a.json['levelsConfirmed']! as List,
        if (a.json['autoCommitConfirmed'] is List) ...a.json['autoCommitConfirmed']! as List,
      ]) {
        if (e is Map && e['page'] is String && e['box'] is String) boxes.add((e['page']! as String, e['box']! as String));
      }
    }
    final doc = d._view;
    for (final (page, box) in boxes) {
      final has = d._json['stewardLevelsConfirmed'] is List &&
          (d._json['stewardLevelsConfirmed']! as List).any(
            (e) => e is Map && e['binder'] == binder && e['steward'] == steward.id && e['page'] == page && e['box'] == box,
          );
      if (has) continue;
      final level = doc.confirmedStewardLevel(steward, binderId: binder, page: page, box: box);
      _putStewardLevel(d, binder, steward.id, page, box, level);
    }
    _putSteward(d, newCode, (row) {
      final approved = row['approved'];
      return {
        ...row,
        'binder': binder,
        'box': steward.id,
        if (approved is! String || DateTime.tryParse(approved) == null)
          'approved': (now ?? DateTime.now()).toUtc().toIso8601String(),
        'grantedUnder': {'closedWrites': closedWrites},
      };
    });
    final left = d._json['stewardApprovals'];
    if (left is List) {
      d._json['stewardApprovals'] = [
        for (final e in left)
          if (!(e is Map && e['code'] == oldCode)) e,
      ];
    }
  });

  /// Allows [session] to use the code [id]. Sessions no longer decide
  /// anything (approval is per code); kept for old callers.
  void addSession(String id, AiCodeSession session) => update((d) {
    final c = d.code(id);
    if (c == null) return;
    d.put(c.copyWith(sessions: [...c.sessions.where((s) => s.id != session.id), session]));
  });

  /// Revokes a session of the code [id]: it is asked again next time.
  void removeSession(String id, String sessionId) => update((d) {
    final c = d.code(id);
    if (c == null) return;
    d.put(c.copyWith(sessions: [...c.sessions.where((s) => s.id != sessionId)]));
  });

  /// Whether writes to [boxId] ask first. An unreadable file reads as
  /// true (the safe side).
  bool askBeforeWrite(String boxId) {
    try {
      return read().askBeforeWrite(boxId);
    } on AiAccessUnreadable {
      return true;
    }
  }

  void setAskBeforeWrite(String boxId, bool value) =>
      update((d) => d.setAskBeforeWrite(boxId, value));

  /// The Writer permission of [boxId]. An unreadable file reads as append
  /// (the narrowest).
  AiWriterPermission writerPermission(String boxId) {
    try {
      return read().writerPermission(boxId);
    } on AiAccessUnreadable {
      return AiWriterPermission.append;
    }
  }

  void setWriterPermission(String boxId, AiWriterPermission value) =>
      update((d) => d.setWriterPermission(boxId, value));

  /// Whether [boxId] takes writes while Noted is closed. An unreadable file
  /// reads as false.
  bool closedWrites(String boxId) {
    try {
      return read().closedWrites(boxId);
    } on AiAccessUnreadable {
      return false;
    }
  }

  void setClosedWrites(String boxId, bool value) =>
      update((d) => d.setClosedWrites(boxId, value));
}
