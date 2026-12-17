// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'notebook.dart';

// The binder inbox in the app (design 2026-12-16-01-t4-binder-inbox, part 2):
// the union read for the Inbox page, the append (B), the copy merge (D), File
// to page… (E) and Dismiss (F), and the pass that runs them. Cleanup (C) is not
// built (revision 10): Noted never cuts entries from `Inbox.md`, and nothing
// here raises `removed` or writes `cleaning` (both pass through, 0050).
//
// Files written, in order: `Inbox.md` only by publish-if-unchanged
// ([replaceIfUnchanged]) and, for a copy's Delete, [deleteFileIfMatches]; the
// binder file's `inboxState` only through [_binderMemberUpdate] (0165); a
// filed entry's box through the page's normal publish, never an undo step.
// Every step re-reads what it is about to change, and a crash between two of
// them leaves what the design's rows say.

/// How long a `pending` append is kept before it is checked against the file.
const Duration inboxPendingCheckAfter = Duration(minutes: 1);

/// How old another install's incomplete `pending` record must be to be resumed
/// here (revision 8).
const Duration inboxPendingTakeoverAfter = Duration(days: 7);

/// One entry of the Inbox page, by hash.
final class InboxItem {
  const InboxItem({
    required this.hash,
    required this.entry,
    required this.count,
    required this.unfiled,
    required this.status,
    required this.filed,
    required this.boxGone,
    required this.removed,
    required this.filing,
  });

  final String hash;
  final InboxEntry entry;

  /// Its occurrences in the union of `Inbox.md`, its copies and `pending`.
  final int count;

  /// The occurrences beyond the filed or dismissed ones.
  final int unfiled;

  /// `open`, `filed` or `dismissed`.
  final String status;
  final List<InboxTarget> filed;

  /// A filed record whose marked box no listed page holds: the entry shows
  /// open again ("Its filed box is gone") and keeps its targets.
  final bool boxGone;
  final int removed;

  /// A user's filing is in progress (resumed by the next pass).
  final bool filing;

  String get id => inboxEntryId(hash);
  bool get open => status == 'open';
}

/// A file of the binder folder that is an inbox copy or looks like one.
final class InboxFileRow {
  const InboxFileRow(this.name, {this.problem, this.identified = true, this.redundant = false, this.leftBySync = false});

  final String name;

  /// Why it isn't read ("Inbox.md isn't UTF-8"), or null.
  final String? problem;

  /// Counted as an inbox copy (it has the header; a copy without it is never
  /// merged or counted). A copy that isn't is a "not identified" row.
  final bool identified;

  /// Everything in it is in `Inbox.md` (or was removed from it): its Delete
  /// passes.
  final bool redundant;

  /// A file sync left here from another remote folder (design R-6): never read
  /// as this binder's inbox; Delete is the user's.
  final bool leftBySync;
}

/// What the Inbox page shows for one binder.
final class InboxPageData {
  const InboxPageData({
    this.items = const [],
    this.files = const [],
    this.problems = const [],
    this.exists = false,
    this.headerless = false,
    this.newerFormat = false,
    this.busy,
    this.full = false,
    this.unfiledBytes = 0,
    this.writable = false,
  });

  /// Newest first.
  final List<InboxItem> items;
  final List<InboxFileRow> files;
  final List<String> problems;

  /// An `Inbox.md` is in the folder.
  final bool exists;

  /// It has no header and isn't adopted: the page offers "Use Inbox.md as the
  /// inbox".
  final bool headerless;
  final bool newerFormat;

  /// Why nothing can be shown or written now ("The binder file can't be read
  /// now"), or null.
  final String? busy;

  /// The bytes of the unfiled occurrences (an append that would take this over
  /// 1 MB is refused).
  final int unfiledBytes;

  /// The unfiled entries total over 1 MB: Noted refuses its own appends.
  final bool full;

  /// Noted may write here (not pull-only, not held, not a newer format).
  final bool writable;

  /// The entries with an occurrence still open: the sidebar's count.
  int get unfiledCount => items.where((i) => i.unfiled > 0).length;
}

/// A refusal of an inbox write the steward's answer follows: [busy] is
/// "try again later", otherwise the inbox can't take entries until the user acts.
class InboxRefused extends NotebookException {
  const InboxRefused(super.message) : busy = false;
  const InboxRefused.busy() : busy = true, super(inboxBusyText);

  final bool busy;
}

/// What a steward is told when the inbox can't be written now.
const String inboxBusyText = "The inbox can't be written now. Try again later.";

/// What a steward is told when its append was published but the file could not be
/// read back and no `pending` record holds it: a retry could add it twice.
const String inboxUncertainText = "The entry may have been added to Inbox.md but couldn't be checked. Read the inbox before trying again.";

/// What a steward is told when its delete request, with no steward inbox box,
/// was written to `Inbox.md`.
const String inboxDeleteRequestWrittenText = 'Written to Inbox.md; there is no steward inbox, so the user deletes by hand.';

/// A sync's answer for an inbox file at [file] in the binder folder [dir]: the
/// remote binder folder the record belongs to, whether it is retained, and the
/// remote folder [dir] mirrors ([here]). Null: the sync holds no record of it.
typedef InboxOwnerOf = ({String folder, bool retained, String? here})? Function(String file, String dir);

/// What an append said.
enum InboxAppendResult { appended }

extension NotebookInbox on Notebook {
  // Reading -------------------------------------------------------------------

  /// The Inbox page's data for binder [binderPath] as last read (null: not read
  /// yet).
  InboxPageData? inboxData(String binderPath) => _inboxData[binderPath];

  /// The count the sidebar shows beside "Inbox": entries with an open
  /// occurrence (0 when not read yet).
  int inboxCount(String binderPath) => _inboxData[binderPath]?.unfiledCount ?? 0;

  /// Reads the binder's inbox now (and runs the pass first when [pass]):
  /// `Inbox.md`, its copies, the binder file's state, and the filed-box check.
  Future<InboxPageData> refreshInbox(String binderPath, {bool pass = true}) =>
      _inboxSerial(binderPath, () async {
        if (pass) await _inboxPassNow(binderPath);
        final seen = await _inboxSignature(binderPath);
        final data = await _inboxReadNow(binderPath);
        _inboxData[binderPath] = data;
        _inboxSeen[binderPath] = seen;
        notifyListeners();
        return data;
      });

  // What the page data depends on, by file stamps (size and modification time,
  // no reads): `Inbox.md` and its copies, the binder file and its copies, and
  // the pages the filed entries point at.
  Future<String> _inboxSignature(String binderPath) async {
    final parts = <String>[];
    String stamp(String path) {
      final s = fileStamp(path);
      return s == null ? '-' : '${s.size}:${s.modifiedNs}:${s.fileId}';
    }

    try {
      final names = <String>[
        for (final e in Directory(binderPath).listSync(followLinks: false))
          if (e is File) e.path.split(RegExp(r'[\\/]')).last,
      ]..sort();
      for (final n in names) {
        if (n != binderFileName && inboxNameKind(n) == InboxNameKind.other && !isStewardCopyName(n)) continue;
        parts.add('$n=${stamp(_inboxPath(binderPath, n))}');
      }
      final pages = <String>{
        for (final i in _inboxData[binderPath]?.items ?? const <InboxItem>[])
          for (final t in i.filed) t.page,
      };
      for (final p in pages.toList()..sort()) {
        parts.add('page $p=${stamp(_storeOf(binderPath).pathFor(p))}');
      }
    } on FileSystemException {
      parts.add('gone');
    }
    return parts.join('|');
  }

