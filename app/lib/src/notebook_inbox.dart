// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'notebook.dart';

// The binder inbox in the app, part 1 (design 2026-12-17-01-t4-inbox-part1):
// the read for the Inbox page, Create Inbox.md, Use Inbox.md as the inbox,
// File to page… and Dismiss.
//
// `Inbox.md` is made once, by the user's Create, and changed only by [_inboxTidy]
// (design lane-binder-files-inbox): it merges the file's conflict copies at a
// quiet moment, removes a copy it has merged a day later, and removes an entry
// 30 days after the user handled it. The binder file's `inboxState` is written only on the user's
// click, through [_binderMemberUpdate] (0165); a filed entry's box goes through
// the page's normal publish, never an undo step. No `inboxState` record is the
// only copy of anything: losing one can only reopen an entry.

/// A header-only temp younger than this belongs to a Create that may still be
/// running (here or on another device sharing the folder): step 1 leaves it.
const Duration inboxLiveTempAge = Duration(minutes: 10);

/// The first and the longest wait before an inconclusive or unstamped inbox read
/// is tried again by a tick (doubling); a changed file or a user open reads at
/// once.
const Duration inboxRetryFirst = Duration(seconds: 30);
const Duration inboxRetryLongest = Duration(minutes: 5);

/// How long `Inbox.md` and its copies must have been unchanged before tidy uses
/// them, and how long a set-aside file is left to the call that may still own it.
const Duration inboxTidyQuiet = Duration(minutes: 2);

/// How long after merging a copy's bytes they may be merged again, so that two
/// devices whose records differ don't rewrite the file in turns.
const Duration inboxTidyRemerge = Duration(hours: 1);

/// How old `Inbox.md` must be, by its modified time, and how long this session
/// must have seen the same bytes in it, before a merged copy is removed.
const Duration inboxTidyCopyAge = Duration(hours: 24);
const Duration inboxTidyReread = Duration(minutes: 10);

/// The most entries one pass removes, and the most target pages it reads again
/// right before a delete.
const int inboxTidyRemovals = 20;
const int inboxTidyPages = 8;

/// How long after a publish its text is kept in memory, for a tool that read
/// the folder while `Inbox.md` was set aside and saves over it.
const Duration inboxTidyKeep = Duration(minutes: 10);

/// When tidy looks again with nothing to wait for.
const Duration inboxTidyIdle = Duration(hours: 1);

/// Test seams: the clock the retry schedule uses, and the count of reads.
DateTime Function() inboxNowForTest = DateTime.now;
int inboxReadCountForTest = 0;

/// Test seam: how many times the inbox listed a binder folder (every listing
/// goes through one helper), and a switch that makes each listing fail.
int inboxListCountForTest = 0;
bool inboxListFailsForTest = false;

/// Test seam: how many note-box data values the inbox decoded (a note box of a
/// type the page doesn't allow is never decoded, 0166).
int inboxDecodeCountForTest = 0;

/// What Dismiss and File say when the binder file's `inboxState` is from a
/// newer Noted.
const String inboxStateNewerText =
    'The inbox state is from a newer Noted. Update Noted.';

/// What Dismiss and File say when the `inboxState` member can't be used.
const String inboxStateUnreadableText =
    "The binder's inbox state can't be read, so Noted leaves it as it is.";

/// What a job says when its binder is gone or the notebook was disposed.
const String inboxUnavailableText = 'That binder is not available.';

/// What a refused page write says when the page's settings can't be read.
const String inboxSettingsUnreadableText =
    "The page's settings can't be read now. Try again.";

/// What the page says while `Inbox.md` is set aside (0131).
const String inboxPutBackText = 'Inbox.md is being put back.';

/// What the page says when File's box was not found again.
const String inboxBoxGoneText = 'The box is gone; nothing was filed.';

/// What File says when the page can't be read right after the box was written.
const String inboxFiledUnconfirmedText =
    'The box is on the page, but the page could not be read to confirm it. '
    'File it to the same page again when the page can be read.';

/// What File says when the save failed after it may have put the box on the page.
const String inboxFiledUnsureText =
    "The box may be on the page, but the save couldn't be confirmed. "
    'File it to the same page again when the page can be read.';

/// What "Use Inbox.md as the inbox" says when the file is no longer the one it
/// was offered for.
const String inboxAdoptStaleText =
    'Inbox.md has changed, so it was not set as the inbox. Look at it again.';

/// One open entry of the Inbox page, by hash.
final class InboxItem {
  const InboxItem({
    required this.hash,
    required this.entry,
    required this.count,
    required this.covered,
    required this.filed,
    required this.boxGone,
    this.reopened = false,
  });

  final String hash;
  final InboxEntry entry;

  /// Its occurrences in `Inbox.md`.
  final int count;

  /// The occurrences filed (box held) or dismissed: [inboxCovered].
  final int covered;

  /// Where it was filed, from the binder's records.
  final List<InboxTarget> filed;

  /// Every filed box it points at is gone: the entry shows open again ("Its
  /// filed box is gone") and keeps its targets.
  final bool boxGone;

  /// Every open occurrence was filed before and is open only because its box is
  /// gone: with a box still there, none would be.
  final bool reopened;

  /// The occurrences still open.
  int get openCount => count - covered;

  String get id => inboxEntryId(hash);
}

/// What the Inbox page shows for one binder.
final class InboxPageData {
  const InboxPageData({
    this.items = const [],
    this.filedTotal = 0,
    this.dismissedTotal = 0,
    this.notice,
    this.problems = const [],
    this.copyLines = const [],
    this.exists = false,
    this.headerless = false,
    this.newerFormat = false,
    this.refusal,
    this.busy,
    this.writable = false,
    this.canCreate = false,
    this.canAdopt = false,
    this.targetPages = const {},
    this.inconclusive = false,
  });

  /// The open entries, newest first.
  final List<InboxItem> items;

  /// The occurrences hidden as filed (box held) and as dismissed.
  final int filedTotal, dismissedTotal;

  /// Why the entries of `Inbox.md` aren't shown (no file, not downloaded, not a
  /// regular file, headerless, too large, not UTF-8), or null.
  final String? notice;

  /// Lines about files Noted keeps (a leftover temp with other bytes).
  final List<String> problems;

  /// Lines about the copies of `Inbox.md` in the folder (0279): what isn't
  /// merged yet, and what Noted leaves as it is.
  final List<String> copyLines;

  /// An `Inbox.md`, its stub or something by that name is in the folder.
  final bool exists;

  /// Some read was inconclusive (a lock, a busy or not downloaded file): this
  /// data is shown but never trusted as a cache hit.
  final bool inconclusive;

  /// Whether the next automatic read must read again whatever the stamps say.
  bool get retry => inconclusive || busy != null;

  /// Whether [other] shows what this shows (and retries as this does): a read
  /// that finds the same is not announced again.
  bool sameShownAs(InboxPageData other) =>
      _shownKey() == other._shownKey();

  String _shownKey() => jsonEncode([
    [
      for (final i in items)
        [
          i.hash,
          // What the card renders: the hash ignores trailing whitespace and
          // line-ending spelling; the rendering mode depends on the raw length.
          i.entry.plain,
          i.entry.validUtf8,
          i.entry.heading,
          i.entry.body.length,
          i.entry.body.hashCode,
          i.count,
          i.covered,
          i.boxGone,
          [for (final t in i.filed) t.toJson()],
        ],
    ],
    filedTotal,
    dismissedTotal,
    notice,
    problems,
    copyLines,
    exists,
    headerless,
    newerFormat,
    refusal,
    busy,
    writable,
    canCreate,
    canAdopt,
    inconclusive,
    targetPages.toList()..sort(),
  ]);

  /// It has no header and isn't adopted: the page offers "Use Inbox.md as the
  /// inbox".
  final bool headerless;

  /// `Inbox.md` or the state is from a newer Noted: File and Dismiss are off.
  final bool newerFormat;

  /// The binder file's `inboxState` can't take a write (newer, or not an
  /// object): File and Dismiss are off, and this says why.
  final String? refusal;

  /// Why nothing can be shown now ("The binder file can't be read now").
  final String? busy;

  /// File and Dismiss are on.
  final bool writable;

  /// "Create Inbox.md" is offered.
  final bool canCreate;

  /// "Use Inbox.md as the inbox" is offered.
  final bool canAdopt;

  /// The pages every record of the merged state points at (the signature).
  final Set<String> targetPages;

  /// The entries with an open occurrence.
  int get openCount => items.length;
}

// What tidy remembers of a binder in this session; losing it only makes waits
// start again.
final class _InboxTidy {
  bool running = false;

  // The inbox signature of the last pass, and when to look again whatever it says.
  String? signature;
  DateTime? nextAt;
  Duration? failure;

  // Since when each file has had its stamp.
  final Map<String, ({String stamp, DateTime at})> since = {};

  // Since when `Inbox.md` has held the same bytes, by their hash.
  ({String hash, DateTime at})? main;

  // When a copy's bytes were last merged, by their hash.
  final Map<String, DateTime> merged = {};

  // What `Inbox.md` held after the last publish (or before one that didn't land),
  // and when it was last put back from here.
  ({String id, Uint8List bytes, DateTime at})? kept;
  DateTime? putBack;
}

// [busy] is unjudged because the read was inconclusive (a lock, a busy or
// not downloaded file): the verdict must not be cached, the next tick asks again.
// [downloading] is the same for a target page whose file is not downloaded (0190):
// it is never read, and a download is asked for once per scan.
enum _BoxFound { present, unjudged, busy, downloading, absent }

extension NotebookInbox on Notebook {
  // Reading -------------------------------------------------------------------

  /// The Inbox page's data for binder [binderPath] as last read (null: not read
  /// yet).
  InboxPageData? inboxData(String binderPath) => _inboxData[binderPath];

  /// The count the sidebar shows beside "Inbox": the open entries of `Inbox.md`
  /// plus the steward inbox box's (0 when not read yet).
  int inboxCount(String binderPath) =>
      (_inboxData[binderPath]?.openCount ?? 0) +
      stewardBadgeOf(binderPath).count;

  /// Reads the binder's inbox now: `Inbox.md`, the binder file's state and the
  /// filed-box check. Read only. [onlyIfChanged]: nothing is read when the files
  /// it depends on are as at the last read.
  Future<InboxPageData> refreshInbox(
    String binderPath, {
    bool onlyIfChanged = false,
  }) async {
    try {
      return await _inboxSerial(binderPath, (id) async {
        final before = _inboxData[binderPath];
        final seen = _inboxSignature(
          binderPath,
          before?.targetPages ?? const {},
        );
        final now = inboxNowForTest();
        final unstamped = seen.contains('=unstamped');
        if (onlyIfChanged &&
            before != null &&
            seen == _inboxSeen[binderPath]) {
          // Nothing changed. A read that was inconclusive (or can't be judged
          // by stamps) is tried again only on its schedule.
          final wait = _inboxRetry[binderPath];
          if (!before.retry && !unstamped) return before;
          if (wait != null && now.isBefore(wait.at)) return before;
        }
        final changed = seen != _inboxSeen[binderPath];
        final data = await _inboxReadNow(binderPath);
        final same = before != null && before.sameShownAs(data);
        if (_inboxBinderId(binderPath) == id && !_disposed) {
          if (data.retry || unstamped) {
            final last = _inboxRetry[binderPath]?.delay;
            final delay = (onlyIfChanged && !changed && last != null)
                ? (last * 2 > inboxRetryLongest ? inboxRetryLongest : last * 2)
                : inboxRetryFirst;
            _inboxRetry[binderPath] = (at: now.add(delay), delay: delay);
          } else {
            _inboxRetry.remove(binderPath);
          }
          if (!same) _inboxData[binderPath] = data;
          _inboxSeen[binderPath] = seen;
          if (!same) notifyListeners();
        }
        return same ? before : data;
      });
    } on NotebookException catch (e) {
      return InboxPageData(busy: e.message);
    }
  }

