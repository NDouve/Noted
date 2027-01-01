// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:noted_core/noted_core.dart';

import 'device_storage.dart';

/// The folder for recovery entries: `recovery` next to `binders.json`, the
/// app settings folder.
///
/// On a device the default `binders.json` is in the documents folder, but
/// recovery goes to the app's support folder (0129).
Directory defaultRecoveryDirectory(File bindersFile) {
  final sep = Platform.pathSeparator;
  final support = deviceSupportDirectory();
  final docs = devicePagesDirectory()?.parent;
  if (support != null && docs != null && recoveryLocationKey(bindersFile.parent.path) == recoveryLocationKey(docs.path)) {
    return Directory('${support.path}${sep}recovery');
  }
  return Directory('${bindersFile.absolute.parent.path}${sep}recovery');
}

/// A comparable form of a storage location: absolute, with forward slashes
/// and, on Windows only, lower case. This mirrors `Notebook._key` in
/// notebook.dart; keep the two in step. [windows] is for tests; it defaults
/// to the platform the app runs on.
String recoveryLocationKey(String path, {bool? windows}) {
  final p = File(path).absolute.path.replaceAll(r'\', '/');
  return (windows ?? Platform.isWindows) ? p.toLowerCase() : p;
}

/// The form of an absolute folder path that [FolderReservations] compares:
/// forward slashes, no trailing or doubled slash, no leading `/private`, and
/// lower case on every platform (a folder that differs only in case is the
/// same name to a user).
String reservationKey(String path) {
  var p = path.replaceAll(r'\', '/').replaceAll(RegExp('/+'), '/');
  if (p.length > 1 && p.endsWith('/')) p = p.substring(0, p.length - 1);
  if (p.startsWith('/private/')) p = p.substring('/private'.length);
  return p.toLowerCase();
}

/// An edit that couldn't be saved because its folder was unavailable.
///
/// On disk an entry is one file in the recovery folder, so it is always one
/// complete generation. It is named `<page id>-<hash of location and id>.entry`
/// (see [recoveryLocationKey]) and holds, for example (all strings, `base`
/// may be null):
///
///     {"format":2,"folder":"D:\Notes","pageId":"p1",
///      "time":"2026-10-25T10:00:00.000Z","base":"...page file text...",
///      "page":"...page file text..."}
///
/// - `page`: exactly the text a normal save of the page writes (`writePage`).
///   Nothing else is derived from the page's content, so an entry never holds
///   anything a page file wouldn't (invariant 3).
/// - `base`: the page file as last read or written by the app, the base of the
///   three-way merge. It is itself a former page file.
/// - `landed` (optional): see [RecoveryLanded].
/// - `ai` (optional): the entry is an AI write that couldn't be saved, with the
///   authority it was made under (see [RecoveryAiOrigin]). Replay checks it again.
/// - `consumed` (optional): the entry holds a merged conflict copy (see
///   [RecoveryConsumed]). It is re-checked against the page file, never replayed.
/// - `binder` (optional): see [RecoveryEntry.binder].
///
/// The file is written to a unique `<name>.entry.<n>.tmp` file and then
/// renamed over the entry, so a crash leaves the previous generation intact.
/// If the rename fails or the process stops, a complete `.tmp` stays;
/// [RecoveryStore.list] promotes it when it is newer than the published
/// entry (or none exists), deletes it when the entry has the same page and
/// base or a strictly later time, and otherwise keeps it and reports it. A newer edit of
/// the same page and location replaces its entry; an existing entry of
/// another location or page under the same name is never replaced (the new
/// one gets `<name>_dup<n>`). Files added while the folder was away are kept
/// apart, in `<page id>.assets` folders (0098).
///
/// Entries written before this layout were two files, `<old name>.canvas` (the
/// page) and `<old name>.json` (the rest, as `format` 1). They are read and
/// converted to the layout above by [RecoveryStore.list].
class RecoveryEntry {
  RecoveryEntry._(
    this.storedFolder,
    this.folder,
    this.pageId,
    this.time,
    this.baseText,
    this.pageText,
    this.page,
    this._stem,
    this._dir, [
    this.landed,
    this.ai,
    this.consumed,
    this.binder,
  ]);

  /// The id of the binder whose edits these are (host-only, not part of [gen]);
  /// null for a page of no binder, or if it wasn't known.
  final String? binder;

  /// The merged-copy mark the entry's file held when it was read or last marked
  /// (host-only: not part of the Box API); null for none. Not part of [gen].
  final RecoveryConsumed? consumed;

  /// Where an AI write kept in recovery came from (the optional `ai` key of the
  /// file; host-only: not part of the Box API); null for an entry that is no
  /// AI write, or whose key is missing or can't be read. Not part of [gen].
  final RecoveryAiOrigin? ai;

  /// The `landed` mark the entry's file held when it was read or last marked
  /// (host-only: not part of the Box API); null for none. Not part of [gen].
  final RecoveryLanded? landed;

  /// Whether the file holds a `done` mark: its edits are held elsewhere.
  bool get isDone => landed?.done ?? false;

  /// The folder as written in the entry's file: on mobile `@documents/...`, or
  /// an absolute path of an older app container (see [resolveStoredPath]).
  /// Every generation hash is over this string.
  final String storedFolder;

  /// The folder the page belongs in, as a path of this container.
  final String folder;
  final String pageId;
  final DateTime time;

  /// The page file as last read or written before the edit; null if unknown.
  final String? baseText;

  /// What a normal save of the page would have written.
  final String pageText;
  final NotedPage page;
  final String _stem;
  final Directory _dir;

  /// The entry's file.
  File get file => File('${_dir.path}${Platform.pathSeparator}$_stem.entry');

  /// Names this generation: a hash of its time, base and page text. Two
  /// entries with the same [gen] hold the same edits.
  late final String gen = RecoveryStore._generationOf(storedFolder, time, baseText, pageText);

  /// Names this entry: its [gen] with the authority it is kept under (0235).
  late final String key = keyOf(gen, ai);
  static String keyOf(String gen, RecoveryAiOrigin? ai) => ai == null ? gen : '$gen ${jsonEncode(ai.toJson())}';
}

/// The `landed` key of an entry file (an optional key of format 2): a fact about
/// the entry's generation that survives a restart.
///
/// - [done]: the entry's edits are held elsewhere; it is only ever deleted,
///   never merged. Any caller whose check showed that may write it.
/// - a settle mark ([out], [theirs], [copyName], [superseded]): the generation
///   landed but is not yet shown to be held; it stays waiting until settled.
///
/// A key that is missing or can't be read is no mark.
class RecoveryLanded {
  /// `{"done": true}`.
  const RecoveryLanded.done()
    : done = true,
      out = null,
      theirs = null,
      copyName = null,
      superseded = false;

  /// A settle mark.
  const RecoveryLanded.settle({required String this.out, this.theirs, this.copyName, this.superseded = false})
    : done = false;

  final bool done;

  /// The page text that was published (settle marks).
  final String? out;

  /// The page text the other writer had (settle marks), if any.
  final String? theirs;

  /// A bare file name in the page's folder, or null.
  final String? copyName;

  /// A later save of the open page holds the edits (settle marks).
  final bool superseded;

  Map<String, Object?> toJson() => done
      ? {'done': true}
      : {'out': out, 'theirs': theirs, 'copy': copyName, 'superseded': superseded};

  /// Reads the value of a `landed` key; null if it is not a mark (never throws).
  static RecoveryLanded? fromJson(Object? raw) {
    if (raw is! Map) return null;
    if (raw['done'] == true) return const RecoveryLanded.done();
    final out = raw['out'];
    final theirs = raw['theirs'];
    final copy = raw['copy'];
    final sup = raw['superseded'];
    if (out is! String || (theirs != null && theirs is! String) || (copy != null && copy is! String)) return null;
    if (sup != null && sup is! bool) return null;
    final bare = copy is String && copy.isNotEmpty && !copy.contains('/') && !copy.contains(r'\') && copy != '.' && copy != '..';
    return RecoveryLanded.settle(out: out, theirs: theirs as String?, copyName: bare ? copy : null, superseded: sup == true);
  }

  @override
  bool operator ==(Object other) =>
      other is RecoveryLanded &&
      other.done == done &&
      other.out == out &&
      other.theirs == theirs &&
      other.copyName == copyName &&
      other.superseded == superseded;

  @override
  int get hashCode => Object.hash(done, out, theirs, copyName, superseded);
}

/// The `ai` key of an entry file (an optional key of format 2): the entry holds
/// an AI write that couldn't be saved, and the authority it was made under. At
/// replay the write is published only while that authority still holds (0229,
/// amended). Not part of the generation hash. A missing key is no origin; an entry
/// whose key is there but can't be read is held as a [DamagedAiWrite].
class RecoveryAiOrigin {
  const RecoveryAiOrigin({required this.code, required this.hash, required this.box, required this.mode, this.grants, this.folder});

  /// The code's id.
  final String code;

  /// The code's stored hash.
  final String hash;

  /// The box that was written.
  final String box;

  /// The write's mode: `append`, `replaceAi` or `replace`.
  final String mode;

  /// The revision of this computer's grants the write was made under, and the
  /// identity of the folder that was chosen; null for a write that names none
  /// (its key is then left out, as in every older entry). Text that is no
  /// revision or identity, empty for a key that can't be read, matches none.
  final String? grants, folder;

  Map<String, Object?> toJson() => {'code': code, 'hash': hash, 'box': box, 'mode': mode, 'grants': ?grants, 'folder': ?folder};

  /// Reads the value of an `ai` key; null if it is not an origin (never throws).
  static RecoveryAiOrigin? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final code = raw['code'], hash = raw['hash'], box = raw['box'], mode = raw['mode'];
    if (code is! String || hash is! String || box is! String || mode is! String) return null;
    if (code.isEmpty || hash.isEmpty || box.isEmpty) return null;
    if (mode != 'append' && mode != 'replaceAi' && mode != 'replace') return null;
    String? basis(String key) => switch (raw[key]) {
      final String s => s,
      _ => raw.containsKey(key) ? '' : null,
    };
    return RecoveryAiOrigin(code: code, hash: hash, box: box, mode: mode, grants: basis('grants'), folder: basis('folder'));
  }

  @override
  bool operator ==(Object other) =>
      other is RecoveryAiOrigin &&
      other.code == code &&
      other.hash == hash &&
      other.box == box &&
      other.mode == mode &&
      other.grants == grants &&
      other.folder == folder;

  @override
  int get hashCode => Object.hash(code, hash, box, mode, grants, folder);
}

/// The `consumed` key of an entry file (an optional key of format 2, the
/// merged-copy mark): the entry holds a conflict copy that a merge consumed. It
/// is retired by a re-check of the page file and never replayed (0183), also
/// after a restart. It holds the user's own changes of the page since the merge
/// ([deleted], [aiAccess], [resolved], [dismissed]), which a redo leaves as they
/// are. Not part of the generation hash. A `landed` mark of the same entry beats
/// it. A key that is missing or can't be read is no mark.
///
/// Raw values are kept as the text they were read as ([RawJson.text]), so a
/// rebuilt value is byte for byte the one that was kept.
class RecoveryConsumed {
  RecoveryConsumed({
    required this.copyTime,
    Set<String> deleted = const {},
    this.hasAiAccess = false,
    this.aiAccess,
    Map<String, Set<String>> resolved = const {},
    Set<String> dismissed = const {},
  }) : deleted = Set.unmodifiable(deleted),
       resolved = Map.unmodifiable({for (final e in resolved.entries) if (e.value.isNotEmpty) e.key: Set<String>.unmodifiable(e.value)}),
       dismissed = Set.unmodifiable(dismissed);

  /// The copy's time (ms since the epoch), for the conflicts a redo records.
  final int copyTime;

  /// The ids of the nodes the user deleted since the merge.
  final Set<String> deleted;

  /// Whether the user changed the page's AI access since the merge ([aiAccess] is
  /// then their value: the raw text, null when they removed the field).
  final bool hasAiAccess;
  final String? aiAccess;

  /// The recorded versions the user resolved away, by box id (the raw text of
  /// each `BoxConflict`).
  final Map<String, Set<String>> resolved;

  /// The boxes whose landed marker the user dismissed.
  final Set<String> dismissed;

  List<String> _sorted(Iterable<String> s) => s.toList()..sort();

  Map<String, Object?> toJson() => {
    'copyTime': copyTime,
    'own': {
      'deleted': _sorted(deleted),
      if (hasAiAccess) 'ai': {'value': aiAccess},
      'resolved': {for (final k in _sorted(resolved.keys)) k: _sorted(resolved[k]!)},
      'dismissed': _sorted(dismissed),
    },
  };

  /// Reads the value of a `consumed` key; null if it is not a mark (never throws).
  static RecoveryConsumed? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final t = raw['copyTime'];
    if (t is! int) return null;
    final own = raw['own'];
    if (own is! Map) return null;
    Set<String>? strings(Object? v) {
      if (v == null) return <String>{};
      if (v is! List || v.any((x) => x is! String)) return null;
      return {for (final x in v) x as String};
    }

    bool rawOk(String text) {
      try {
        RawJson.parse(text);
        return true;
      } on FormatException {
        return false;
      }
    }

    final deleted = strings(own['deleted']);
    final dismissed = strings(own['dismissed']);
    if (deleted == null || dismissed == null) return null;
    var has = false;
    String? ai;
    if (own.containsKey('ai')) {
      final a = own['ai'];
      if (a is! Map) return null;
      final v = a['value'];
      if (v != null && (v is! String || !rawOk(v))) return null;
      has = true;
      ai = v as String?;
    }
    final resolved = <String, Set<String>>{};
    final r = own['resolved'];
    if (r != null) {
      if (r is! Map) return null;
      for (final e in r.entries) {
        final k = e.key;
        final v = strings(e.value);
        if (k is! String || v == null) return null;
        for (final text in v) {
          if (!rawOk(text) || BoxConflict.tryRead(RawJson.parse(text)) == null) return null;
        }
        resolved[k] = v;
      }
    }
    return RecoveryConsumed(copyTime: t, deleted: deleted, hasAiAccess: has, aiAccess: ai, resolved: resolved, dismissed: dismissed);
  }

  @override
  bool operator ==(Object other) => other is RecoveryConsumed && jsonEncode(other.toJson()) == jsonEncode(toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

/// An entry whose `ai` key is there but can't be read: an AI write that nobody
/// can authorize. It is never an entry: it isn't replayed, replaced, settled or
/// cleaned up, and its file stays as it is until the user deletes it
/// ([RecoveryTx.deleteDamagedAi]) or its page.
class DamagedAiWrite {
  const DamagedAiWrite._(this.path, this.identity, this.folder, this.binder, this.pageId, this.title);

  /// The entry's file.
  final String path;

  /// The file's content when it was listed.
  final ContentIdentity identity;

  /// The folder the write was kept for and the binder it names, as in [RecoveryEntry].
  final String folder;
  final String? binder;

  /// The page, and its title in the entry.
  final String pageId, title;

  /// Names this file with exactly this content, for as long as the app runs.
  String get key => 'damaged-ai-${contentHash(utf8.encode(jsonEncode([path, identity.length, identity.sha256])))}';
}

// The `ai` key of an entry file is there but can't be read. [env] is the rest.
class _DamagedAiOrigin extends FormatException {
  const _DamagedAiOrigin(this.env) : super("its AI write details can't be read");
  final _Env env;
}

/// What writing (or clearing) a landed mark did.
enum LandedMarkOutcome {
  /// The entry holds the mark now (or already did).
  published,

  /// The caller's check said no at the last moment, or the transaction was
  /// abandoned: nothing was written.
  refused,

  /// The slot holds another generation.
  newer,

  /// There is no file.
  gone,

  /// Not published: the file can't be read, is busy, or a write failed.
  failed,
}

/// An entry was not replaced because the slot holds something that isn't one
/// of the generations the writer may replace (R-1 v5, build note 1).
class RecoveryRefused implements Exception {
  const RecoveryRefused(this.why);
  final String why;
  @override
  String toString() => why;
}

/// What the recovery files reserve for a new folder's name, taken by
/// [RecoveryTx.folderReservations]. It holds only until the next recovery
/// transaction starts or a file changes: see [stillHolds].
class FolderReservations {
  // Unmodifiable copies: nothing a caller does changes what this reserves or
  // what [stillHolds] checks.
  FolderReservations._(
    this._store,
    Set<String> folders,
    Set<String> unavailable,
    Map<String, String> hashes,
    this._files,
    this.revision,
    this.newer,
    this.unresolved,
    List<String> names,
  ) : folders = Set.unmodifiable(folders),
      unavailable = Set.unmodifiable(unavailable),
      hashes = Map.unmodifiable(hashes),
      _names = List.unmodifiable(names);

  final RecoveryStore _store;

  /// The [reservationKey]s of every folder a recovery file may replay into,
  /// and of their ancestors.
  final Set<String> folders;

  /// The recovery files that couldn't be read or were not files, and the
  /// recovery folder if it couldn't be listed or changed while it was read.
  final Set<String> unavailable;

  /// The content hash of every recovery file read, by path.
  final Map<String, String> hashes;

  /// The store's [RecoveryStore.revision] when this was taken.
  final int revision;

  /// A recovery file from a newer version of Noted, by path: where it goes is
  /// unknown until Noted is updated. Null: none.
  final String? newer;

  /// A recovery file whose folder can't be told, or something else under a
  /// recovery file's name, by path: it stays so until the file is moved. Null: none.
  final String? unresolved;

  final List<String> _names;

  // The paths of the files that name a folder, by its reservation key.
  final Map<String, Set<String>> _files;

  /// Whether a recovery file may replay into a folder this can't name.
  bool get unknown => unavailable.isNotEmpty || newer != null || unresolved != null;

  /// Whether a recovery file may replay into [folder] or a folder inside it.
  bool reserves(String folder) => folders.contains(reservationKey(folder));

  /// The paths of the recovery files that may replay into [folder] or a folder inside it.
  Set<String> filesFor(String folder) => {
    for (final f in _files.entries)
      if (within(f.key, folder)) ...f.value,
  };

  /// Whether [entryFolder] is [folder] or inside it, compared as [reserves] does.
  static bool within(String entryFolder, String folder) {
    final e = reservationKey(entryFolder);
    final f = reservationKey(folder);
    return e == f || e.startsWith('$f/');
  }

  /// Whether nothing changed since this was taken: no recovery transaction
  /// started, none is still running after a timeout, the folder lists the
  /// same names and every file read holds the same bytes. Synchronous, for
  /// the check right before a folder is made.
  bool stillHolds() {
    if (_store.revision != revision || _store.hasAbandonedJob) return false;
    try {
      if (!RecoveryStore._sameNames(_names, _store._inventorySync())) return false;
    } on FileSystemException {
      return false;
    }
    for (final h in hashes.entries) {
      final read = readStoredSync(h.key);
      if (read is! StoredBytes || contentHash(read.bytes) != h.value) return false;
    }
    return true;
  }
}

/// A recovery transaction did not finish within its limit.
class RecoveryTimeout implements Exception {
  const RecoveryTimeout();
  @override
  String toString() => "the recovery folder isn't responding";
}

/// What a scan of the recovery folder found: [entries] that can be used and
/// [problems] (descriptions of files that can't be read; they are kept).
class RecoveryListing {
  const RecoveryListing(this.entries, this.problems, [this.damaged = const []]);
  final List<RecoveryEntry> entries;
  final List<String> problems;

  /// The same damaged entries as [problems], one for each, with the entry's
  /// path (without extension) and a short reason, for the sidebar.
  final List<UnreadablePage> damaged;
}

// A parsed entry file.
/// What one entry file holds, for [EntryGuard].
typedef HeldPage = ({String folder, String pageId, String page, String? base, String? binder});

/// Asked before an entry's file goes: whether [going] may be unlinked, replaced
/// by [by] (null: nothing takes its place) or marked done, which has it deleted
/// later with no look at the page. [others] reads the page's other entries. The
/// answer is asked again, synchronously, right before the file goes. Page folders
/// are looked at only through [looks]; null: not at all, and what only a look
/// could tell is no.
typedef EntryGuard = Future<bool Function()> Function(HeldPage going, HeldPage? by, List<HeldPage> Function() others, FolderLooks? looks);

/// The looks at page folders that one recovery transaction may take. They share
/// one budget, well under the transaction's limit; a folder that didn't answer
/// in time is not asked again; and they end when new edits wait to be written in
/// a later transaction. No answer never lets an entry go.
class FolderLooks {
  FolderLooks(this._budget, this._uptime, this._timer);

  final Duration _budget;
  final Duration Function() _uptime;
  final Timer Function(Duration, void Function()) _timer;
  Duration _spent = Duration.zero;
  final Set<String> _silent = {};
  final Completer<void> _ended = Completer<void>();

  // The looks that were given up and have not returned, by folder, of every
  // transaction: a folder that never answers has one waiting for it, not one
  // more at each try.
  static final Map<String, int> _late = {};

  /// Whether [folder] may be asked.
  bool mayAsk(String folder) => !_ended.isCompleted && _spent < _budget && !_silent.contains(folder) && !_late.containsKey(folder);

  /// Ends the look that is running, and every later one.
  void end() {
    if (!_ended.isCompleted) _ended.complete();
  }

  /// What [look] finds in [folder], or null when it may not be asked, [look]
  /// throws, or it doesn't answer within [limit] and what is left of the budget.
  /// One given up keeps [folder] from being asked, by any transaction, until it
  /// returns.
  Future<T?> soon<T extends Object>(String folder, Duration limit, Future<T> Function() look) async {
    if (!mayAsk(folder)) return null;
    final start = _uptime();
    final left = _budget - _spent;
    final done = Completer<T?>();
    void finish(T? v) {
      if (!done.isCompleted) done.complete(v);
    }

    final timer = _timer(left < limit ? left : limit, () {
      if (!done.isCompleted) _silent.add(folder);
      finish(null);
    });
    unawaited(_ended.future.then((_) => finish(null)));
    var returned = false, late = false;
    void back(T? v) {
      returned = true;
      if (late) {
        final n = _late[folder]! - 1;
        n > 0 ? _late[folder] = n : _late.remove(folder);
      }
      finish(v);
    }

    unawaited(Future.sync(look).then<void>(back, onError: (Object _) => back(null)));
    try {
      return await done.future;
    } finally {
      timer.cancel();
      if (!returned) {
        late = true;
        _late[folder] = (_late[folder] ?? 0) + 1;
      }
      _spent += _uptime() - start;
    }
  }

  /// As [soon], for a synchronous [look], which nothing can end: only at a
  /// folder that answered in this transaction.
  T? now<T extends Object>(String folder, T? Function() look) {
    if (!mayAsk(folder)) return null;
    final start = _uptime();
    try {
      return look();
    } finally {
      _spent += _uptime() - start;
    }
  }
}

class _Env {
  _Env(this.folder, this.id, this.time, this.timeOk, this.base, this.text, this.key, this.rawKey, {this.landed, this.path, this.ai, this.consumed, this.binder});

  /// The `binder` and `consumed` keys of the file, if it has readable ones.
  final String? binder;
  final RecoveryConsumed? consumed;

  /// The `ai` key of the file, if it has one (one that can't be read is a
  /// [_DamagedAiOrigin]).
  final RecoveryAiOrigin? ai;
  final String folder;

  /// The file it was read from, when it was read from one ([RecoveryStore._peek]).
  final String? path;

  /// The `landed` mark of the file, if it has a readable one.
  final RecoveryLanded? landed;
  final String id;
  final DateTime time;

  /// False if the time couldn't be read ([time] is then the epoch).
  final bool timeOk;
  final String? base;
  final String text;

  /// The location key ([RecoveryStore._locKey]): equal for every form of one
  /// folder.
  final String key;

  /// The key of the folder string as written ([RecoveryStore._key]): two files
  /// whose raw keys differ are of different forms.
  final String rawKey;
}

/// The recovery folder: one entry per page and location, never deleted except
/// by [delete] (and the superseded leftovers described at [RecoveryEntry]).
///
/// Every write, migration, promotion and deletion runs one after another, per
/// folder and across instances, so [list] never sees a write half done. A
/// `hook` runs inside that sequence, so it must not call back into the store.
class RecoveryStore {
  /// [windows] says whether locations compare without regard to case (see
  /// [recoveryLocationKey]); [hook] is called at named points of a write
  /// (write: before anything is written; delete: before an entry is removed) or a
  /// migration, so tests can inject a failure there (`legacy-scan`: the scan for
  /// a legacy `.canvas` holding an entry starts, from a delete and from
  /// [RecoveryTx.legacyCanvasHolds]; `tmp-settle`: a
  /// leftover `.tmp` is about to be removed or put in place; `tmp-written`: a new
  /// generation is complete but not yet published; `envelope-published`: an
  /// old entry is converted but its old files are still there;
  /// `legacy-first-deleted`: the first of the old files is removed;
  /// `legacy-final-check`: just before the last comparison of a set-aside old
  /// file; `legacy-compare`: an old file equals what was read and is set aside, not
  /// yet deleted; `legacy-half-read`: a lone old file was read and an entry holds it, but
  /// it is not yet removed; `verify`:
  /// before an entry is read back).
  RecoveryStore(this.directory, {this.windows, this.hook});

  final Directory directory;
  final bool? windows;
  Future<void> Function(String point)? hook;

  /// Every file of this store that holds a page goes only with this guard's yes,
  /// except one whose page and base another file holds exactly, and a delete the
  /// user asked for. Null: nothing is asked.
  EntryGuard? mayGo;

  /// The id of the binder that a folder is listed for, or was last: a new entry names it.
  /// [notedBinder]: the one known for the entry of a key, before the one its file names.
  String? Function(String folder)? binderOf, notedBinder;

  // [also]: entries on disk that the index may not have yet.
  // [looks]: as in [EntryGuard].
  Future<bool Function()> _askMayGo(HeldPage going, String path, FolderLooks? looks, [HeldPage? by, List<HeldPage> also = const []]) async {
    final guard = mayGo;
    if (guard == null) return () => true;
    try {
      final still = await guard(going, by, () => [..._othersOf(going, path), ...also], looks);
      return () {
        try {
          return still();
        } on Object {
          return false;
        }
      };
    } on Object catch (e) {
      debugPrint('Asking whether a kept entry may go failed, so it is kept: $e');
      return () => false;
    }
  }

  // What the other entries of the page in the same folder hold on the disk now: one
  // page id can be in two folders, and each lands in its own.
  List<HeldPage> _othersOf(HeldPage going, String path) {
    final out = <HeldPage>[];
    for (final x in entriesFor(going.folder, going.pageId)) {
      if (x.file.path == path) continue;
      try {
        final e = _heldBy(_parse(x.file.readAsStringSync()));
        if (e.pageId == going.pageId && !_apart(e.binder, going.binder)) out.add(e);
      } on Object {
        // Gone or unreadable: it holds nothing.
      }
    }
    return out;
  }

  HeldPage _heldBy(_Env e) => (folder: e.folder, pageId: e.id, page: e.text, base: e.base, binder: notedBinder?.call(_keyOfEnv(e)) ?? e.binder);
  HeldPage _heldByEntry(RecoveryEntry e) => (folder: e.folder, pageId: e.pageId, page: e.pageText, base: e.baseText, binder: notedBinder?.call(e.key) ?? e.binder);

  static int _tmpCounter = 0;
  static final Map<String, Future<void>> _chains = {};

  // How many transactions have started on each folder, keyed as [_chains].
  static final Map<String, int> _revisions = {};

  /// How many transactions have started on this folder (also from other
  /// instances): a [FolderReservations] taken at another revision is stale.
  int get revision => _revisions[recoveryLocationKey(directory.path, windows: windows)] ?? 0;

  /// How long one transaction may take before its caller gets a
  /// [RecoveryTimeout] and the next transaction runs (the abandoned one may
  /// still finish). Recovery is on the local disk, so this is generous.
  Duration transactionLimit = const Duration(seconds: 10);

  static final Stopwatch _realClock = Stopwatch()..start();

  /// Test seam: the time source of the transaction limit's "out of time" check.
  @visibleForTesting
  Duration Function() uptime = () => _realClock.elapsed;

  /// Test seam: makes the timer that ends a transaction at its limit.
  @visibleForTesting
  Timer Function(Duration, void Function()) timerFactory = Timer.new;

  /// Runs [job] after every earlier transaction on this folder (also from
  /// other instances) and before any later one (L2). Inside, [RecoveryTx]
  /// lists, writes and deletes without waiting for the chain again; a job
  /// must not await the notebook's save chain, a dialog or a page folder (only
  /// [RecoveryTx.looks] may, and nothing is written after one that could have been
  /// written before it).
  ///
  /// A transaction that times out is fenced: its caller gets the error and
  /// the next transaction runs, but while the abandoned job is still running
  /// every later transaction fails at once with the same [RecoveryTimeout]
  /// (nothing else may change the folder under it), and the abandoned job's
  /// own writes and deletes stop at their last check (it must not rename or
  /// delete over a slot that changed since it chose it).
  ///
  /// A kept copy that was given up ([RecoveryTx.copying]) counts as such a job,
  /// but not for [edits]: it only adds a file of its own, and never over another.
  ///
  /// [edits]: [job] writes new edits, which wait for no look at a page folder:
  /// until it starts, the transactions before it take none.
  Future<T> transaction<T>(Future<T> Function(RecoveryTx tx) job, {Duration? limit, bool edits = false}) {
    final k = recoveryLocationKey(directory.path, windows: windows);
    final prev = _chains[k] ?? Future<void>.value();
    final c = Completer<T>();
    if (edits) {
      _editsWaiting[k] = (_editsWaiting[k] ?? 0) + 1;
      _running[k]?.looks.end();
    }
    _chains[k] = prev.then((_) async {
      if (edits) _editsWaiting[k] = _editsWaiting[k]! - 1;
      // Every transaction that starts makes earlier folder reservations stale,
      // also one that fails at once.
      _revisions[k] = (_revisions[k] ?? 0) + 1;
      final lateCopies = _lateCopies[k] ?? 0;
      if ((_outstanding[k] ?? 0) > 0 || lateCopies > 0 && !edits) {
        c.completeError(const RecoveryTimeout());
        return;
      }
      final tx = _running[k] = RecoveryTx._(this, limit ?? transactionLimit, uptime);
      if (lateCopies > 0) tx.endCopying();
      if ((_editsWaiting[k] ?? 0) > 0) tx.looks.end();
      final over = Completer<void>();
      final timer = timerFactory(limit ?? transactionLimit, () {
        if (!c.isCompleted) {
          tx.abandoned = true;
          _outstanding[k] = (_outstanding[k] ?? 0) + 1;
          c.completeError(const RecoveryTimeout());
        }
        if (!over.isCompleted) over.complete();
      });
      unawaited(() async {
        try {
          final v = await job(tx);
          if (!c.isCompleted) c.complete(v);
        } on Object catch (e, s) {
          if (!c.isCompleted) c.completeError(e, s);
        } finally {
          timer.cancel();
          if (tx.abandoned) {
            final n = (_outstanding[k] ?? 1) - 1;
            if (n <= 0) {
              _outstanding.remove(k);
            } else {
              _outstanding[k] = n;
            }
          }
          if (!over.isCompleted) over.complete();
        }
      }());
      await over.future;
    });
    return c.future;
  }

  // The transaction that started last, and how many that write new edits wait, by
  // folder.
  static final Map<String, RecoveryTx> _running = {};
  static final Map<String, int> _editsWaiting = {};

  // Abandoned (timed out, still running) transactions, by folder.
  static final Map<String, int> _outstanding = {};

  // Kept copies that were given up and are still being written, by folder.
  static final Map<String, int> _lateCopies = {};

  void _countLateCopy(Future<void> job) {
    final k = recoveryLocationKey(directory.path, windows: windows);
    _lateCopies[k] = (_lateCopies[k] ?? 0) + 1;
    unawaited(job.whenComplete(() => _lateCopies[k] = _lateCopies[k]! - 1));
  }

  /// Whether a transaction that timed out, or a kept copy that was given up
  /// ([RecoveryTx.copying]), is still running on this folder.
  bool get hasAbandonedJob {
    final k = recoveryLocationKey(directory.path, windows: windows);
    return (_outstanding[k] ?? 0) > 0 || (_lateCopies[k] ?? 0) > 0;
  }

  Future<T> _serial<T>(Future<T> Function(RecoveryTx tx) f) => transaction(f);

  // The names in the folder, each with its kind, sorted; [_absentMark] alone
  // when the folder is not there (its parent was listed to confirm it). Throws
  // a [FileSystemException] if either can't be listed. Synchronous, for the
  // check right before a folder is made.
  List<String> _inventorySync() {
    final type = FileSystemEntity.typeSync(directory.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      _confirmAbsentSync(directory);
      return const [_absentMark];
    }
    if (type != FileSystemEntityType.directory) {
      throw FileSystemException('the recovery folder is not a folder', directory.path);
    }
    return [for (final e in directory.listSync(followLinks: false)) _inventoryName(e)]..sort();
  }

  Future<List<String>> _inventory() async {
    final type = await FileSystemEntity.type(directory.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      await _confirmAbsent(directory);
      return const [_absentMark];
    }
    if (type != FileSystemEntityType.directory) {
      throw FileSystemException('the recovery folder is not a folder', directory.path);
    }
    return [await for (final e in directory.list(followLinks: false)) _inventoryName(e)]..sort();
  }

  static const _absentMark = '\u0000absent';

  // Confirms [d] is absent by listing the nearest folder above it that is
  // there (a folder above it may be missing too); throws if it appeared.
  static void _confirmAbsentSync(Directory d) {
    final parent = d.parent;
    if (parent.path != d.path && FileSystemEntity.typeSync(parent.path, followLinks: false) == FileSystemEntityType.notFound) {
      return _confirmAbsentSync(parent);
    }
    final name = _baseName(d.path);
    if (parent.listSync(followLinks: false).any((e) => _baseName(e.path) == name)) {
      throw FileSystemException('the recovery folder appeared while it was listed', d.path);
    }
  }

  static Future<void> _confirmAbsent(Directory d) async {
    final parent = d.parent;
    if (parent.path != d.path &&
        await FileSystemEntity.type(parent.path, followLinks: false) == FileSystemEntityType.notFound) {
      return _confirmAbsent(parent);
    }
    final name = _baseName(d.path);
    if (await parent.list(followLinks: false).any((e) => _baseName(e.path) == name)) {
      throw FileSystemException('the recovery folder appeared while it was listed', d.path);
    }
  }

  static String _baseName(String path) => path.split(RegExp(r'[\\/]')).last;

  static String _inventoryName(FileSystemEntity e) =>
      '${_baseName(e.path)}\u0000${e is File ? 'f' : e is Directory ? 'd' : 'l'}';

  static final _casWrapped = RegExp(r'^(.+)\.[^.]+\.cas-(?:old|verified)$');
  static final _keptCopy = RegExp(r'-(?:conflict|recovered)-[0-9a-f]{8}$');

  // The kind of recovery file [name] is (a set-aside wrapper is taken off
  // first), or null for a file of no kind here.
  static ({String kind, String stem})? _kindOf(String name) {
    final inner = _casWrapped.firstMatch(name)?.group(1) ?? name;
    if (inner.endsWith('.tmp') && inner.contains(_rekeyMark)) {
      return (kind: 'rekey', stem: inner.substring(0, inner.indexOf(_rekeyMark)));
    }
    final at = inner.indexOf('.entry.');
    if (at >= 0 && inner.endsWith('.tmp')) return (kind: 'entry', stem: inner.substring(0, at));
    if (inner.endsWith('.entry')) {
      return (kind: 'entry', stem: inner.substring(0, inner.length - '.entry'.length).replaceFirst(_keptCopy, ''));
    }
    for (final ext in const ['.json.tmp', '.canvas.tmp', '.json', '.canvas']) {
      if (inner.endsWith(ext)) {
        return (kind: inner == name ? ext : '$ext aside', stem: inner.substring(0, inner.length - ext.length));
      }
    }
    return null;
  }

  // See [RecoveryTx.folderReservations]. Reads every recovery file once and
  // changes nothing: no sweep, settle, migration or re-key.
  Future<FolderReservations> _folderReservationsNow(RecoveryTx tx) async {
    if (tx.abandoned) throw const RecoveryTimeout();
    final rev = revision;
    final folders = <String>{};
    final unavailable = <String>{};
    final hashes = <String, String>{};
    final files = <String, Set<String>>{};
    String? newer;
    String? unresolved;
    var at = ''; // the file being read
    List<String> names;
    try {
      names = await _inventory();
    } on FileSystemException {
      return FolderReservations._(this, const {}, {directory.path}, const {}, const {}, rev, null, null, const []);
    }
    void reserve(String folder) {
      final r = resolveStoredPath(folder, windows: windows);
      if (isDocumentsForm(r) || !_absolutePath(r)) {
        unresolved ??= at;
        return;
      }
      var k = reservationKey(r);
      (files[k] ??= {}).add(at);
      while (true) {
        folders.add(k);
        final cut = k.lastIndexOf('/');
        if (cut <= 0) break;
        k = k.substring(0, cut);
      }
    }

    final metas = <String, String>{};
    final canvases = <String, String>{};
    final metaAsides = <String, List<String>>{}; // the same under set-aside names
    final canvasAsides = <String, List<String>>{};
    final pages = <String>{}; // stems with a `.canvas` read, malformed or not
    final sep = Platform.pathSeparator;
    for (final n in names) {
      if (n == _absentMark) break;
      final name = n.substring(0, n.lastIndexOf('\u0000'));
      final isFile = n.endsWith('\u0000f');
      final stubOf = stubTargetName(name);
      final kind = _kindOf(stubOf ?? name);
      if (kind == null) continue; // not a recovery file: an asset folder, anything else
      final path = '${directory.path}$sep$name';
      // A stub, a link or a folder under a recovery file's name: what it holds
      // can't be known now.
      if (stubOf != null || !isFile) {
        unavailable.add(path);
        if (stubOf == null) unresolved ??= path;
        continue;
      }
      at = path;
      final read = await readStored(path);
      if (read is! StoredBytes) {
        unavailable.add(path);
        continue;
      }
      hashes[path] = contentHash(read.bytes);
      if (kind.kind == '.canvas') pages.add(kind.stem);
      final String text;
      try {
        text = utf8.decode(read.bytes);
      } on FormatException {
        continue; // malformed: never replayed, left as it is
      }
      try {
        switch (kind.kind) {
          case 'entry' || 'rekey':
            final meta = jsonDecode(text);
            if (meta is Map && meta['format'] is int && (meta['format'] as int) > 2) {
              newer ??= at; // a newer build's entry: where it goes is unknown
              continue;
            }
            final env = _parse(text);
            // A re-key temp is named after the old file, as in [_rekeyPass].
            final raw = _rawName(env.folder, env.id);
            _checkIdentity(kind.kind == 'rekey' ? raw : kind.stem, raw, env.id, readPage(env.text), env.base);
            reserve(env.folder);
          case '.json':
            metas[kind.stem] = text;
          case '.canvas':
            canvases[kind.stem] = text;
          case '.canvas aside':
            (canvasAsides[kind.stem] ??= []).add(text);
          case '.json.tmp' || '.json aside' || '.json.tmp aside':
            if (kind.kind == '.json aside') (metaAsides[kind.stem] ??= []).add(text);
            final m = _legacyMeta(jsonDecode(text));
            if (kind.stem == _legacyName(m.folder, m.id)) reserve(m.folder);
        }
      } on UnsupportedPageFormatException {
        newer ??= at; // a newer build's page or base: whose it is is unknown
      } on Object {
        // Malformed or not this entry's: never replayed, left as it is.
      }
    }
    // Old two-file entries: a pair is checked as the migration checks it; a
    // lone metadata file reserves its location, a lone page reserves nothing. A
    // half under a set-aside name counts where its own name is free: the next
    // listing puts it back there and migrates the pair.
    void check(void Function() f) {
      try {
        f();
      } on UnsupportedPageFormatException {
        newer ??= at; // a newer build's page or base: whose it is is unknown
      } on Object {
        // Malformed: contributes nothing.
      }
    }

    for (final stem in {...metas.keys, ...metaAsides.keys}) {
      at = '${directory.path}$sep$stem.json';
      final pageTexts = pages.contains(stem)
          ? [?canvases[stem]] // none: a page that is not UTF-8, the pair is malformed
          : canvasAsides[stem] ?? const <String>[];
      for (final text in metas.containsKey(stem) ? [metas[stem]!] : metaAsides[stem]!) {
        check(() {
          final m = _legacyMeta(jsonDecode(text));
          final name = _legacyName(m.folder, m.id);
          for (final page in pageTexts) {
            check(() {
              _checkIdentity(stem, name, m.id, readPage(page), m.base);
              reserve(m.folder);
            });
          }
          if (pages.contains(stem) || stem != name) return;
          reserve(m.folder);
          if (m.base case final base?) readPage(base);
        });
      }
    }
    try {
      final again = await _inventory();
      if (!_sameNames(names, again)) unavailable.add(directory.path);
    } on FileSystemException {
      unavailable.add(directory.path);
    }
    if (tx.abandoned) throw const RecoveryTimeout();
    return FolderReservations._(this, folders, unavailable, hashes, files, rev, newer, unresolved, names);
  }

  static bool _sameNames(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _absolutePath(String p) => p.startsWith('/') || p.startsWith(r'\') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(p);

  // The generation hash of an entry with these parts, over the folder as
  // stored in its file.
  static String _generationOf(String storedFolder, DateTime time, String? base, String pageText) =>
      contentHash(utf8.encode(jsonEncode([storedFolder, time.toUtc().toIso8601String(), base, pageText])));
  static String _keyOfEnv(_Env e) => RecoveryEntry.keyOf(_generationOf(e.folder, e.time, e.base, e.text), e.ai);

  /// The generation hash of an entry for [resolvedFolder] (a path of this
  /// container) with these parts: the hash of the entry [write] would make.
  /// The only way for a caller to compute one.
  String generationFor(String resolvedFolder, DateTime time, String? base, String pageText) =>
      _generationOf(storedPath(resolvedFolder, windows: windows), time, base, pageText);

  // The entries this process knows of: built by every listing and kept
  // current by every write and delete. This process is the only writer, so
  // open, preview, the quit notice and the delete question read it without
  // touching the disk.
  final List<RecoveryEntry> _index = [];
  bool _indexed = false;

  // The entry files the last listing found whose `ai` key can't be read, by
  // [DamagedAiWrite.key]. Never part of the index.
  final Map<String, DamagedAiWrite> _damagedAi = {};

  /// The AI writes whose authority can't be read, as of the last listing.
  List<DamagedAiWrite> get damagedAiWrites => List.unmodifiable(_damagedAi.values);

  /// Those of [pageId], whatever folder they were kept for.
  List<DamagedAiWrite> damagedAiOfPage(String pageId) => [
    for (final d in _damagedAi.values)
      if (d.pageId == pageId) d,
  ];

  // Generations whose page landed but whose entry could not be deleted yet, each
  // with the authority of that entry: a generation doesn't name it, and one with
  // another authority was not approved (never landed, never deleted for this).
  final Set<(String, RecoveryAiOrigin?)> _landed = {};

  // Old-form files whose re-keyed twin exists but which could not be deleted:
  // the twin's [RecoveryEntry.key] -> the generations of all of them (one twin
  // can have several old aliases, all of its authority). When the twin lands, so did each alias's
  // generation (build note 3): none is re-keyed again, and their entries are
  // offered as landed. Listings only add to it; nothing prunes it. After a
  // restart it is found again only while the new-form twin entry is still on
  // disk (the re-key pass or the listing of one generation once adds each
  // alias whose delete fails again).
  final Map<String, Set<String>> _twinOf = {};
  final Set<(String, RecoveryAiOrigin?)> _landedOld = {};

  // The files of each recorded alias (its [RecoveryEntry.key] -> the paths of its
  // old-form files; two can share one generation), so retiring the twin can
  // look at each one (the `landed` mark, step D).
  final Map<String, Set<String>> _aliasFile = {};

  // Whether a re-key pass has looked at every old-form file, and the names
  // (stems) of those it could not read. Until a pass has finished, and while an
  // unread file's name starts with a done twin's page prefix, an alias of that
  // twin may be among the unknown: the twin is not deleted (step D). Only on a
  // platform with old-form folders.
  bool _rekeyComplete = false;
  Set<String> _unreadStems = {};

  bool _aliasMayBeUnknown(String pageId) =>
      isMobilePlatform && (!_rekeyComplete || _unreadStems.any((s) => s.startsWith('${_safe(pageId)}-')));

  /// Whether a listing has filled the index.
  bool get indexed => _indexed;

  /// Every entry the index holds.
  List<RecoveryEntry> get indexEntries => List.unmodifiable(_index);

  /// The entries of [pageId] in [folder], from the index.
  List<RecoveryEntry> entriesFor(String folder, String pageId) {
    final k = _locKey(folder);
    return [
      for (final e in _index)
        if (e.pageId == pageId && _locKey(e.storedFolder) == k) e,
    ];
  }

  /// The entries of [pageId] in any folder, from the index.
  List<RecoveryEntry> entriesOfPage(String pageId) => [
    for (final e in _index)
      if (e.pageId == pageId) e,
  ];

  /// Whether generation [gen] of authority [ai] landed in its page but is still on disk.
  bool isLanded(String gen, [RecoveryAiOrigin? ai]) => _landed.contains((gen, ai));

  /// Whether the entry [key] ([RecoveryEntry.key]) still brings its edits back: it is
  /// in the index and did not land, and its file, read again now, holds exactly what
  /// the index has, marks included. Synchronous, for the guard of a delete that
  /// this entry justifies ([guardRetire]). [file]: the one in that file.
  bool holdsNow(String key, [String? file]) {
    final e = _index.where((x) => x.key == key && (file == null || x.file.path == file)).firstOrNull;
    return e != null && !isLanded(e.gen, e.ai) && !e.isDone && _stillHolds(e.file.path, _envOf(e));
  }

  /// Marks [gen] of authority [ai] as landed: open and replay delete it and merge nothing.
  void markLanded(String gen, [RecoveryAiOrigin? ai]) {
    _landed.add((gen, ai));
    _retireTwin(gen, ai);
  }

  /// The landed generations that are still in the index.
  List<RecoveryEntry> get landedEntries => [
    for (final e in _index)
      if (isLanded(e.gen, e.ai)) e,
  ];

  void _indexPut(RecoveryEntry e) {
    _index.removeWhere((x) => x.file.path == e.file.path);
    _index.add(e);
  }

  // A retired generation with an old-form twin that could not be deleted: the
  // twin is retired with it, so no later listing offers it again.
  void _retireTwin(String gen, RecoveryAiOrigin? ai) {
    for (final old in _twinOf[RecoveryEntry.keyOf(gen, ai)] ?? const <String>{}) {
      _landedOld.add((old, ai));
    }
  }

  void _indexRemove(RecoveryEntry e) {
    _index.removeWhere((x) => x.file.path == e.file.path && x.gen == e.gen);
    if (!_index.any((x) => x.gen == e.gen && x.ai == e.ai)) _landed.remove((e.gen, e.ai));
  }

  static int _fnv(String s) {
    var h = 0xcbf29ce484222325;
    for (final u in utf8.encode(s)) {
      h = ((h ^ u) * 0x100000001b3) & 0x7fffffffffffffff;
    }
    return h;
  }

  static String _safe(String pageId) {
    final safe = pageId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return safe.length > 40 ? safe.substring(0, 40) : safe;
  }

  // The key of a folder string as written. An `@documents/` string is its own
  // key (never resolved against the working directory); case is folded on
  // Windows only.
  String _key(String folder) {
    if (isDocumentsForm(folder)) return (windows ?? Platform.isWindows) ? folder.toLowerCase() : folder;
    return recoveryLocationKey(folder, windows: windows);
  }

  // The folder in the form a new file is written in.
  String _canon(String folder) => storedPath(resolveStoredPath(folder, windows: windows), windows: windows);

  // The location key: the same for a folder in any form (stored, old absolute
  // or resolved). Used for every comparison of locations.
  String _locKey(String folder) => _key(_canon(folder));

  // Whether [folder] is an old form of a location: absolute where this build
  // writes `@documents/` (a path of an older app container). Never on desktop.
  bool _isOldForm(String folder) => !isDocumentsForm(folder) && _canon(folder) != folder;

  // The name of the entry of [pageId] in [folder] as written: the name its file
  // was given, which [_checkIdentity] checks.
  String _rawName(String folder, String pageId) =>
      '${_safe(pageId)}-${_fnv('${_key(folder)}|$pageId').toRadixString(16)}';

  // The name a new entry of [pageId] in [folder] gets.
  String _name(String folder, String pageId) => _rawName(_canon(folder), pageId);

  // The name entries had before the layout changed: it folded case on every
  // platform.
  static String _legacyName(String folder, String pageId) =>
      '${_safe(pageId)}-${_fnv('${folder.replaceAll(r'\', '/').toLowerCase()}|$pageId').toRadixString(16)}';

  String _path(String stem, String ext) => '${directory.path}${Platform.pathSeparator}$stem.$ext';

  // The k-th file an entry of [folder] and [id] may have: the name, then
  // `<name>_dup2`, `_dup3`, ...
  // With [raw], by the name of [folder] as written, not its canonical form.
  File _slot(String folder, String id, int k, {bool raw = false}) {
    final n = raw ? _rawName(folder, id) : _name(folder, id);
    return File(_path(k == 1 ? n : '${n}_dup$k', 'entry'));
  }

  // [selectedKey]: the entry ([RecoveryEntry.key]) the slot held when the writer chose it (null:
  // it was free). Just before the rename the slot is looked at again, and a
  // writer whose transaction was abandoned stops: it must not publish over a
  // slot that changed since (build: R-1 v5 pre-merge, timed-out transactions).
  Future<void> _atomic(File f, String text, {bool checkSlot = false, String? selectedKey, RecoveryTx? tx, bool Function()? mayReplace}) async {
    final tmp = File('${f.path}.${DateTime.now().microsecondsSinceEpoch}-${_tmpCounter++}.tmp');
    try {
      await tmp.writeAsString(text, flush: true);
    } on Object {
      await _tryDelete(tmp);
      rethrow;
    }
    // A failure injected here stands for a crash: the file stays.
    await hook?.call('tmp-written');
    if (checkSlot) {
      final now = await _peek(f);
      final nowKey = now == null ? (await f.exists() ? '?' : null) : _keyOfEnv(now);
      if ((tx?.abandoned ?? false) || nowKey != selectedKey || !(mayReplace?.call() ?? true)) {
        await _tryDelete(tmp);
        if (tx?.abandoned ?? false) throw const RecoveryTimeout();
        throw const RecoveryRefused('the entry changed while it was being written');
      }
    }
    // If the rename fails, the complete tmp stays: it may be the only copy of
    // the newest edit, and the next listing promotes it.
    await tmp.rename(f.path);
  }

  // Writes [text] to a unique tmp and publishes it at the free slot [f] without
  // replacing anything. False if a file is at [f] now (the tmp is removed).
  // [stillWanted]: asked right before the publish; false counts as such a file.
  // Throws [PublicationUnconfirmed] when the entry may have been there before
  // the file that is at [f] now: it is not written to another slot.
  Future<bool> _atomicNew(File f, String text, {bool Function()? stillWanted}) async {
    final tmp = File('${f.path}.${DateTime.now().microsecondsSinceEpoch}-${_tmpCounter++}.tmp');
    try {
      await tmp.writeAsString(text, flush: true);
    } on Object {
      await _tryDelete(tmp);
      rethrow;
    }
    // A failure injected here stands for a crash: the complete tmp stays.
    await hook?.call('tmp-written');
    var published = false;
    try {
      published = (stillWanted?.call() ?? true) && await _moveToFree(tmp, f);
      return published;
    } finally {
      // A refused or failed publish leaves no tmp behind.
      if (!published) await _tryDelete(tmp);
    }
  }

  // Whether anything is at [f]'s path: a file, a directory, or a link (also a
  // dangling one). A slot like that is never published into.
  static bool _occupied(File f) => FileSystemEntity.typeSync(f.path, followLinks: false) != FileSystemEntityType.notFound;

  // Moves the finished file [from] to the free slot [to] without replacing
  // anything. False if something is there now. Where the volume can't do an
  // exclusive publish (no hard links) and the slot is still free, it renames,
  // as the store always did: only for files of the same form (cross-form moves
  // call [publishNew] themselves). The no-replace rename comes first
  // (the coordinated [moveExclusive]); the check-then-rename stays only for a
  // volume that can't rename without replacing, and a busy file rethrows.
  Future<bool> _moveToFree(File from, File to) async {
    try {
      return await publishNew(from, to.path);
    } on StorageBusy {
      rethrow; // nothing was written: never a fallback write
    } on FileSystemException catch (e, st) {
      switch (await moveExclusive(from.path, to.path)) {
        case MoveOutcome.moved:
          return true;
        case MoveOutcome.targetExists:
          return false;
        case MoveOutcome.unknown:
          throw PublicationUnconfirmed(to.path);
        case MoveOutcome.busy:
          Error.throwWithStackTrace(e, st);
        case MoveOutcome.cannotRename:
          if (_occupied(to)) return false;
          await from.rename(to.path);
          return true;
      }
    }
  }

  // Looks at the next slot after a lost publish: the same one again if
  // something is there now, else the following one (never a busy loop).
  static int _afterLostPublish(File slot, int k) => _occupied(slot) ? k - 1 : k;

  static Future<void> _tryDelete(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } on Object {
      // Nothing more to do.
    }
  }

  // Old files (their names) whose entry in the current form may have been
  // written and replaced since. Not written again while this store lives.
  final Set<String> _inDoubt = {};
  static const _convertedInDoubt = 'it may have been converted already; it is kept as it is';

  static String _encode(
    String folder,
    String pageId,
    String time,
    String? base,
    String page, [
    RecoveryLanded? landed,
    RecoveryAiOrigin? ai,
    RecoveryConsumed? consumed,
    String? binder,
  ]) => jsonEncode({
    'format': 2,
    'folder': folder,
    'pageId': pageId,
    'time': time,
    'base': base,
    'page': page,
    if (landed != null) 'landed': landed.toJson(),
    if (ai != null) 'ai': ai.toJson(),
    if (consumed != null) 'consumed': consumed.toJson(),
    'binder': ?binder,
  });

  static DateTime? _tryTime(Object? raw) => DateTime.tryParse('$raw')?.toUtc();

  static DateTime _time(Object? raw) => _tryTime(raw) ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  // Whether [held] makes a copy with [text], [base] and [time] redundant: the
  // same page and base, or a strictly later time (when both can be read). An
  // equal time with different content, or a time that can't be read, never
  // does.
  static bool _stands(_Env held, String text, String? base, DateTime? time) =>
      (held.text == text && held.base == base) || (time != null && held.timeOk && held.time.isAfter(time));

  // [_stands] between files of one form. Between files whose raw folder strings
  // differ (an old absolute form and the new one) only identity (same page and
  // base) makes one redundant: a later time never does (cross-form rule).
  bool _standsFrom(_Env held, String rawKey, String text, String? base, DateTime? time) =>
      held.rawKey == rawKey ? _stands(held, text, base, time) : (held.text == text && held.base == base);

  // Whether an entry already holds what an old metadata file holds.
  // The metadata holds no page text, so a strictly later entry of the same
  // location key and page stands for it whatever form it is in.
  bool _jsonHeld(_Env e, ({String folder, String id, DateTime? time, String? base}) m) =>
      e.key == _locKey(m.folder) &&
      e.id == m.id &&
      (e.base == m.base || (m.time != null && e.timeOk && e.time.isAfter(m.time!)));

  // Parses an entry file's text. Throws a FormatException if it isn't one, and a
  // [_DamagedAiOrigin] if only its `ai` key can't be read: no caller but a listing
  // may use such a file, so it counts as unreadable everywhere else.
  _Env _parse(String text, {String? path}) {
    final meta = jsonDecode(text);
    if (meta is! Map || meta['format'] != 2) throw const FormatException('unknown format');
    final folder = meta['folder'];
    final id = meta['pageId'];
    final b = meta['base'];
    final page = meta['page'];
    if (folder is! String || id is! String || page is! String || (b != null && b is! String)) {
      throw const FormatException('missing fields');
    }
    final t = _tryTime(meta['time']);
    final ai = RecoveryAiOrigin.fromJson(meta['ai']);
    final env = _Env(
      folder,
      id,
      t ?? _time(null),
      t != null,
      b as String?,
      page,
      _locKey(folder),
      _key(folder),
      landed: RecoveryLanded.fromJson(meta['landed']),
      ai: ai,
      consumed: RecoveryConsumed.fromJson(meta['consumed']),
      binder: meta['binder'] is String ? meta['binder'] as String : null,
      path: path,
    );
    if (ai == null && meta.containsKey('ai')) throw _DamagedAiOrigin(env);
    return env;
  }

  // What a listing makes of the entry file at [path] holding [bytes]: an entry,
  // or a damaged AI write if everything but its `ai` key agrees. Throws for any
  // other file.
  ({RecoveryEntry? entry, DamagedAiWrite? damagedAi}) _listed(String path, List<int> bytes) {
    final stem = _stemOf(path);
    NotedPage checked(_Env env) {
      final page = readPage(env.text);
      _checkIdentity(stem, _rawName(env.folder, env.id), env.id, page, env.base);
      return page;
    }

    try {
      final env = _parse(utf8.decode(bytes));
      return (entry: _entryOf(env, checked(env), stem), damagedAi: null);
    } on _DamagedAiOrigin catch (e) {
      final page = checked(e.env);
      return (entry: null, damagedAi: DamagedAiWrite._(path, ContentIdentity.ofBytes(bytes), resolveStoredPath(e.env.folder, windows: windows), e.env.binder, e.env.id, page.meta.title));
    }
  }

  void _setDamagedAi(List<DamagedAiWrite> found) => _damagedAi
    ..clear()
    ..addAll({for (final d in found) d.key: d});

  // Deletes the file of [d] while it holds exactly what was listed and
  // [stillAllowed] says so. False: it is kept.
  Future<bool> _deleteDamagedAiNow(DamagedAiWrite d, RecoveryTx tx, bool Function()? stillAllowed) async {
    if (tx.abandoned) throw const RecoveryTimeout();
    final r = await deleteFileIfMatches(
      d.path,
      identity: d.identity,
      stillRedundant: () => !tx.abandoned && (stillAllowed?.call() ?? true),
    );
    if (tx.abandoned && !r.deleted) throw const RecoveryTimeout();
    if (!r.deleted && r.outcome != DeleteOutcome.absent) return false;
    _damagedAi.remove(d.key);
    return true;
  }

  // The envelope of an entry file, only if [list] would accept it: the
  // embedded page, the base and the file name must agree with the metadata. A
  // file that fails is null, so it is never replaced, never counts as holding
  // or superseding anything, and is left to [list] to report.
  Future<_Env?> _peek(File f) async {
    try {
      final env = _parse(await f.readAsString(), path: f.path);
      _checkIdentity(_stemOf(f.path), _rawName(env.folder, env.id), env.id, readPage(env.text), env.base);
      return env;
    } on Object {
      return null;
    }
  }

  /// Writes (or replaces) the entry of [page], belonging in [folder].
  ///
  /// With [replaceable] ([RecoveryEntry.key]s), a slot that holds anything else is not
  /// replaced: a [RecoveryRefused] is thrown and the slot is left as it is, even if the
  /// index doesn't list it (a file put there from outside). A slot holding an entry of
  /// [passOver] is left alone, as with [freshSlot]: the write goes to another slot. With
  /// [beside] so is a slot that would be refused.
  Future<RecoveryEntry> write({
    required String folder,
    required NotedPage page,
    required String? baseText,
    required DateTime time,
    Set<String>? replaceable,
    bool freshSlot = false,
    bool beside = false,
    Set<String> passOver = const {},
    RecoveryLanded? landed,
    RecoveryAiOrigin? ai,
    RecoveryConsumed? consumed,
  }) => _serial(
    (tx) => _writeNow(
      folder: folder,
      page: page,
      baseText: baseText,
      time: time,
      replaceable: replaceable,
      freshSlot: freshSlot,
      beside: beside,
      passOver: passOver,
      landed: landed,
      ai: ai,
      consumed: consumed,
      tx: tx,
    ),
  );

  Future<RecoveryEntry> _writeNow({
    required String folder,
    required NotedPage page,
    required String? baseText,
    required DateTime time,
    Set<String>? replaceable,
    bool freshSlot = false,
    bool beside = false,
    Set<String> passOver = const {},
    RecoveryLanded? landed,
    RecoveryAiOrigin? ai,
    RecoveryConsumed? consumed,
    String? binder,
    RecoveryTx? tx,
    bool Function()? stillWanted,
  }) async {
    binder ??= binderOf?.call(folder);
    // Asked before each step of a kept copy that changes the folder: it may go on
    // after it was given up ([RecoveryTx.copying]).
    void fence() {
      if (!(stillWanted?.call() ?? true)) throw const RecoveryRefused('it is not wanted any more');
    }

    await hook?.call('write');
    fence();
    await directory.create(recursive: true);
    try {
      // An entry of the old layout for this page is converted first, so the
      // new generation replaces it, not sits beside it. A file a crashed
      // checked delete set aside is put back first, so no pair is split. A kept
      // copy replaces nothing, and leaves them to the next write.
      if (stillWanted == null) {
        await sweepAsideFiles(directory, extension: '.canvas');
        await sweepAsideFiles(directory, extension: '.json');
        await _migrate([], [], tx, null);
      }
    } on Object {
      // Never let it stop the edit from being kept.
    }
    // The entry of this page and location, or a free name; an entry of
    // another location or page (or one that can't be read) is never replaced.
    final key = _locKey(folder);
    final stored = storedPath(folder, windows: windows);
    final text = writePage(page);
    File? target;
    String? selectedKey;
    (String, RecoveryAiOrigin?)? replaced;
    bool Function()? mayReplace;
    for (var k = 1; target == null; k++) {
      final f = _slot(folder, page.id, k);
      if (!await f.exists()) {
        target = f;
        break;
      }
      if (freshSlot) continue;
      final e = await _peek(f);
      if (e != null && e.key == key && e.id == page.id) {
        final held = _keyOfEnv(e);
        // An AI write kept for recovery is never replaced by a write that is not one.
        // Nor is a merged copy's entry by a write without its mark, or another binder's.
        if (_apart(e.binder, binder) || passOver.contains(held) || (e.ai != null && ai == null) || (e.consumed != null && consumed == null)) continue;
        selectedKey = held;
        replaced = (_generationOf(e.folder, e.time, e.base, e.text), e.ai);
        if (replaceable != null && !replaceable.contains(selectedKey)) {
          if (beside) {
            selectedKey = null;
            replaced = null;
            continue;
          }
          throw const RecoveryRefused('the recovery folder holds an entry for this page that Noted did not write');
        }
        // One that holds what this write doesn't stays: the write goes beside it,
        // and whether it may go is asked once the edits are on the disk.
        mayReplace = await _askMayGo(_heldBy(e), f.path, null, (folder: folder, pageId: page.id, page: text, base: baseText, binder: binder));
        if (!mayReplace()) {
          mayReplace = null;
          selectedKey = null;
          replaced = null;
          continue;
        }
        target = f;
      }
    }
    final content = _encode(stored, page.id, time.toUtc().toIso8601String(), baseText, text, landed, ai, consumed, binder);
    if (stillWanted != null) {
      // Without replacing: new edits may take the slot meanwhile.
      fence();
      try {
        if (!await _atomicNew(target, content, stillWanted: stillWanted)) throw const RecoveryRefused('its place was taken, or it is not wanted any more');
      } on PublicationUnconfirmed {
        throw const RecoveryRefused('it may have been written already');
      }
      fence();
    } else {
      await _atomic(target, content, checkSlot: true, selectedKey: selectedKey, tx: tx, mayReplace: mayReplace);
    }
    final written = RecoveryEntry._(
      stored,
      resolveStoredPath(stored, windows: windows),
      page.id,
      time.toUtc(),
      baseText,
      text,
      page,
      _stemOf(target.path),
      directory,
      landed,
      ai,
      consumed,
      binder,
    );
    // The generation this one replaced is retired, and so is its old-form twin.
    if (replaced != null) {
      _retireTwin(replaced.$1, replaced.$2);
      _noteReplaced(target.path, RecoveryEntry.keyOf(replaced.$1, replaced.$2), written.key);
    }
    _indexPut(written);
    return written;
  }

  // Checks that the identities of an entry agree: the metadata's page id, the
  // page's, the base's and the file name's. Throws a FormatException if not.
  // [allowedStem] is the name the entry must have.
  static void _checkIdentity(String stem, String allowedStem, String id, NotedPage page, String? base) {
    if (page.id != id) {
      throw FormatException('the page is "${page.id}" but the entry says "$id"');
    }
    if (base != null) {
      final b = readPage(base);
      if (b.id != id) throw FormatException('the base is page "${b.id}" but the entry says "$id"');
    }
    if (stem != allowedStem && !RegExp('^${RegExp.escape(allowedStem)}_dup\\d+\$').hasMatch(stem)) {
      throw const FormatException('the file name does not belong to the entry');
    }
  }

  static String _why(Object e) => e is FormatException
      ? e.message
      : e is PageFormatException
      ? e.message
      : _plain(e);

  // Not a format error: a plain reason for the user, the detail to the log.
  static String _plain(Object e) {
    debugPrint('Reading a recovery file failed: $e');
    return "the file couldn't be read";
  }

  // The stem of the recovery file at [path]: its name with its one extension
  // taken off, never more. Reservation, migration and listing all name files
  // this way, so a name with an extra dotted part (`<stem>.backup.entry`)
  // fails [_checkIdentity] in all three and is left (0124).
  static String _stemOf(String path) => _baseName(path).replaceFirst(RegExp(r'\.[^.]*$'), '');

  // [_stemOf] of a path whose extension [_migrate] or a listing already took
  // off: the name as it is.
  static String _stemOfBase(String base) => _baseName(base);

  static void _report(List<String> problems, List<UnreadablePage> damaged, String path, String why) {
    problems.add('$path: $why');
    damaged.add(UnreadablePage(path, "Recovery entry can't be read: $why"));
  }

  // Every readable entry file in the folder.
  Future<List<_Env>> _envelopes() async {
    final out = <_Env>[];
    await for (final f in directory.list()) {
      if (f is File && f.path.endsWith('.entry')) {
        final e = await _peek(f);
        if (e != null) out.add(e);
      }
    }
    return out;
  }

  // Removes the files of an old entry. After it was converted, the metadata
  // goes first, so that what is left after an interruption is a page file
  // that equals the new entry's page. After it was superseded by an entry
  // with other content, the page file goes first, so that what is left is a
  // metadata file that the entry is known to stand for. Either way the
  // leftover is recognised as already dealt with and just removed.
  //
  // Each file goes only while it still holds the bytes that were read and
  // converted (0124, 0131); one that was replaced meanwhile is kept and
  // reported as a lone file on every start. When the first file now holds
  // other bytes than were read (it was replaced), the second is still removed
  // against the bytes that were read: left in place, it would be paired with
  // the replacement on the next start, and the time rule (a strictly later
  // entry stands for the pair) would then remove the replacement against its
  // own fresh bytes. When the first delete failed for any other reason (busy
  // folder, I/O error), both stay and the next start retries the pair.
  //
  // A pair's page text is deleted only once an entry holds it (see [_migrate]),
  // so a replacement that looks like part of an original pair is published
  // first and loses nothing.
  Future<void> _removeLegacy(
    String base,
    List<int> metaBytes,
    List<int> pageBytes, {
    required bool pageFirst,
    bool Function()? stillRedundant,
  }) async {
    final (first, second) = pageFirst
        ? ('$base.canvas', '$base.json')
        : ('$base.json', '$base.canvas');
    List<int> bytesOf(String p) => p.endsWith('.json') ? metaBytes : pageBytes;
    try {
      await _deleteChecked(first, bytesOf(first), stillRedundant: first.endsWith('.canvas') ? stillRedundant : null);
    } on Object catch (e) {
      if (e is RecoveryTimeout) rethrow;
      var message = e is FormatException ? e.message : 'it could not be removed ($e)';
      // Only a first file that now holds other bytes is a replacement.
      var replaced = false;
      try {
        final now = File(first);
        replaced = await now.exists() && !_sameBytes(await now.readAsBytes(), bytesOf(first));
      } on Object {
        replaced = false;
      }
      if (!replaced) throw FormatException(message);
      // Page first (an entry holds the text, or it was published base-less): a
      // replaced .canvas keeps the .json, so the next pass pairs the
      // replacement and deals with it. Only the converted path (json first)
      // still deletes its partner against the bytes read (0219).
      if (pageFirst) throw FormatException(message);
      try {
        await _deleteChecked(second, bytesOf(second), stillRedundant: second.endsWith('.canvas') ? stillRedundant : null);
      } on Object catch (e2) {
        if (e2 is RecoveryTimeout) rethrow;
        message += '; the other file: ${e2 is FormatException ? e2.message : e2}';
      }
      throw FormatException(message);
    }
    await hook?.call('legacy-first-deleted');
    await _deleteChecked(second, bytesOf(second), stillRedundant: second.endsWith('.canvas') ? stillRedundant : null);
  }

  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // Deletes [path] only while it holds [bytes]; otherwise it is kept and a
  // FormatException tells why, so the caller reports it with the path. The
  // primitive sets a file aside while it compares; a leftover under that name
  // is put back by the sweep at the start of [_listNow] and of [_writeNow].
  Future<void> _deleteChecked(String path, List<int> bytes, {bool Function()? stillRedundant}) async {
    final DeleteResult r;
    try {
      r = await deleteFileIfMatches(
        path,
        bytes: bytes,
        beforeDelete: () async => await hook?.call('legacy-compare'),
        stillRedundant: stillRedundant,
        beforeFinalCheck: (_) async => await hook?.call('legacy-final-check'),
      );
    } on KeptFileSystemException catch (e) {
      throw FormatException('it could not be removed and is kept as ${e.keptPaths.join(', ')}');
    } on StorageBusy {
      throw const FormatException('the folder was busy, so it is kept');
    }
    if (r.deleted || r.outcome == DeleteOutcome.absent) return;
    final kept = [if (r.keptPath != null) r.keptPath!, ...r.alsoKept].where((k) => k != path);
    throw FormatException(
      'it changed while it was being converted, so it is kept'
      '${kept.isEmpty ? '' : ' as ${kept.join(', ')}'}',
    );
  }

  // The base of the entry file at [path], if it has one that can be read.
  String? _baseOf(String? path) {
    if (path == null) return null;
    try {
      return _parse(File(path).readAsStringSync()).base;
    } on Object {
      return null;
    }
  }

  // Whether the entry file that held a pair's page text still does: read again
  // synchronously, right before the unlink, so a holder replaced or removed
  // after rule H looked keeps the pair. It must parse as an entry of the same
  // location key and page with the exact text and the pair's base or no base.
  bool _holderStillHolds(String? path, String key, String id, String text, String? base) {
    if (path == null) return false;
    try {
      final e = _parse(File(path).readAsStringSync());
      _checkIdentity(_stemOf(path), _rawName(e.folder, e.id), e.id, readPage(e.text), e.base);
      return e.key == key && e.id == id && e.text == text && (e.base == base || e.base == null);
    } on Object {
      return false;
    }
  }

  /// Whether [entry]'s file still holds its page text, read synchronously: for a
  /// delete that relies on it.
  bool entryHoldsText(RecoveryEntry entry) => _entryStillHasText(entry.file.path, entry.pageText);

  // Whether the entry file at [path] still parses as an entry that passes the
  // identity check and holds exactly [text] (read synchronously, for the guard
  // of a lone .canvas's delete).
  bool _entryStillHasText(String? path, String text) {
    if (path == null) return false;
    try {
      final e = _parse(File(path).readAsStringSync());
      _checkIdentity(_stemOf(path), _rawName(e.folder, e.id), e.id, readPage(e.text), e.base);
      return e.text == text;
    } on Object {
      return false;
    }
  }

  // Converts entries of the old two-file layout to the single file. Safe to
  // stop at any point and to run again: the new file is complete before the
  // old ones are removed. An old entry whose page text an entry of the same
  // page and location holds (the same text and base, or the same text with no
  // base) is just removed. One that a
  // strictly later entry stands for, but nothing holds, is published with no
  // base (a replacement's base is unknown). Otherwise it is converted with its
  // base, under `<name>_dup<n>` if the name is taken; one whose time can't be
  // read stays as it is. Done entries count as holders, and none is deleted
  // here (the landed-leftover pass does that). Old
  // files that can't be converted stay, and are described in [problems] and
  // [damaged].
  Future<void> _migrate(List<String> problems, List<UnreadablePage> damaged, RecoveryTx? tx, FolderLooks? looks) async {
    final bases = <String>{};
    await for (final f in directory.list()) {
      if (f is! File) continue;
      final p = f.path;
      if (p.endsWith('.canvas') || p.endsWith('.json')) bases.add(p.substring(0, p.lastIndexOf('.')));
    }
    List<_Env>? envs;
    for (final base in bases.toList()..sort()) {
      final stem = _stemOfBase(base);
      try {
        final metaFile = File('$base.json');
        final pageFile = File('$base.canvas');
        final hasMeta = await metaFile.exists();
        final hasPage = await pageFile.exists();
        if (!hasMeta || !hasPage) {
          // Half an old entry: only removed when an entry already holds it.
          envs ??= await _envelopes();
          if (hasPage) {
            final bytes = await pageFile.readAsBytes();
            final text = utf8.decode(bytes);
            readPage(text);
            final holding = envs.where((e) => e.text == text).firstOrNull;
            if (holding != null) {
              await hook?.call('legacy-half-read');
              try {
                await _deleteChecked(pageFile.path, bytes, stillRedundant: () => _entryStillHasText(holding.path, text));
              } finally {
                envs = null;
              }
              continue;
            }
            throw const FormatException('the .json file of the entry is missing');
          }
          final bytes = await metaFile.readAsBytes();
          final m = _legacyMeta(jsonDecode(utf8.decode(bytes)));
          if (envs.any((e) => _jsonHeld(e, m))) {
            await hook?.call('legacy-half-read');
            try {
              await _deleteChecked(metaFile.path, bytes);
            } finally {
              envs = null;
            }
            continue;
          }
          throw const FormatException('the .canvas file of the entry is missing');
        }
        final metaBytes = await metaFile.readAsBytes();
        final pageBytes = await pageFile.readAsBytes();
        final m = _legacyMeta(jsonDecode(utf8.decode(metaBytes)));
        final text = utf8.decode(pageBytes);
        _checkIdentity(stem, _legacyName(m.folder, m.id), m.id, readPage(text), m.base);
        final key = _locKey(m.folder);
        var already = false;
        String? holder;
        // One pass over the entries (done ones too) before the slots. T: a
        // strictly later entry of this location key and page stands for the
        // pair by time, whatever form it is in. Rule H: an entry holds the
        // pair's page text, with the same base or with no base (a base-less
        // entry's replay keeps every box of the text), whether or not T holds.
        envs ??= await _envelopes();
        var timeSuperseded = false;
        for (final e in envs) {
          if (e.key == key &&
              e.id == m.id &&
              m.time != null &&
              e.timeOk &&
              e.time.isAfter(m.time!)) {
            timeSuperseded = true;
            break;
          }
        }
        for (final e in envs) {
          if (e.key == key && e.id == m.id && e.text == text && (e.base == m.base || e.base == null)) {
            already = true;
            holder = e.path;
            break;
          }
        }
        // Not held but superseded by time: the page comes back as an entry
        // with no base (a replacement's base is unknown). Otherwise it is
        // converted with its base.
        final converted = !already && !timeSuperseded;
        final content = _encode(
          m.folder,
          m.id,
          (m.time ?? _time(null)).toIso8601String(),
          timeSuperseded ? null : m.base,
          text,
        );
        // The slots of the entry's own raw name: an old-form entry is
        // converted in its own form and moved by the re-key pass.
        for (var k = 1; !already; k++) {
          final f = _slot(m.folder, m.id, k, raw: true);
          if (tx?.abandoned ?? false) throw const RecoveryTimeout();
          if (!_occupied(f)) {
            // Taken without replacing anything; if something appeared
            // meanwhile, the same slot is looked at again.
            if (_inDoubt.contains(base)) throw const FormatException(_convertedInDoubt);
            final bool made;
            try {
              made = await _atomicNew(f, content);
            } on PublicationUnconfirmed {
              _inDoubt.add(base);
              throw const FormatException(_convertedInDoubt);
            }
            if (made) {
              envs = null; // the entries changed
              holder = f.path; // the entry just published holds the text
              break;
            }
            k = _afterLostPublish(f, k);
            continue;
          }
          final e = await _peek(f);
          if (e == null || e.key != key || e.id != m.id) continue;
          if (m.time == null) {
            throw const FormatException(
              'its time can\'t be read, so it is kept beside the entry that has its name',
            );
          }
        }
        await hook?.call('envelope-published');
        // What the pair holds and the entry that stands for it may not: its base.
        final heldBase = already || timeSuperseded ? _baseOf(holder) : m.base;
        final mayGo = await _askMayGo(
          (folder: m.folder, pageId: m.id, page: text, base: m.base, binder: null),
          pageFile.path,
          looks,
          null,
          [(folder: m.folder, pageId: m.id, page: text, base: heldBase, binder: null)],
        );
        if (tx?.abandoned ?? false) throw const RecoveryTimeout();
        if (!mayGo()) {
          debugPrint('The old recovery entry $stem holds a file its page does not, so it is kept');
          continue;
        }
        try {
          await _removeLegacy(
            base,
            metaBytes,
            pageBytes,
            pageFirst: !converted,
            stillRedundant: () => _holderStillHolds(holder, key, m.id, text, timeSuperseded && !already ? null : m.base) && mayGo(),
          );
        } finally {
          envs = null; // a delete may have changed the folder
        }
      } on Object catch (e) {
        if (e is RecoveryTimeout) rethrow;
        _report(problems, damaged, base, _why(e));
      }
    }
  }

  static ({String folder, String id, DateTime? time, String? base}) _legacyMeta(Object? meta) {
    if (meta is! Map || meta['format'] != 1) throw const FormatException('unknown format');
    final folder = meta['folder'];
    final id = meta['pageId'];
    final b = meta['base'];
    if (folder is! String || id is! String || (b != null && b is! String)) {
      throw const FormatException('missing fields');
    }
    return (folder: folder, id: id, time: _tryTime(meta['time']), base: b as String?);
  }

  // Deals with `.tmp` files left by a write that didn't finish. One that is a
  // complete, consistent entry is promoted if no entry of its page and
  // location holds it, or if it is strictly newer; it is deleted if an entry
  // has the same page and base or a strictly later time; with the same time
  // and other content it is kept under the next free name. One whose time
  // can't be read, and the rest, are kept and reported.
  Future<void> _settleTmps(List<String> problems, List<UnreadablePage> damaged, RecoveryTx? tx, FolderLooks? looks) async {
    final tmps = <File>[];
    await for (final f in directory.list()) {
      if (f is File && f.path.endsWith('.tmp')) tmps.add(f);
    }
    tmps.sort((a, b) => a.path.compareTo(b.path));
    List<_Env>? envs;
    for (final f in tmps) {
      final file = f.path.split(RegExp(r'[\\/]')).last;
      // A re-key temp is settled by the re-key pass, never renamed over anything.
      if (file.contains(_rekeyMark)) continue;
      try {
        final text = await f.readAsString();
        final at = file.indexOf('.entry.');
        if (at >= 0) {
          final env = _parse(text);
          _checkIdentity(file.substring(0, at), _rawName(env.folder, env.id), env.id, readPage(env.text), env.base);
          // The same entry but for its merged-copy mark: a mark write that did not
          // finish. It settles into the slot that holds its generation, wherever
          // that is (a free slot 1 is no reason to start a second file), and only
          // if it is not older than that slot's last write; a tmp with the mark
          // replaces the slot, one without the mark the slot has is dropped.
          var markWrite = false;
          final tmpMicros = int.tryParse(RegExp(r'\.(\d+)-\d+\.tmp$').firstMatch(file)?.group(1) ?? '');
          for (var k = 1; k <= 64 && !markWrite; k++) {
            if (tx?.abandoned ?? false) throw const RecoveryTimeout();
            final target = _slot(env.folder, env.id, k, raw: true);
            if (!_occupied(target)) continue;
            final e = await _peek(target);
            if (e == null || e.key != env.key || e.id != env.id || e.ai != env.ai || e.consumed == env.consumed || e.binder != env.binder) continue;
            if (e.rawKey != env.rawKey || e.text != env.text || e.base != env.base || !e.timeOk || !env.timeOk || e.time != env.time || e.landed != null) continue;
            markWrite = true;
            // An older tmp never replaces a mark; the only mark there is is carried
            // whatever its time (an unmarked slot would replay what the mark drops).
            final older = e.consumed != null && tmpMicros != null && tmpMicros ~/ 1000 < (await File(target.path).lastModified()).millisecondsSinceEpoch;
            if (env.consumed != null && !older) {
              await _settleTmp(f, text, target.path, e, replace: true);
              envs = null;
            } else {
              await _settleTmp(f, text, target.path, e);
            }
          }
          if (markWrite) continue;
          // Another slot of this page and location may already hold exactly
          // this; the tmp must not be renamed over an older slot then. Only after
          // the look for its own generation: another entry of the same text that
          // got the mark first does not make this one's mark write redundant.
          envs ??= await _envelopes();
          final held = envs.where((e) => _sameContent(e, env) && !_doneBefore(e, env)).firstOrNull;
          if (held != null) {
            envs = null; // read again if the tmp stays
            await _settleTmp(f, text, held.path!, held);
            continue;
          }
          // A tmp named for a `_dupN` slot was heading for a fresh slot: it
          // goes only into a free one, never over slot 1 or any entry there.
          final fresh = RegExp(r'_dup\d+\.entry\.').hasMatch(file);
          // Only the slots of its own raw name: an old-form tmp never meets a
          // new-key slot here (the re-key pass moves it).
          for (var k = 1; ; k++) {
            if (tx?.abandoned ?? false) throw const RecoveryTimeout();
            final target = _slot(env.folder, env.id, k, raw: true);
            if (fresh && _occupied(target)) continue;
            if (!_occupied(target)) {
              // Never over a file that appeared meanwhile.
              final bool moved;
              try {
                moved = await _moveToFree(f, target);
              } on PublicationUnconfirmed {
                envs = null;
                if (_occupied(f)) rethrow;
                break; // it is not here any more: whatever is there stands
              }
              if (moved) {
                envs = null; // the entries changed
                break;
              }
              k = _afterLostPublish(target, k);
              continue;
            }
            final e = await _peek(target);
            if (e == null || e.key != env.key || e.id != env.id || e.ai != env.ai || e.consumed != env.consumed || _apart(e.binder, env.binder)) continue;
            if (_sameContent(e, env) && _doneBefore(e, env)) continue;
            if (_standsFrom(e, env.rawKey, env.text, env.base, env.timeOk ? env.time : null)) {
              // Older, but it may hold what the entry only refers to: then it
              // takes the next free name.
              final mayGo = await _askMayGo(_heldBy(env), f.path, looks, _heldBy(e));
              if (!mayGo()) {
                if (looks == null) break; // for a listing that may look
                continue;
              }
              await _settleTmp(f, text, target.path, e, mayGo: mayGo);
              break;
            }
            if (!env.timeOk) throw const FormatException('its time can\'t be read, so it is kept');
            // A twin marked done (kept for its old-form aliases) is never replaced:
            // the temp takes the next free name and is offered.
            if (e.landed?.done ?? false) continue;
            if (e.rawKey == env.rawKey && e.timeOk && env.time.isAfter(e.time)) {
              // The copies its writer made of what [e] alone holds let it be replaced:
              // beside it, both would be merged. The first listing has no index yet.
              final others = [for (final x in envs!) if (x.id == env.id && x.key == env.key && x.path != target.path) _heldBy(x)];
              final mayGo = await _askMayGo(_heldBy(e), target.path, looks, _heldBy(env), others);
              if (!mayGo()) continue;
              await _settleTmp(f, text, target.path, e, replace: true, mayGo: mayGo);
              _noteReplaced(target.path, _keyOfEnv(e), _keyOfEnv(env));
              envs = null;
              break;
            }
            // Same time, other content (or the entry's time is unreadable):
            // both are kept; it takes the next free name.
          }
        } else if (file.endsWith('.canvas.tmp') || file.endsWith('.json.tmp')) {
          // An unfinished write of the old layout: removed when an entry
          // already holds what it holds.
          envs ??= await _envelopes();
          final _Env? held;
          if (file.endsWith('.canvas.tmp')) {
            readPage(text);
            held = envs.where((e) => e.text == text).firstOrNull;
          } else {
            final m = _legacyMeta(jsonDecode(text));
            held = envs.where((e) => _jsonHeld(e, m)).firstOrNull;
          }
          if (held == null) throw const FormatException('an unfinished write was left here');
          envs = null; // read again if the tmp stays
          await _settleTmp(f, text, held.path!, held);
        } else {
          throw const FormatException('an unfinished write was left here');
        }
      } on Object catch (e) {
        if (e is RecoveryTimeout) rethrow;
        _report(problems, damaged, f.path, _why(e));
      }
    }
  }

  // Removes the unfinished write [tmp], which held [text], because the entry at
  // [path] (read as [seen]) makes it redundant or, with [replace], puts it in that
  // entry's place. Both files are read again right before: one that changed
  // since keeps the tmp, and it is reported. So does a no of [mayGo], for what goes
  // with a page or base that the other doesn't have.
  Future<void> _settleTmp(File tmp, String text, String path, _Env seen, {bool replace = false, bool Function()? mayGo}) async {
    await hook?.call('tmp-settle');
    if (!(mayGo?.call() ?? true)) throw const FormatException('it holds a file the page does not, so it is kept');
    if (!_stillHolds(path, seen) || tmp.readAsStringSync() != text) {
      throw const FormatException('the entry it belongs to changed meanwhile, so it is kept');
    }
    if (replace) {
      tmp.renameSync(path);
    } else {
      tmp.deleteSync();
    }
  }

  /// Reads every entry. Files that can't be read, or whose identities
  /// disagree, are reported, not removed, and are never offered.
  ///
  /// Refreshes the index from what it finds.
  Future<RecoveryListing> list() => _serial((tx) => _listNow(tx, tx.looks));

  /// Fills the index from the entry files as they are, without settling,
  /// converting or deleting anything: for a process that doesn't hold the
  /// recovery lock (it only reads).
  Future<void> indexReadOnly() => _serial((tx) async {
    final entries = <RecoveryEntry>[];
    final damagedAi = <DamagedAiWrite>[];
    var complete = true;
    if (await directory.exists()) {
      await for (final f in directory.list()) {
        if (f is! File || !f.path.endsWith('.entry')) continue;
        try {
          final l = _listed(f.path, await f.readAsBytes());
          if (l.entry != null) entries.add(l.entry!);
          if (l.damagedAi != null) damagedAi.add(l.damagedAi!);
        } on Object {
          complete = false;
          // Reported by a real listing; not offered here.
        }
      }
    }
    _setDamagedAi(damagedAi);
    _setIndex(entries, complete: complete);
  });

  /// Reads [entry]'s file again: true only if it holds exactly this generation.
  /// With [consumed], the file must also hold a readable merged-copy mark equal to it.
  Future<bool> verify(RecoveryEntry entry, {RecoveryConsumed? consumed}) =>
      _serial((tx) => _verifyNow(entry, consumed));

  Future<bool> _verifyNow(RecoveryEntry entry, RecoveryConsumed? consumed) async {
    final e = await _peek(entry.file);
    return e != null && _keyOfEnv(e) == entry.key && (consumed == null || e.consumed == consumed);
  }

  RecoveryEntry _entryOf(_Env env, NotedPage page, String stem) => RecoveryEntry._(
    env.folder,
    resolveStoredPath(env.folder, windows: windows),
    env.id,
    env.time,
    env.base,
    env.text,
    page,
    stem,
    directory,
    env.landed,
    env.ai,
    env.consumed,
    env.binder,
  );

  // The envelope [e] was listed from.
  _Env _envOf(RecoveryEntry e) => _Env(
    e.storedFolder,
    e.pageId,
    e.time,
    e.time.millisecondsSinceEpoch != 0,
    e.baseText,
    e.pageText,
    _locKey(e.storedFolder),
    _key(e.storedFolder),
    landed: e.landed,
    ai: e.ai,
    consumed: e.consumed,
    binder: e.binder,
  );

  // [e] with other marks (the same file, the same generation).
  RecoveryEntry _marked(RecoveryEntry e, {required RecoveryLanded? landed, required RecoveryConsumed? consumed, required String? binder}) => RecoveryEntry._(
    e.storedFolder,
    e.folder,
    e.pageId,
    e.time,
    e.baseText,
    e.pageText,
    e.page,
    e._stem,
    e._dir,
    landed,
    e.ai,
    consumed,
    binder,
  );

  Future<RecoveryListing> _listNow(RecoveryTx tx, FolderLooks? looks) async {
    await hook?.call('list');
    final entries = <RecoveryEntry>[];
    final problems = <String>[];
    final damaged = <UnreadablePage>[];
    final damagedAi = <DamagedAiWrite>[];
    if (!await directory.exists()) {
      _setDamagedAi(const []);
      _setIndex(const [], complete: true);
      return const RecoveryListing([], []);
    }

    // Settling a tmp can publish the entry that an old half-file waits for, so
    // the old files are looked at again afterwards; only that pass reports.
    // A crashed delete-if-unchanged left an entry under a set-aside name: put
    // it back first, so nothing below sees the entry as missing.
    await sweepAsideFiles(directory, extension: '.entry');
    // The same for an old-layout file a checked delete was comparing.
    await sweepAsideFiles(directory, extension: '.canvas');
    await sweepAsideFiles(directory, extension: '.json');
    await _removeLeftovers(tx);
    await _migrate([], [], tx, looks);
    await _settleTmps(problems, damaged, tx, looks);
    await _migrate(problems, damaged, tx, looks);
    // Entries of an old app container are moved to the current key before the
    // index is built, so no replay ever sees both keys.
    await _rekeyPass(tx, problems, damaged);
    final oldBytes = <String, List<int>>{};
    final names = <String>[];
    await for (final f in directory.list()) {
      if (f is File && f.path.endsWith('.entry')) {
        names.add(f.path.substring(0, f.path.length - '.entry'.length));
      }
    }
    for (final base in names..sort()) {
      try {
        // A readable entry in a `_dup` slot is an entry like any other (a
        // fresh slot is written on purpose), so it is not reported.
        final bytes = await File('$base.entry').readAsBytes();
        final l = _listed('$base.entry', bytes);
        if (l.entry != null) {
          entries.add(l.entry!);
          // Only an old-form copy can be dropped as listed twice.
          if (_isOldForm(l.entry!.storedFolder)) oldBytes[l.entry!.file.path] = bytes;
        }
        if (l.damagedAi != null) damagedAi.add(l.damagedAi!);
      } on Object catch (e) {
        _report(problems, damaged, base, _why(e));
      }
    }
    if (tx.abandoned) throw const RecoveryTimeout();
    await _listOnce(entries, oldBytes, tx);
    for (final e in entries) {
      if (_landedOld.contains((e.gen, e.ai))) _landed.add((e.gen, e.ai));
    }
    _setDamagedAi(damagedAi);
    _setIndex(entries, complete: problems.isEmpty && damaged.isEmpty);
    return RecoveryListing(entries, problems, damaged);
  }

  // The same generation (page, location, base and text) in two forms is listed
  // once: the copy in the current form stays, the other is deleted if it is
  // unchanged. Copies of one form are left as they are.
  //
  // A mark the dropped copy carries and the kept one lacks is written to the
  // kept one first (G); if that isn't published, the copy is not dropped. It goes
  // only by the bytes it was listed from ([oldBytes], by path), and while the
  // kept one still holds the entry: a file that changed since stays listed.
  Future<void> _listOnce(List<RecoveryEntry> entries, Map<String, List<int>> oldBytes, RecoveryTx tx) async {
    final groups = <String, List<RecoveryEntry>>{};
    for (final e in entries) {
      final id = contentHash(utf8.encode(jsonEncode([e.pageId, _locKey(e.storedFolder), e.baseText, e.pageText, e.ai?.toJson(), e.consumed?.toJson(), e.binder])));
      (groups[id] ??= []).add(e);
    }
    for (final g in groups.values) {
      if (g.length < 2) continue;
      final current = [for (final e in g) if (!_isOldForm(e.storedFolder)) e];
      for (final other in g) {
        if (!_isOldForm(other.storedFolder)) continue;
        // Any of them may be its copy, not only the first: one kept earlier and
        // done says nothing of it.
        final i = current.indexWhere((e) => _oneEntry(_envOf(e), _envOf(other)));
        if (i < 0) continue;
        var keep = current[i];
        if (other.landed != null && keep.landed == null) {
          final m = await _markNow(keep, other.landed, tx);
          if (m.outcome != LandedMarkOutcome.published) continue;
          final marked = _marked(keep, landed: other.landed, consumed: keep.consumed, binder: keep.binder);
          final at = entries.indexOf(keep);
          if (at >= 0) entries[at] = marked;
          current[i] = marked;
          keep = marked;
        }
        final bytes = oldBytes[other.file.path];
        if (bytes == null) continue;
        final kept = keep;
        try {
          final r = await _deleteCopy(other.file.path, bytes, () => _stillHolds(kept.file.path, _envOf(kept)));
          if (!r.deleted && r.outcome != DeleteOutcome.absent) continue; // changed: keep listing it
        } on FileSystemException {
          // Can't be deleted now: listed once all the same, and landed with its twin.
          (_twinOf[keep.key] ??= {}).add(other.gen);
          (_aliasFile[other.key] ??= {}).add(other.file.path);
        }
        entries.remove(other);
      }
    }
  }

  static const _rekeyMark = '.rekey.';

  /// Test seam: replaces the delete-if-unchanged of an old-form file by the
  /// re-key pass and by the listing of one generation once (for instance to
  /// throw a [FileSystemException], as a file held open does).
  @visibleForTesting
  Future<DeleteResult> Function(String path, List<int> expected)? deleteForTest;

  // Deletes [path], a copy of an entry another file holds, while it still holds
  // [bytes] and [stillHeld] (synchronous) finds the entry in that other file
  // right before the unlink. Otherwise it stays.
  Future<DeleteResult> _deleteCopy(String path, List<int> bytes, bool Function() stillHeld) async {
    final test = deleteForTest;
    if (test == null) {
      return deleteFileIfMatches(
        path,
        bytes: bytes,
        beforeDelete: () async => await hook?.call('copy-compared'),
        stillRedundant: stillHeld,
      );
    }
    if (!stillHeld()) return const DeleteResult(DeleteOutcome.changed);
    return test(path, bytes);
  }

  // Whether [a] and [b] hold the same edits of one page and location, with the
  // same AI origin, merged-copy mark and binder (the time and the landed mark apart).
  static bool _sameContent(_Env a, _Env b) =>
      a.key == b.key && a.id == b.id && a.text == b.text && a.base == b.base && a.ai == b.ai && a.consumed == b.consumed && a.binder == b.binder;

  // Whether [a] and [b] are two binders, as far as entries say.
  static bool _apart(String? a, String? b) => a != null && b != null && a != b;

  // Whether [a] is done and [b], of the same text, is not and may have been kept
  // later. The mark then says nothing of [b]: the two are never taken for one
  // entry, and the mark is never carried to [b]. (Times that can't be read are
  // one generation, so they compare as equal.)
  static bool _doneBefore(_Env a, _Env b) =>
      (a.landed?.done ?? false) && !(b.landed?.done ?? false) && (a.timeOk != b.timeOk || b.time.isAfter(a.time));

  static bool _oneEntry(_Env a, _Env b) => _sameContent(a, b) && !_doneBefore(a, b) && !_doneBefore(b, a);

  // Whether the entry file at [path] still holds what [seen] was read from it:
  // the same content, generation and landed mark. Read again synchronously, for
  // the guard of a delete that it justifies.
  bool _stillHolds(String path, _Env seen) {
    try {
      final e = _parse(File(path).readAsStringSync());
      _checkIdentity(_stemOf(path), _rawName(e.folder, e.id), e.id, readPage(e.text), e.base);
      return _sameContent(e, seen) && e.rawKey == seen.rawKey && e.timeOk == seen.timeOk && e.time == seen.time && e.landed == seen.landed;
    } on Object {
      return false;
    }
  }

  // Moves the entries of an old app container to the current key (mobile only):
  // see the design note. Each step is safe to stop at; an old file is deleted
  // only after its twin was published exclusively and read back.
  Future<void> _rekeyPass(RecoveryTx tx, List<String> problems, List<UnreadablePage> damaged) async {
    if (!isMobilePlatform) return;
    // Until the pass has looked at every old-form file, a done twin may still
    // have an alias it doesn't know of: such a twin is not deleted.
    _rekeyComplete = false;
    // Re-key temps of an earlier pass: published to a free slot, or removed if
    // the same generation is held. Never renamed over anything.
    final temps = <File>[];
    final olds = <File>[];
    await for (final f in directory.list()) {
      if (f is! File) continue;
      if (f.path.endsWith('.tmp') && f.path.contains(_rekeyMark)) temps.add(f);
      if (f.path.endsWith('.entry')) olds.add(f);
    }
    temps.sort((a, b) => a.path.compareTo(b.path));
    olds.sort((a, b) => a.path.compareTo(b.path));
    for (final t in temps) {
      if (tx.abandoned || tx.outOfTime) return;
      try {
        final env = _parse(await t.readAsString());
        // The temp is named after the old file, so its name is not checked.
        final n = _rawName(env.folder, env.id);
        _checkIdentity(n, n, env.id, readPage(env.text), env.base);
        await _publishOrHeld(t, env, tx, deleteOnStop: false);
      } on Object catch (e) {
        // Locked, or not a complete entry: left where it is (the old file is
        // still the copy) and reported.
        _report(problems, damaged, t.path, _why(e));
      }
    }
    final unread = <String>{};
    for (final old in olds) {
      if (tx.abandoned || tx.outOfTime) return;
      final List<int> bytes;
      final _Env env;
      try {
        bytes = await old.readAsBytes();
        env = _parse(utf8.decode(bytes));
        _checkIdentity(_stemOf(old.path), _rawName(env.folder, env.id), env.id, readPage(env.text), env.base);
      } on Object {
        unread.add(_stemOf(old.path));
        continue; // reported by the listing
      }
      if (!_isOldForm(env.folder)) continue;
      final oldGen = _generationOf(env.folder, env.time, env.base, env.text);
      // A generation that landed (the replay could not delete its entry) is
      // left for deletion, never re-keyed into a new generation that would
      // replay again.
      if (_landedOld.contains((oldGen, env.ai)) || isLanded(oldGen, env.ai)) continue;
      try {
        await _rekeyOne(tx, old, bytes, env, oldGen);
      } on FileSystemException {
        // Locked or full: the old file stays the copy; the next listing retries.
      } on FormatException catch (e) {
        _report(problems, damaged, old.path, e.message);
      }
    }
    _unreadStems = unread;
    _rekeyComplete = true;
  }

  Future<void> _rekeyOne(RecoveryTx tx, File old, List<int> bytes, _Env env, String oldGen) async {
    final newFolder = _canon(env.folder);
    final meta = Map<String, Object?>.of(jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>);
    meta['folder'] = newFolder;
    final tmp = File('${directory.path}${Platform.pathSeparator}${_stemOf(old.path)}$_rekeyMark'
        '${DateTime.now().microsecondsSinceEpoch}-${_tmpCounter++}.tmp');
    try {
      await tmp.writeAsString(jsonEncode(meta), flush: true);
    } on Object {
      await _tryDelete(tmp);
      rethrow;
    }
    // A failure injected here stands for a crash: the temp stays.
    await hook?.call('tmp-written');
    final twin = _Env(newFolder, env.id, env.time, env.timeOk, env.base, env.text, _locKey(newFolder), _key(newFolder), landed: env.landed, ai: env.ai, consumed: env.consumed, binder: env.binder);
    final slot = await _publishOrHeld(tmp, twin, tx);
    if (slot == null) return; // abandoned or out of time: the old file stays
    // Read back: only a twin that holds the page, base, text and marks lets the
    // old file go; one we published must be the same generation.
    final back = await _peek(slot.file);
    if (back == null || !_oneEntry(back, twin)) return;
    // The old file's mark too: without it the twin would be replayed again.
    if (env.landed != null && (slot.published ? back.landed != env.landed : back.landed == null)) return;
    final newGen = _generationOf(back.folder, back.time, back.base, back.text);
    if (slot.published && newGen != _generationOf(newFolder, env.time, env.base, env.text)) return;
    if (tx.abandoned) return;
    await hook?.call('rekey-before-delete');
    if (tx.abandoned || tx.outOfTime) return;
    try {
      final r = await _deleteCopy(old.path, bytes, () => _stillHolds(slot.file.path, back));
      if (r.outcome == DeleteOutcome.changed || r.outcome == DeleteOutcome.changedKept) return;
    } on FileSystemException {
      // The twin exists: this generation is one, and lands once.
      (_twinOf[RecoveryEntry.keyOf(newGen, env.ai)] ??= {}).add(oldGen);
      (_aliasFile[RecoveryEntry.keyOf(oldGen, env.ai)] ??= {}).add(old.path);
    }
  }

  // Publishes the re-key temp [tmp] (the entry [env], in the current form) at
  // the first free slot, or removes it if a slot already holds the same page,
  // location, base and text. Returns the slot that holds the generation, or
  // null (the temp is then removed or, if unreadable, left).
  Future<({File file, bool published})?> _publishOrHeld(
    File tmp,
    _Env env,
    RecoveryTx tx, {
    bool deleteOnStop = true,
  }) async {
    final key = _keyOfEnv(env);
    for (var k = 1; ; k++) {
      if (tx.abandoned || tx.outOfTime) {
        if (deleteOnStop) await _tryDelete(tmp);
        return null;
      }
      final slot = _slot(env.folder, env.id, k);
      if (!_occupied(slot)) {
        final bool done;
        try {
          if (_inDoubt.contains(key)) throw PublicationUnconfirmed(slot.path);
          done = await publishNew(tmp, slot.path);
        } on PublicationUnconfirmed {
          _inDoubt.add(key);
          if (deleteOnStop) await _tryDelete(tmp);
          throw const FormatException(_convertedInDoubt);
        } on StorageBusy {
          // Nothing was written: the old file stays the copy; a later listing retries.
          if (deleteOnStop) await _tryDelete(tmp);
          rethrow;
        } on FileSystemException {
          // No hard links here (exFAT/FAT, some network or FUSE storage): the
          // entry can't be moved without risking another one. The old file stays.
          if (deleteOnStop) await _tryDelete(tmp);
          throw const FormatException("couldn't be moved to the current folder form; it is kept as it is");
        }
        if (done) {
          await hook?.call('rekey-published');
          return (file: slot, published: true);
        }
        continue; // taken meanwhile: the next slot, with the same temp
      }
      final e = await _peek(slot);
      if (e != null && _oneEntry(e, env)) {
        // The temp's mark, if the slot lacks it, goes to the slot first (G).
        if (env.landed != null && e.landed == null) {
          final held = _entryOf(e, readPage(e.text), _stemOf(slot.path));
          if ((await _markNow(held, env.landed, tx)).outcome != LandedMarkOutcome.published) {
            if (deleteOnStop) await _tryDelete(tmp);
            return null;
          }
        }
        await _tryDelete(tmp);
        return (file: slot, published: false);
      }
    }
  }

  // [complete]: every entry file could be read. One that couldn't may still hold a
  // landed generation, so nothing is forgotten then.
  void _setIndex(List<RecoveryEntry> entries, {required bool complete}) {
    _index
      ..clear()
      ..addAll(entries);
    _indexed = true;
    final gens = {for (final e in entries) (e.gen, e.ai)};
    if (complete) _landed.removeWhere((g) => !gens.contains(g));
    // A done mark is a landed generation (found again after a restart).
    for (final e in entries) {
      if (e.isDone) markLanded(e.gen, e.ai);
    }
    // The settle marks are adopted here, in the same synchronous step as the
    // fill, before anything reads the new index (P6).
    final adopt = onIndexed;
    if (adopt != null) {
      try {
        adopt(List.unmodifiable(entries));
      } on Object catch (e) {
        debugPrint('Adopting the landed marks failed: $e');
      }
    }
  }

  /// Called synchronously inside every index fill (a listing and
  /// [indexReadOnly]) with the entries just indexed: the notebook adopts the
  /// settle marks they carry. Must not await or start store work.
  void Function(List<RecoveryEntry> entries)? onIndexed;

  /// Writes (or, with a null [mark], clears) [entry]'s `landed` mark in a
  /// transaction of its own: only for a caller outside any transaction (inside
  /// one, [RecoveryTx.mark]: the chain is not re-entrant). The file is replaced
  /// only while it still holds the bytes just read. Changes nothing in memory
  /// but the index's copy of the mark.
  Future<LandedMarkOutcome> writeLandedMark(RecoveryEntry entry, RecoveryLanded? mark) =>
      _serial((tx) => _markGuarded(entry, mark, tx, null));

  // A done entry is deleted later with no look at the page, so the mark asks
  // [mayGo] as the delete does.
  Future<LandedMarkOutcome> _markGuarded(RecoveryEntry entry, RecoveryLanded? mark, RecoveryTx tx, bool Function()? stillAllowed) async {
    final mayGo = (mark?.done ?? false) ? await _askMayGo(_heldByEntry(entry), entry.file.path, tx.looks) : null;
    return (await _markNow(entry, mark, tx, stillAllowed: () => (stillAllowed?.call() ?? true) && (mayGo?.call() ?? true))).outcome;
  }

  /// Writes [entry]'s merged-copy mark in a transaction of its own: only for a
  /// caller outside any transaction (inside one, [RecoveryTx.markConsumed]). The
  /// file is replaced only while it still holds the bytes just read, the same
  /// generation and no `landed` mark; the other keys stay.
  Future<LandedMarkOutcome> writeConsumedMark(RecoveryEntry entry, RecoveryConsumed mark) =>
      _serial((tx) async => (await _markNow(entry, null, tx, consumed: mark)).outcome);

  // The envelope of [bytes] read from [f], if [list] would accept it.
  _Env? _envOfBytes(File f, List<int> bytes) {
    try {
      final env = _parse(utf8.decode(bytes));
      _checkIdentity(_stemOf(f.path), _rawName(env.folder, env.id), env.id, readPage(env.text), env.base);
      return env;
    } on Object {
      return null;
    }
  }

  // Whether [env] is [entry]: its generation, kept under the same AI authority
  // or under none (0235: the generation leaves the `ai` key out).
  static bool _holds(_Env env, RecoveryEntry entry) =>
      env.ai == entry.ai && _generationOf(env.folder, env.time, env.base, env.text) == entry.gen;

  // Step A: publishes [entry]'s file with [mark] set (cleared when null), only
  // while it holds the bytes just read and the same generation. [stillAllowed]
  // (synchronous) is asked at the last moment. Never throws.
  Future<({LandedMarkOutcome outcome, List<int>? bytes})> _markNow(
    RecoveryEntry entry,
    RecoveryLanded? mark,
    RecoveryTx? tx, {
    bool Function()? stillAllowed,
    bool sweep = true,
    // Writes the merged-copy mark instead of the landed one: the same
    // generation and bytes are required, and no `landed` mark may be there. Or
    // the binder, whatever marks are there.
    RecoveryConsumed? consumed,
    String? binder,
  }) async {
    ({LandedMarkOutcome outcome, List<int>? bytes}) no(LandedMarkOutcome o) => (outcome: o, bytes: null);
    try {
      await hook?.call('mark-landed');
    } on Object {
      return no(LandedMarkOutcome.failed);
    }
    final f = entry.file;
    _Env? publishedOver; // what a try that may have landed was made from
    for (var attempt = 0; attempt < 2; attempt++) {
      final List<int> bytes;
      try {
        bytes = await f.readAsBytes();
      } on StorageBusy {
        return no(LandedMarkOutcome.failed);
      } on FileSystemException {
        return no(_occupied(f) ? LandedMarkOutcome.failed : LandedMarkOutcome.gone);
      }
      final env = _envOfBytes(f, bytes);
      if (env == null) return no(LandedMarkOutcome.failed);
      if (!_holds(env, entry)) return no(LandedMarkOutcome.newer);
      // done is terminal: neither a settle mark nor a clear replaces it.
      if (binder == null && env.landed?.done == true && !(mark?.done ?? false)) return no(LandedMarkOutcome.refused);
      // A landed mark beats the merged-copy mark: it is not changed any more.
      if (consumed != null && env.landed != null) return no(LandedMarkOutcome.refused);
      if (binder != null ? env.binder == binder : (consumed != null ? env.consumed == consumed : env.landed == mark)) {
        if ((tx?.abandoned ?? false) || !(stillAllowed?.call() ?? true)) return no(LandedMarkOutcome.refused);
        _indexMarked(entry, mark, consumed, binder);
        return (outcome: LandedMarkOutcome.published, bytes: bytes);
      }
      // Neither this mark nor what it was published over: it may be newer.
      if (publishedOver != null && (env.landed != publishedOver.landed || env.consumed != publishedOver.consumed || env.binder != publishedOver.binder)) {
        return no(LandedMarkOutcome.failed);
      }
      final String marked;
      try {
        await hook?.call('mark-read'); // the bytes are read, nothing is written yet
        final meta = Map<String, Object?>.of(jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>);
        final value = binder ?? consumed?.toJson() ?? mark?.toJson();
        if (value == null) {
          meta.remove('landed');
        } else {
          meta[binder != null ? 'binder' : (consumed != null ? 'consumed' : 'landed')] = value;
        }
        marked = jsonEncode(meta);
      } on Object {
        return no(LandedMarkOutcome.failed);
      }
      final tmp = File('${f.path}.${DateTime.now().microsecondsSinceEpoch}-${_tmpCounter++}.tmp');
      Future<({LandedMarkOutcome outcome, List<int>? bytes})> notPublished() async {
        await _tryDelete(tmp);
        return no(LandedMarkOutcome.failed);
      }

      try {
        await tmp.writeAsString(marked, flush: true);
      } on Object {
        return notPublished();
      }
      final ReplaceResult r;
      try {
        r = await replaceIfUnchanged(
          tmp,
          f.path,
          bytes,
          beforeAsideDelete: (_) async => await hook?.call('mark-aside-delete'),
          beforeFinalCheck: (_) async => await hook?.call('mark-final-check'),
          stillAllowed: () => !(tx?.abandoned ?? false) && (stillAllowed?.call() ?? true),
        );
      } on StorageBusy {
        return notPublished();
      } on FileSystemException {
        return notPublished();
      } on Object {
        return notPublished();
      }
      if (r.keptPath != null && sweep) {
        // A kept copy under an aside or verified name becomes a conflict copy first.
        try {
          await sweepAsideFiles(directory, extension: '.entry');
        } on Object {
          // The next listing sweeps it.
        }
        await _removeLeftovers(tx, sweep: false);
      }
      if (r.refused) {
        await _tryDelete(tmp);
        return no(LandedMarkOutcome.refused);
      }
      if (r.replaced) {
        _indexMarked(entry, mark, consumed, binder);
        return (outcome: LandedMarkOutcome.published, bytes: utf8.encode(marked));
      }
      await _tryDelete(tmp);
      // Changed under us: look again. Another generation (or none) is the
      // answer; the same generation is tried once more.
      final now = await _peek(f);
      if (now == null) return no(_occupied(f) ? LandedMarkOutcome.failed : LandedMarkOutcome.gone);
      if (!_holds(now, entry)) return no(LandedMarkOutcome.newer);
      if (r.outcome == ReplaceOutcome.publishedUnconfirmed || r.mayBeInstalled) publishedOver = env;
    }
    return no(LandedMarkOutcome.failed);
  }

  // The index's copy of [entry] holds what [_markNow] wrote: [binder], else [consumed], else [mark].
  void _indexMarked(RecoveryEntry entry, RecoveryLanded? mark, RecoveryConsumed? consumed, String? binder) {
    final at = _index.indexWhere((x) => x.file.path == entry.file.path && x.gen == entry.gen);
    if (at < 0) return;
    final e = _index[at];
    _index[at] = _marked(e, landed: binder == null && consumed == null ? mark : e.landed, consumed: binder == null && consumed != null ? consumed : e.consumed, binder: binder ?? e.binder);
  }

  static final RegExp _leftoverName = RegExp(r'^(.+)-(?:conflict|recovered)-[0-9a-f]{8}\.entry$');

  // Step F: a `-conflict-` or `-recovered-` copy that `replaceIfUnchanged` left
  // beside a slot (a crash, or a delete of the set-aside file that failed) and
  // that holds the same key, id, text and base as a slot is removed against the
  // bytes read. It holds the slot's earlier bytes, so a mark it has that the
  // slot lacks is carried to the slot first. The slot is read again at the
  // unlink. Other content is never touched (the listing reports it). Never throws.
  Future<void> _removeLeftovers(RecoveryTx? tx, {bool sweep = true}) async {
    try {
      if (!await directory.exists()) return;
      final slots = <({_Env env, String stem})>[];
      final leftovers = <File>[];
      await for (final f in directory.list()) {
        if (f is! File || !f.path.endsWith('.entry')) continue;
        final name = f.path.split(RegExp(r'[\\/]')).last;
        if (_leftoverName.hasMatch(name)) {
          leftovers.add(f);
          continue;
        }
        final e = await _peek(f);
        if (e != null) slots.add((env: e, stem: _stemOf(f.path)));
      }
      leftovers.sort((a, b) => a.path.compareTo(b.path));
      for (final l in leftovers) {
        if (tx?.abandoned ?? false) return;
        try {
          final bytes = await l.readAsBytes();
          final env = _parse(utf8.decode(bytes));
          final stem = _leftoverName.firstMatch(l.path.split(RegExp(r'[\\/]')).last)!.group(1)!;
          _checkIdentity(stem, _rawName(env.folder, env.id), env.id, readPage(env.text), env.base);
          // The slot of its own generation first: another entry of the same text
          // must not get its mark.
          final same = slots
              .where((s) => s.env.key == env.key && s.env.id == env.id && s.env.text == env.text && s.env.base == env.base && s.env.ai == env.ai)
              .where((s) => !_doneBefore(s.env, env) && !_doneBefore(env, s.env));
          final slot = same.where((s) => s.env.rawKey == env.rawKey && s.env.timeOk == env.timeOk && s.env.time == env.time).firstOrNull ?? same.where((s) => !_apart(s.env.binder, env.binder)).firstOrNull;
          if (slot == null) continue;
          // The merged-copy mark is not part of what the slot holds: one the
          // leftover has and the slot lacks is carried to the slot first.
          final carriesConsumed = env.consumed != null && slot.env.consumed == null && slot.env.landed == null && env.landed == null;
          if (carriesConsumed) {
            final held = _entryOf(slot.env, readPage(slot.env.text), slot.stem);
            final m = await _markNow(held, null, tx, sweep: false, consumed: env.consumed);
            if (m.outcome != LandedMarkOutcome.published) continue;
          }
          if (env.landed != null && slot.env.landed == null) {
            final held = _entryOf(slot.env, readPage(slot.env.text), slot.stem);
            final m = await _markNow(held, env.landed, tx, sweep: false);
            if (m.outcome != LandedMarkOutcome.published) continue;
          }
          await hook?.call('leftover-carried');
          if (tx?.abandoned ?? false) return;
          // The slot is read again: it goes only while the text is still there, of
          // the generation the slot had, with the marks it had or was just given
          // (one it got since, for example from another leftover, is no loss).
          final now = await _peek(File(slot.env.path!));
          if (now == null || now.key != env.key || now.id != env.id || now.text != env.text || now.base != env.base || now.ai != env.ai) continue;
          if (now.rawKey != slot.env.rawKey || now.timeOk != slot.env.timeOk || now.time != slot.env.time) continue;
          final consumed = carriesConsumed ? env.consumed : slot.env.consumed;
          if (consumed != null && now.consumed != consumed) continue;
          if (now.landed == null && (env.landed ?? slot.env.landed) != null) continue;
          if (_doneBefore(now, env)) continue;
          await deleteFileIfMatches(
            l.path,
            bytes: bytes,
            beforeDelete: () async => await hook?.call('leftover-delete'),
            stillRedundant: () => _stillHolds(slot.env.path!, now),
          );
        } on Object {
          // Kept; the listing reports it.
        }
      }
    } on Object {
      // Never stops a listing.
    }
  }

  // Step D: retires [entry] (the twin of recorded old-form aliases). The twin is
  // marked done first, then each alias goes (one that holds another generation
  // is dropped from the set, not deleted; one that can't be read or deleted
  // stays), and the twin goes only after the last alias.
  Future<void> _retireWithAliases(
    RecoveryEntry entry,
    RecoveryTx? tx,
    Set<String> aliases,
    bool Function() guardsHold,
    void Function(RetireOutcome) note,
    bool guarded, {
    bool keepTwin = false,
  }) async {
    final m = await _markNow(entry, const RecoveryLanded.done(), tx, stillAllowed: guardsHold);
    switch (m.outcome) {
      case LandedMarkOutcome.refused || LandedMarkOutcome.failed:
        note(RetireOutcome.kept);
        // A caller with a retire guard reads the outcome. One without (Discard
        // kept changes, a user-intent delete) must not take a kept entry for a
        // deleted one: it gets a failure and keeps the entry listed.
        if (!guarded) {
          throw FileSystemException('the retirement of the entry could not be recorded, so it is kept', entry.file.path);
        }
        return;
      case LandedMarkOutcome.newer:
        note(RetireOutcome.newer);
        return;
      case LandedMarkOutcome.gone:
        _indexRemove(entry);
        note(RetireOutcome.gone);
        return;
      case LandedMarkOutcome.published:
        break;
    }
    markLanded(entry.gen, entry.ai);
    note(RetireOutcome.deleted);
    final remaining = {...aliases};
    for (final ag in aliases) {
      if (tx?.abandoned ?? false) break;
      if (await _retireAlias(ag, entry.ai)) remaining.remove(ag);
    }
    for (final g in aliases.difference(remaining)) {
      _aliasFile.remove(RecoveryEntry.keyOf(g, entry.ai)); // _retireAlias removed the paths it finished with
    }
    if (remaining.isNotEmpty) {
      _twinOf[entry.key] = remaining;
      _retireTwin(entry.gen, entry.ai);
      return;
    }
    if (_aliasMayBeUnknown(entry.pageId)) {
      // The known aliases are gone, but an old-form file of this page could not
      // be read: it may be one more alias, so the twin (its mark) stays.
      _twinOf.remove(entry.key); // the next delete takes the plain path, which checks again
      note(RetireOutcome.kept);
      if (!guarded) {
        throw FileSystemException('the old-form copies of this entry are not all known yet, so it is kept', entry.file.path);
      }
      return;
    }
    _twinOf.remove(entry.key);
    // A legacy .canvas holds the text: the done twin stays until it is gone.
    if (keepTwin) return;
    if (tx?.abandoned ?? false) return;
    try {
      final r = await deleteFileIfUnchanged(entry.file.path, m.bytes!);
      if (r.deleted || r.outcome == DeleteOutcome.absent) _indexRemove(entry);
    } on Object catch (e) {
      debugPrint('Deleting the retired twin ${entry.file.path} failed: $e');
    }
  }

  // Whether the aliases of generation [gen] are no longer copies to keep: each
  // file is gone, was deleted, or now holds another generation or another AI
  // authority than [ai], the twin's (0235). A path that is finished is dropped
  // from the record; the rest stay.
  Future<bool> _retireAlias(String gen, RecoveryAiOrigin? ai) async {
    final paths = _aliasFile[RecoveryEntry.keyOf(gen, ai)];
    if (paths == null || paths.isEmpty) return false;
    for (final p in paths.toList()) {
      if (await _retireAliasPath(gen, ai, p)) paths.remove(p);
    }
    return paths.isEmpty;
  }

  Future<bool> _retireAliasPath(String gen, RecoveryAiOrigin? ai, String path) async {
    final file = File(path);
    try {
      if (!_occupied(file)) return true;
      final bytes = await file.readAsBytes();
      final env = _envOfBytes(file, bytes);
      if (env == null) return false;
      if (_generationOf(env.folder, env.time, env.base, env.text) != gen) return true;
      // An entry of its own now, which landed nowhere: the next listing offers it.
      if (env.ai != ai) return true;
      final r = await (deleteForTest ?? deleteFileIfUnchanged)(path, bytes);
      return r.deleted || r.outcome == DeleteOutcome.absent;
    } on StorageBusy {
      return false;
    } on FileSystemException {
      return false;
    } on Object {
      return false;
    }
  }

  /// Removes [entry]'s file.
  ///
  /// [guarded]: the caller set a retire guard ([guardRetire]) and reads the
  /// outcome ([takeRetire]); only then may an entry that is kept (its file can't
  /// be read, or the done mark could not be written) return normally. Without it
  /// that is a failure. [byUser]: the user asked for it, so [mayGo] isn't asked.
  /// [twin]: another entry, for another folder, that holds the page too: it
  /// counts as an entry of this one's own folder in [mayGo].
  Future<void> delete(RecoveryEntry entry, {bool guarded = false, bool byUser = false, RecoveryEntry? twin}) =>
      _serial((tx) => _deleteNow(entry, tx, guarded, byUser, twin));

  // Page checks for deletes the page justifies, by [RecoveryEntry.key]. A caller
  // sets one with [guardRetire] just before its delete and reads the outcome with
  // [takeRetire] just after, which also removes the guard. _deleteNow only
  // reads the guard, so an unguarded delete of the same entry can't
  // consume another caller's; a second guard on an entry composes with the
  // first (every guard must pass).
  final Map<String, List<bool Function()>> _retireGuards = {};
  final Map<String, RetireOutcome> _retireOutcomes = {};

  /// Requires [stillHeld] (synchronous, nothing awaited) to be true at the
  /// unlink of the file of entry [key], in the next delete of it.
  void guardRetire(String key, bool Function() stillHeld) {
    _retireOutcomes.remove(key); // an old outcome is not this delete's
    (_retireGuards[key] ??= []).add(stillHeld);
  }

  /// What the last delete of [key] did, if one ran; ends the guards of [key].
  RetireOutcome? takeRetire(String key) {
    _retireGuards.remove(key);
    return _retireOutcomes.remove(key);
  }

  // Whether a legacy `*.canvas` file in the folder, or one a failed or interrupted
  // checked delete left under a set-aside name (`*.canvas.*.cas-old`,
  // `.cas-verified`; the sweep may not have put it back), holds exactly [text].
  // One that can't be read (or a folder that can't be listed) counts as holding: the
  // entry is kept, never unlinked on a guess. Only bytes that aren't text count
  // as not holding: the migration never converts them either.
  Future<bool> _legacyCanvasHolds(String text) async {
    try {
      await hook?.call('legacy-scan');
      await for (final f in directory.list()) {
        if (f is! File) continue;
        final n = f.path.split(RegExp(r'[\\/]')).last;
        final aside = n.contains('.canvas.') && (n.endsWith(asideSuffix) || n.endsWith(verifiedSuffix));
        if (!f.path.endsWith('.canvas') && !aside) continue;
        try {
          if (utf8.decode(await f.readAsBytes()) == text) return true;
        } on FormatException {
          continue;
        }
      }
    } on FileSystemException {
      return true;
    }
    return false;
  }

  // Retires [entry] while a legacy `.canvas` holds its text: the done mark is
  // written (step A, the retire guards asked at the last moment) and the file
  // stays. A refusal or a failure keeps the entry, as a failed mark does.
  Future<void> _markHeldDone(
    RecoveryEntry entry,
    RecoveryTx? tx,
    bool Function() guardsHold,
    void Function(RetireOutcome) note,
    bool guarded,
  ) async {
    final m = await _markNow(entry, const RecoveryLanded.done(), tx, stillAllowed: guardsHold);
    switch (m.outcome) {
      case LandedMarkOutcome.refused || LandedMarkOutcome.failed:
        note(RetireOutcome.kept);
        if (!guarded) {
          throw FileSystemException('the retirement of the entry could not be recorded, so it is kept', entry.file.path);
        }
      case LandedMarkOutcome.newer:
        note(RetireOutcome.newer);
      case LandedMarkOutcome.gone:
        _indexRemove(entry);
        note(RetireOutcome.gone);
      case LandedMarkOutcome.published:
        markLanded(entry.gen, entry.ai);
        note(RetireOutcome.deleted);
    }
  }

  /// Entries that go before what is in another one's file, by that file's path: it is their copy, and
  /// a stop between the two must never leave the old one alone, to be replayed again.
  final Map<String, RecoveryEntry> goesFirst = {};

  // For a file in [goesFirst]: the entry ([RecoveryEntry.key]) that a write of ours
  // put in the place of another, by that one's.
  final Map<String, String> _replacedBy = {};

  void _noteReplaced(String path, String was, String now) {
    if (was == now || !goesFirst.containsKey(path)) return;
    _replacedBy
      ..remove(now)
      ..[was] = now;
  }

  /// The entry ([RecoveryEntry.key]) that has the edits of [key], one whose file is
  /// in [goesFirst]: [key], or the newest that Noted wrote in its place.
  String standsNow(String key) {
    var k = key;
    for (var next = _replacedBy[k]; next != null; next = _replacedBy[k]) {
      k = next;
    }
    return k;
  }

  // Whether every retire guard of the entry [key] allows its delete now. Synchronous.
  bool _guardsHold(String key) {
    for (final g in [...?_retireGuards[key]]) {
      try {
        if (!g()) return false;
      } on Object {
        return false;
      }
    }
    return true;
  }

  Future<void> _deleteNow(RecoveryEntry entry, [RecoveryTx? tx, bool guarded = false, bool byUser = false, RecoveryEntry? twin]) async {
    // An outcome is kept only for a generation that a caller guarded (and will
    // take); an unguarded delete leaves none behind.
    void note(RetireOutcome o) {
      if (_retireGuards.containsKey(entry.key)) _retireOutcomes[entry.key] = o;
    }

    // Only the generation that was listed: a newer one written since stays.
    final f = entry.file;
    List<int>? bytes;
    try {
      bytes = await f.readAsBytes();
    } on Object {
      // Gone or unreadable: decided below.
    }
    final e = bytes == null ? null : _envOfBytes(f, bytes);
    if (bytes == null || e == null) {
      // Gone or unreadable: nothing of ours to remove; forget it if it's gone.
      if (!await f.exists()) {
        // What goes first goes all the same: nothing else would let it go later.
        if (goesFirst[f.path] case final old? when _guardsHold(entry.key) && !(tx?.abandoned ?? false)) {
          await _deleteNow(old, tx, false, byUser);
          goesFirst.remove(f.path);
        }
        _indexRemove(entry);
        note(RetireOutcome.gone);
      } else {
        note(RetireOutcome.kept);
        if (!guarded) throw FileSystemException("the entry can't be read, so it is kept", f.path);
      }
      return;
    }
    if (e.text == entry.pageText && e.base == entry.baseText && e.time == entry.time && e.ai == entry.ai) {
      await hook?.call('delete');
      if (tx?.abandoned ?? false) throw const RecoveryTimeout();
      final mayGo = byUser ? null : await _askMayGo(_heldBy(e), f.path, tx?.looks, null, [if (twin != null) _heldByEntry(twin)]);
      if (tx?.abandoned ?? false) throw const RecoveryTimeout();
      // The page check, then the unlink, with nothing awaited between.
      bool guardsHold() {
        if (mayGo != null && !mayGo()) return false;
        return _guardsHold(entry.key);
      }

      if (goesFirst[f.path] case final old? when guardsHold()) {
        await _deleteNow(old, tx, false, byUser);
        goesFirst.remove(f.path);
      }
      // A caller without a retire guard must not take a kept entry for a deleted one.
      void keptFor() {
        note(RetireOutcome.kept);
        if (!guarded && mayGo != null && !mayGo()) {
          throw FileSystemException('the entry holds a file the page does not, so it is kept', f.path);
        }
      }

      // An entry is never unlinked while a legacy `.canvas` still holds its
      // exact text: the next migration would publish that page again and replay
      // it. It is marked done instead and goes once no `.canvas` holds it.
      final canvasHolds = await _legacyCanvasHolds(e.text);
      // The scan was awaited: a transaction that timed out meanwhile changes nothing.
      if (tx?.abandoned ?? false) throw const RecoveryTimeout();
      final aliases = _twinOf[entry.key];
      if (aliases != null && aliases.isNotEmpty) {
        await _retireWithAliases(entry, tx, aliases, guardsHold, note, guarded, keepTwin: canvasHolds);
        return;
      }
      if (canvasHolds) {
        if (e.landed?.done ?? false) {
          if (!guardsHold()) {
            keptFor();
            return;
          }
          note(RetireOutcome.deleted); // done already: stays, listed landed
          return;
        }
        await _markHeldDone(entry, tx, guardsHold, note, guarded);
        return;
      }
      if (!guardsHold()) {
        keptFor();
        return;
      }
      if (e.landed?.done ?? false) {
        if (_aliasMayBeUnknown(entry.pageId)) {
          // An old-form file could not be read: it may be an alias of this twin.
          note(RetireOutcome.kept);
          if (!guarded) {
            throw FileSystemException('the old-form copies of this entry are not all known yet, so it is kept', f.path);
          }
          return;
        }
      }
      // Only the bytes that were read above: a file put in the slot since stays.
      final r = await deleteFileIfMatches(f.path, bytes: bytes, stillRedundant: () => guardsHold() && !(tx?.abandoned ?? false));
      if (r.deleted || r.outcome == DeleteOutcome.absent) {
        _retireTwin(entry.gen, entry.ai);
        _indexRemove(entry);
        note(r.deleted ? RetireOutcome.deleted : RetireOutcome.gone);
        return;
      }
      if (tx?.abandoned ?? false) throw const RecoveryTimeout();
      final now = await _peek(f);
      if (now != null && !_holds(now, entry)) {
        note(RetireOutcome.newer);
        return;
      }
      note(RetireOutcome.kept);
      if (!guarded) throw FileSystemException('the entry changed while it was being deleted, so it is kept', f.path);
    } else {
      note(RetireOutcome.newer);
    }
  }
}

/// What a delete of one entry generation did (see [RecoveryStore.guardRetire]).
enum RetireOutcome {
  /// The file was removed.
  deleted,

  /// There was no file.
  gone,

  /// The file is there and stays: unreadable, or the page check refused.
  kept,

  /// A newer generation is in the slot, and stays.
  newer,
}

/// What a recovery transaction can do ([RecoveryStore.transaction]).
class RecoveryTx {
  RecoveryTx._(this.store, this._limit, this._uptime) : _start = _uptime();

  final RecoveryStore store;
  final Duration _limit;
  final Duration Function() _uptime;
  final Duration _start;

  /// Whether most of the transaction's time is used: long work that can be
  /// finished by a later listing stops here rather than exceed the limit.
  bool get outOfTime => (_uptime() - _start) * 4 > _limit * 3;

  /// Set when the transaction timed out: it must not change the folder any more.
  bool abandoned = false;

  /// The looks at page folders this transaction may take: a quarter of its time.
  late final FolderLooks looks = FolderLooks(_limit ~/ 4, _uptime, store.timerFactory);

  /// The time this transaction may spend on kept copies, which new edits wait for:
  /// after a write of one that failed or took too long, it writes no more of them.
  late final FolderLooks _copying = FolderLooks(_limit ~/ 5, _uptime, store.timerFactory);

  /// Ends [copying]: there is no room for kept copies.
  void endCopying() => _copying.end();

  /// Runs [write], which writes kept copies, each with the [stillWanted] it is
  /// given. Throws when one fails, or they take too long: a write that is still
  /// running then is counted as abandoned, changes nothing but its own unfinished
  /// file, and removes that.
  Future<void> copying(Future<void> Function(bool Function() stillWanted) write) async {
    Object? why;
    var ended = false;
    Future<bool>? job;
    final done = await _copying.soon('', _limit, () => job = () async {
      try {
        await write(() => _copying.mayAsk('') && !abandoned);
        return true;
      } on Object catch (e) {
        why = e;
        return false;
      } finally {
        ended = true;
      }
    }());
    if (done ?? false) return;
    _copying.end();
    if (job != null && !ended) store._countLateCopy(job!);
    throw why ?? const FileSystemException('writing the kept copies took too long');
  }

  /// [beforeEdits]: new edits are written after it, so no page folder is looked
  /// at; what needs a look waits for another listing.
  Future<RecoveryListing> list({bool beforeEdits = false}) => store._listNow(this, beforeEdits ? null : looks);

  /// The folders the recovery files may replay into, read without changing
  /// any file (no sweep, settle, migration or re-key), for a new folder's
  /// name. A file that can't be read now, a stub, a link or folder under a
  /// recovery file's name, a folder that changed while it was read, or an
  /// entry whose location can't be resolved makes it [FolderReservations.unknown].
  /// Malformed files reserve nothing and are left as they are.
  Future<FolderReservations> folderReservations() => store._folderReservationsNow(this);

  /// [binder]: the one the entry names; null: the one [RecoveryStore.binderOf] knows.
  /// [stillWanted]: asked again right before the entry is published; false: it is
  /// not, and leaves nothing.
  Future<RecoveryEntry> write({
    required String folder,
    required NotedPage page,
    required String? baseText,
    required DateTime time,
    Set<String>? replaceable,
    bool freshSlot = false,
    bool beside = false,
    Set<String> passOver = const {},
    RecoveryLanded? landed,
    RecoveryAiOrigin? ai,
    RecoveryConsumed? consumed,
    String? binder,
    bool Function()? stillWanted,
  }) => store._writeNow(
    folder: folder,
    page: page,
    baseText: baseText,
    time: time,
    replaceable: replaceable,
    freshSlot: freshSlot,
    beside: beside,
    passOver: passOver,
    landed: landed,
    ai: ai,
    consumed: consumed,
    binder: binder,
    tx: this,
    stillWanted: stillWanted,
  );

  /// Whether a legacy `*.canvas` file in the folder holds exactly [text] (one
  /// that can't be read counts as holding; see [RecoveryStore._legacyCanvasHolds]).
  Future<bool> legacyCanvasHolds(String text) => store._legacyCanvasHolds(text);

  Future<void> delete(RecoveryEntry entry, {bool guarded = false, bool byUser = false, RecoveryEntry? twin}) => store._deleteNow(entry, this, guarded, byUser, twin);

  /// What [RecoveryStore.mayGo] says of [entry] now. With [by], what is about to
  /// take its place: new edits, so no page folder is looked at.
  Future<bool> mayGo(RecoveryEntry entry, {HeldPage? by}) async =>
      (await store._askMayGo(store._heldByEntry(entry), entry.file.path, by == null ? looks : null, by))();

  /// As [mayGo], of one version [entry] holds, asked as an entry with no base
  /// and not as a kept copy; nothing is said for [entry] itself.
  Future<bool> pageMayGo(RecoveryEntry entry, String page, {HeldPage? by}) async => (await store._askMayGo(
    (folder: entry.folder, pageId: entry.pageId, page: page, base: null, binder: store._heldByEntry(entry).binder),
    entry.file.path,
    by == null ? looks : null,
    by,
  ))();

  /// Deletes the file of [write] while it still holds exactly what was listed.
  /// False: it changed since, or [stillAllowed] (asked synchronously, last right
  /// before the unlink) says no, and it is kept.
  Future<bool> deleteDamagedAi(DamagedAiWrite write, {bool Function()? stillAllowed}) =>
      store._deleteDamagedAiNow(write, this, stillAllowed);

  /// Writes (or, with a null [mark], clears) [entry]'s `landed` mark inside
  /// this transaction (see [RecoveryStore.writeLandedMark]). [stillAllowed] is
  /// asked synchronously just before the file is replaced.
  Future<LandedMarkOutcome> mark(RecoveryEntry entry, RecoveryLanded? mark, {bool Function()? stillAllowed}) async =>
      store._markGuarded(entry, mark, this, stillAllowed);

  /// Writes [entry]'s merged-copy mark inside this transaction (see
  /// [RecoveryStore.writeConsumedMark]).
  Future<LandedMarkOutcome> markConsumed(RecoveryEntry entry, RecoveryConsumed mark, {bool Function()? stillAllowed}) async =>
      (await store._markNow(entry, null, this, stillAllowed: stillAllowed, consumed: mark)).outcome;

  /// Writes [binder] as the one whose edits [entry]'s are; its other keys stay.
  Future<LandedMarkOutcome> markBinder(RecoveryEntry entry, String binder) async => (await store._markNow(entry, null, this, binder: binder)).outcome;

  /// Reads [entry]'s file again: true only if it holds exactly this generation.
  /// With [consumed], the file must also hold a readable merged-copy mark equal to it.
  Future<bool> verify(RecoveryEntry entry, {RecoveryConsumed? consumed}) async {
    await store.hook?.call('verify');
    return store._verifyNow(entry, consumed);
  }
}

/// Checks a recovered page [result] (read back from disk) against the three
/// pages it came from. Returns null if it is sound, else why not:
///
/// - every box of [theirs] is still there, unless [mine] deleted it and
///   [theirs] had not changed it since [base];
/// - every box of [mine] is still there, unless [theirs] removed it while
///   [mine] hadn't changed it since [base];
/// - a box that [mine] changed keeps [mine]'s content verbatim, or is
///   conflicted (the other version recorded), or was merged by its codec;
///   what must not happen is that [theirs]'s version silently replaces it. One
///   that differs only by its revision ([sameButRevision]) has no edit to lose.
String? verifyRecoveredPage({
  required NotedPage base,
  required NotedPage mine,
  required NotedPage? theirs,
  required NotedPage result,
}) {
  if (result.id != mine.id) return 'the page id changed';
  final out = {for (final n in result.nodes) n.id: n};
  final baseById = {for (final n in base.nodes) n.id: n};
  final theirsById = {for (final n in theirs?.nodes ?? const <CanvasNode>[]) n.id: n};
  final mineIds = {for (final n in mine.nodes) n.id};
  for (final id in theirsById.keys) {
    if (out.containsKey(id)) continue;
    // A box the edits deleted, which the saved file still had as it was in
    // the base, is meant to be gone.
    final b = baseById[id];
    final deletedHere = b != null && !mineIds.contains(id) && theirsById[id]!.toRaw() == b.toRaw();
    if (!deletedHere) return 'box $id of the saved file is missing';
  }
  for (final m in mine.nodes) {
    final b = baseById[m.id];
    final x = out[m.id];
    final changed = b == null || b.toRaw() != m.toRaw();
    if (x == null) {
      if (!changed && theirs != null && !theirsById.containsKey(m.id)) continue; // removed there
      return 'box ${m.id} is missing';
    }
    if (!changed || x.toRaw() == m.toRaw()) continue;
    // A label [mine] changed is kept (the label merge rule keeps a changed
    // mine, task 6), also in a conflicted result; a sealed result keeps its
    // own.
    if (m is BoxRecord && b is BoxRecord && x is BoxRecord && !x.isSealed && m.rawLabel?.text != b.rawLabel?.text) {
      if (x.rawLabel?.text != m.rawLabel?.text) return 'the label of box ${m.id} was lost';
    }
    if (x is BoxRecord && x.isConflicted) continue;
    final t = theirsById[m.id];
    if (t == null || x.toRaw() != t.toRaw()) continue;
    if (sameButRevision(m, x) || b != null && sameButRevision(m, b)) continue;
    // A box sealed there keeps its own label.
    if (x is BoxRecord && x.isSealed && m is BoxRecord && sameBoxContent(m, x)) continue;
    return 'the edit of box ${m.id} was lost';
  }
  return null;
}

/// Whether [a] and [b] are one box that differs at most in its revision and who
/// made it when: written twice with the same result, such as a file moved to
/// the page's folder and back, or moved there on two devices.
bool sameButRevision(CanvasNode a, CanvasNode b) {
  if (a is! BoxRecord || b is! BoxRecord) return a.toRaw() == b.toRaw();
  RawJson rest(BoxRecord x) {
    var noted = x.noted;
    for (final k in const ['rev', 'baseRev', 'at', 'device']) {
      noted = noted.remove(k);
    }
    return noted.toRaw();
  }

  return a.fields.remove('noted').toRaw() == b.fields.remove('noted').toRaw() && rest(a) == rest(b);
}