  // One inbox job of a binder at a time (the steps of B, C, D, E and F each
  // read what they are about to change, and these never interleave on one
  // device).
  Future<T> _inboxSerial<T>(String binderPath, Future<T> Function() job) {
    final prev = _inboxQueue[binderPath] ?? Future<void>.value();
    final run = prev.then((_) => job());
    _inboxQueue[binderPath] = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  // The one reader of an inbox file (`Inbox.md` or a copy): the length is
  // checked before anything is read, so a file over [inboxFileMaxBytes] or one
  // not downloaded is never opened (every path: creation, pending recovery, copy
  // merge, Delete's check). Null: no bytes to use now.
  Future<StoredBytes?> _inboxReadBounded(String path) async {
    try {
      if (isDataless(path) || File(path).lengthSync() > inboxFileMaxBytes) return null;
    } on FileSystemException {
      return null;
    }
    final r = await _read(path);
    return r is StoredBytes ? r : null;
  }

  String _inboxPath(String binderPath, [String name = inboxFileName]) => '$binderPath${Platform.pathSeparator}$name';

  Future<({InboxState state, Binder? main, bool ok, Map<String, Binder> copies})> _inboxBinderStates(String binderPath) async {
    final id = _binderIds[Notebook._key(binderPath)] ?? _binders[binderPath]?.saved?.id;
    final states = <InboxState>[];
    Binder? main;
    var ok = false;
    final copies = <String, Binder>{};
    final names = <String>[];
    try {
      for (final e in Directory(binderPath).listSync(followLinks: false)) {
        if (e is File) names.add(e.path.split(RegExp(r'[\\/]')).last);
      }
    } on FileSystemException {
      return (state: InboxState.empty, main: null, ok: false, copies: copies);
    }
    names.sort();
    final first = [
      binderFileName,
      for (final n in names)
        if (n != binderFileName && isStewardCopyName(n)) n,
    ];
    for (final n in first) {
      final r = await _read(_inboxPath(binderPath, n));
      if (r is! StoredBytes) continue;
      try {
        final b = Binder.parse(r.text);
        if (id != null && b.id != id) continue;
        states.add(b.inboxState);
        if (n == binderFileName) {
          main = b;
          ok = true;
        } else {
          copies[n] = b;
        }
      } on Object {
        // Unreadable: no state from it.
      }
    }
    return (state: InboxState.union(states), main: main, ok: ok, copies: copies);
  }

  // The marked box of [hash] on page [pageId] of this binder, read from the
  // saved page through the steward read gate (the filed-box check). True: held;
  // false: verified absent (the page or the box is gone, the page isn't this
  // binder's, or the file reads without it); null: the page can't be read now,
  // which says nothing about the box.
  Future<bool?> _inboxBoxState(String binderPath, String pageId, String hash, {String? boxId}) async {
    if (_loc[pageId] != binderPath) return false;
    try {
      final page = await _stewardPageRead(() => _loadPage(_storeOf(binderPath), pageId));
      return _noteHasMarked(page, hash, boxId: boxId);
    } on Object {
      return File(_storeOf(binderPath).pathFor(pageId)).existsSync() ? null : false;
    }
  }

  bool _noteHasMarked(NotedPage page, String hash, {String? boxId}) {
    if (!effectiveBoxTypeAllowed('noted.note', [page.meta, ..._metaChain(page.id).skip(1)], binder: _binderOf(page.id)).allowed) {
      return false;
    }
    for (final n in page.nodes) {
      if (n is! BoxRecord || n.typeId != 'noted.note' || n.dataVersion != 1 || isEncryptedBox(n)) continue;
      if (boxId != null && n.id != boxId) continue;
      try {
        final d = n.data?.decode();
        if (d is Map && noteDocumentHasEntry(d['document'], inboxEntryId(hash))) return true;
      } on Object {
        // Not a note it can read.
      }
    }
    return false;
  }

  // Whether the sync's record of [path] is retained, or belongs to another
  // remote folder than the one this binder's folder mirrors (design R-6: a file
  // counts only when its record is live and this binder's).
  bool _inboxLeftBySync(String binderPath, String path) {
    for (final hook in inboxOwnerHooks) {
      final o = hook(path, binderPath);
      if (o != null && (o.retained || o.folder != o.here)) return true;
    }
    return false;
  }

  Future<InboxPageData> _inboxReadNow(String binderPath) async {
    final s = _binders[binderPath];
    if (s == null || !s.available) return const InboxPageData(busy: 'That binder is not available.');
    final writable = !_isLocked(binderPath);
    final bs = await _inboxBinderStates(binderPath);
    if (!bs.ok) return InboxPageData(busy: "The binder file can't be read now", writable: false);
    final state = bs.state;
    final names = <String>[];
    try {
      for (final e in Directory(binderPath).listSync(followLinks: false)) {
        if (e is File) {
          final name = e.path.split(RegExp(r'[\\/]')).last;
          if (inboxNameKind(name) != InboxNameKind.other) names.add(name);
        }
      }
    } on FileSystemException {
      return const InboxPageData(busy: "The folder can't be read now");
    }
    names.sort();
    final problems = <String>[];
    final files = <InboxFileRow>[];
    final mainCounts = <String, int>{};
    final copyCounts = <String, List<int>>{};
    final first = <String, InboxEntry>{};
    var exists = false;
    var headerless = false;
    var newer = false;
    Uint8List? mainBytes;
    final parsedCopies = <String, InboxFile>{};
    for (final name in names) {
      final path = _inboxPath(binderPath, name);
      final isMain = name == inboxFileName;
      // A file the sync keeps for another remote folder (retained) is never this
      // binder's inbox: its entries don't show (design R-6).
      if (_inboxLeftBySync(binderPath, path)) {
        files.add(InboxFileRow(name, identified: true, leftBySync: true));
        if (isMain) exists = true;
        continue;
      }
      if (isDataless(path)) {
        files.add(InboxFileRow(name, problem: 'Not downloaded yet', identified: isMain));
        if (isMain) exists = true;
        continue;
      }
      try {
        if (File(path).lengthSync() > inboxFileMaxBytes) {
          problems.add('$name: ${inboxTooLargeText((File(path).lengthSync() / (1024 * 1024)).ceil())}');
          if (isMain) exists = true;
          continue;
        }
      } on FileSystemException {
        continue;
      }
      final r = await _inboxReadBounded(path);
      if (r is! StoredBytes) continue;
      final file = InboxFile.parse(r.bytes, adopted: isMain && state.adopted);
      if (isMain) {
        exists = true;
        mainBytes = r.bytes;
      }
      if (file.problem == InboxFileProblem.notIdentified) {
        if (isMain) {
          headerless = true;
        } else {
          files.add(InboxFileRow(name, identified: false));
        }
        continue;
      }
      if (file.problemText != null) {
        problems.add('$name: ${file.problemText}');
        if (!isMain) files.add(InboxFileRow(name, problem: file.problemText));
        continue;
      }
      if (file.newerVersion && isMain) newer = true;
      if (!isMain) parsedCopies[name] = file;
      for (final e in file.counts.entries) {
        if (isMain) {
          mainCounts[e.key] = e.value;
        } else {
          (copyCounts[e.key] ??= []).add(e.value);
        }
      }
      for (final e in file.entries) {
        first.putIfAbsent(e.hash, () => e);
      }
    }
    for (final e in parsedCopies.entries) {
      final missing = inboxMissingOccurrences(e.value.counts, mainCounts, InboxState.empty);
      files.add(InboxFileRow(e.key, redundant: missing.isEmpty && !e.value.entries.any((x) => x.pseudo)));
    }
    final pendingCount = <String, int>{};
    final pendingText = <String, String>{};
    for (final p in state.pending.entries) {
      final h = p.key.split(':').first;
      if ((pendingCount[h] ?? 0) < p.value.n) pendingCount[h] = p.value.n;
      pendingText.putIfAbsent(h, () => p.value.text);
    }
    final items = <InboxItem>[];
    var unfiledBytes = 0;
    for (final h in {...first.keys, ...pendingCount.keys}) {
      var e = first[h];
      if (e == null) {
        final parsed = parseInboxEntries(utf8.encode(pendingText[h]!));
        if (parsed == null || parsed.length != 1 || parsed.single.hash != h) continue;
        e = parsed.single;
      }
      final rec = state.record(h);
      final mainCount = [mainCounts[h] ?? 0, pendingCount[h] ?? 0].reduce((a, b) => a > b ? a : b);
      var boxGone = false;
      if (rec != null && rec.knownStatus == 'filed') {
        var held = false;
        for (final t in rec.filed) {
          // Unreadable (null) says nothing: only a verified absence reopens it.
          if (await _inboxBoxState(binderPath, t.page, h) != false) {
            held = true;
            break;
          }
        }
        boxGone = !held;
      }
      final copies = copyCounts[h] ?? const <int>[];
      final unfiled = inboxUnfiledOccurrences(state, h, mainCount, copies, ignoreFiled: boxGone);
      var extra = 0;
      for (final c in copies) {
        final x = c - mainCount;
        if (x > extra) extra = x;
      }
      final status = unfiled > 0 || rec?.knownStatus == null ? 'open' : rec!.knownStatus!;
      if (unfiled > 0) unfiledBytes += unfiled * e.length;
      items.add(
        InboxItem(
          hash: h,
          entry: e,
          count: mainCount + extra,
          unfiled: unfiled,
          status: status,
          filed: rec?.filed ?? const [],
          boxGone: boxGone,
          removed: rec?.removed ?? 0,
          filing: rec?.filing?.byUser ?? false,
        ),
      );
    }
    items.sort((a, b) {
      final at = a.entry.time, bt = b.entry.time;
      if (at == null || bt == null) {
        if (at == null && bt == null) return a.hash.compareTo(b.hash);
        return at == null ? 1 : -1;
      }
      final c = bt.compareTo(at);
      return c != 0 ? c : a.hash.compareTo(b.hash);
    });
    final identified = exists && !headerless;
    return InboxPageData(
      items: items,
      files: files,
      problems: problems,
      exists: exists,
      headerless: headerless,
      newerFormat: newer || state.newerFormat,
      full: unfiledBytes > inboxUnfiledMaxBytes,
      unfiledBytes: unfiledBytes,
      writable: writable && identified && mainBytes != null && !newer && !state.newerFormat,
    );
  }

  // Writing the state ----------------------------------------------------------

  Future<BinderUpdate> _inboxStateWrite(String binderPath, InboxState Function(InboxState onDisk) change, {AiLinkCode? Function()? check}) async {
    final s = _binders[binderPath];
    if (s == null) return const BinderRefused(BinderRefusal.inUse, "The binder file can't be written now.");
    AiLinkCode? denied;
    final r = await _binderMemberUpdate(
      s,
      (onDisk) {
        final st = onDisk.inboxState;
        _inboxSeam('state-locked');
        if (st.newerFormat) return onDisk;
        return onDisk.withInboxState(change(st));
      },
      // The steward's check, asked right before the publish (revision 10, R-7);
      // a denial is never retried as a content collision.
      stillAllowed: check == null
          ? null
          : () {
              // Synchronous: the flag marks exactly this write's own publish.
              _inboxOwnBinderCheck = '$binderPath${Platform.pathSeparator}$binderFileName';
              try {
                denied = check();
              } finally {
                _inboxOwnBinderCheck = null;
              }
              return denied == null;
            },
    );
    if (denied != null) throw _StewardDenied(denied!);
    return r;
  }

  Future<void> _inboxStateWriteOrThrow(String binderPath, InboxState Function(InboxState onDisk) change, {AiLinkCode? Function()? check}) async {
    _inboxCheck(check);
    final r = await _inboxStateWrite(binderPath, change, check: check);
    if (r is BinderRefused) throw NotebookException(r.reason);
  }

  String _inboxNowIso() => now().toUtc().toIso8601String();

  String get _inboxDevice => inboxDevice;

  // The pass ---------------------------------------------------------------------

  /// S, settle, A, the resume of filings, pending appends, D and (when due) C
  /// for binder [binderPath]: what a binder opening, the Inbox page opening and
  /// the daily timer run. Safe to call at any time; does nothing in a binder
  /// that can't be written.
  Future<void> inboxPass(String binderPath) {
    inboxPassesQueuedForTest++;
    _inboxPassing[binderPath] = (_inboxPassing[binderPath] ?? 0) + 1;
    return _inboxSerial(binderPath, () => _inboxPassNow(binderPath)).whenComplete(() {
      final n = (_inboxPassing[binderPath] ?? 1) - 1;
      if (n <= 0) {
        _inboxPassing.remove(binderPath);
      } else {
        _inboxPassing[binderPath] = n;
      }
    });
  }

  Future<void> _inboxPassNow(String binderPath) async {
    final s = _binders[binderPath];
    if (s == null || !s.available) return;
    // The write steps only where Noted may write; the read-again below always
    // (a pull-only binder shows what was pulled).
    if (!_isLocked(binderPath)) await _inboxPassWrites(binderPath);
    // An outside append, a synced copy or another device's state: the count the
    // sidebar shows follows the files when they moved on since the last read.
    try {
      if (await _inboxSignature(binderPath) != _inboxSeen[binderPath]) await _inboxRefreshQuiet(binderPath);
    } on FileSystemException {
      // The folder vanished: the next pass reads again.
    }
  }

  Future<void> _inboxPassWrites(String binderPath) async {
    try {
      // S. Aside files: put back, or kept as -recovered- copies.
      await _lockRun(Directory(binderPath), () async {
        await sweepAsideFiles(Directory(binderPath), extension: '.md', only: (n) => inboxNameKind(n) != InboxNameKind.other);
      });
      await _inboxCreateIfDue(binderPath);
      await _inboxResumeFilings(binderPath);
      await _inboxCheckPending(binderPath);
      await _inboxMergeCopies(binderPath);
    } on NotebookException {
      // A binder that can't be written now: the next pass tries again.
    } on FileSystemException {
      // A folder that vanished between two steps: nothing changed.
    }
  }

  // A. Create `Inbox.md` with its header when there is none and `created` is
  // unset; a header-identified file first seen gets `identified` written.
  Future<void> _inboxCreateIfDue(String binderPath) async {
    final bs = await _inboxBinderStates(binderPath);
    if (!bs.ok) return;
    final st = bs.state;
    final path = _inboxPath(binderPath);
    final present = File(path).existsSync() || isDataless(path);
    if (!present) {
      if (st.created != null) return;
      await _inboxCreateFile(binderPath);
      return;
    }
    if (st.identifiedAt != null || st.newerFormat) return;
    final r = await _inboxReadBounded(path);
    if (r is! StoredBytes) return;
    final f = InboxFile.parse(r.bytes);
    if (f.hasHeader && f.problem == null) {
      await _inboxStateWriteOrThrow(binderPath, (s) => s.identifiedAt == null ? s.copyWith(identifiedAt: _inboxNowIso(), identifiedBy: 'header') : s);
    }
  }

  Future<void> _inboxCreateFile(String binderPath) async {
    final path = _inboxPath(binderPath);
    final tmp = File('$path.${DateTime.now().microsecondsSinceEpoch}.tmp');
    final bytes = utf8.encode('$inboxHeaderLine\n');
    await _lockRun(Directory(binderPath), () async {
      await tmp.writeAsBytes(bytes, flush: true);
      try {
        await publishExclusive(tmp, path);
      } finally {
        try {
          await deleteFileIfMatches(tmp.path, bytes: bytes);
        } on Object {
          // Published (gone), or kept for the user.
        }
      }
    });
    await _inboxStateWriteOrThrow(binderPath, (s) => s.copyWith(created: s.created ?? _inboxNowIso(), identifiedAt: s.identifiedAt ?? _inboxNowIso(), identifiedBy: s.identifiedBy ?? 'header'));
  }

  /// "Create Inbox.md" (the page's offer when the file is absent).
  Future<void> inboxCreateFile(String binderPath) => _inboxSerial(binderPath, () async {
    _stewardWritable(binderPath);
    if (File(_inboxPath(binderPath)).existsSync()) throw const NotebookException('Inbox.md already exists.');
    await _inboxCreateFile(binderPath);
    await _inboxRefreshQuiet(binderPath);
  });

  /// "Use Inbox.md as the inbox": the user adopts a headerless file.
  Future<void> inboxAdopt(String binderPath) => _inboxSerial(binderPath, () async {
    _stewardWritable(binderPath);
    await _inboxStateWriteOrThrow(binderPath, (s) => s.copyWith(identifiedAt: _inboxNowIso(), identifiedBy: 'adopted'));
    await _inboxRefreshQuiet(binderPath);
  });

  Future<void> _inboxRefreshQuiet(String binderPath) async {
    final seen = await _inboxSignature(binderPath);
    _inboxData[binderPath] = await _inboxReadNow(binderPath);
    _inboxSeen[binderPath] = seen;
    notifyListeners();
  }

  // B. Append -------------------------------------------------------------------

  /// Appends an entry (`## <time> · <label>`, [body], [tags] as the last line)
  /// to `Inbox.md` as the user: the intent first as `pending`, then
  /// publish-if-unchanged against what was read, then a read-back. Throws a
  /// [NotebookException] with the reason when it can't be done now.
  Future<InboxAppendResult> inboxAppendEntry(String binderPath, {required String label, required String body, String tags = ''}) =>
      _inboxSerial(binderPath, () => _inboxAppendNow(binderPath, label: label, body: body, tags: tags));

  Future<InboxAppendResult> _inboxAppendNow(String binderPath, {required String label, required String body, String tags = ''}) async {
    _stewardWritable(binderPath);
    final entryText = inboxEntryText(time: now(), label: label, body: body, tags: tags);
    return _inboxAppendText(binderPath, entryText);
  }

  Future<InboxAppendResult> _inboxAppendText(String binderPath, String entryText, {bool steward = false, AiLinkCode? Function()? check}) async {
    final bs = await _inboxBinderStates(binderPath);
    if (!bs.ok) throw const InboxRefused.busy();
    if (bs.state.newerFormat) throw const InboxRefused('Inbox.md is from a newer Noted. Update Noted.');
    final data = await _inboxReadNow(binderPath);
    if (data.headerless) {
      throw const InboxRefused("This binder's Inbox.md isn't a Noted inbox. Choose 'Use Inbox.md as the inbox' in Noted.");
    }
    if (data.newerFormat) throw const InboxRefused('Inbox.md is from a newer Noted. Update Noted.');
    if (data.problems.any((p) => p.startsWith('$inboxFileName:'))) {
      throw InboxRefused(data.problems.firstWhere((p) => p.startsWith('$inboxFileName:')).substring(inboxFileName.length + 2));
    }
    if (data.full) throw const InboxRefused(inboxFullText);
    if (!data.exists || data.busy != null) throw const InboxRefused.busy();
    if (_inboxLeftBySync(binderPath, _inboxPath(binderPath))) throw const InboxRefused.busy();
    final parsed = parseInboxEntries(utf8.encode(entryText));
    if (parsed == null || parsed.length != 1 || parsed.single.pseudo) throw const NotebookException("That isn't an inbox entry.");
    final h = parsed.single.hash;
    final path = _inboxPath(binderPath);
    for (var attempt = 0; attempt < 5; attempt++) {
      final r = await _inboxReadBounded(path);
      if (r is! StoredBytes) throw const InboxRefused.busy();
      final before = InboxFile.parse(r.bytes, adopted: bs.state.adopted);
      if (before.problem != null) throw const InboxRefused.busy();
      final have = before.counts[h] ?? 0;
      final want = have + 1;
      final ap = inboxAppend(r.bytes, entryText);
      if (ap == null) throw const NotebookException("That isn't an inbox entry.");
      // The write boundary: what is refused here never reaches `pending` or the
      // file (a file over 16 MB or an entry over 32 KB is read as nothing).
      if (utf8.encode(entryText).length > inboxEntryMaxBytes) throw const InboxRefused('That entry is too long for the inbox (32 KB).');
      if (r.bytes.length + ap.appended.length > inboxFileMaxBytes) throw const InboxRefused(inboxFullText);
      if (data.unfiledBytes + parsed.single.length > inboxUnfiledMaxBytes) throw const InboxRefused(inboxFullText);
      Future<void> writePending() => _inboxStateWriteOrThrow(binderPath, check: steward ? check : null, (st) {
        final key = '$h:$_inboxDevice';
        final old = st.pending[key];
        return st.copyWith(
          pending: {
            ...st.pending,
            key: InboxPending(text: entryText, n: old != null && old.n > want ? old.n : want, at: old?.at ?? _inboxNowIso()),
          },
        );
      });
      if (!steward) {
        // The intent first: if the file never gets it, the next pass appends it.
        await writePending();
        _inboxSeam('pending-written');
      }
      _inboxCheck(check);
      final published = await _inboxPublishBytes(binderPath, r.bytes, [...r.bytes, ...ap.appended], check: check);
      if (published) {
        if (steward) {
          // The steward's order: publish, read back, `pending` last (the
          // answer follows the file; a stale overwrite is re-appended). A
          // revocation here leaves the entry in the file and no `pending`.
          _inboxSeam('published');
          _inboxSeam('read-back');
          // A real read-back: the file read again holds the occurrence.
          final back = await _inboxReadBounded(path);
          final inFile = back != null && (InboxFile.parse(back.bytes, adopted: bs.state.adopted).counts[h] ?? 0) >= want;
          var durable = inFile;
          if (check?.call() == null) {
            try {
              await writePending();
              durable = true;
            } on Object {
              // The entry is in the file, or the next pass sees it missing.
            }
          }
          // Success is told only with the occurrence in a file or a `pending`
          // record to re-append it; otherwise it is not done.
          // An unreadable read-back is not "not landed": the entry may be there.
          if (!durable) throw back == null ? const InboxRefused(inboxUncertainText) : const InboxRefused.busy();
        }
        await _inboxRefreshQuiet(binderPath);
        return InboxAppendResult.appended;
      }
    }
    throw const NotebookException('The inbox keeps changing. Try again later.');
  }

  // Publishes [next] over `Inbox.md` if it still holds [expected]: false when
  // it changed (the target is as it was).
  Future<bool> _inboxPublishBytes(String binderPath, List<int> expected, List<int> next, {AiLinkCode? Function()? check}) async {
    AiLinkCode? denied;
    final path = _inboxPath(binderPath);
    final tmp = File('$path.${DateTime.now().microsecondsSinceEpoch}.tmp');
    late ReplaceResult res;
    await _lockRun(Directory(binderPath), () async {
      await tmp.writeAsBytes(next, flush: true);
      _inboxSeam('publish-locked');
      try {
        res = await replaceIfUnchanged(
          tmp,
          path,
          expected,
          // The steward's check, right before the publish (revision 10, R-7).
          stillAllowed: check == null
              ? null
              : () {
                  denied = check();
                  return denied == null;
                },
        );
      } finally {
        try {
          await deleteFileIfMatches(tmp.path, bytes: next);
        } on Object {
          // Gone already (published), or kept for the user.
        }
      }
    });
    if (res.refused && denied != null) throw _StewardDenied(denied!);
    return res.outcome == ReplaceOutcome.replaced;
  }

  // Pending appends. A record is complete once the union of `Inbox.md` and its
  // copies holds its entry at a count of at least its `n` (revision 10, R-5):
  // never resumed, never blocking, and whatever device sees it removes it from
  // the main binder file (this device's own after a minute, or at the next
  // launch's first pass). An incomplete record of this install is appended again;
  // an incomplete record of another install once it is [inboxPendingTakeoverAfter]
  // old, with its stored text verbatim (the same bytes, so the same `H`).
  Future<void> _inboxCheckPending(String binderPath) async {
    final bs = await _inboxBinderStates(binderPath);
    if (!bs.ok || bs.state.pending.isEmpty) return;
    final data = await _inboxReadNow(binderPath);
    if (data.busy != null || !data.exists || data.headerless) return;
    final nowAt = now();
    final counts = await _inboxUnionCounts(binderPath, bs.state);
    final mine = ':$_inboxDevice';
    final done = <String>[];
    // Grouped by hash: the text, and the most any incomplete record wants.
    final wantText = <String, String>{};
    final want = <String, int>{};
    for (final e in bs.state.pending.entries) {
      final h = e.key.split(':').first;
      // A record whose text isn't exactly its entry is never appended (it would
      // append again on every pass); it stays until the user clears the state.
      final parsed = parseInboxEntries(utf8.encode(e.value.text));
      if (parsed == null || parsed.length != 1 || parsed.single.hash != h) continue;
      final own = e.key.endsWith(mine);
      final at = e.value.at == null ? null : DateTime.tryParse(e.value.at!);
      final fresh = own && _inboxLaunchChecked.contains(binderPath) && at != null && nowAt.difference(at) < inboxPendingCheckAfter;
      if (fresh) continue;
      if ((counts[h] ?? 0) >= e.value.n) {
        done.add(e.key);
      } else if (own || (at != null && nowAt.difference(at) >= inboxPendingTakeoverAfter)) {
        wantText.putIfAbsent(h, () => e.value.text);
        if ((want[h] ?? 0) < e.value.n) want[h] = e.value.n;
      }
    }
    _inboxLaunchChecked.add(binderPath);
    for (final h in want.keys) {
      // The outstanding count is read again before each append: two records
      // for one entry never append twice.
      var have = counts[h] ?? 0;
      var tries = 0;
      while (have < want[h]! && tries++ < want[h]!) {
        try {
          await _inboxAppendText(binderPath, wantText[h]!);
        } on NotebookException {
          break; // Waits for the next pass.
        }
        have = (await _inboxUnionCounts(binderPath, bs.state))[h] ?? 0;
      }
    }
    if (done.isNotEmpty) {
      await _inboxStateWriteOrThrow(binderPath, (st) => st.copyWith(pending: {for (final e in st.pending.entries) if (!done.contains(e.key)) e.key: e.value}));
    }
  }

  // The count of each entry in the union of `Inbox.md` and its copies (the
  // larger of the files, as the union read counts), not counting `pending`.
  Future<Map<String, int>> _inboxUnionCounts(String binderPath, InboxState state) async {
    final out = <String, int>{};
    try {
      for (final e in Directory(binderPath).listSync(followLinks: false)) {
        if (e is! File) continue;
        final name = e.path.split(RegExp(r'[\\/]')).last;
        final kind = inboxNameKind(name);
        if (kind == InboxNameKind.other || _inboxLeftBySync(binderPath, e.path) || isDataless(e.path)) continue;
        final r = await _inboxReadBounded(e.path);
        if (r is! StoredBytes) continue;
        final f = InboxFile.parse(r.bytes, adopted: name == inboxFileName && state.adopted);
        if (f.problem != null) continue;
        for (final c in f.counts.entries) {
          if ((out[c.key] ?? 0) < c.value) out[c.key] = c.value;
        }
      }
    } on FileSystemException {
      // Nothing counted: nothing complete.
    }
    return out;
  }

  // A seam tests use to stop a step between two writes.
  void _inboxSeam(String name) => inboxSeamForTest?.call(name);

  // The inbox version kind (iCloud): the folder of a listed binder whose
  // `inboxState` has `identified`.
  bool _isIdentifiedInboxFolder(String dir) {
    final k = Notebook._key(dir);
    for (final s in _binders.values) {
      if (Notebook._key(s.path) == k) return s.binder?.inboxState.identifiedAt != null;
    }
    return false;
  }

  @visibleForTesting
  bool isIdentifiedInboxFolderForTest(String dir) => _isIdentifiedInboxFolder(dir);

  /// Whether this device still owes the binder inbox work: an entry in
  /// `pending` (not yet confirmed in `Inbox.md`) or a user's `filing` in
  /// progress (a filing record names no device, and a steward's call writes
  /// none). Removing the binder from the sidebar asks first.
  Future<bool> inboxWorkOwed(String binderPath) async {
    try {
      final bs = await _inboxBinderStates(binderPath);
      if (!bs.ok) return false;
      final st = bs.state;
      final dev = _inboxDevice;
      if (st.entries.values.any((r) => r.filing?.byUser ?? false)) return true;
      // A record whose entry is present is complete: nothing is owed for it.
      final counts = await _inboxUnionCounts(binderPath, st);
      return st.pending.entries.any((e) => e.key.endsWith(':$dev') && (counts[e.key.split(':').first] ?? 0) < e.value.n);
    } on Object {
      return false;
    }
  }

  // D. Copy merge -------------------------------------------------------------------

  Future<void> _inboxMergeCopies(String binderPath) async {
    final path = _inboxPath(binderPath);
    if (_inboxLeftBySync(binderPath, path)) return;
    for (var attempt = 0; attempt < 5; attempt++) {
      final bs = await _inboxBinderStates(binderPath);
      if (!bs.ok || bs.state.newerFormat) return;
      final st = bs.state;
      final r = await _inboxReadBounded(path);
      if (r is! StoredBytes) return;
      final main = InboxFile.parse(r.bytes, adopted: st.adopted);
      if (main.problem != null || main.newerVersion) return;
      final mainCounts = main.counts;
      final append = <InboxEntry, Uint8List>{};
      final need = <String, int>{};
      final names = <String>[];
      for (final e in Directory(binderPath).listSync(followLinks: false)) {
        if (e is! File) continue;
        final name = e.path.split(RegExp(r'[\\/]')).last;
        if (inboxNameKind(name) == InboxNameKind.copyShaped && !_inboxLeftBySync(binderPath, e.path)) names.add(name);
      }
      names.sort();
      // Merge: the larger of what two copies need, not their sum.
      final bytes = BytesBuilder();
      for (final name in names) {
        final cr = await _inboxReadBounded(_inboxPath(binderPath, name));
        if (cr is! StoredBytes) continue;
        final c = InboxFile.parse(cr.bytes, adopted: false);
        if (c.problem != null) continue;
        final have = <String, int>{};
        for (final x in c.entries) {
          if (x.pseudo) continue;
          final inMain = (mainCounts[x.hash] ?? 0) + (need[x.hash] ?? 0);
          have[x.hash] = (have[x.hash] ?? 0) + 1;
          if (have[x.hash]! > inMain) {
            need[x.hash] = (need[x.hash] ?? 0) + 1;
            append[x] = Uint8List.fromList(cr.bytes.sublist(x.start, x.end));
            final sep = bytes.length == 0 ? (r.bytes.isEmpty || r.bytes.last == 0x0A ? '\n' : '\n\n') : '\n';
            bytes.add(utf8.encode(sep));
            bytes.add(append[x]!);
            if (append[x]!.isEmpty || append[x]!.last != 0x0A) bytes.add([0x0A]);
          }
        }
      }
      if (bytes.length == 0) return;
      final added = bytes.takeBytes();
      // What is appended must read back as exactly those entries, no more.
      final after = InboxFile.parse([...r.bytes, ...added], adopted: st.adopted);
      if (after.problem != null || after.entries.length != main.entries.length + append.length) return;
      if (await _inboxPublishBytes(binderPath, r.bytes, [...r.bytes, ...added])) return;
    }
  }

  /// Delete of the copy [name]: only while everything in it is in `Inbox.md`,
  /// re-read right before the unlink.
  Future<void> inboxDeleteCopy(String binderPath, String name) => _inboxSerial(binderPath, () async {
    if (inboxNameKind(name) != InboxNameKind.copyShaped) throw const NotebookException("That isn't an inbox copy.");
    if (_inboxLeftBySync(binderPath, _inboxPath(binderPath, name))) {
      throw const NotebookException('Sync left this file here from another folder. Noted keeps it.');
    }
    _stewardWritable(binderPath);
    // The binder this folder holds, as the notebook knows it: a binder file of
    // another binder (replaced before the watcher noticed) stops the Delete.
    final expectedId = _binderIds[Notebook._key(binderPath)] ?? _binders[binderPath]?.saved?.id;
    if (expectedId == null || !(await _inboxBinderStates(binderPath)).ok) {
      throw const NotebookException("The binder file can't be read now, so the copy is kept.");
    }
    await _inboxMergeCopies(binderPath);
    final path = _inboxPath(binderPath, name);
    final r = await _inboxReadBounded(path);
    if (r == null) throw const NotebookException("That copy can't be read now.");
    final probe = InboxFile.parse(r.bytes, adopted: true);
    if (probe.problem != null) throw const NotebookException("That copy can't be read, so it is kept.");
    // Under the gated folder lock, like every other delete in the folder.
    final res = await _lockRun(
      Directory(binderPath),
      () => deleteFileIfMatches(
        path,
        bytes: r.bytes,
        stillRedundant: () => _inboxCopyRedundantSync(binderPath, r.bytes, expectedId),
      ),
    );
    if (res.outcome != DeleteOutcome.deleted && res.outcome != DeleteOutcome.absent) {
      throw const NotebookException('That copy holds something Inbox.md lacks, so it is kept.');
    }
    await _inboxRefreshQuiet(binderPath);
  });

  // The check right before a copy's unlink, read synchronously: no
  // placeholder, no pseudo-entry, every hash of the copy at most as often as in
  // `Inbox.md`. Any doubt keeps it.
  bool _inboxCopyRedundantSync(String binderPath, List<int> copyBytes, String expectedId) {
    try {
      final mainPath = _inboxPath(binderPath);
      if (File(mainPath).lengthSync() > inboxFileMaxBytes) return false;
      final main = readStoredSync(mainPath);
      final binder = readStoredSync(_inboxPath(binderPath, binderFileName));
      if (main is! StoredBytes || binder is! StoredBytes) return false;
      final b = Binder.parse(binder.text);
      if (b.id != expectedId) return false;
      final states = [b.inboxState];
      for (final e in Directory(binderPath).listSync(followLinks: false)) {
        if (e is! File) continue;
        final n = e.path.split(RegExp(r'[\\/]')).last;
        if (n == binderFileName || !isStewardCopyName(n)) continue;
        final cr = readStoredSync(e.path);
        if (cr is! StoredBytes) continue;
        try {
          final cb = Binder.parse(cr.text);
          if (cb.id == b.id) states.add(cb.inboxState);
        } on Object {
          // No state from it.
        }
      }
      final st = InboxState.union(states);
      final c = InboxFile.parse(copyBytes, adopted: true);
      final m = InboxFile.parse(main.bytes, adopted: st.adopted);
      if (c.problem != null || m.problem != null) return false;
      if (c.entries.any((e) => e.pseudo)) return false;
      return inboxMissingOccurrences(c.counts, m.counts, InboxState.empty).isEmpty;
    } on Object {
      return false;
    }
  }

  // E and F -------------------------------------------------------------------------

  InboxItem _inboxItemOrThrow(InboxPageData data, String hash) {
    for (final i in data.items) {
      if (i.hash == hash) return i;
    }
    throw const NotebookException('That entry is no longer in the inbox.');
  }

  /// File to page…: the entry [hash] becomes a note box on page [pageId] of this
  /// binder (E, as the user). Throws when the page can't take it.
  Future<void> inboxFileToPage(String binderPath, String hash, String pageId) => _inboxSerial(binderPath, () => _inboxFileLocked(binderPath, hash, pageId));

  // The steward's authority, asked again right before a write (0239): a denial
  // ends the op with that answer and writes nothing more.
  void _inboxCheck(AiLinkCode? Function()? check) {
    final denied = check?.call();
    if (denied != null) throw _StewardDenied(denied);
  }

  // [by] 'steward' (a running steward's one call, E): no `filing` record; the
  // page publication comes first, then `filed` as the job's last write.
  Future<void> _inboxFileLocked(String binderPath, String hash, String pageId, {String by = 'user', AiLinkCode? Function()? check, ({String code, String? stewardId})? owner}) async {
    _stewardWritable(binderPath);
    if (_loc[pageId] != binderPath) throw const NotebookException("That page isn't in this binder.");
    if (isReadOnlyPage(pageId) || !boxTypeAvailabilityFor(pageId, 'noted.note').allowed) {
      throw const NotebookException("That page doesn't allow note boxes.");
    }
    final data = await _inboxReadNow(binderPath);
    if (!data.writable) throw const NotebookException("The inbox can't be written now.");
    final item = _inboxItemOrThrow(data, hash);
    final box = inboxFileBoxId(hash, pageId);
    // The union count and removed, read when the user acts.
    final c = item.count, r = item.removed;
    if (by == 'user') {
      await _inboxStateWriteOrThrow(binderPath, (st) {
        final rec = st.entries[hash] ?? const InboxRecord(n: 0);
        return st.copyWith(
          entries: {
            ...st.entries,
            hash: rec.copyWith(filing: InboxFiling(pageId, box, by: by, c: c, r: r)),
          },
        );
      });
      _inboxSeam('filing-written');
    }
    await _inboxFinishFiling(binderPath, hash, item.entry, pageId, box, c, r, steward: by != 'user', check: check, owner: owner);
    await _inboxRefreshQuiet(binderPath);
  }

  // Steward ops while Noted runs (design part 2, "Steward ops while running") -----
  //
  // Run outside the steward job queue: the inbox jobs are serialized per binder
  // and write the binder file and a page through their own paths.

  /// Whether [op] with [args] is an inbox op for `Inbox.md` (an add, an update
  /// naming an `md-<H>` entry, or a delete request when the binder has no
  /// steward inbox box: [hasInboxBox] false; with one it is a box entry with
  /// Delete…).
  bool inboxMdOp(String op, Map<String, Object?> args, {required bool hasInboxBox}) =>
      op == 'add_inbox_entry' ||
      (op == 'request_delete' && !hasInboxBox) ||
      (op == 'update_inbox_entry' && args['entry_id'] is String && inboxHashOfId(args['entry_id']! as String) != null);

  /// One steward inbox op on `Inbox.md`. [check] is the authority right before
  /// each write (null: still allowed).
  Future<AiLinkResponse> inboxStewardOp(
    String op,
    Map<String, Object?> args,
    StewardHit hit,
    String binderPath,
    AiLinkCode? Function() check,
  ) async {
    String? str(String k) => args[k] is String ? args[k]! as String : null;
    AiLinkResponse busy() => AiLinkResponse.error(AiLinkCode.busy, inboxBusyText);
    try {
      if (op == 'update_inbox_entry') return await _inboxSerial(binderPath, () => _inboxStewardUpdate(args, hit, binderPath, check));
      if (op == 'add_inbox_entry' && str('type') == 'delete_request') {
        return AiLinkResponse.error(AiLinkCode.badRequest, 'Use request_delete to ask for a delete.');
      }
      final text = op == 'request_delete' ? (str('reason') ?? '') : (str('text') ?? '');
      if (text.isEmpty || text.length > stewardEntryMaxChars) {
        return AiLinkResponse.error(AiLinkCode.badRequest, 'The entry needs text of at most 20,000 characters.');
      }
      final boxArg = str('box_id');
      final pageArg = str('page_id');
      // A delete request with no steward inbox box is a plain entry naming the
      // page (by title and id) and the box; the user deletes by hand.
      final pageTitle = pageArg == null ? null : pageTitleOf(pageArg);
      final body = op == 'request_delete'
          ? 'Delete request: page ${pageTitle == null || pageTitle.trim().isEmpty ? '' : '"${pageTitle.trim()}" '}($pageArg)${boxArg == null ? '' : ', box $boxArg'}\n\n$text'
          : text;
      // The same fields the steward inbox box keeps (0239): the type, the
      // commitment, the reason and the source, as the entry's last line.
      final tags = op == 'request_delete'
          ? inboxTagsLine(type: 'delete_request', commitment: 'none', reason: str('reason') ?? '', source: 'page:$pageArg${boxArg == null ? '' : ' box:$boxArg'}')
          : inboxTagsLine(type: str('type') ?? 'finding', commitment: str('commitment') ?? 'none', reason: str('reason') ?? '', source: str('source') ?? '');
      final label = inboxStewardLabel(hit.code.label);
      return await _inboxSerial(binderPath, () async {
        _stewardWritable(binderPath);
        _inboxCheck(check);
        await _inboxCreateIfDue(binderPath);
        _inboxCheck(check);
        final entryText = inboxEntryText(time: now(), label: label, body: body, tags: tags);
        await _inboxAppendText(binderPath, entryText, steward: true, check: check);
        final h = parseInboxEntries(utf8.encode(entryText))!.single.hash;
        return AiLinkStewardDone({
          'entry': inboxEntryId(h),
          if (op == 'request_delete') 'message': inboxDeleteRequestWrittenText,
        });
      });
    } on _StewardDenied catch (e) {
      return AiLinkResponse.error(e.code);
    } on InboxRefused catch (e) {
      return e.busy ? busy() : AiLinkResponse.error(AiLinkCode.notWritable, e.message);
    } on NotebookException {
      return busy();
    }
  }

  Future<AiLinkResponse> _inboxStewardUpdate(
    Map<String, Object?> args,
    StewardHit hit,
    String binderPath,
    AiLinkCode? Function() check,
  ) async {
    String? str(String k) => args[k] is String ? args[k]! as String : null;
    final busy = AiLinkResponse.error(AiLinkCode.busy, inboxBusyText);
    final hash = inboxHashOfId(str('entry_id') ?? '')!;
    final status = str('status');
    if (status != 'filed' && status != 'dismissed') {
      return AiLinkResponse.error(AiLinkCode.badRequest, 'status must be "filed" or "dismissed".');
    }
    _stewardWritable(binderPath);
    final bs = await _inboxBinderStates(binderPath);
    if (!bs.ok) return AiLinkResponse.error(AiLinkCode.busy, inboxBusyText);
    if (bs.state.entries[hash]?.filing?.by == 'user') return AiLinkResponse.error(AiLinkCode.busy, 'The user is filing this entry in Noted.');
    final data = await _inboxReadNow(binderPath);
    if (data.busy != null || !data.writable) return AiLinkResponse.error(AiLinkCode.busy, inboxBusyText);
    final item = data.items.where((i) => i.hash == hash).firstOrNull;
    if (item == null) return AiLinkResponse.error(AiLinkCode.noBox, 'That entry is no longer in the inbox.');
    final denied = check();
    if (denied != null) return AiLinkResponse.error(denied);
    final id = inboxEntryId(hash);
    if (status == 'dismissed') {
      await _inboxMarkHandled(binderPath, hash, item, filed: null, check: check);
      return AiLinkStewardDone({'entry': id});
    }
    final page = str('page_id');
    if (page == null) return AiLinkResponse.error(AiLinkCode.badRequest, 'Filing an entry needs page_id.');
    if (_loc[page] != binderPath) return AiLinkResponse.error(AiLinkCode.noBox, 'No such page, or this steward does not reach it.');
    final box = str('box_id');
    if (box != null) {
      // A box id is recorded only once that box is found on that page with the marker.
      final held = await _inboxBoxState(binderPath, page, hash, boxId: box);
      if (held == null) return busy;
      if (!held) {
        return AiLinkResponse.error(AiLinkCode.noBox, 'That box is not on the page, or does not hold the entry.');
      }
      _inboxCheck(check);
      await _inboxMarkHandled(binderPath, hash, item, filed: InboxTarget(page, box), check: check);
      return AiLinkStewardDone({'entry': id, 'box': box});
    }
    await _inboxFileLocked(binderPath, hash, page, by: 'steward', check: check, owner: (code: hit.code.id, stewardId: hit.boundId));
    return AiLinkStewardDone({'entry': id, 'box': inboxFileBoxId(hash, page)});
  }

  Future<void> _inboxMarkHandled(String binderPath, String hash, InboxItem item, {required InboxTarget? filed, AiLinkCode? Function()? check}) async {
    final c = item.count, r = item.removed;
    await _inboxStateWriteOrThrow(binderPath, check: check, (st) {
      final rec = st.entries[hash] ?? const InboxRecord(n: 0);
      return st.copyWith(
        entries: {
          ...st.entries,
          hash: rec.copyWith(
            // A reopened entry (its filed box is gone) is dismissed by an explicit Dismiss.
            status: filed != null || (rec.status == 'filed' && !item.boxGone) ? 'filed' : 'dismissed',
            at: _inboxNowIso(),
            n: _max(rec.n, r + c),
            filed: filed == null ? rec.filed : InboxTarget.mergeLists(rec.filed, [filed], firstWins: true),
          ),
        },
      );
    });
    await _inboxRefreshQuiet(binderPath);
  }

  // E steps 2 and 3: the box (made if absent, accepted only if it is a marked
  // note box), then the re-read of the saved page, then `filed`.
  Future<void> _inboxFinishFiling(
    String binderPath,
    String hash,
    InboxEntry entry,
    String pageId,
    String box,
    int c,
    int r, {
    bool steward = false,
    AiLinkCode? Function()? check,
    ({String code, String? stewardId})? owner,
  }) async {
    var refused = false;
    var restricted = false;
    var unreached = false;
    await _stewardPublishPage(binderPath, pageId, authorize: check, (p) {
      // The bytes being replaced are read: the authority is asked on them now
      // (the saved steward page can't be read once the replace set it aside).
      if (steward) _inboxCheck(check);
      final existing = p.node(box);
      if (existing != null) {
        // Accepted only as a note box carrying the marker; any other box
        // refuses and nothing is written.
        if (existing is BoxRecord && _noteHasMarked(p, hash, boxId: box)) return null;
        refused = true;
        return null;
      }
      // The restrictions of the page as its file holds it now, on every try
      // (a header synced in since the notebook last looked): the steward must
      // still reach it, and note boxes must be allowed there.
      final chain = [p.meta, ..._metaChain(p.id).skip(1)];
      if (steward && !stewardReaches(effectiveAiAccess(chain, binder: _aiBinderOf(p.id)).value)) {
        unreached = true;
        return null;
      }
      if (!effectiveBoxTypeAllowed('noted.note', chain, binder: _binderOf(p.id)).allowed) {
        restricted = true;
        return null;
      }
      final codec = modules.codecs.codecFor('noted.note');
      if (codec == null) {
        refused = true;
        return null;
      }
      var blocks = markdownToNoteBlocks(inboxBodyWithoutImages(entry.body));
      if (blocks.isEmpty) {
        blocks = [
          {'type': 'paragraph', 'data': {'delta': <Object?>[]}},
        ];
      }
      final first = blocks.first;
      final fd = first['data'] is Map ? Map<String, Object?>.from(first['data']! as Map) : <String, Object?>{};
      fd[stewardEntryAttribute] = inboxEntryId(hash);
      blocks[0] = {...first, 'data': fd};
      final Object? data;
      if (owner != null) {
        // A steward's filing is its own create (like create_box): the box is
        // the steward's, with its last-write hash taken over the document that
        // carries the marker (revision 10, R-9).
        final made = stewardNewNoteData('', code: owner.code, stewardId: owner.stewardId);
        final document = <String, Object?>{'type': 'page', 'children': blocks};
        final settings = settingsOfData(made);
        data = codec.decode(
          dataWithSettings(
            {...made, 'document': document},
            boxSettingsWith(settings, (s) {
              final st = s['steward'] is Map ? Map<String, Object?>.from(s['steward']! as Map) : <String, Object?>{};
              st['text'] = stewardDocumentHash(document);
              s['steward'] = st;
            }),
          ),
          1,
        );
      } else {
        data = codec.decode({'document': {'type': 'page', 'children': blocks}}, 1);
      }
      var bottom = 0.0;
      for (final b in p.nodes.whereType<BoxRecord>()) {
        if (b.bounds.bottom > bottom) bottom = b.bounds.bottom;
      }
      final stamp = now().millisecondsSinceEpoch;
      final seed = createBox(codec, Bounds(40, bottom + 24, 360, 200), device: deviceName, at: stamp);
      // The id and rev derive from (H, page) so a second device makes the same
      // box.
      var record = BoxRecord.create(
        id: box,
        typeId: seed.typeId,
        dataVersion: seed.dataVersion,
        bounds: seed.bounds,
        data: RawJson.encode(codec.encode(data)),
        snapshotText: codec.snapshotText(data),
        rev: inboxFileBoxId(hash, '$pageId:rev'),
        device: deviceName,
        at: stamp,
      );
      record = _stewardPlaced(p, const {}, record, noteMarkdown: entry.body, estimated: true);
      return p.insertNode(record);
    });
    if (unreached) throw const _StewardDenied(AiLinkCode.noBox);
    if (restricted) {
      if (!steward) await _inboxStateWriteOrThrow(binderPath, (st) => _withoutFiling(st, hash));
      throw const InboxRefused("That page doesn't allow note boxes.");
    }
    if (refused) {
      if (!steward) await _inboxStateWriteOrThrow(binderPath, (st) => _withoutFiling(st, hash));
      throw const InboxRefused('A box with this id already exists on this page.');
    }
    _inboxSeam('box-written');
    // Re-read the saved page (through the read gate): the box is there, it was
    // deleted meanwhile, or the page can't be read now (null: says nothing).
    final there = await _inboxBoxState(binderPath, pageId, hash, boxId: box);
    if (steward) {
      // No `filing` record: the entry stays unfiled unless this last write lands.
      if (there == null) throw const InboxRefused.busy();
      if (!there) throw const NotebookException("The box wasn't saved.");
      _inboxCheck(check);
    } else if (there == null) {
      return; // keeps `filing`: the resume finds the box on the next pass
    }
    await _inboxStateWriteOrThrow(binderPath, check: steward ? check : null, (st) {
      if (there != true) return _withoutFiling(st, hash);
      final rec = st.entries[hash] ?? const InboxRecord(n: 0);
      final targets = InboxTarget.mergeLists(rec.filed, [InboxTarget(pageId, box)], firstWins: true);
      return st.copyWith(
        entries: {
          ...st.entries,
          hash: rec.copyWith(
            status: 'filed',
            at: _inboxNowIso(),
            n: _max(rec.n, r + c),
            filed: targets,
            clearFiling: true,
          ),
        },
      );
    });
  }

  InboxState _withoutFiling(InboxState st, String hash) {
    final rec = st.entries[hash];
    if (rec == null) return st;
    if (rec.status == null && rec.n == 0 && rec.filed.isEmpty) {
      return st.copyWith(entries: {...st.entries}..remove(hash));
    }
    return st.copyWith(entries: {...st.entries, hash: rec.copyWith(clearFiling: true)});
  }

  int _max(int a, int b) => a > b ? a : b;

  // The resume: this device's, or any device's user filing found after recovery
  // replay; the derived id keeps it to one box.
  Future<void> _inboxResumeFilings(String binderPath) async {
    final bs = await _inboxBinderStates(binderPath);
    if (!bs.ok) return;
    for (final e in bs.state.entries.entries) {
      final f = e.value.filing;
      if (f == null || !f.byUser) continue;
      if (_loc[f.page] != binderPath) {
        // The page is gone from this binder: dropped, the entry unfiled.
        await _inboxStateWriteOrThrow(binderPath, (st) => _withoutFiling(st, e.key));
        continue;
      }
      if (_deleteHolds(f.page)) continue;
      final data = await _inboxReadNow(binderPath);
      final item = data.items.where((i) => i.hash == e.key).firstOrNull;
      if (item == null) continue;
      try {
        await _inboxFinishFiling(binderPath, e.key, item.entry, f.page, f.box, f.c ?? item.count, f.r ?? item.removed);
      } on NotebookException {
        // Waits for the next pass.
      }
    }
  }

  /// Dismiss: the entry [hash] is handled (F). One state write.
  Future<void> inboxDismiss(String binderPath, String hash) => _inboxSerial(binderPath, () async {
    _stewardWritable(binderPath);
    final data = await _inboxReadNow(binderPath);
    if (!data.writable) throw const NotebookException("The inbox can't be written now.");
    final item = _inboxItemOrThrow(data, hash);
    final c = item.count, r = item.removed;
    await _inboxStateWriteOrThrow(binderPath, (st) {
      final rec = st.entries[hash] ?? const InboxRecord(n: 0);
      return st.copyWith(
        entries: {
          ...st.entries,
          hash: rec.copyWith(status: rec.status == 'filed' && !item.boxGone ? 'filed' : 'dismissed', at: _inboxNowIso(), n: _max(rec.n, r + c)),
        },
      );
    });
    await _inboxRefreshQuiet(binderPath);
  });
}