  /// A binder was removed from the list, or its folder renamed or moved: what
  /// was read for the old path goes, and a job still queued under it ends at its
  /// re-resolve step.
  void _inboxForget(String path) {
    _inboxData.remove(path);
    _inboxSeen.remove(path);
    _inboxRetry.remove(path);
    _inboxQueue.remove(path);
    _inboxTidies.remove(path);
    // The steward's reading of that path goes too, so a binder added at the same
    // path never shows (or counts) the old one's entries.
    _stewardViews.remove(path);
    _stewardBadges.remove(path);
    _stewardSkipped.remove(path);
    _stewardRefreshTimers.remove(path)?.cancel();
    _stewardRefreshTimers.remove('defer:$path')?.cancel();
  }

  static String _inboxStamp(String path) {
    final s = fileStamp(path);
    if (s != null) return '${s.size}:${s.modifiedNs}:${s.fileId}';
    // No stamp (a file system that gives no file id, a missing file): size and
    // modified time stand in for it; a file that can't even be stat'ed is
    // "unstamped" (only a read can say, on the retry schedule).
    try {
      final st = File(path).statSync();
      if (st.type == FileSystemEntityType.notFound) return '-';
      return 'stat:${st.size}:${st.modified.microsecondsSinceEpoch}';
    } on FileSystemException {
      return '=unstamped';
    }
  }

  // What the page data depends on, by file stamps (no reads): `Inbox.md`, its
  // stub, the binder file and its copies, and the pages of every target of every
  // record in the merged state.
  String _inboxSignature(String binderPath, Set<String> targetPages) {
    final parts = <String>[];
    const stamp = _inboxStamp;
    try {
      // One listing, used for the names and for the copy index below.
      final files = _inboxFolderFiles(binderPath);
      final names = <String>{
        inboxFileName,
        stubNameOf(inboxFileName),
        binderFileName,
        for (final e in files)
          if (e is File) ...[
            if (isStewardCopyName(e.path.split(RegExp(r'[\\/]')).last))
              e.path.split(RegExp(r'[\\/]')).last,
            if (_inboxLeftoverName.hasMatch(
              e.path.split(RegExp(r'[\\/]')).last,
            ))
              e.path.split(RegExp(r'[\\/]')).last,
            if (_inboxAsideTarget(e.path.split(RegExp(r'[\\/]')).last) != null)
              e.path.split(RegExp(r'[\\/]')).last,
          ],
        for (final n in _inboxCopyNames(files)) ...[n, stubNameOf(n)],
      }.toList()..sort();
      for (final n in names) {
        parts.add('$n=${stamp(_inboxPath(binderPath, n))}');
      }
      // Whether note boxes can be decoded at all: a held entry is read again when
      // the module is switched back on.
      parts.add('note=${modules.codecs.isEnabled('noted.note')}');
      final main = _inboxPath(binderPath);
      parts.add('dl=${isDataless(main) || hasStub(main)}');
      final store = _storeOf(binderPath);
      // The target pages and their ancestors: a restriction on an ancestor
      // decides whether a filed box can be judged.
      final pages = <String>{...targetPages};
      for (final p in targetPages) {
        final tree = treeOfPage(p);
        var up = tree.parentIdOf(p);
        while (up != null && pages.add(up)) {
          up = tree.parentIdOf(up);
        }
      }
      for (final p in pages.toList()..sort()) {
        parts.add('page $p=${stamp(store.pathFor(p))}');
      }
      // A target's registration and download state: a page that finishes
      // downloading or is registered later is read again (0190).
      for (final p in targetPages.toList()..sort()) {
        final safe = RegExp(r'^[0-9a-f]{16}$').hasMatch(p);
        final path = safe ? store.pathFor(p) : null;
        final dl = path != null && (isDataless(path) || hasStub(path));
        parts.add('target $p=reg:${_loc[p] == binderPath}|dl:$dl');
      }
      // The copy-shaped files of the targets (0215): their stamps and download
      // state, so a copy that arrives or finishes downloading is read.
      final ids = {
        for (final p in targetPages)
          if (RegExp(r'^[0-9a-f]{16}$').hasMatch(p)) p,
      };
      if (ids.isNotEmpty) {
        final copies = _inboxCopiesIn(binderPath, files, ids);
        for (final p in ids.toList()..sort()) {
          // The literal `<id>.canvas`, whatever the store remembers for the id
          // (a stale path to a vanished copy hides it): its stamp, its stub's and
          // its download state.
          final literal = _inboxPath(binderPath, '$p.canvas');
          parts.add(
            'literal $p=${stamp(literal)}|${stamp(_inboxPath(binderPath, stubNameOf('$p.canvas')))}|dl:${isDataless(literal) || hasStub(literal)}',
          );
          for (final c in (copies[p] ?? const <String>{}).toList()..sort()) {
            final name = c.split(RegExp(r'[\\/]')).last;
            parts.add(
              'copy $name=${stamp(c)}|${stamp(_inboxPath(binderPath, stubNameOf(name)))}|dl:${isDataless(c) || hasStub(c)}',
            );
          }
        }
      }
    } on FileSystemException {
      parts.add('gone');
    }
    return parts.join('|');
  }

  static final RegExp _inboxLeftoverName = RegExp(
    r'^Inbox\.md\.[0-9a-f]{16}\.noted-tmp$',
  );

  // The `Inbox.md` or copy of it that the set-aside file [name] goes back to
  // (0131), or null. Only a file tidy may have moved: never one of a name it
  // leaves alone.
  static String? _inboxAsideTarget(String name) {
    for (final suffix in const [asideSuffix, verifiedSuffix]) {
      if (!name.endsWith(suffix)) continue;
      final body = name.substring(0, name.length - suffix.length);
      final dot = body.lastIndexOf('.');
      if (dot <= 0) return null;
      final target = body.substring(0, dot);
      return _inboxAsideName(target) ? target : null;
    }
    return null;
  }

  static bool _inboxAsideName(String target) =>
      target == inboxFileName ||
      inboxCopyKindOf(target) == InboxCopyKind.explicit;

  // The copies of `Inbox.md` among [files] by name, a stub counting as its file.
  static List<String> _inboxCopyNames(Iterable<FileSystemEntity> files) => <String>{
    for (final e in files)
      if (_inboxRealName(e) case final n when inboxCopyKindOf(n) != null) n,
  }.toList()..sort();

  static String _inboxRealName(FileSystemEntity e) {
    final name = e.path.split(RegExp(r'[\\/]')).last;
    return stubTargetName(name) ?? name;
  }

  // The id of the binder listed at [binderPath], or null.
  String? _inboxBinderId(String binderPath) =>
      _binderIds[Notebook._key(binderPath)] ??
      _binders[binderPath]?.saved?.id ??
      _binders[binderPath]?.binder?.id;

