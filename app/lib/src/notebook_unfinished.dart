// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'notebook.dart';

// Unfinished saves: the temporary file of a page save that Noted never finished
// (it was killed, or the power went, before the file was published). Its text
// may be in no other file, so it is listed with its time, and the user keeps it
// or deletes it. Nothing here can tell whether that text was published, thrown
// away or deleted since, so it never lands by itself and is never called newer.
//
// Only one that holds the text of the page file is removed unasked.

/// A page save that was never finished, listed under "Can't open".
class UnfinishedSave {
  const UnfinishedSave({
    required this.path,
    required this.pageId,
    required this.title,
    required this.time,
    required this.canAct,
  });

  /// The temporary file.
  final String path;
  final String pageId;

  /// The title the page has now, or had in the save.
  final String title;

  /// When the save began.
  final DateTime time;

  /// Whether Keep both and Delete are offered: not in a folder that is
  /// download only, held or away, nor without the recovery lock.
  final bool canAct;

  String get _when {
    final l = time.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${l.year}-${two(l.month)}-${two(l.day)} ${two(l.hour)}:${two(l.minute)}';
  }

  String get label => 'Unfinished save of "$title", $_when';

  /// The sidebar's explanation, ending with what can be done.
  String get tooltip =>
      'Noted stopped while it was saving "$title" on $_when. The page file holds something else. '
      '${canAct ? 'Keep both adds what was in this save to the page. Delete removes it.' : "Nothing can be changed here now, so it stays as it is."}';
}

// A listed unfinished save with what it was listed for.
typedef _Unfinished = ({
  String path,
  String loc,
  int micros,
  List<int> bytes,
  NotedPage page,
});

// The temporary name of a page save: the page file's, the time in microseconds
// and a number. A name a sweep gave it is one too.
final RegExp _pageTempName = RegExp(
  r'^(.+\.canvas)\.(\d{16})-\d+(?:-(?:recovered|conflict)-[0-9a-f]+)?\.tmp$',
);

// Page saves that began later are this process's own, or belong to another one
// that is running: they are never touched.
final int _unfinishedBefore = DateTime.now().microsecondsSinceEpoch;

extension NotebookUnfinishedSaves on Notebook {
  /// The page saves that were never finished, oldest first.
  List<UnfinishedSave> get unfinishedSaves => [
    for (final u in _unfinishedSaves)
      if (_locOfFolder(File(u.path).parent.path) == u.loc)
        UnfinishedSave(
          path: u.path,
          pageId: u.page.id,
          title: Notebook._titleOrUntitled(
            _metas[u.page.id]?.title ?? u.page.meta.title,
          ),
          time: DateTime.fromMicrosecondsSinceEpoch(u.micros),
          canAct: _mayActOnUnfinished(u),
        ),
  ];

  bool _mayActOnUnfinished(_Unfinished u) {
    final home = _loc[u.page.id];
    if (_recovery == null ||
        _isLocked(u.loc) ||
        (home != null && _isLocked(home))) {
      return false;
    }
    return recoveryLock?.check() ?? true;
  }

  // Lists the page temps of [st]'s folder, in the scan's turn at it. [sweep]: a
  // temp whose own delete was cut short is put back first.
  Future<void> _findUnfinished(PageStore st, {required bool sweep}) async {
    final dir = st.directory;
    final before = _unfinishedBefore;
    bool ours(String name) {
      final m = _pageTempName.firstMatch(name);
      return m != null && int.parse(m[2]!) < before;
    }

    final found = <String>{};
    try {
      if (sweep) {
        await sweepAsideFiles(
          dir,
          extension: '.tmp',
          only: ours,
          expect: captureCoordinationCheck([dir.path]),
          stillAllowed: () => !_disposed,
        );
      }
      if (await dir.exists()) {
        await for (final f in dir.list(followLinks: false)) {
          if (f is File && ours(_nameOfFile(f.path))) found.add(f.path);
        }
      }
    } on FileSystemException catch (e) {
      debugPrint('Looking for unfinished saves in a page folder failed: $e');
      return;
    }
    final key = Notebook._key(dir.path);
    _pageTemps.removeWhere((p) => Notebook._key(File(p).parent.path) == key);
    _pageTemps.addAll(found);
  }

  static String _nameOfFile(String path) => path.split(RegExp(r'[\\/]')).last;