  // One inbox job of a binder at a time. Every job re-resolves its binder at its
  // start (B3): if [binderPath] no longer lists the binder it was queued for (it
  // was removed, or its folder was renamed or moved), the job ends with "That
  // binder is not available." and writes nothing.
  Future<T> _inboxSerial<T>(
    String binderPath,
    Future<T> Function(String binderId) job,
  ) {
    final id = _inboxBinderId(binderPath);
    final prev = _inboxQueue[binderPath] ?? Future<void>.value();
    final run = prev.then((_) {
      final now = _inboxBinderId(binderPath);
      if (_disposed ||
          id == null ||
          now != id ||
          _binders[binderPath] == null ||
          _removedBinders.contains(id)) {
        throw const NotebookException('That binder is not available.');
      }
      return holdingFolderNames(() => job(id)); // no folder is renamed between its steps
    });
    _inboxQueue[binderPath] = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  // Before each write of a job: a notebook that was disposed writes nothing more.
  void _inboxAlive() {
    if (_disposed) throw const NotebookException('That binder is not available.');
  }

  String _inboxPath(String binderPath, [String name = inboxFileName]) =>
      '$binderPath${Platform.pathSeparator}$name';

  // The binder file and its same-id copies (display only: writes go to the main
  // file).
  // [inconclusive]: a copy could not be read now (not downloaded, locked): the
  // merged state is shown but not trusted as a verdict, and is read again.
  // [mixed]: a copy of the binder file has another id or can't be read, so a file
  // in the folder may be another binder's.
  Future<
    ({InboxState state, Binder? main, bool ok, bool inconclusive, bool mixed})
  >
  _inboxBinderStates(
    String binderPath, {
    List<FileSystemEntity>? files,
  }) async {
    var inconclusive = false, mixed = false;
    final id =
        _binderIds[Notebook._key(binderPath)] ??
        _binders[binderPath]?.saved?.id;
    final states = <InboxState>[];
    Binder? main;
    final names = <String>[];
    try {
      for (final e in files ?? _inboxFolderFiles(binderPath)) {
        if (e is File) names.add(e.path.split(RegExp(r'[\\/]')).last);
      }
    } on FileSystemException {
      return (
        state: InboxState.empty,
        main: null,
        ok: false,
        inconclusive: true,
        mixed: true,
      );
    }
    names.sort();
    final first = [
      binderFileName,
      for (final n in names)
        if (n != binderFileName && isStewardCopyName(n)) n,
    ];
    for (final n in first) {
      final r = await _read(_inboxPath(binderPath, n));
      if (r is! StoredBytes) {
        // A copy that vanished since the listing says nothing; one that can't be
        // read now (not downloaded, locked) may hold a record: not a verdict.
        if (r is! StoredMissing) inconclusive = mixed = true;
        continue;
      }
      try {
        final b = Binder.parse(r.text);
        if (id != null && b.id != id) {
          mixed = true;
          continue;
        }
        states.add(b.inboxState);
        if (n == binderFileName) main = b;
      } on Object {
        // Unreadable: no state from it.
        mixed = true;
      }
    }
    return (
      state: InboxState.union(states),
      main: main,
      ok: main != null,
      inconclusive: inconclusive,
      mixed: mixed,
    );
  }

  // The text a write to this binder file's `inboxState` is refused with, or null.
  String? _inboxStateRefusal(Binder b) {
    if (b.inboxStateUnreadable) return inboxStateUnreadableText;
    if (b.inboxState.newerFormat) return inboxStateNewerText;
    return null;
  }

  // The marked note box of [hash] in [n]: a readable note box carrying the entry's
  // marker. Anything else (another type, encrypted, unreadable) isn't.
  bool _inboxMarked(BoxRecord n, String hash) {
    if (n.typeId != 'noted.note' || n.dataVersion != 1 || isEncryptedBox(n)) {
      return false;
    }
    try {
      inboxDecodeCountForTest++;
      final d = n.data?.decode();
      return d is Map &&
          noteDocumentHasEntry(d['document'], inboxEntryId(hash));
    } on Object {
      return false;
    }
  }

  // The restrictions of page [p] (the bytes being replaced, or just read) from
  // fresh reads, never `_metaChain` or the cached binder (B2): each ancestor's
  // header from a fresh read of its page file, following the parent each freshly
  // read file records (0025), and the binder's settings from a fresh read of the
  // binder file. [refusal] is the text to refuse with.
  ({List<PageMeta> chain, Binder? binder, String? refusal}) _inboxFreshChain(
    String binderPath,
    NotedPage p,
  ) {
    const noChain = <PageMeta>[];
    ({List<PageMeta> chain, Binder? binder, String? refusal}) refuse(
      String why,
    ) => (chain: noChain, binder: null, refusal: why);
    final unreadable = refuse(inboxSettingsUnreadableText);
    final outside = refuse("That page isn't in this binder.");
    final store = _storeOf(binderPath);
    final chain = <PageMeta>[p.meta];
    final seen = <String>{p.id};
    var parent = p.meta.parentId;
    while (parent != null) {
      if (!seen.add(parent) || _loc[parent] != binderPath) return outside;
      final r = _readSync(store.pathFor(parent));
      if (r is StoredMissing) return outside;
      if (r is! StoredBytes) return unreadable;
      try {
        final page = readPage(r.pageText);
        if (page.id != parent) return unreadable;
        chain.add(page.meta);
        parent = page.meta.parentId;
      } on Object {
        return unreadable;
      }
    }
    final f = _readSync(_inboxPath(binderPath, binderFileName));
    if (f is! StoredBytes) return unreadable;
    try {
      final b = Binder.parse(f.text);
      if (b.id != _inboxBinderId(binderPath)) return unreadable;
      return (chain: chain, binder: b, refusal: null);
    } on Object {
      return unreadable;
    }
  }

  // A target page that is not registered at this binder (0190), or is registered
  // here but its file is missing (sync may have renamed it to a copy). Its file is
  // never read while it is not downloaded: a download is asked for (once per
  // scan, by [asked]) and the box is "downloading", not gone. A downloaded page
  // that is merely not registered yet is busy (asked again when it is); a page
  // registered elsewhere, deleted or not a page is absent. Only a page file's
  // structure is read, with no side effects: its boxes are never decoded.
  //
  // [copies] is the scan's one index of the copy-shaped files (see
  // [_inboxCopies]); [verdicts] holds this scan's verdict for each page, so
  // entries filed onto one page are judged once.
  Future<_BoxFound> _inboxUnregisteredTarget(
    String binderPath,
    String pageId,
    Set<String>? scanAsks, {
    Map<String, Set<String>>? copies,
    Map<String, _BoxFound>? verdicts,
  }) async {
    final cached = verdicts?[pageId];
    if (cached != null) return cached;
    final v = await _inboxUnregisteredVerdict(binderPath, pageId, scanAsks, copies);
    verdicts?[pageId] = v;
    return v;
  }

  static String _foldPath(String s) {
    final n = s.replaceAll('\\', '/');
    return Platform.isWindows ? n.toLowerCase() : n;
  }

  Future<_BoxFound> _inboxUnregisteredVerdict(
    String binderPath,
    String pageId,
    Set<String>? scanAsks,
    Map<String, Set<String>>? index,
  ) async {
    if (!RegExp(r'^[0-9a-f]{16}$').hasMatch(pageId)) return _BoxFound.absent;
    final PageStore store;
    final String path;
    try {
      store = _storeOf(binderPath);
      path = store.pathFor(pageId);
    } on NotebookException {
      return _BoxFound.busy;
    }
    // The literal `<id>.canvas` is looked at whatever the store remembers for the
    // id: a path to a copy that has vanished must not hide the original's stub.
    final literal = _inboxPath(binderPath, '$pageId.canvas');
    final stale = _foldPath(literal) != _foldPath(path);
    var coming = false;
    for (final p in [path, if (stale) literal]) {
      if (isDataless(p) || hasStub(p)) {
        coming = true;
        if (scanAsks == null || scanAsks.add(p)) askSafely(p, askDownload);
      }
    }
    if (coming) return _BoxFound.downloading;
    final at = _loc[pageId];
    if (at != null && at != binderPath) return _BoxFound.absent;
    final canonical = await _inboxCanonicalTarget(store, pageId, path, scanAsks);
    if (canonical != _BoxFound.absent) return canonical;
    return _inboxCopiesVerdict(binderPath, pageId, scanAsks, index);
  }

  // Absent under its own name: the copy-shaped files of page [pageId] count as
  // the page's (0215). One that is not downloaded is asked for and never read
  // (0190); one that can't be verified holds the entry (0124); a readable page
  // with another id is ignored. With [hash], the page's own file is there without
  // that entry's box: a readable copy then counts only if it may hold the box.
  Future<_BoxFound> _inboxCopiesVerdict(
    String binderPath,
    String pageId,
    Set<String>? scanAsks,
    Map<String, Set<String>>? index, {
    String? hash,
  }) async {
    if (!RegExp(r'^[0-9a-f]{16}$').hasMatch(pageId)) return _BoxFound.absent;
    final literal = _inboxPath(binderPath, '$pageId.canvas');
    final List<String> copies;
    try {
      final own = _foldPath(_storeOf(binderPath).pathFor(pageId));
      final found = (index ?? _inboxCopies(binderPath, {pageId}))[pageId] ?? const <String>{};
      copies = [
        if (_foldPath(literal) != own) literal,
        for (final c in found.toList()..sort())
          if (_foldPath(c) != own) c,
      ];
    } on NotebookException {
      return _BoxFound.busy;
    } on FileSystemException {
      return _BoxFound.busy;
    }
    var unavailable = false;
    for (final c in copies) {
      if (isDataless(c) || hasStub(c)) {
        unavailable = true;
        if (scanAsks == null || scanAsks.add(c)) askSafely(c, askDownload);
      }
    }
    if (unavailable) return _BoxFound.downloading;
    for (final c in copies) {
      try {
        // Read without asking: the request goes through [scanAsks], once.
        final r = await _stewardPageRead(() => readStored(c));
        if (r is StoredMissing) continue;
        if (r is StoredNotDownloaded) {
          if (scanAsks == null || scanAsks.add(c)) askSafely(c, askDownload);
          return _BoxFound.downloading;
        }
        if (r is! StoredBytes) return _BoxFound.busy;
        final page = readPage(r.pageText);
        if (page.id != pageId) continue;
        if (hash != null &&
            _inboxPageHolds(binderPath, page, hash) == _BoxFound.absent) {
          continue;
        }
        return _BoxFound.busy;
      } on NotebookException {
        return _BoxFound.busy;
      } on Object {
        return _BoxFound.busy;
      }
    }
    return _BoxFound.absent;
  }

  // The real paths of the copy-shaped files (0215) of the pages [ids] in the
  // binder folder, by page id: `<id>-<anything>.canvas` shapes the sync clients
  // make, a stub counting as its file. One listing, no links followed. Throws the
  // listing's [FileSystemException].
  Map<String, Set<String>> _inboxCopies(String binderPath, Set<String> ids) =>
      _inboxCopiesIn(binderPath, _inboxFolderFiles(binderPath), ids);

  // The binder folder's entries: one nonrecursive listing, no links followed.
  List<FileSystemEntity> _inboxFolderFiles(String binderPath) {
    inboxListCountForTest++;
    if (inboxListFailsForTest) {
      throw FileSystemException('listing failed', binderPath);
    }
    return Directory(binderPath).listSync(followLinks: false);
  }

  // [_inboxCopies] over a listing already made.
  Map<String, Set<String>> _inboxCopiesIn(
    String binderPath,
    Iterable<FileSystemEntity> files,
    Set<String> ids,
  ) {
    final out = <String, Set<String>>{};
    String fold(String s) => Platform.isWindows ? s.toLowerCase() : s;
    final want = {for (final id in ids) fold('$id.canvas'): id};
    for (final e in files) {
      if (e is! File) continue;
      final name = e.path.split(RegExp(r'[\\/]')).last;
      final real = stubTargetName(name) ?? name;
      for (final cand in conflictCopyOriginalNames(real)) {
        final id = want[fold(cand)];
        if (id != null) {
          (out[id] ??= <String>{}).add(_inboxPath(binderPath, real));
          break;
        }
      }
    }
    return out;
  }

  // The target's own file, as [_inboxUnregisteredTarget] judged it before the
  // copies were looked at.
  Future<_BoxFound> _inboxCanonicalTarget(
    PageStore store,
    String pageId,
    String path,
    Set<String>? scanAsks,
  ) async {
    try {
      await _stewardPageRead(() => store.load(pageId));
      return _BoxFound.busy;
    } on StorageBusy catch (e) {
      if (e.reason == StorageBusyReason.dataless) {
        if (scanAsks == null || scanAsks.add(path)) askSafely(path, askDownload);
        return _BoxFound.downloading;
      }
      return _BoxFound.busy;
    } on NotebookException {
      return _BoxFound.busy;
    } on FileSystemException catch (e) {
      if (e is PathNotFoundException) return _BoxFound.absent;
      return isSharingViolation(e) ? _BoxFound.busy : _BoxFound.absent;
    } on Object {
      return _BoxFound.absent;
    }
  }

  // The filed box of [hash] on page [pageId] of this binder, read from the saved
  // page through the steward read gate (the filed-box check). Present: a marked
  // note box is there. Unjudged: the page is busy or not downloaded, or the box
  // at the derived id is in a type now disallowed or switched off, encrypted or
  // undecodable: held, and said nothing about. Absent: the page was deleted or
  // moved out of the binder, or no copy of it may hold the box and its file is
  // unreadable or malformed, or reads without any box at the derived id and
  // without a marked note box.
  Future<_BoxFound> _inboxBoxState(
    String binderPath,
    String pageId,
    String hash, {
    Set<String>? scanAsks,
    Map<String, Set<String>>? copies,
    Map<String, _BoxFound>? verdicts,
  }) async {
    if (_loc[pageId] != binderPath) {
      return _inboxUnregisteredTarget(
        binderPath,
        pageId,
        scanAsks,
        copies: copies,
        verdicts: verdicts,
      );
    }
    // The page has no box of the entry, or can't be read as a page: sync may have
    // put another version at its name and its own under a copy's.
    Future<_BoxFound> without() =>
        _inboxCopiesVerdict(binderPath, pageId, scanAsks, copies, hash: hash);
    final store = _storeOf(binderPath);
    final NotedPage page;
    try {
      page = await _stewardPageRead(() => _loadPage(store, pageId));
    } on StorageBusy {
      askSafely(store.pathFor(pageId), askDownload);
      return _BoxFound.busy;
    } on NotebookException {
      return _BoxFound.busy;
    } on PathNotFoundException {
      // Its file is not where it was: absent only when no copy stands for it.
      return _inboxUnregisteredTarget(
        binderPath,
        pageId,
        scanAsks,
        copies: copies,
        verdicts: verdicts,
      );
    } on FileSystemException catch (e) {
      // Locked by another process: the file may be fine, so nothing is judged
      // from it. Any other failure (access denied, an I/O error) is an
      // unreadable file: absent, unless a copy has the box.
      return isSharingViolation(e) ? _BoxFound.busy : without();
    } on Object {
      return without();
    }
    final held = _inboxPageHolds(binderPath, page, hash);
    return held == _BoxFound.absent ? without() : held;
  }

  // Whether [page], as just read, holds the filed box of [hash] (see
  // [_inboxBoxState]).
  _BoxFound _inboxPageHolds(String binderPath, NotedPage page, String hash) {
    final at = page.node(inboxFileBoxId(hash, page.id));
    if (at is BoxRecord && isEncryptedBox(at)) return _BoxFound.unjudged;
    // A note box is decoded only where the page allows its type and the module
    // is on (0166): asked once, at the first note box, from fresh reads. Not
    // allowed: held and said nothing about. The restrictions couldn't be read
    // now: held, and asked again.
    _BoxFound? held;
    var asked = false;
    _BoxFound? cannotDecode() {
      if (!asked) {
        asked = true;
        final fresh = _inboxFreshChain(binderPath, page);
        if (fresh.refusal == inboxSettingsUnreadableText) {
          // Could not be read now: asked again. The other refusals (a parent
          // loop, a parent in another binder or missing) are permanent until a
          // file changes: held, and read again when one does.
          held = _BoxFound.busy;
        } else if (fresh.refusal != null) {
          held = _BoxFound.unjudged;
        } else if (!effectiveBoxTypeAllowed(
              'noted.note',
              fresh.chain,
              binder: fresh.binder,
            ).allowed ||
            modules.codecs.codecFor('noted.note') == null) {
          held = _BoxFound.unjudged;
        }
      }
      return held;
    }

    if (at is BoxRecord && at.typeId == 'noted.note') {
      final why = cannotDecode();
      if (why != null) return why;
      try {
        if (at.dataVersion != 1) return _BoxFound.unjudged;
        inboxDecodeCountForTest++;
        if (at.data?.decode() is! Map) {
          return _BoxFound.unjudged;
        }
      } on Object {
        return _BoxFound.unjudged;
      }
    }
    for (final n in page.nodes) {
      if (n is! BoxRecord ||
          n.typeId != 'noted.note' ||
          n.dataVersion != 1 ||
          isEncryptedBox(n)) {
        continue;
      }
      final why = cannotDecode();
      if (why != null) return why;
      if (_inboxMarked(n, hash)) return _BoxFound.present;
    }
    return _BoxFound.absent;
  }

  Future<InboxPageData> _inboxReadNow(String binderPath) async {
    inboxReadCountForTest++;
    final s = _binders[binderPath];
    if (s == null || !s.available) {
      return const InboxPageData(busy: 'That binder is not available.');
    }
    final locked = _isLocked(binderPath);
    final pullOnly = _pullOnly(binderPath);
    // The scan's one listing: the binder states, the leftovers and the copy index
    // all read it. One that fails holds the whole read as busy, to be retried.
    final List<FileSystemEntity> files;
    try {
      files = _inboxFolderFiles(binderPath);
    } on FileSystemException {
      return const InboxPageData(busy: "The binder file can't be read now");
    }
    final bs = await _inboxBinderStates(binderPath, files: files);
    if (!bs.ok) {
      return const InboxPageData(busy: "The binder file can't be read now");
    }
    final state = bs.state;
    final refusal =
        _inboxStateRefusal(bs.main!) ??
        (state.newerFormat ? inboxStateNewerText : null);
    final targets = {
      for (final r in state.entries.values)
        for (final t in r.filed) t.page,
    };
    final problems = <String>[...await _inboxLeftoverProblems(binderPath, files)];
    var inconclusive = bs.inconclusive;

    // `Inbox.md`, read only as a regular file (nothing follows a symlink), and
    // downloaded first when it isn't here.
    final path = _inboxPath(binderPath);
    String? notice;
    var exists = false,
        headerless = false,
        newerFile = false,
        canCreate = false;
    InboxFile? file;
    Uint8List? fileBytes;
    if (isDataless(path) || hasStub(path)) {
      askSafely(path, askDownload);
      exists = true;
      notice = 'Inbox.md is still downloading';
      inconclusive = true;
    } else {
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        if (_inboxSetAside(files)) {
          exists = true;
          notice = inboxPutBackText;
        } else if (pullOnly) {
          notice = "Inbox.md isn't synced to this device yet.";
        } else {
          notice = 'This binder has no Inbox.md.';
          canCreate = !locked;
        }
      } else if (type != FileSystemEntityType.file) {
        exists = true;
        notice = "Inbox.md isn't a regular file, so Noted doesn't read it.";
      } else {
        exists = true;
        var big = -1;
        try {
          if (File(path).lengthSync() > inboxFileMaxBytes) {
            big = (File(path).lengthSync() / (1024 * 1024)).ceil();
          }
        } on FileSystemException {
          // Read below.
        }
        if (big >= 0) {
          notice = inboxTooLargeText(big);
        } else {
          final r = await _read(path);
          if (r is StoredBytes) {
            fileBytes = r.bytes;
            file = InboxFile.parse(r.bytes, adopted: state.adopted);
            if (file.problem == InboxFileProblem.notIdentified) {
              headerless = true;
              notice = "Inbox.md isn't a Noted inbox: it has no header line.";
              file = null;
            } else if (file.problemText != null) {
              notice = file.problemText;
              file = null;
            } else if (file.newerVersion) {
              newerFile = true;
            }
          } else if (r is StoredNotDownloaded) {
            notice = 'Inbox.md is still downloading';
            inconclusive = true;
          } else if (r is StoredMissing) {
            exists = false;
            notice = pullOnly
                ? "Inbox.md isn't synced to this device yet."
                : 'This binder has no Inbox.md.';
            canCreate = !pullOnly && !locked;
          } else {
            notice = "Inbox.md can't be read now.";
            inconclusive = true;
          }
        }
      }
    }

    final items = <InboxItem>[];
    // The download asks of this scan: one per target page.
    final askedDownloads = <String>{};
    // One copy index and one verdict per page looked for by its copies for the
    // whole scan.
    final verdicts = <String, _BoxFound>{};
    Map<String, Set<String>>? copies;
    var filedTotal = 0, dismissedTotal = 0;
    if (file != null) {
      // Registered targets too: whether their files are there is known only when
      // they are read.
      final ids = {
        for (final p in targets)
          if (RegExp(r'^[0-9a-f]{16}$').hasMatch(p)) p,
      };
      if (ids.isNotEmpty) copies = _inboxCopiesIn(binderPath, files, ids);
      final first = <String, InboxEntry>{};
      for (final e in file.entries) {
        first.putIfAbsent(e.hash, () => e);
      }
      final counts = file.counts;
      for (final e in first.entries) {
        final h = e.key;
        final count = counts[h]!;
        final rec = state.record(h);
        var held = false;
        var gone = false;
        if (rec != null &&
            rec.filedN > rec.dismissedN &&
            count > rec.dismissedN) {
          // Held when any target is (a box that can't be judged now is held);
          // gone when every target is absent.
          for (final t in rec.filed) {
            final st = await _inboxBoxState(
              binderPath,
              t.page,
              h,
              scanAsks: askedDownloads,
              copies: copies,
              verdicts: verdicts,
            );
            if (st == _BoxFound.busy || st == _BoxFound.downloading) {
              inconclusive = true;
            }
            if (st == _BoxFound.downloading) {
              const line = 'A filed page is still downloading';
              if (!problems.contains(line)) problems.add(line);
            }
            if (st != _BoxFound.absent) {
              held = true;
              break;
            }
          }
          gone = !held && rec.filed.isNotEmpty;
        }
        final covered = inboxCovered(rec, count, held);
        final dismissed = rec == null
            ? 0
            : (rec.dismissedN > count ? count : rec.dismissedN);
        dismissedTotal += dismissed;
        filedTotal += covered > dismissed ? covered - dismissed : 0;
        if (count - covered > 0) {
          items.add(
            InboxItem(
              hash: h,
              entry: e.value,
              count: count,
              covered: covered,
              filed: rec?.filed ?? const [],
              boxGone: gone,
              reopened: gone && inboxCovered(rec, count, true) == count,
            ),
          );
        }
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
    }
    final copyNotes = _inboxCopyLines(
      binderPath,
      files,
      main: file,
      mainBytes: file == null ? null : fileBytes,
      state: bs.main!.inboxState,
      mixed: bs.mixed,
    );
    if (copyNotes.retry) inconclusive = true;
    final identified = file != null;
    return InboxPageData(
      items: items,
      filedTotal: filedTotal,
      dismissedTotal: dismissedTotal,
      notice: notice,
      problems: problems,
      copyLines: copyNotes.lines,
      exists: exists,
      headerless: headerless,
      newerFormat: newerFile || state.newerFormat,
      refusal: refusal,
      writable: !locked && identified && !newerFile && refusal == null,
      canCreate: canCreate && refusal == null,
      canAdopt: headerless && !locked && refusal == null,
      targetPages: targets,
      inconclusive: inconclusive,
    );
  }

  // Whether an aside of `Inbox.md` waits to be put back.
  bool _inboxSetAside(Iterable<FileSystemEntity> files) => files.any(
    (e) =>
        e is File &&
        _inboxAsideTarget(e.path.split(RegExp(r'[\\/]')).last) == inboxFileName,
  );

  // Reads the copy [name] of `Inbox.md` in one synchronous step. [line]: why it
  // can't be read as a file at all. [retry]: that may be otherwise soon.
  ({Uint8List? bytes, InboxFile? file, String? line, bool retry})
  _inboxCopyRead(String binderPath, String name) {
    ({Uint8List? bytes, InboxFile? file, String? line, bool retry}) no(
      String? line, {
      bool retry = false,
    }) => (bytes: null, file: null, line: line, retry: retry);
    final path = _inboxPath(binderPath, name);
    if (isDataless(path) || hasStub(path)) {
      askSafely(path, askDownload);
      return no('$name is still downloading', retry: true);
    }
    try {
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) return no(null, retry: true);
      if (type != FileSystemEntityType.file) {
        return no("$name isn't a regular file, so Noted doesn't read it.");
      }
      final length = File(path).lengthSync();
      if (length > inboxFileMaxBytes) {
        return no(
          '$name is too large to merge (${(length / (1024 * 1024)).ceil()} MB), so Noted leaves it as it is.',
        );
      }
    } on FileSystemException {
      return no("$name can't be read now.", retry: true);
    }
    final r = _readSync(path);
    if (r is StoredNotDownloaded) {
      return no('$name is still downloading', retry: true);
    }
    if (r is! StoredBytes) {
      return no(
        r is StoredMissing ? null : "$name can't be read now.",
        retry: true,
      );
    }
    return (
      bytes: r.bytes,
      file: InboxFile.parse(r.bytes),
      line: null,
      retry: false,
    );
  }

  // Entries of a copy, handled as long ago as a due entry, that aren't added to
  // `Inbox.md`: all but those whose filed box is known to be gone. Withheld is
  // no proof: a delete asks [_inboxDueNow].
  Set<String> _inboxWithheld(
    String binderPath,
    InboxFile copy,
    InboxState state,
    Map<String, _TargetPage> pages, {
    int limit = inboxTidyPages,
  }) => inboxDue(
    destroyed: copy,
    state: state,
    now: now(),
    filedBoxAt: (h, r) {
      final box = _inboxFiledBox(binderPath, h, r, pages, limit: limit);
      return box.known && box.at == null ? null : inboxHandledTime(r.filedAt);
    },
  );

  // The entries of [destroyed] that may go now (section 1 of the design), of
  // those in [only]. Synchronous; every page not in [pages] is read now.
  Set<String> _inboxDueNow(
    String binderPath,
    InboxFile destroyed,
    InboxState state,
    Map<String, _TargetPage> pages, {
    Set<String>? only,
    int limit = inboxTidyPages,
  }) {
    final due = inboxDue(
      destroyed: destroyed,
      state: state,
      now: now(),
      filedBoxAt: (h, r) => only != null && !only.contains(h)
          ? null
          : _inboxFiledBox(binderPath, h, r, pages, limit: limit).at,
    );
    return only == null ? due : due.intersection(only);
  }