  // The page a temp holds. Null: it can't be read now, is cut short, or is no
  // page of the file it was written for; it is then left alone.
  Future<_Unfinished?> _readUnfinished(String path) async {
    final loc = _locOfFolder(File(path).parent.path);
    final name = _pageTempName.firstMatch(_nameOfFile(path));
    if (loc == null || name == null || !_mayTouch(loc)) return null;
    try {
      final r = await _read(path);
      if (r is! StoredBytes) return null;
      final page = readPage(r.pageText);
      final target = name[1]!;
      final own = '${page.id}.canvas';
      if (target != own &&
          !conflictCopyOriginalNames(target).contains(own) &&
          _pathId[Notebook._key(
                '${File(path).parent.path}${Platform.pathSeparator}$target',
              )] !=
              page.id) {
        return null;
      }
      return (
        path: path,
        loc: loc,
        micros: int.parse(name[2]!),
        bytes: r.bytes,
        page: page,
      );
    } on Object {
      return null;
    }
  }

  // Looks at the temps found again: one that holds what its page file holds is
  // removed, one whose text a copy of the page or recovery holds is not listed.
  Future<void> _refreshUnfinished() async {
    if (_pageTemps.isEmpty && _unfinishedSaves.isEmpty) return;
    final run = ++_unfinishedSavesRun;
    final listed = <_Unfinished>[];
    for (final path in _pageTemps.toList()..sort()) {
      final u = await _readUnfinished(path);
      if (_disposed || run != _unfinishedSavesRun) return;
      if (u == null || await _isHeldElsewhere(u)) continue;
      listed.add(u);
    }
    if (_disposed || run != _unfinishedSavesRun) return;
    listed.sort((a, b) => a.micros.compareTo(b.micros));
    _unfinishedSaves = listed;
    notifyListeners();
  }

  Future<bool> _isHeldElsewhere(_Unfinished u) async {
    final id = u.page.id;
    final text = writePage(u.page);
    if (_recovery?.entriesOfPage(id).any((e) => e.pageText == text) ?? false) {
      return true;
    }
    // The page file: where the page is listed now, and in the temp's own folder.
    final files = <String>{};
    for (final loc in {?_loc[id], u.loc}) {
      try {
        files.add(_storeOf(loc).pathFor(id));
      } on NotebookException {
        // That folder is away.
      }
    }
    for (final file in files) {
      final r = await _read(file);
      if (r is! StoredBytes) continue;
      if (listEquals(r.bytes, u.bytes)) {
        if (_mayActOnUnfinished(u) &&
            _lockProblem() == null &&
            !_isBusy(id) &&
            !_deleteHolds(id)) {
          await _deleteTemp(u, stillRedundant: () => _readHolds(file, u.bytes));
        }
        return true;
      }
      if (_samePageText(r, text)) return true;
    }
    // The page's readable copies.
    final own = {for (final f in files) _nameOfFile(f), '$id.canvas'};
    try {
      await for (final f in File(u.path).parent.list(followLinks: false)) {
        if (f is! File ||
            !conflictCopyOriginalNames(_nameOfFile(f.path)).any(own.contains)) {
          continue;
        }
        if (_samePageText(await _read(f.path), text)) return true;
      }
    } on FileSystemException {
      // Not listed now: the save is, which loses nothing.
    }
    return false;
  }

  static bool _samePageText(StoredRead r, String text) {
    if (r is! StoredBytes) return false;
    try {
      return writePage(readPage(r.pageText)) == text;
    } on Object {
      return false;
    }
  }

  // Deletes the temp of [u] while it holds what was read. False: it is still
  // there, or changed.
  Future<bool> _deleteTemp(
    _Unfinished u, {
    bool Function()? stillRedundant,
  }) async {
    final st = _storeOf(u.loc);
    try {
      final r = await _underFolderLock(
        st,
        () => deleteFileIfMatches(
          u.path,
          bytes: u.bytes,
          stillRedundant: stillRedundant,
          expect: captureCoordinationCheck([u.path]),
        ),
      );
      if (!r.deleted && r.outcome != DeleteOutcome.absent) return false;
      _pageTemps.remove(u.path);
      return true;
    } on Object catch (e) {
      debugPrint('Deleting an unfinished save failed: $e');
      // It may be under its set-aside name: put back, so it is seen again.
      await _underFolderLock(
        st,
        () => _findUnfinished(st, sweep: true),
      ).catchError((Object _) {});
      return false;
    }
  }

  // Whether entry [e] may be merged into its page now. Keep both writes such an
  // entry (no base) and then deletes the temp: when that was cut short the temp
  // goes first, or the same text would be offered again after it landed.
  Future<bool> _tempGoneFor(RecoveryStore rec, RecoveryEntry e) async {
    if (_pageTemps.isEmpty || e.baseText != null || e.ai != null) return true;
    for (final path in _pageTemps.toList()) {
      final u = await _readUnfinished(path);
      if (u == null ||
          u.page.id != e.pageId ||
          writePage(u.page) != e.pageText) {
        continue;
      }
      if (_isLocked(u.loc) ||
          !await _deleteTemp(u, stillRedundant: () => rec.entryHoldsText(e))) {
        if (!_disposed) _backoff.schedule();
        return false;
      }
    }
    return true;
  }