  // When the note box an entry was filed into was last edited, from the target
  // pages' files as they are now. Not known: a page isn't settled, can't be read
  // or judged now, or is one more than [limit] pages. Known with no time: every
  // target page was read, and the box is on none.
  ({bool known, DateTime? at}) _inboxFiledBox(
    String binderPath,
    String hash,
    InboxRecord record,
    Map<String, _TargetPage> pages, {
    required int limit,
  }) {
    const unknown = (known: false, at: null);
    if (record.filed.isEmpty) return unknown;
    DateTime? latest;
    for (final t in record.filed) {
      if (!_inboxPageSettled(t.page)) return unknown;
      if (!pages.containsKey(t.page) && pages.length >= limit) return unknown;
      final target = pages[t.page] ??= _inboxTargetNow(binderPath, t.page);
      if (!target.known) return unknown;
      final page = target.page;
      if (page == null) continue;
      BoxRecord? marked;
      for (final n in page.nodes.whereType<BoxRecord>()) {
        if (_inboxMarked(n, hash)) {
          marked = n;
          break;
        }
      }
      if (marked == null) {
        // The box is there in a form that says nothing (encrypted, another type).
        final ids = {inboxFileBoxId(hash, t.page), if (t.box != null) t.box!};
        if (ids.any((id) => page.node(id) != null)) return unknown;
        continue;
      }
      final ms = marked.editedAt;
      if (ms == null) return unknown;
      final at = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
      if (latest == null || at.isAfter(latest)) latest = at;
    }
    return (known: true, at: latest);
  }

  // Target page [id] from its file. A page whose note boxes may not be decoded
  // (0166) isn't known.
  _TargetPage _inboxTargetNow(String binderPath, String id) {
    const unknown = (known: false, page: null);
    if (!RegExp(r'^[0-9a-f]{16}$').hasMatch(id)) return unknown;
    try {
      final path = _storeOf(binderPath).pathFor(id);
      if (isDataless(path) || hasStub(path)) return unknown;
      final loc = _loc[id];
      if (loc != null && loc != binderPath) return unknown;
      final r = _readSync(path);
      if (r is StoredMissing) return loc == null ? (known: true, page: null) : unknown;
      if (r is! StoredBytes || loc == null) return unknown;
      final page = readPage(r.pageText);
      if (page.id != id) return unknown;
      final fresh = _inboxFreshChain(binderPath, page);
      if (fresh.refusal != null ||
          !effectiveBoxTypeAllowed('noted.note', fresh.chain, binder: fresh.binder).allowed ||
          modules.codecs.codecFor('noted.note') == null) {
        return unknown;
      }
      return (known: true, page: page);
    } on Object {
      return unknown;
    }
  }

  // Whether page [id]'s file is all there is of it: not open, no save waiting or
  // running, no trouble, and nothing in recovery, whose edits may still land on
  // the file (a deleted box, most of all). Any doubt is a no.
  bool _inboxPageSettled(String id) {
    if (id == currentId || id == _preview?.id || id == _pendingSave?.id || id == _diskBlockId) return false;
    if (_isBusy(id) || _detached.containsKey(id) || _refusedOpen.containsKey(id)) return false;
    if (_trouble.kind != TroubleKind.saved && _trouble.pageId == id) return false;
    if (!_chain.isIdle || _pageTickets.isNotEmpty) return false;
    final rec = _recovery;
    if (rec == null) return true;
    if (rec.indexEntries.any((e) => e.pageId == id)) return false;
    try {
      return !rec.directory.existsSync() ||
          !rec.directory.listSync(followLinks: false).any(
            (e) => e.path.split(RegExp(r'[\\/]')).last.contains(id),
          );
    } on FileSystemException {
      return false;
    }
  }

  // What the page says about the copies in the folder (0279).
  ({List<String> lines, bool retry}) _inboxCopyLines(
    String binderPath,
    List<FileSystemEntity> files, {
    required InboxFile? main,
    required Uint8List? mainBytes,
    required InboxState state,
    required bool mixed,
  }) {
    final lines = <String>[];
    var retry = false;
    for (final name in _inboxCopyNames(files)) {
      final kind = inboxCopyKindOf(name)!;
      if (kind == InboxCopyKind.other) {
        lines.add(
          "$name isn't named like a sync copy, so Noted leaves it as it is.",
        );
        continue;
      }
      final read = _inboxCopyRead(binderPath, name);
      if (read.retry) retry = true;
      if (read.line != null) lines.add(read.line!);
      final copy = read.file;
      if (copy == null) continue;
      final verdict = judgeInboxCopy(
        kind: kind,
        copy: copy,
        main: main,
        state: state,
        mixedFolder: mixed,
      );
      final line = switch (verdict) {
        InboxCopyVerdict.headerless =>
          '$name has no header line, so Noted leaves it as it is.',
        InboxCopyVerdict.notUtf8 =>
          "$name isn't UTF-8, so Noted leaves it as it is.",
        InboxCopyVerdict.tooLarge =>
          '$name is too large to merge (${copy.megabytes} MB), so Noted leaves it as it is.',
        InboxCopyVerdict.newer => '$name is from a newer Noted. Update Noted.',
        InboxCopyVerdict.looseText =>
          '$name has text outside its entries, so Noted leaves it as it is.',
        InboxCopyVerdict.foreign =>
          "$name may belong to another binder, so it isn't merged.",
        InboxCopyVerdict.other => null,
        InboxCopyVerdict.mergeable => () {
          final pages = <String, _TargetPage>{};
          final aged = _inboxWithheld(binderPath, copy, state, pages);
          final missing = inboxMissingCount(
            main: main,
            copy: copy,
            withheld: aged,
          );
          if (missing == 0) {
            // Said only with the proof a delete would need: the user may act on it.
            return kind == InboxCopyKind.likely &&
                    main != null &&
                    inboxHolds(
                      now: main,
                      destroyed: copy,
                      due: _inboxDueNow(binderPath, copy, state, pages),
                    )
                ? 'Everything in $name is in Inbox.md or handled. You can delete $name.'
                : null;
          }
          if (mainBytes != null &&
              !main!.newerVersion &&
              mainBytes.length + read.bytes!.length > inboxFileMaxBytes &&
              planInboxTidy(
                    main: mainBytes,
                    copies: [read.bytes!],
                    due: const {},
                    withheld: aged,
                    adopted: state.adopted,
                  ) ==
                  null) {
            return "Inbox.md would be too large with $name, so $name isn't merged.";
          }
          return missing == 1
              ? "$name has 1 entry that isn't in Inbox.md yet."
              : "$name has $missing entries that aren't in Inbox.md yet.";
        }(),
      };
      if (line != null) lines.add(line);
    }
    return (lines: lines, retry: retry);
  }

  // Create's leftovers that hold other bytes than the header: kept, and listed.
  Future<List<String>> _inboxLeftoverProblems(
    String binderPath,
    List<FileSystemEntity> files,
  ) async {
    final out = <String>[];
    final header = inboxNewFileBytes();
    try {
      for (final e in files) {
        if (e is! File) continue;
        final name = e.path.split(RegExp(r'[\\/]')).last;
        if (!_inboxLeftoverName.hasMatch(name)) continue;
        var same = false;
        if (e.lengthSync() == header.length) {
          final r = await _read(e.path);
          same =
              r is StoredBytes &&
              r.bytes.length == header.length &&
              _sameBytes(r.bytes, header);
        }
        if (!same) {
          out.add(
            '$name: a leftover of Noted with other content; Noted keeps it',
          );
        }
      }
    } on FileSystemException {
      // The folder vanished: nothing to list.
    }
    out.sort();
    return out;
  }

  bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // Writing the state ----------------------------------------------------------

  // The binder file's `inboxState` changed by [change], per key on the file as it
  // is on disk (0165). A member this build can't use refuses the write with its
  // message (never a silent no-op, never replaced).
  Future<void> _inboxStateWrite(
    String binderPath,
    InboxState Function(InboxState onDisk) change, {
    String? hash,
    CoordinationCheck? expect,
    bool Function()? stillAllowed,
  }) async {
    _inboxAlive();
    final s = _binders[binderPath];
    if (s == null) {
      throw const NotebookException("The binder file can't be written now.");
    }
    String? refusal;
    final r = await _binderMemberUpdate(s, (onDisk) {
      // Asked again inside the folder lock, after any wait: a notebook disposed
      // meanwhile writes nothing.
      refusal = _disposed || !(stillAllowed?.call() ?? true)
          ? inboxUnavailableText
          : _inboxStateRefusal(onDisk);
      if (refusal == null &&
          hash != null &&
          onDisk.inboxState.unreadable.containsKey(hash)) {
        refusal = inboxStateUnreadableText;
      }
      if (refusal != null) return onDisk;
      return onDisk.withInboxStateChange(change(onDisk.inboxState));
    }, stillAllowed: () => !_disposed && (stillAllowed?.call() ?? true), expect: expect);
    if (refusal != null) throw NotebookException(refusal!);
    if (r is BinderRefused) throw NotebookException(r.reason);
  }

  String _inboxNowIso() => now().toUtc().toIso8601String();

  Future<void> _inboxSeam(String step) async => await inboxSeamForTest?.call(step);

  // Refuses before anything is written when the binder file's state can't take a
  // write (a box with no record is avoided by asking first).
  Future<void> _inboxRequireWritable(String binderPath, {String? hash}) async {
    _stewardWritable(binderPath);
    final bs = await _inboxBinderStates(binderPath);
    if (!bs.ok) {
      throw const NotebookException("The binder file can't be read now.");
    }
    final why =
        _inboxStateRefusal(bs.main!) ??
        (bs.state.newerFormat ? inboxStateNewerText : null);
    if (why != null) throw NotebookException(why);
    // A record of this entry that could not be read is kept as written: a write
    // to its key refuses, every other key is written as usual.
    if (hash != null && bs.main!.inboxState.unreadable.containsKey(hash)) {
      throw const NotebookException(inboxStateUnreadableText);
    }
  }

  // Create Inbox.md -------------------------------------------------------------

  /// "Create Inbox.md" (the page's offer when there is no file): the one write of
  /// `Inbox.md` Noted ever makes. A temp with a random name is made with an
  /// exclusive create and holds the header; it is published only if no file is at
  /// `Inbox.md` (or its stub), and the result is checked: when another writer's
  /// file won, nothing is written to the binder file.
  ///
  /// The click's coordination check and binder section are taken before the job
  /// is queued and kept to its end (0189): every mutation, the publish and the
  /// state write that follows ask [allowed] again, so a binder removed, a
  /// notebook disposed, a root lost or a coordinator released meanwhile writes
  /// nothing more.
  Future<void> inboxCreateFile(String binderPath) {
    final check = captureCoordinationCheck([binderPath]);
    final section = _binders[binderPath];
    return _inboxSerial(binderPath, (id) => _inboxCreateJob(binderPath, id, check, section));
  }

  // Whether the file at [path] holds exactly [want], by the routed read. Called
  // only after the caller found a downloaded regular file of exactly that length
  // (the routed read has no length bound).
  bool _headerStillThere(String path, List<int> want) {
    final r = _readSync(path);
    return r is StoredBytes && _sameBytes(r.bytes, want);
  }

  // Synchronous and nonthrowing: the job's binder is still listed and available,
  // nothing locked it or made it pull-only, and the coordination it decided under
  // still holds.
  bool _inboxAllowed(
    String binderPath,
    String id,
    CoordinationCheck check,
    BinderSection? section,
  ) {
    try {
      return !_disposed &&
          section != null &&
          identical(_binders[binderPath], section) &&
          section.available &&
          _inboxBinderId(binderPath) == id &&
          !_removedBinders.contains(id) &&
          !_isLocked(binderPath) &&
          !_pullOnly(binderPath) &&
          check.holds();
    } on Object {
      return false;
    }
  }

  // An exclusive temp beside `Inbox.md` holding [bytes], under a name drawn at
  // random; a taken name draws another, up to five times. No existing file is
  // ever opened for writing.
  Future<File> _inboxTemp(
    String binderPath,
    List<int> bytes,
    void Function() requireAllowed,
  ) async {
    File? drawn;
    for (var i = 0; i < 5 && drawn == null; i++) {
      final hex = [
        for (var k = 0; k < 8; k++)
          inboxRandom.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ].join();
      final candidate = File('${_inboxPath(binderPath)}.$hex.noted-tmp');
      try {
        candidate.createSync(exclusive: true);
        drawn = candidate;
      } on FileSystemException {
        if (FileSystemEntity.typeSync(candidate.path, followLinks: false) ==
            FileSystemEntityType.notFound) {
          rethrow;
        }
      }
    }
    if (drawn == null) {
      throw const NotebookException("The inbox can't be written now.");
    }
    final tmp = drawn;
    requireAllowed();
    await tmp.writeAsBytes(bytes, flush: true);
    return tmp;
  }

  Future<void> _inboxCreateJob(
    String binderPath,
    String id,
    CoordinationCheck check,
    BinderSection? section,
  ) async {
    bool allowed() => _inboxAllowed(binderPath, id, check, section);

    // What [allowed] refused for.
    NotebookException whyNot() {
      if (_disposed ||
          section == null ||
          !identical(_binders[binderPath], section) ||
          !section.available ||
          _inboxBinderId(binderPath) != id ||
          _removedBinders.contains(id)) {
        return const NotebookException(inboxUnavailableText);
      }
      if (!check.holds()) {
        return const NotebookException('The folder is busy. Try again.');
      }
      try {
        _stewardWritable(binderPath);
      } on NotebookException catch (e) {
        return e;
      }
      // The binder is as the click found it and the coordination holds: the
      // operation was refused for now (a grant timed out or is pending).
      return const NotebookException('The folder is busy. Try again.');
    }

    void requireAllowed() {
      if (!allowed()) throw whyNot();
    }

    await _inboxRequireWritable(binderPath);
    requireAllowed();
    final path = _inboxPath(binderPath);
    if (File(path).existsSync() || isDataless(path) || hasStub(path)) {
      throw const NotebookException('Inbox.md already exists.');
    }
    try {
      if (_inboxSetAside(_inboxFolderFiles(binderPath))) {
        throw const NotebookException(inboxPutBackText);
      }
    } on FileSystemException {
      throw const NotebookException("The inbox can't be written now.");
    }
    final bytes = inboxNewFileBytes();
    final bool published;
    try {
      published = await _lockRun(Directory(binderPath), () async {
        requireAllowed();
        // 1. This binder's leftovers that hold exactly the header go; any other
        // bytes are kept (and listed on the page).
        // A recent one may be a live Create's (another Notebook has its own folder
        // lock), so it is left: only an old header-only temp goes.
        for (final e in _inboxFolderFiles(binderPath)) {
          if (e is File &&
              _inboxLeftoverName.hasMatch(
                e.path.split(RegExp(r'[\\/]')).last,
              )) {
            try {
              if (DateTime.now().difference(e.lastModifiedSync()) <
                  inboxLiveTempAge) {
                continue;
              }
            } on FileSystemException {
              continue;
            }
            requireAllowed();
            await deleteFileIfMatches(
              e.path,
              bytes: bytes,
              expect: check,
              beforeMoveAside: () {
                if (!allowed()) {
                  throw StorageBusy(StorageBusyReason.coordination, [e.path], 'Create is no longer allowed');
                }
              },
              stillRedundant: allowed,
            );
          }
        }
        requireAllowed();
        // 2. The temp.
        final tmp = await _inboxTemp(binderPath, bytes, requireAllowed);
        await _inboxSeam('create-temp-written');
        // 3. Published only when nothing is at the name; the result is checked. A
        // temp that is gone is a lost publish (another writer removed it), not a
        // crash; any other failure says why. The click's coordination check rides
        // the publish, and right before the OS call the binder's authority, its
        // file and the temp's exact header bytes are checked again, with nothing
        // awaited in between.
        bool won;
        try {
          requireAllowed();
          won = await publishExclusive(
            tmp,
            path,
            expect: check,
            beforeOsCall: () {
              final type = FileSystemEntity.typeSync(tmp.path, followLinks: false);
              if (type == FileSystemEntityType.notFound) {
                throw FileSystemException('The temp is gone', tmp.path);
              }
              // Nothing is read unless the temp is still a regular file (a link
              // or a directory is never followed or opened), downloaded and of
              // exactly the header's length; at most that many bytes are read.
              if (!allowed() ||
                  type != FileSystemEntityType.file ||
                  isDataless(tmp.path) ||
                  hasStub(tmp.path) ||
                  tmp.lengthSync() != bytes.length ||
                  !BinderStore(Directory(binderPath)).fileHoldsBinderSync(id) ||
                  !_headerStillThere(tmp.path, bytes) ||
                  // Last: a stub of Inbox.md that arrived during the reads above.
                  !allowed() ||
                  hasStub(path)) {
                throw StorageBusy(StorageBusyReason.coordination, [path], 'Create is no longer allowed');
              }
            },
          );
        } on StorageBusy {
          throw whyNot();
        } on FileSystemException catch (e) {
          if (!tmp.existsSync()) return false;
          throw NotebookException(
            "Inbox.md couldn't be created: ${e.osError?.message ?? e.message}",
          );
        }
        // 4. The temp goes (after a publish it is already gone).
        try {
          await deleteFileIfMatches(
            tmp.path,
            bytes: bytes,
            expect: check,
            beforeMoveAside: () {
              if (!allowed()) {
                throw StorageBusy(StorageBusyReason.coordination, [tmp.path], 'Create is no longer allowed');
              }
            },
            stillRedundant: allowed,
          );
        } on Object {
          // Published (gone), or kept for the user.
        }
        return won;
      });
    } on StorageBusy {
      throw whyNot();
    } on FileSystemException catch (e) {
      throw NotebookException(
        "Inbox.md couldn't be created: ${e.osError?.message ?? e.message}",
      );
    }
    await _inboxSeam('create-published');
    // 5. The state write follows a published file only: another writer's file
    // that won, headed or not, is shown as it is. Access lost after the publish
    // (the binder removed, the notebook disposed, the folder released) skips the
    // write and says nothing: the file is published, its header identifies it
    // (0294), and the next read shows it.
    if (published && allowed()) {
      try {
        await _inboxStateWrite(
          binderPath,
          (st) => st.copyWith(
            created: st.created ?? _inboxNowIso(),
            identifiedAt: st.identifiedAt ?? _inboxNowIso(),
            identifiedBy: st.identifiedBy ?? 'header',
          ),
          expect: check,
          stillAllowed: allowed,
        );
      } on NotebookException catch (e) {
        if (e.message != inboxUnavailableText || allowed()) rethrow;
      }
    }
    // The refresh that ends the job is quiet too when access was lost.
    try {
      await _inboxRefreshJob(binderPath, id);
    } on NotebookException {
      if (allowed()) rethrow;
    }
  }

  // Whether the file at [path] is one [_inboxReadNow] offers for adoption.
  bool _inboxHeaderless(String path) {
    if (hasStub(path) || FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) return false;
    if (FileStat.statSync(path).size > inboxFileMaxBytes) return false;
    final r = _readSync(path);
    return r is StoredBytes && InboxFile.parse(r.bytes).problem == InboxFileProblem.notIdentified;
  }

  /// "Use Inbox.md as the inbox": the user adopts a headerless file. One state
  /// write, and only while the file can still be adopted: the offer may be older
  /// than the file. A file that is the inbox by now needs no record.
  Future<void> inboxAdopt(String binderPath) => _inboxSerial(binderPath, (
    id,
  ) async {
    await _inboxRequireWritable(binderPath);
    // What [data], just read, says of a file that isn't offered.
    Future<void> notOffered(InboxPageData data) async {
      await _inboxRefreshJob(binderPath, id);
      if (data.writable) return;
      // Not downloaded or locked: that is said, not that it changed.
      throw NotebookException(data.busy ?? (data.inconclusive ? data.notice : null) ?? inboxAdoptStaleText);
    }
    final data = await _inboxReadNow(binderPath);
    if (!data.canAdopt) return notOffered(data);
    await _inboxSeam('adopt-checked');
    // Read and judged again at the write, which may have waited for the folder.
    var changed = false;
    try {
      await _inboxStateWrite(
        binderPath,
        (st) => st.copyWith(identifiedAt: _inboxNowIso(), identifiedBy: 'adopted'),
        stillAllowed: () => !(changed = !_inboxHeaderless(_inboxPath(binderPath))),
      );
    } on NotebookException {
      if (!changed) rethrow;
      return notOffered(await _inboxReadNow(binderPath));
    }
    await _inboxRefreshJob(binderPath, id);
  });

  // The read that ends a job, inside it.
  Future<void> _inboxRefreshJob(String binderPath, String id) async {
    final seen = _inboxSignature(
      binderPath,
      _inboxData[binderPath]?.targetPages ?? const {},
    );
    final data = await _inboxReadNow(binderPath);
    if (_inboxBinderId(binderPath) != id || _disposed) return;
    _inboxData[binderPath] = data;
    _inboxSeen[binderPath] = seen;
    // A user action restarts the retry schedule (30 s), as an open does.
    if (data.retry || seen.contains('=unstamped')) {
      _inboxRetry[binderPath] = (
        at: inboxNowForTest().add(inboxRetryFirst),
        delay: inboxRetryFirst,
      );
    } else {
      _inboxRetry.remove(binderPath);
    }
    notifyListeners();
  }

  // File and Dismiss --------------------------------------------------------------

  InboxItem _inboxItemOrThrow(InboxPageData data, String hash) {
    for (final i in data.items) {
      if (i.hash == hash) return i;
    }
    throw const NotebookException('That entry is no longer in the inbox.');
  }

  /// File to page…: the entry [hash] becomes a note box on page [pageId] of this
  /// binder. Returns a note for the user when the box was written but couldn't be
  /// confirmed ([inboxFiledUnconfirmedText], [inboxFiledUnsureText]); throws when it can't be done.
  Future<String?> inboxFileToPage(
    String binderPath,
    String hash,
    String pageId,
  ) => _inboxSerial(binderPath, (id) async {
    await _inboxRequireWritable(binderPath, hash: hash);
    if (_loc[pageId] != binderPath) {
      throw const NotebookException("That page isn't in this binder.");
    }
    // 1. Read the inbox now and take c.
    final data = await _inboxReadNow(binderPath);
    if (!data.writable) {
      throw const NotebookException("The inbox can't be written now.");
    }
    final item = _inboxItemOrThrow(data, hash);
    // The scan's copy index was made before its target reads were awaited: an
    // earlier target judged absent is looked at again, with a fresh listing,
    // before the entry may go onto another page (0215, 0294). An occurrence that
    // was never filed doesn't depend on those pages and is filed whatever they are.
    for (final t in item.reopened ? item.filed : const <InboxTarget>[]) {
      final found = await _inboxBoxState(binderPath, t.page, hash);
      if (found == _BoxFound.present) {
        throw const NotebookException('That entry is no longer in the inbox.');
      }
      if (found != _BoxFound.absent) {
        throw const NotebookException(
          "A page this entry was filed onto can't be checked now, so nothing was filed.",
        );
      }
    }
    final c = item.count;
    final box = inboxFileBoxId(hash, pageId);
    // 2. Publish the page with the box, checking the restrictions inside.
    await _inboxSeam('before-publish');
    try {
      await _inboxPublishBox(binderPath, hash, item.entry, pageId, box);
    } on _UnconfirmedSave {
      // The box may be on the page, and nothing is recorded: filing it to the same
      // page again finds it, filing it to another would put a box on both.
      await _inboxRefreshJob(binderPath, id);
      return inboxFiledUnsureText;
    } on NotebookException {
      rethrow;
    } on PageFormatException {
      await _inboxRefreshJob(binderPath, id);
      throw const NotebookException(
        "That page's file can't be read as a page, so nothing was filed.",
      );
    } on FileSystemException catch (e) {
      await _inboxRefreshJob(binderPath, id);
      throw NotebookException(
        "That page can't be read now, so nothing was filed: ${e is StorageBusy ? 'it is busy or not downloaded' : (e.osError?.message ?? e.message)}",
      );
    }
    await _inboxSeam('box-written');
    // 3. Re-read the page.
    final there = await _inboxBoxState(binderPath, pageId, hash);
    // 4. Box present: the state write. Absent or busy: nothing.
    String? note;
    if (there == _BoxFound.present) {
      await _inboxStateWrite(binderPath, hash: hash, (st) {
        final rec = st.entries[hash] ?? const InboxRecord();
        return st.copyWith(
          entries: {
            ...st.entries,
            hash: rec.withFiled(c, _inboxNowIso(), InboxTarget(pageId, box)),
          },
        );
      });
    } else if (there == _BoxFound.absent) {
      await _inboxRefreshJob(binderPath, id);
      throw const NotebookException(inboxBoxGoneText);
    } else {
      note = inboxFiledUnconfirmedText;
    }
    await _inboxRefreshJob(binderPath, id);
    return note;
  });