  // The unfinished save listed at [path], read again. Throws if it can't be
  // acted on now.
  Future<_Unfinished> _unfinishedNow(String path) async {
    final listed = _unfinishedSaves.where((u) => u.path == path).firstOrNull;
    if (listed == null) {
      throw const NotebookException(
        'That unfinished save is not there any more.',
      );
    }
    _assertWritable(listed.loc);
    final id = listed.page.id;
    if (_loc[id] case final home?) _assertWritable(home);
    final problem = _recovery == null
        ? 'recovery is not available'
        : _lockProblem();
    if (problem != null) {
      throw NotebookException(
        "The unfinished save can't be changed now: $problem",
      );
    }
    if (_keepingUnfinished || _isBusy(id) || _deleteHolds(id)) {
      throw const NotebookException(
        'Noted is still working on this page. Try again in a moment.',
      );
    }
    final now = await _readUnfinished(path);
    if (now == null || !listEquals(now.bytes, listed.bytes)) {
      await _refreshUnfinished();
      throw const NotebookException(
        "The unfinished save has changed or can't be read now, so it was left as it is.",
      );
    }
    return now;
  }

  /// "Keep both": what the unfinished save at [path] holds is added to its page,
  /// as a copy of the page from another device would be: a box only one of them
  /// has is kept, and one that differs gets both versions.
  ///
  /// The text is always in the file or in recovery: the entry is written and read
  /// back, the file is deleted while the entry holds its text, and only then is
  /// the entry merged into the page.
  Future<void> keepUnfinishedSave(String path) async {
    final u = await _unfinishedNow(path);
    if (_keepingUnfinished) return; // a second click
    _keepingUnfinished = true;
    try {
      await _keepUnfinished(u);
    } finally {
      _keepingUnfinished = false;
      if (!_disposed) await _refreshUnfinished();
    }
  }

  Future<void> _keepUnfinished(_Unfinished u) async {
    final path = u.path;
    final rec = _recovery!;
    final id = u.page.id;
    final wasOpen = _isEditableOpen(id);
    if (wasOpen) {
      // The open page's edits must be saved or kept before the editor goes (0137).
      if (!await _leaveOpenPage(stayIfUnsafe: true)) {
        if (_disposed) return;
        _notices.add(
          "Couldn't add the unfinished save: this page's changes aren't saved yet. Try again once saving works.",
        );
        notifyListeners();
        return;
      }
      if (_disposed) return;
      if (_current?.page.id == id) _disposeCurrent();
    }
    try {
      final folder = _normalizePath(_storeOf(_loc[id] ?? u.loc).directory.path);
      final written = await rec.transaction(
        (tx) => tx.write(
          folder: folder,
          page: u.page,
          baseText: null,
          time: DateTime.fromMicrosecondsSinceEpoch(u.micros),
          freshSlot: true,
        ),
      );
      final entry = rec.indexEntries
          .where((e) => e.gen == written.gen)
          .firstOrNull;
      if (entry == null || !await rec.transaction((tx) => tx.verify(entry))) {
        throw const NotebookException(
          "The unfinished save couldn't be put in recovery, so it was left as it is.",
        );
      }
      await syncHook?.call('unfinished-kept', path);
      if (!await _deleteTemp(
        u,
        stillRedundant: () => rec.entryHoldsText(entry),
      )) {
        // Not both: the entry goes again while the file still holds the text.
        if (_readHolds(path, u.bytes)) {
          await rec.transaction((tx) => _deleteExactly(rec, tx, entry));
        }
        throw const NotebookException(
          "The unfinished save couldn't be removed, so it was left as it is. Try again in a moment.",
        );
      }
      await syncHook?.call('unfinished-removed', path);
      await _recoverPending();
    } finally {
      // Nothing else was opened meanwhile.
      if (!_disposed &&
          wasOpen &&
          _current == null &&
          _openingId == null &&
          _loc[id] != null) {
        try {
          await _openFresh(id);
        } on _OpenSuperseded {
          // A newer open owns the screen.
        }
      }
    }
  }

  /// "Delete" on the unfinished save at [path]: after asking, deletes exactly
  /// what was listed. True if it was deleted.
  Future<bool> deleteUnfinishedSave(String path) async {
    final u = await _unfinishedNow(path);
    if (!await _ask(
      UserQuestion.deleteUnfinishedSave,
      Notebook._titleOrUntitled(_metas[u.page.id]?.title ?? u.page.meta.title),
    )) {
      return false;
    }
    final gone = await _deleteTemp(await _unfinishedNow(path));
    await _refreshUnfinished();
    if (!gone) {
      throw const NotebookException(
        "The unfinished save couldn't be deleted. Try again in a moment.",
      );
    }
    return true;
  }
}