  // File's step 2: the page changed by one note box through the publish-first
  // page write (0249), checked and built on the bytes being replaced.
  Future<void> _inboxPublishBox(
    String binderPath,
    String hash,
    InboxEntry entry,
    String pageId,
    String box,
  ) async {
    _inboxAlive();
    String? refusal;
    // The page whose bytes the last try built on, and why a write was denied.
    NotedPage? lastTry;
    String? denial;
    // [authorize] is asked inside the folder lock after any wait, and again right
    // before the replace: a notebook disposed meanwhile writes nothing, and an
    // ancestor's or the binder's restriction that arrived during the wait (the
    // page's own file is unchanged, so the publish would land) is checked again
    // from fresh reads.
    AiLinkCode? authorize() {
      if (_disposed) {
        denial = inboxUnavailableText;
        return AiLinkCode.busy;
      }
      final p = lastTry;
      final why = p == null ? null : _inboxWriteRefusal(binderPath, p);
      if (why == null) return null;
      denial = why;
      return AiLinkCode.notWritable;
    }

    await _stewardPublishPage(binderPath, pageId, authorize: authorize, (p) {
      refusal = null;
      lastTry = p;
      // This closure runs on every try, before the write waits for the folder
      // lock; what is asked again inside the lock, after the wait, and right
      // before the replace, is [authorize] above.
      if (_disposed) {
        refusal = inboxUnavailableText;
        return null;
      }
      final existing = p.node(box);
      if (existing != null) {
        // Accepted only as a note box carrying the marker, and only where the
        // page allows note boxes (it isn't decoded otherwise, 0166); any other
        // box refuses and nothing is written.
        if (existing is BoxRecord && existing.typeId == 'noted.note') {
          final why = _inboxWriteRefusal(binderPath, p);
          if (why != null) {
            refusal = why;
            return null;
          }
          if (_inboxMarked(existing, hash)) return null;
        }
        refusal = 'A box with this id already exists on this page.';
        return null;
      }
      // The restrictions from fresh reads, on every try (B2): the target's own
      // header from these bytes, each ancestor and the binder from the files.
      final why = _inboxWriteRefusal(binderPath, p);
      if (why != null) {
        refusal = why;
        return null;
      }
      final codec = modules.codecs.codecFor('noted.note')!;
      var blocks = markdownToNoteBlocks(inboxBodyWithoutImages(entry.body));
      if (blocks.isEmpty) {
        blocks = [
          {
            'type': 'paragraph',
            'data': {'delta': <Object?>[]},
          },
        ];
      }
      final first = blocks.first;
      final fd = first['data'] is Map
          ? Map<String, Object?>.from(first['data']! as Map)
          : <String, Object?>{};
      fd[stewardEntryAttribute] = inboxEntryId(hash);
      blocks[0] = {...first, 'data': fd};
      final data = codec.decode({
        'document': {'type': 'page', 'children': blocks},
      }, 1);
      var bottom = 0.0;
      for (final b in p.nodes.whereType<BoxRecord>()) {
        if (b.bounds.bottom > bottom) bottom = b.bounds.bottom;
      }
      final stamp = now().millisecondsSinceEpoch;
      final seed = createBox(
        codec,
        Bounds(40, bottom + 24, 360, 200),
        device: deviceName,
        at: stamp,
      );
      // The id and rev derive from (H, page) so a second device makes the same box.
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
      record = _stewardPlaced(
        p,
        const {},
        record,
        noteMarkdown: entry.body,
        estimated: true,
      );
      return p.insertNode(record);
    }).onError<_StewardDenied>(
      (e, _) => throw NotebookException(denial ?? inboxUnavailableText),
    );
    if (refusal != null) throw NotebookException(refusal!);
  }

  // Why a note box can't be written to [p] now, or null: the restrictions from
  // fresh reads (the page's own header from [p], each ancestor and the binder
  // from the files), the binder file's lock, the type's availability.
  String? _inboxWriteRefusal(String binderPath, NotedPage p) {
    final fresh = _inboxFreshChain(binderPath, p);
    if (fresh.refusal != null) return fresh.refusal;
    if (_isLocked(binderPath)) return "The binder file can't be written now.";
    if (!effectiveBoxTypeAllowed(
          'noted.note',
          fresh.chain,
          binder: fresh.binder,
        ).allowed ||
        modules.codecs.codecFor('noted.note') == null) {
      return "That page doesn't allow note boxes.";
    }
    return null;
  }

  /// Dismiss: the entry [hash] is handled. One state write.
  Future<void> inboxDismiss(String binderPath, String hash) => _inboxSerial(
    binderPath,
    (id) async {
      await _inboxRequireWritable(binderPath, hash: hash);
      // 1. Read now and take c.
      final data = await _inboxReadNow(binderPath);
      if (!data.writable) {
        throw const NotebookException("The inbox can't be written now.");
      }
      final c = _inboxItemOrThrow(data, hash).count;
      // 2. One state write.
      await _inboxStateWrite(binderPath, hash: hash, (st) {
        final rec = st.entries[hash] ?? const InboxRecord();
        return st.copyWith(
          entries: {...st.entries, hash: rec.withDismissed(c, _inboxNowIso())},
        );
      });
      await _inboxRefreshJob(binderPath, id);
    },
  );

  // Tidy ----------------------------------------------------------------------

  // Tidies the inbox of every binder this device may write, one at a time.
  Future<void> _inboxTidyAll() async {
    for (final b in binders.toList()) {
      if (_disposed) return;
      if (!b.available || b.missing || b.other != null || _isLocked(b.path)) {
        continue;
      }
      await _inboxTidy(b.path);
    }
  }

  // One look at the binder's inbox: a pass when something in the folder changed or
  // the time the last pass set has come. It never throws; a pass that failed is
  // tried again on a doubling schedule.
  Future<void> _inboxTidy(String binderPath) async {
    final seen = _inboxSeen[binderPath];
    if (seen == null) return;
    final mem = _inboxTidies[binderPath] ??= _InboxTidy();
    if (mem.running) return;
    final next = mem.nextAt;
    if (seen == mem.signature && next != null && now().isBefore(next)) return;
    mem.running = true;
    try {
      mem.signature = seen;
      final wait = _inboxTidyIdleNow(binderPath)
          ? inboxTidyIdle
          : await _inboxSerial(binderPath, (id) {
              final check = captureCoordinationCheck([binderPath]);
              final section = _binders[binderPath];
              return _lockRun(
                Directory(binderPath),
                () => _inboxTidyTurn(binderPath, id, check, section, mem),
              );
            });
      mem.failure = null;
      mem.nextAt = now().add(wait);
    } on Object catch (e) {
      // Busy, held, gone or refused: nothing was lost, and it is looked at again.
      if (!_disposed) debugPrint('The inbox was not tidied: $e');
      final last = mem.failure;
      final delay = last == null
          ? inboxRetryFirst
          : (last * 2 > inboxRetryLongest ? inboxRetryLongest : last * 2);
      mem.failure = delay;
      mem.nextAt = now().add(delay);
    } finally {
      mem.running = false;
    }
  }

  // Whether the folder gives tidy nothing to do: no copy, nothing set aside, no
  // text kept from a publish, and no entry handled long enough ago.
  bool _inboxTidyIdleNow(String binderPath) {
    if (_inboxTidies[binderPath]?.kept != null) return false;
    final files = _inboxFolderFiles(binderPath);
    if (_inboxAsides(files).isNotEmpty) return false;
    if (_inboxCopyNames(files).any((n) => inboxCopyKindOf(n) != InboxCopyKind.other)) return false;
    final state = _inboxStateNow(binderPath, _inboxBinderId(binderPath) ?? '');
    if (state == null) return true;
    final limit = now().subtract(inboxHandledAge);
    return !state.entries.values.any(
      (r) => [r.filedAt, r.dismissedAt].any((t) => !(inboxHandledTime(t)?.isAfter(limit) ?? true)),
    );
  }

  static List<String> _inboxAsides(Iterable<FileSystemEntity> files) => [
    for (final e in files)
      if (e is File)
        if (e.path.split(RegExp(r'[\\/]')).last case final n
            when _inboxAsideTarget(n) != null)
          n,
  ];

  // One pass, in one turn of the folder's lock (the binder file's id was read at
  // its start). Returns how long to wait before the next look. It writes no
  // state and takes no other turn.
  Future<Duration> _inboxTidyTurn(
    String binderPath,
    String id,
    CoordinationCheck check,
    BinderSection? section,
    _InboxTidy mem,
  ) async {
    bool allowed() => _inboxAllowed(binderPath, id, check, section);
    void requireAllowed() {
      if (!allowed()) {
        throw StorageBusy(StorageBusyReason.coordination, [binderPath], 'The inbox may not be tidied now');
      }
    }

    requireAllowed();
    var wait = inboxTidyIdle;
    void waitFor(Duration d) {
      if (d < wait) wait = d;
    }

    final files = _inboxFolderFiles(binderPath);
    // How much longer [name], with [stamp], must stay as it is.
    Duration unquiet(String name, String stamp) {
      final was = mem.since[name];
      if (was == null || was.stamp != stamp || now().isBefore(was.at)) {
        mem.since[name] = (stamp: stamp, at: now());
        return inboxTidyQuiet;
      }
      final left = inboxTidyQuiet - now().difference(was.at);
      return left.isNegative ? Duration.zero : left;
    }

    // 1. What a crashed or refused call left set aside goes back, never over
    // anything: a taken name makes it a copy.
    final asides = _inboxAsides(files);
    final copyNames = [
      for (final n in _inboxCopyNames(files))
        if (inboxCopyKindOf(n) != InboxCopyKind.other) n,
    ];
    mem.since.removeWhere((n, _) => n != inboxFileName && !asides.contains(n) && !copyNames.contains(n));
    if (asides.isNotEmpty) {
      var left = Duration.zero;
      for (final n in asides) {
        final d = unquiet(n, '');
        if (d > left) left = d;
      }
      if (left > Duration.zero) return left;
      await sweepAsideFiles(
        Directory(binderPath),
        extension: '.md',
        only: _inboxAsideName,
        expect: check,
        stillAllowed: allowed,
      );
      return inboxTidyQuiet;
    }

    // 2. The files as they are now.
    final states = await _inboxBinderStates(binderPath, files: files);
    final binder = states.main;
    if (binder == null) return inboxRetryLongest;
    if (_inboxStateRefusal(binder) != null) return wait;
    final state = binder.inboxState;
    final path = _inboxPath(binderPath);
    final mainStamp = _inboxStamp(path);
    final main = _inboxMainNow(binderPath, state);
    if (main == null) return inboxRetryLongest;
    if (main.file.problem != null || (main.file.hasHeader && main.file.version != inboxFormatVersion)) return wait;
    final left = unquiet(inboxFileName, mainStamp);
    if (left > Duration.zero) waitFor(left);
    final copies = <_InboxCopy>[];
    for (final name in copyNames) {
      final stamp = _inboxStamp(_inboxPath(binderPath, name));
      final read = _inboxCopyRead(binderPath, name);
      if (read.retry) waitFor(inboxRetryLongest);
      final file = read.file;
      if (file == null) continue;
      final verdict = judgeInboxCopy(
        kind: inboxCopyKindOf(name)!,
        copy: file,
        main: main.file,
        state: state,
        mixedFolder: states.mixed,
      );
      if (verdict != InboxCopyVerdict.mergeable) continue;
      final copyLeft = unquiet(name, stamp);
      if (copyLeft > Duration.zero) {
        waitFor(copyLeft);
        continue;
      }
      copies.add((name: name, bytes: read.bytes!, file: file, hash: contentHash(read.bytes!)));
    }
    if (left > Duration.zero) return wait;

    // 3. The one new text. What the last publish left is one more copy while
    // `Inbox.md` has been as it is since those minutes: a save by a tool that saw
    // no file is made good. Once an hour, so that two devices don't take turns.
    final kept = mem.kept, putBack = mem.putBack;
    var keptOver = false;
    final sources = [...copies];
    if (kept != null) {
      final age = now().difference(kept.at);
      final changed = mem.since[inboxFileName]!.at.difference(kept.at);
      keptOver = age.isNegative || age >= inboxTidyKeep;
      if (!keptOver) waitFor(inboxTidyKeep - age);
      if (!age.isNegative &&
          kept.id == id &&
          changed <= inboxTidyKeep &&
          !states.mixed &&
          (putBack == null || now().difference(putBack).abs() >= inboxTidyRemerge)) {
        sources.add((
          name: '',
          bytes: kept.bytes,
          file: InboxFile.parse(kept.bytes, adopted: state.adopted),
          hash: contentHash(kept.bytes),
        ));
      }
    }
    // The target pages first, one at a time, so that no turn of the event loop
    // reads many of them.
    final pages = <String, _TargetPage>{};
    for (final f in [main.file, for (final c in sources) c.file]) {
      final aged = inboxDue(
        destroyed: f,
        state: state,
        now: now(),
        filedBoxAt: (_, r) => inboxHandledTime(r.filedAt),
      );
      for (final t in [for (final h in aged) ...state.record(h)!.filed]) {
        if (pages.containsKey(t.page)) continue;
        pages[t.page] = _inboxTargetNow(binderPath, t.page);
        await Future<void>(() {});
      }
    }
    final due = <String>{};
    final duePages = <String>{};
    final mayGo = _inboxDueNow(binderPath, main.file, state, pages, limit: pages.length);
    for (final h in [for (final e in main.file.entries) if (mayGo.contains(e.hash)) e.hash]) {
      final with_ = {...duePages, for (final t in state.record(h)!.filed) t.page};
      if (due.length >= inboxTidyRemovals || with_.length > inboxTidyPages) continue;
      due.add(h);
      duePages.addAll(with_);
    }
    final withheld = {
      for (final c in sources) ..._inboxWithheld(binderPath, c.file, state, pages, limit: pages.length),
    };
    final adding = <_InboxCopy>[];
    for (final c in sources) {
      if (inboxMissingCount(main: main.file, copy: c.file, withheld: withheld) == 0) continue;
      final last = mem.merged[c.hash];
      final again = last == null ? Duration.zero : inboxTidyRemerge - now().difference(last);
      if (again > Duration.zero && again <= inboxTidyRemerge) {
        waitFor(again);
      } else {
        adding.add(c);
      }
    }
    InboxTidyPlan? planOf(List<_InboxCopy> with_) => planInboxTidy(
      main: main.bytes,
      copies: [for (final c in with_) c.bytes],
      due: due,
      withheld: withheld,
      adopted: state.adopted,
    );
    var used = adding;
    var plan = planOf(used);
    if (plan == null) {
      // Too large with all of them: as many as fit, in order.
      used = [];
      plan = planOf(used);
      for (final c in adding) {
        final p = planOf([...used, c]);
        if (p == null) continue;
        used = [...used, c];
        plan = p;
      }
    }
    if (plan != null && plan.changes) {
      mem.kept ??= (id: id, bytes: main.bytes, at: now());
      if (await _inboxTidyPublish(binderPath, id, check, requireAllowed, allowed, main, plan)) {
        mem.kept = (id: id, bytes: plan.bytes, at: now());
        for (final c in used) {
          mem.merged[c.hash] = now();
          if (c.name.isEmpty) mem.putBack = now();
        }
      }
      return inboxTidyQuiet;
    }
    if (keptOver) mem.kept = null;

    // 4. The copies nothing is needed of any more, only of names no user gives a
    // file. A later look than the one that merged them: `Inbox.md` has held their
    // entries for a day (0183).
    final hash = contentHash(main.bytes);
    final sinceMain = mem.main;
    if (sinceMain == null || sinceMain.hash != hash || now().isBefore(sinceMain.at)) {
      mem.main = (hash: hash, at: now());
    }
    final reread = inboxTidyReread - now().difference(mem.main!.at);
    for (final c in copies) {
      if (inboxCopyKindOf(c.name) != InboxCopyKind.explicit) continue;
      if (!_inboxAccounted(binderPath, id, c.file)) continue;
      final age = _inboxAge(path);
      if (age == null) continue;
      if (reread > Duration.zero || age < inboxTidyCopyAge) {
        if (reread > Duration.zero) waitFor(reread);
        if (age < inboxTidyCopyAge) waitFor(inboxTidyCopyAge - age);
        continue;
      }
      requireAllowed();
      await deleteFileIfMatches(
        _inboxPath(binderPath, c.name),
        bytes: c.bytes,
        expect: check,
        beforeMoveAside: () => inboxSeamForTest?.call('tidy-copy-before-aside'),
        afterRead: () => inboxSeamForTest?.call('tidy-copy-read'),
        beforeDelete: () => _inboxSeam('tidy-copy-before-delete'),
        beforeFinalCheck: (_) => _inboxSeam('tidy-copy-before-drop'),
        afterFinalRead: (_) => _inboxSeam('tidy-copy-drop-read'),
        // Asked again right before the unlink: everything in the copy is in the
        // file as it is now.
        stillRedundant: () {
          final old = _inboxAge(path);
          return allowed() &&
              old != null &&
              old >= inboxTidyCopyAge &&
              _inboxAccounted(binderPath, id, c.file);
        },
      );
      waitFor(inboxTidyQuiet);
    }
    return wait;
  }

  // How long ago the file at [path] was modified, or null when that can't be said
  // or is in the future.
  Duration? _inboxAge(String path) {
    try {
      final st = File(path).statSync();
      if (st.type != FileSystemEntityType.file) return null;
      final age = now().difference(st.modified);
      return age.isNegative ? null : age;
    } on FileSystemException {
      return null;
    }
  }

  // The only write of `Inbox.md` after Create: [plan] over the bytes [main] was
  // read with, if they are still there. Returns whether it landed.
  Future<bool> _inboxTidyPublish(
    String binderPath,
    String id,
    CoordinationCheck check,
    void Function() requireAllowed,
    bool Function() allowed,
    _InboxMain main,
    InboxTidyPlan plan,
  ) async {
    final path = _inboxPath(binderPath);
    final tmp = await _inboxTemp(binderPath, plan.bytes, requireAllowed);
    try {
      await _inboxSeam('tidy-temp-written');
      requireAllowed();
      final r = await replaceIfUnchanged(
        tmp,
        path,
        main.bytes,
        expect: check,
        beforeMoveAside: () => inboxSeamForTest?.call('tidy-before-aside'),
        afterRead: () => inboxSeamForTest?.call('tidy-aside-read'),
        beforePublish: () => inboxSeamForTest?.call('tidy-before-publish'),
        beforeRestore: () => inboxSeamForTest?.call('tidy-before-restore'),
        beforeAsideDelete: (_) => _inboxSeam('tidy-published'),
        beforeFinalCheck: (_) => _inboxSeam('tidy-before-drop'),
        afterFinalRead: (_) => _inboxSeam('tidy-drop-read'),
        // Right before the OS publish: this binder, still ours to write, and every
        // entry that leaves may still go.
        stillAllowed: () {
          if (!allowed()) return false;
          final state = _inboxStateNow(binderPath, id);
          return state != null &&
              _inboxDueNow(binderPath, main.file, state, {}, only: plan.removed).length == plan.removed.length;
        },
        // Right before the old bytes go: everything in them is in the file now, or
        // may go. Otherwise they stay as a `-recovered-` copy, merged later.
        stillRedundant: () => _inboxAccounted(binderPath, id, main.file),
      );
      return r.outcome == ReplaceOutcome.replaced;
    } finally {
      // Not published: what it holds is in `Inbox.md`, set aside, or in a copy.
      try {
        if (tmp.existsSync()) {
          await deleteFileIfMatches(tmp.path, bytes: plan.bytes, expect: check, stillRedundant: allowed);
        }
      } on FileSystemException catch (e) {
        debugPrint('A temp of Inbox.md stays: ${e.message}');
      }
    }
  }

  // The binder file's state as it is now, or null when the file isn't this
  // binder's, can't be read or can't be used by this build. Synchronous.
  InboxState? _inboxStateNow(String binderPath, String id) {
    try {
      final r = _readSync(_inboxPath(binderPath, binderFileName));
      if (r is! StoredBytes) return null;
      final b = Binder.parse(r.text);
      return b.id != id || _inboxStateRefusal(b) != null ? null : b.inboxState;
    } on Object {
      return null;
    }
  }

  // `Inbox.md` as it is now, or null when it isn't there or can't be read.
  // Synchronous.
  _InboxMain? _inboxMainNow(String binderPath, InboxState state) {
    final path = _inboxPath(binderPath);
    try {
      if (isDataless(path) || hasStub(path)) return null;
      if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) return null;
      if (File(path).lengthSync() > inboxFileMaxBytes) return null;
      final r = _readSync(path);
      if (r is! StoredBytes) return null;
      return (bytes: r.bytes, file: InboxFile.parse(r.bytes, adopted: state.adopted));
    } on FileSystemException {
      return null;
    }
  }

  // Whether every entry of [destroyed], the file whose bytes are about to go, is
  // in `Inbox.md` as it is now or may go now ([inboxHolds]). Any doubt is a no.
  // Synchronous: the caller deletes with nothing awaited after it.
  bool _inboxAccounted(String binderPath, String id, InboxFile destroyed) {
    try {
      final state = _inboxStateNow(binderPath, id);
      final main = state == null ? null : _inboxMainNow(binderPath, state);
      if (main == null || main.file.newerVersion) return false;
      final have = main.file.counts;
      return inboxHolds(
        now: main.file,
        destroyed: destroyed,
        due: _inboxDueNow(
          binderPath,
          destroyed,
          state!,
          {},
          only: {
            for (final e in destroyed.counts.entries)
              if ((have[e.key] ?? 0) < e.value) e.key,
          },
        ),
      );
    } on Object {
      return false;
    }
  }
}

// A target page as its file is now; known with no page: there is no such page.
typedef _TargetPage = ({bool known, NotedPage? page});
typedef _InboxMain = ({Uint8List bytes, InboxFile file});
// A copy, or with no name the text kept from the last publish.
typedef _InboxCopy = ({String name, Uint8List bytes, InboxFile file, String hash});
