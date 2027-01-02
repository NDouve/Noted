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
// Only one that holds the text of the page file is removed unasked, and the one
// the user chose Keep both for. One whose whole text is in the page file (where a
// box or the page itself was placed is no text) is not listed, and it stays.

/// A page save that was never finished, listed under "Can't open".
class UnfinishedSave {
  const UnfinishedSave({
    required this.path,
    required this.pageId,
    required this.title,
    required this.time,
    required this.canAct,
    this.pageGone = false,
    this.pageDamaged = false,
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

  /// Whether the page itself is not there any more.
  final bool pageGone;

  /// Whether the page's file is there and can't be read as a page.
  final bool pageDamaged;

  /// The date and time the save began, as the row and the question show it.
  String get when => _whenOf(time);

  static String _whenOf(DateTime time) {
    final l = time.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${l.year}-${two(l.month)}-${two(l.day)} ${two(l.hour)}:${two(l.minute)}';
  }

  /// The sidebar's explanation, ending with what can be done.
  String get tooltip => [
    'Noted stopped while it was saving "$title" on $when.',
    pageGone
        ? 'The page is not here any more.'
        : pageDamaged
        ? "The page file can't be read."
        : 'The page file holds something else.',
    if (!canAct)
      'Nothing can be changed here now, so it stays as it is.'
    else if (pageGone)
      'Keep both makes the page again. Delete removes this save.'
    else if (pageDamaged)
      'Keep both makes a page of this save, beside the damaged file. Delete removes this save.'
    else
      'Keep both adds what was in this save to the page. Where both changed the same box, you choose which to keep. '          'Delete removes this save.',
  ].join(' ');
}

// A listed unfinished save with what it was listed for. [text] is the hash of its
// page's text as this version writes it.
typedef _Unfinished = ({
  String path,
  String loc,
  int micros,
  ContentIdentity identity,
  String pageId,
  String title,
  String text,
});

// What the last read of a page file or a page temp found. Kept while the file's
// stamp is the same; where files have no stamps a temp is read once per start, and
// again before anything is done with it.
typedef _SeenPage = ({
  FileStamp? stamp,
  _Seen state,
  ContentIdentity? identity,
  String? pageId,
  String? title,
  String? text,
  Set<String>? parts,
});

enum _Seen { page, notPage, missing, notNow }

// The temporary name of a page save: the page file's, the time in microseconds
// and a number. A name a sweep gave it is one too.
final RegExp _pageTempName = RegExp(
  r'^(.+\.canvas)\.(\d{16})-\d+(?:-(?:recovered|conflict)-[0-9a-f]+)?\.tmp$',
);
final RegExp _setAsideName = RegExp(r'\.[^.]+\.cas-(?:old|verified)$');

// Page saves that began later are this process's own, or belong to another one
// that is running: they are never touched. Only one dated ahead of the clock (it
// was changed since) can't be told by its time: see [_aheadTemps].
final int _unfinishedBefore = DateTime.now().microsecondsSinceEpoch;

bool _samePath(String a, String b) => Notebook._key(a) == Notebook._key(b);
int _pathHash(String path) => Notebook._key(path).hashCode;
Set<String> _pathSet() => LinkedHashSet(equals: _samePath, hashCode: _pathHash);
Map<String, V> _pathMap<V>() =>
    LinkedHashMap(equals: _samePath, hashCode: _pathHash);

const String _unfinishedGone =
    'The file of this unfinished save is no longer there.';

// A page temp dated ahead of the clock. The save of another computer whose clock
// is ahead looks the same while it runs, so it counts as left over only when the
// file has stayed as it is for [Notebook.unfinishedAheadWait].
class _AheadTemp {
  _AheadTemp(this.stamp);

  final FileStamp? stamp;
  final Stopwatch seen = Stopwatch()..start();
  bool leftOver = false;
}

extension NotebookUnfinishedSaves on Notebook {
  /// The page saves that were never finished, oldest first.
  List<UnfinishedSave> get unfinishedSaves => [
    for (final u in _unfinishedSaves)
      if (_locOfFolder(File(u.path).parent.path) == u.loc)
        UnfinishedSave(
          path: u.path,
          pageId: u.pageId,
          title: Notebook._titleOrUntitled(_metas[u.pageId]?.title ?? u.title),
          time: DateTime.fromMicrosecondsSinceEpoch(u.micros),
          canAct: _mayActOnUnfinished(u),
          pageGone: !_loc.containsKey(u.pageId) && !_isUnreadablePage(u),
          pageDamaged: !_loc.containsKey(u.pageId) && _isUnreadablePage(u),
        ),
  ];

  /// Completes when the unfinished saves of every folder have been looked at.
  @visibleForTesting
  Future<void> get unfinishedIdleForTest async {
    while (_unfinishedLooks.isNotEmpty || _unfinishedRuns.isNotEmpty) {
      await Future.wait([..._unfinishedLooks, ..._unfinishedRuns.values]);
    }
  }

  bool _mayActOnUnfinished(_Unfinished u) {
    final home = _loc[u.pageId];
    if (_recovery == null ||
        _isLocked(u.loc) ||
        (home != null && _isLocked(home))) {
      return false;
    }
    return recoveryLock?.check() ?? true;
  }

  // Whether the page's own file is among those that can't be opened.
  bool _isUnreadablePage(_Unfinished u) {
    final file = Notebook._key(
      '${File(u.path).parent.path}${Platform.pathSeparator}${u.pageId}.canvas',
    );
    return [
      ...unreadable,
      ...?_binders[u.loc]?.unreadable,
    ].any((x) => Notebook._key(x.path) == file);
  }

  // Looks for unfinished saves in [st]'s folder after a scan of it, in a turn of
  // its own: the scan's caller applies what it found first, and nothing awaits in
  // between (a check would take up the choices the scan released).
  void _lookAfterScan(
    PageStore st, {
    required bool Function() maySweep,
    required CoordinationCheck expect,
  }) {
    final loc = _locOfFolder(st.directory.path);
    late final Future<void> look;
    look =
        _inFlight(
              'findUnfinished',
              () => _underFolderLock(st, gate: false, () async {
                if (_disposed || !_mayTouch(st.directory.path)) return;
                await _findUnfinished(st, sweep: maySweep(), expect: expect);
              }),
            )
            .then((_) async {
              await _dropPutBack();
              if (_disposed) return;
              if (loc ?? _locOfFolder(st.directory.path) case final at?) {
                _lookAtUnfinished(onlyLoc: at);
              }
            })
            .catchError((Object e) {
              debugPrint('Looking for unfinished saves failed: $e');
            })
            .whenComplete(() => _unfinishedLooks.remove(look));
    _unfinishedLooks.add(look);
  }

  // Takes the set-aside files of page temps that were put back since a scan
  // listed them from the files that can't be opened. One in a folder that doesn't
  // answer stays listed.
  Future<void> _dropPutBack() async {
    final back = <String>{};
    for (final u in [
      ..._unreadable,
      for (final f in _folders.values) ...f.unreadable,
      for (final b in _binders.values) ...b.unreadable,
    ]) {
      if (_disposed) return;
      if (_isTempAside(u) &&
          await _folderAnswers(File(u.path).parent.path) &&
          await FileSystemEntity.type(u.path, followLinks: false) ==
              FileSystemEntityType.notFound) {
        back.add(u.path);
      }
    }
    if (_disposed || back.isEmpty) return;
    var changed = false;
    List<UnreadablePage> left(List<UnreadablePage> all) {
      if (!all.any((u) => back.contains(u.path))) return all;
      changed = true;
      return [
        for (final u in all)
          if (!back.contains(u.path)) u,
      ];
    }

    _unreadable = left(_unreadable);
    for (final f in _folders.values) {
      f.unreadable = left(f.unreadable);
    }
    for (final b in _binders.values) {
      b.unreadable = left(b.unreadable);
    }
    if (changed) notifyListeners();
  }

  // Lists the page temps of [st]'s folder, in a turn at it, and the names of the
  // page's copies. [sweep]: a temp whose own delete was cut short is put back
  // first, under the coordination the scan decided with. Not at all once the
  // notebook is disposed: one held up here would go on to sweep the folder.
  Future<void> _findUnfinished(
    PageStore st, {
    required bool sweep,
    required CoordinationCheck expect,
  }) async {
    if (_disposed) return;
    final dir = st.directory;
    final before = _unfinishedBefore;
    final now = DateTime.now().microsecondsSinceEpoch;
    bool ours(String name) {
      final m = _pageTempName.firstMatch(name);
      return m != null && int.parse(m[2]!) < before;
    }

    // No save that runs on this clock began after now.
    bool ahead(String name) {
      final m = _pageTempName.firstMatch(name);
      return m != null && int.parse(m[2]!) > now;
    }

    final temps = <String>{}, asides = <String>{}, copies = <String>{};
    try {
      if (sweep) {
        await sweepAsideFiles(
          dir,
          extension: '.tmp',
          only: ours,
          expect: expect,
          stillAllowed: () => !_disposed,
        );
        if (_disposed) return;
      }
      if (await dir.exists()) {
        await for (final f in dir.list(followLinks: false)) {
          if (_disposed) return;
          if (f is! File) continue;
          final name = _nameOfFile(f.path);
          if (ours(name) || (_aheadTemps[f.path]?.leftOver ?? false)) {
            temps.add(f.path);
          } else if (ahead(name)) {
            if (!_aheadTemps.containsKey(f.path)) {
              _noteAhead(f.path, _AheadTemp(fileStamp(f.path)));
            }
          } else if (_setAsideName.hasMatch(name) &&
              ours(name.replaceFirst(_setAsideName, ''))) {
            asides.add(f.path);
          } else if (conflictCopyOriginalNames(name).isNotEmpty) {
            copies.add(f.path);
          }
        }
      }
    } on StorageBusy {
      return; // what was known stays
    } on FileSystemException catch (e) {
      debugPrint('Looking for unfinished saves in a page folder failed: $e');
      return;
    }
    final key = Notebook._key(dir.path);
    for (final (all, found) in [
      (_pageTemps, temps),
      (_pageTempAsides, asides),
      (_pageCopies, copies),
    ]) {
      all.removeWhere((p) => Notebook._key(File(p).parent.path) == key);
      if (found.isNotEmpty) all.addAll(found);
    }
  }

  // Part of each folder check: a listed save whose file is gone leaves the list,
  // and one dated ahead of the clock is listed once it is known to be left over.
  Future<void> _checkUnfinished() async {
    final again = _unfinishedSkipped.toSet();
    for (final loc in again) {
      _noteSkipped(loc, skipped: false);
    }
    for (final u in _unfinishedSaves.toList()) {
      if (_mayTouch(u.loc) &&
          await _folderAnswers(File(u.path).parent.path) &&
          !await File(u.path).exists()) {
        again.add(u.loc);
      }
      if (_disposed) return;
    }
    for (final MapEntry(key: path, value: temp)
        in _aheadTemps.entries.toList()) {
      if (temp.leftOver) continue;
      final loc = _locOfFolder(File(path).parent.path);
      if (loc == null || !_mayTouch(loc)) continue;
      if (!await _folderAnswers(File(path).parent.path)) continue;
      final there = await File(path).exists();
      if (_disposed) return;
      final stamp = fileStamp(path);
      if (!there) {
        _noteAhead(path, null);
      } else if (stamp != temp.stamp) {
        _noteAhead(path, _AheadTemp(stamp));
      } else if (temp.seen.elapsed >= unfinishedAheadWait) {
        temp.leftOver = true;
        _notePageTemp(path, there: true);
        again.add(loc);
      }
    }
    for (final loc in again) {
      _lookAtUnfinished(onlyLoc: loc);
    }
  }

  // Whether [u], listed by a scan as left over, is a page temp's set-aside file.
  bool _isTempAside(UnreadablePage u) =>
      _setAsideName.hasMatch(_nameOfFile(u.path)) &&
      _pageTempName.hasMatch(
        _nameOfFile(u.path).replaceFirst(_setAsideName, ''),
      );

  static String _nameOfFile(String path) => path.split(RegExp(r'[\\/]')).last;

  // The page made beside the page of the recovery entry [gen]; null: forgotten.
  void _noteBesidePage(String gen, bool Function()? holds) =>
      holds == null ? _besidePages.remove(gen) : _besidePages[gen] = holds;

  // What is known of the file at [path]; null, or not [there]: it is forgotten.
  void _notePageTemp(String path, {required bool there}) =>
      there ? _pageTemps.add(path) : _pageTemps.remove(path);
  void _noteAhead(String path, _AheadTemp? temp) =>
      temp == null ? _aheadTemps.remove(path) : _aheadTemps[path] = temp;
  void _noteSkipped(String loc, {required bool skipped}) =>
      skipped ? _unfinishedSkipped.add(loc) : _unfinishedSkipped.remove(loc);
  void _noteSeen(String path, _SeenPage? page) =>
      page == null ? _seenPages.remove(path) : _seenPages[path] = page;

  // The page file or page temp at [path], read only if it changed since the last
  // look, or when [fresh]. Without a stamp a page file is always read: a save may
  // have changed it, which never happens to a temp. It can't be read now while its
  // folder doesn't answer.
  Future<_SeenPage> _seePage(String path, {bool fresh = false}) async {
    final answers = await _folderAnswers(File(path).parent.path);
    final stamp = answers ? fileStamp(path) : null;
    final known = _seenPages[path];
    if (!fresh &&
        known != null &&
        known.stamp == stamp &&
        (stamp != null || _pageTempName.hasMatch(_nameOfFile(path)))) {
      return known;
    }
    _SeenPage seen(_Seen state, [ContentIdentity? identity, NotedPage? page]) =>
        (
          stamp: stamp,
          state: state,
          identity: identity,
          pageId: page?.id,
          title: page?.meta.title,
          text: page == null ? null : textHash(writePage(page)),
          parts: page == null ? null : partsOf(page),
        );
    if (!answers) return seen(_Seen.notNow);
    try {
      await syncHook?.call('unfinished-read', path);
      switch (await _read(path)) {
        case final StoredBytes r:
          final identity = ContentIdentity.ofBytes(r.bytes);
          NotedPage? page;
          try {
            page = readPage(r.pageText);
          } on Object {
            page = null; // cut short, damaged, of a newer version
          }
          final now = seen(
            page == null ? _Seen.notPage : _Seen.page,
            identity,
            page,
          );
          _noteSeen(path, now);
          return now;
        case StoredMissing():
          _noteSeen(path, null);
          return seen(_Seen.missing);
        default:
          return seen(_Seen.notNow);
      }
    } on StorageBusy {
      return seen(_Seen.notNow);
    } on FileSystemException {
      return seen(_Seen.notNow);
    }
  }

  // Whether the temp at [path] was written for a file of page [id].
  bool _tempIsOf(String path, String id) {
    final target = _pageTempName.firstMatch(
      _nameOfFile(path).replaceFirst(_setAsideName, ''),
    )?[1];
    if (target == null) return false;
    return target == '$id.canvas' ||
        conflictCopyOriginalNames(target).contains('$id.canvas') ||
        _pathId[Notebook._key(
              '${File(path).parent.path}${Platform.pathSeparator}$target',
            )] ==
            id;
  }

  static int _microsOf(String path) => int.parse(
    _pageTempName.firstMatch(
      _nameOfFile(path).replaceFirst(_setAsideName, ''),
    )![2]!,
  );

  // The page a temp holds. Null: it can't be read now, is cut short, or is no
  // page of the file it was written for; it is then left alone.
  _Unfinished? _unfinishedOf(String path, String loc, _SeenPage seen) {
    final id = seen.pageId;
    if (seen.state != _Seen.page || id == null || !_tempIsOf(path, id)) {
      return null;
    }
    return (
      path: path,
      loc: loc,
      micros: _microsOf(path),
      identity: seen.identity!,
      pageId: id,
      title: seen.title!,
      text: seen.text!,
    );
  }

  // Looks at the temps again, each folder on its own and beside whatever asked:
  // neither a replay nor the first page waits for a slow folder.
  void _lookAtUnfinished({String? onlyLoc}) {
    if (_pageTemps.isEmpty && _unfinishedSaves.isEmpty) return;
    final locs = {
      for (final p in _pageTemps) ?_locOfFolder(File(p).parent.path),
      for (final u in _unfinishedSaves) u.loc,
    };
    for (final loc in locs) {
      if (onlyLoc != null && loc != onlyLoc) continue;
      _spawnOutside(() => unawaited(_refreshUnfinished(loc)));
    }
  }

  // One look at a folder at a time; one that waits takes later requests along.
  Future<void> _refreshUnfinished(String loc) {
    if (_unfinishedWaiting[loc] case final waiting?) return waiting;
    final running = _unfinishedRuns[loc];
    late final Future<void> run;
    run = (running ?? Future<void>.value())
        .then((_) {
          if (identical(_unfinishedWaiting[loc], run)) {
            unawaited(_unfinishedWaiting.remove(loc));
          }
          return _inFlight('refreshUnfinished', () => _refreshNow(loc));
        })
        .catchError((Object e) {
          debugPrint('Looking at unfinished saves failed: $e');
        })
        .whenComplete(() {
          if (identical(_unfinishedRuns[loc], run)) {
            unawaited(_unfinishedRuns.remove(loc));
          }
        });
    if (running != null) _unfinishedWaiting[loc] = run;
    return _unfinishedRuns[loc] = run;
  }

  // One that holds what its page file holds is removed, one whose text the page,
  // a copy of it or recovery holds is not listed.
  // What is known stays while a drive doesn't answer, and the next check looks again.
  Future<void> _refreshNow(String loc) async {
    final listed = <_Unfinished>[];
    if (_mayTouch(loc) &&
        !await _folderAnswers(_storeOrFolder(loc).directory.path)) {
      _noteSkipped(loc, skipped: true);
      return;
    }
    for (final path in _pageTemps.toList()..sort()) {
      if (_disposed) return;
      if (_locOfFolder(File(path).parent.path) != loc || !_mayTouch(loc)) {
        continue;
      }
      _SeenPage? seen;
      try {
        seen = await _seePage(path);
      } on Object catch (e) {
        debugPrint('Looking at an unfinished save failed: $e'); // the others go on
      }
      if (_disposed) return;
      if (seen?.state == _Seen.missing) _notePageTemp(path, there: false);
      // One listed before that can't be read just now stays listed.
      final u = seen == null || seen.state == _Seen.notNow
          ? _unfinishedSaves.where((u) => _samePath(u.path, path)).firstOrNull
          : _unfinishedOf(path, loc, seen);
      if (u == null) continue;
      final home = _loc[u.pageId];
      if (home != null &&
          home != loc &&
          !await _folderAnswers(_storeOrFolder(home).directory.path)) {
        // Whether the page holds it can't be told.
        _noteSkipped(loc, skipped: true);
        if (_unfinishedSaves.any((x) => _samePath(x.path, path))) listed.add(u);
        continue;
      }
      try {
        if (await _isHeldElsewhere(u)) continue;
      } on Object catch (e) {
        debugPrint('Comparing an unfinished save failed: $e');
      }
      listed.add(u);
    }
    if (_disposed) return;
    final now = [
      for (final u in _unfinishedSaves)
        if (u.loc != loc) u,
      ...listed,
    ]..sort((a, b) => a.micros.compareTo(b.micros));
    if (listEquals(now, _unfinishedSaves)) return;
    _unfinishedSaves = now;
    notifyListeners();
  }

  Future<bool> _isHeldElsewhere(_Unfinished u) async {
    final id = u.pageId;
    final here = {?_loc[id], u.loc};
    final kept = _recovery?.entriesOfPage(id) ?? const <RecoveryEntry>[];
    if (kept.any((e) => here.any((loc) => !_ofOtherPage(e, loc)) && textHash(e.pageText) == u.text)) return true;
    // The page file: where the page is listed now, and in the temp's own folder.
    final files = <String>{};
    for (final loc in here) {
      try {
        files.add(_storeOf(loc).pathFor(id));
      } on NotebookException {
        // That folder is away.
      }
    }
    for (final file in files) {
      final seen = await _seePage(file);
      if (seen.identity == u.identity) {
        if (_mayActOnUnfinished(u) &&
            _lockProblem() == null &&
            !_isBusy(id) &&
            !_deleteHolds(id)) {
          await _deleteTemp(
            u,
            stillRedundant: () => _fileHolds(file, u.identity),
          );
        }
        return true;
      }
      final mine = (await _seePage(u.path)).parts;
      if (seen.pageId == id &&
          mine != null &&
          (seen.parts?.containsAll(mine) ?? false)) {
        return true;
      }
    }
    // The page's readable copies, as the last scan listed them.
    final own = {for (final f in files) _nameOfFile(f), '$id.canvas'};
    for (final copy in _pageCopies.toList()) {
      if (_locOfFolder(File(copy).parent.path) == u.loc &&
          conflictCopyOriginalNames(_nameOfFile(copy)).any(own.contains) &&
          (await _seePage(copy)).text == u.text) {
        return true;
      }
    }
    return false;
  }

  // Whether the file at [path] holds exactly what [identity] says, read now.
  bool _fileHolds(String path, ContentIdentity identity) {
    final r = _readSync(path);
    return r is StoredBytes && ContentIdentity.ofBytes(r.bytes) == identity;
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
          identity: u.identity,
          stillRedundant: stillRedundant,
          expect: captureCoordinationCheck([u.path]),
        ),
      );
      if (!r.deleted && r.outcome != DeleteOutcome.absent) return false;
      _notePageTemp(u.path, there: false);
      _noteAhead(u.path, null);
      _noteSeen(u.path, null);
      return true;
    } on StorageBusy {
      return false; // nothing was changed
    } on FileSystemException catch (e) {
      debugPrint('Deleting an unfinished save failed: $e');
      // It may be under its set-aside name: put back, so it is seen again.
      await _putTempsBack(st);
      return false;
    }
  }

  Future<void> _putTempsBack(PageStore st) async {
    try {
      await _underFolderLock(
        st,
        () => _findUnfinished(
          st,
          sweep: true,
          expect: captureCoordinationCheck([st.directory.path]),
        ),
      );
    } on StorageBusy {
      // The next scan does it.
    } on FileSystemException {
      // The next scan does it.
    }
  }

  // Whether entry [e] may be merged into its page now. Keep both writes an entry
  // with no base and then deletes the temp: when that was cut short the temp goes
  // first, or the same text would be offered again after it landed. Its entry is
  // known by the time: the one in the temp's name, to the microsecond (an entry a
  // failed save writes has the time it was written).
  Future<bool> _tempGoneFor(RecoveryStore rec, RecoveryEntry e) async {
    if (e.baseText != null || e.ai != null) return true;
    // Its temp may be one that the last scans have still to look for.
    await Future.wait(_unfinishedLooks.toList());
    if (_disposed) return false;
    bool its(String path) =>
        _microsOf(path) == e.time.microsecondsSinceEpoch &&
        _tempIsOf(path, e.pageId);
    bool wait() {
      if (!_disposed) _backoff.schedule();
      return false;
    }

    for (final path in _pageTempAsides.where(its).toList()) {
      final loc = _locOfFolder(File(path).parent.path);
      if (loc == null || _isLocked(loc)) return wait();
      await _putTempsBack(_storeOf(loc));
      if (_pageTempAsides.contains(path)) return wait();
    }
    for (final path in _pageTemps.where(its).toList()) {
      final loc = _locOfFolder(File(path).parent.path);
      if (loc == null || _isLocked(loc)) return wait();
      final seen = await _seePage(path, fresh: true);
      if (seen.state == _Seen.missing) {
        _notePageTemp(path, there: false);
        continue;
      }
      // While it can't be read it may hold what the entry holds.
      if (seen.state == _Seen.notNow) return wait();
      final u = _unfinishedOf(path, loc, seen);
      if (u == null || u.text != textHash(e.pageText)) continue;
      if (!await _deleteTemp(u, stillRedundant: () => rec.entryHoldsText(e))) {
        return wait();
      }
    }
    return true;
  }

  // The unfinished save listed at [path], read again. Throws if it can't be
  // acted on now.
  Future<_Unfinished> _unfinishedNow(String path) async {
    // A caller may spell the path its own way (`C:/pages/./x` for `C:\pages\x`).
    final asked = File(path).absolute.uri.normalizePath().toFilePath();
    final listed = _unfinishedSaves
        .where((u) => _samePath(u.path, path) || _samePath(u.path, asked))
        .firstOrNull;
    if (listed == null) {
      throw const NotebookException(_unfinishedGone);
    }
    _assertWritable(listed.loc);
    final id = listed.pageId;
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
    final now = await _seePage(listed.path, fresh: true);
    if (now.identity != listed.identity) {
      await _refreshUnfinished(listed.loc);
      throw NotebookException(
        now.state == _Seen.missing ? _unfinishedGone : "The unfinished save has changed or can't be read now, so it was left as it is.",
      );
    }
    return listed;
  }

  /// "Keep both": what the unfinished save at [path] holds is added to its page,
  /// as a copy of the page from another device would be: a box only one of them
  /// has is kept, and one that differs gets both versions.
  ///
  /// The text is always in the file or in recovery: the entry is written and read
  /// back, the file is deleted while the entry holds its text, and only then is
  /// the entry merged into the page. A title, a line or a page field the page has
  /// not is not merged: a page of the save is made beside it first.
  ///
  /// Nothing can be merged into a page file that is damaged: the save then becomes
  /// a page file beside it, which the page is shown from; the damaged file stays.
  Future<void> keepUnfinishedSave(String path) async {
    final u = await _unfinishedNow(path);
    if (_keepingUnfinished) return; // a second click
    _keepingUnfinished = true;
    try {
      await _keepUnfinished(u);
    } finally {
      _keepingUnfinished = false;
      if (!_disposed) await _refreshUnfinished(u.loc);
    }
  }

  Future<void> _keepUnfinished(_Unfinished u) async {
    final path = u.path;
    final rec = _recovery!;
    final id = u.pageId;
    // Read once more: the text that goes to recovery is the text that is deleted.
    final read = await _read(path);
    if (read is StoredMissing) {
      throw const NotebookException(_unfinishedGone);
    }
    if (read is! StoredBytes ||
        ContentIdentity.ofBytes(read.bytes) != u.identity) {
      throw const NotebookException(
        "The unfinished save has changed or can't be read now, so it was left as it is.",
      );
    }
    final page = readPage(read.pageText);
    final st = _storeOf(_loc[id] ?? u.loc);
    final there = await _seePage(st.pathFor(id), fresh: true);
    if (there.state == _Seen.notNow) {
      throw const NotebookException(
        "The page's file can't be read right now. Try again in a moment.",
      );
    }
    if (there.state == _Seen.notPage ||
        (there.state == _Seen.page && there.pageId != id)) {
      // A page of a newer version is not damaged: nothing older goes beside it.
      try {
        if (await _read(st.pathFor(id)) case StoredBytes(:final pageText)) {
          readPage(pageText);
        }
      } on UnsupportedPageFormatException {
        throw const NotebookException(
          'This page is from a newer version of Noted, so the unfinished save was left as it is.',
        );
      } on Object {
        // Damaged.
      }
      return _keepBesideDamaged(u, page, st);
    }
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
      final beside = await _keepBesidePage(u, page);
      final folder = _normalizePath(_storeOf(_loc[id] ?? u.loc).directory.path);
      final written = await rec.transaction(
        (tx) => tx.write(
          folder: folder,
          page: page,
          baseText: null,
          time: DateTime.fromMicrosecondsSinceEpoch(u.micros),
          freshSlot: true,
        ),
      );
      final entry = rec.indexEntries
          .where((e) => e.key == written.key)
          .firstOrNull;
      if (entry == null || !await rec.transaction((tx) => tx.verify(entry))) {
        throw const NotebookException(
          "The unfinished save couldn't be put in recovery, so it was left as it is.",
        );
      }
      if (beside != null) _noteBesidePage(entry.key, beside);
      await syncHook?.call('unfinished-kept', path);
      if (!await _deleteTemp(
        u,
        stillRedundant: () =>
            rec.entryHoldsText(entry) && (beside?.call() ?? true),
      )) {
        // Not both: the entry goes again, only while the file holds the text at
        // the unlink.
        bool held() => _fileHolds(path, u.identity);
        if (held() &&
            await rec.transaction((tx) => _deleteExactly(rec, tx, entry, stillHeld: held))) {
          throw const NotebookException(
            "The unfinished save couldn't be removed, so it was left as it is. Try again in a moment.",
          );
        }
        _backoff.schedule();
        throw const NotebookException(
          'The unfinished save is kept in recovery, and is added to the page when its file can be removed.',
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

  // Where [saved] holds a title, a line or a page field its page has not: a new
  // page of it beside that page, with its files, since the merge adds only boxes.
  // Made as a page from a template is: new ids, and nothing it grants an AI.
  // Returns whether the new file still holds it; null: none is needed.
  Future<bool Function()?> _keepBesidePage(_Unfinished u, NotedPage saved) async {
    final id = u.pageId;
    final loc = _loc[id] ?? u.loc;
    switch (await _read(_storeOf(loc).pathFor(id))) {
      case StoredMissing():
        return null; // the page is made again, with all of it
      case StoredBytes(:final pageText):
        final now = readPage(pageText);
        if (!hasMoreThanBoxes(saved, now)) return null;
        return _makeBesidePage(saved, now, loc, u.loc);
      default:
        throw const NotebookException(
          "The page's file can't be read right now. Try again in a moment.",
        );
    }
  }

  // What must hold when the entry [e] of a replay goes, beside [held]. [now] is
  // the page file that takes its place, which another writer may have put there
  // since Keep both looked: a title, a line or a page field of [e] that it has
  // not is on a page beside it first, made here if none is. An entry with a base
  // was merged with those; an AI write has only boxes; a merged copy's own are
  // settled by its merge, also while its mark is still being set.
  Future<_PageCheck> _heldWithBeside(
    RecoveryEntry e,
    String loc,
    NotedPage now,
    String label,
    _PageCheck held,
  ) async {
    if (e.baseText != null || e.ai != null || e.consumed != null || !hasMoreThanBoxes(e.page, now)) return held;
    var beside = _besidePages[e.key];
    if (beside == null || !beside()) {
      try {
        beside =
            await _besidePageOf(e.page, loc) ??
            await _makeBesidePage(e.page, now, loc, loc);
      } on NotebookException catch (ex) {
        if (!_disposed) _backoff.schedule();
        throw _ReplayFailure(
          "the title, lines or page settings kept for $label can't be put on a page of their own just now",
          detail: ex.message,
          transient: true,
        );
      }
      _noteBesidePage(e.key, beside);
    }
    final there = beside;
    return (path: held.path, holds: () => held.holds() && there());
  }

  // The page made of [saved] in [loc] before a restart, if it is still as it was
  // made: whether it still is.
  Future<bool Function()?> _besidePageOf(NotedPage saved, String loc) async {
    final st = _storeOf(loc);
    for (final MapEntry(key: id, value: meta) in _metas.entries.toList()) {
      if (id == saved.id || _loc[id] != loc || meta.title != saved.meta.title) continue;
      final path = st.pathFor(id);
      if (await _read(path) case StoredBytes(:final pageText)) {
        final page = Notebook._tryRead(pageText);
        if (page != null && isPageMadeOf(page, saved)) return _pageHolds(path, pageText).holds;
      }
    }
    return null;
  }

  // Makes the page of [_keepBesidePage] beside the page that is [now] in [loc].
  // The files it shows are in that page's folder there and in [savedIn].
  Future<bool Function()> _makeBesidePage(
    NotedPage saved,
    NotedPage now,
    String loc,
    String savedIn,
  ) async {
    final id = saved.id;
    final st = _storeOf(loc);
    final copy =
        NotedTemplate.forPage(
          name: saved.meta.title,
          page: withoutCopiedSettings(
            saved.withMeta(
              stricterAiAccess(
                saved.meta,
                now.meta,
                topOfChain: _topOfChain(loc, now),
              ),
            ),
            modules.codecs,
            skipTypes: _typesOffUnder(id, [now.meta]),
            dropTypes: const {stewardBoxTypeId, stewardInboxTypeId},
          ),
        ).instantiatePage(
          parentId: now.meta.parentId,
          order: _treeOf(loc).nextOrder(now.meta.parentId),
        );
    // Its files first: they are in the page's folder.
    final files = AttachmentCopy();
    var writing = false; // from here the page may be there even if its write fails (0196)
    final from = {_assetsDir(loc, id).path, _assetsDir(savedIn, id).path};
    try {
      for (final dir in from.map(Directory.new)) {
        if (!dir.existsSync()) continue;
        final (:held, :unreadable) = _notDownloadedIn([dir]);
        if (held.isNotEmpty) throw _downloadRefusal(held, unreadable: unreadable);
        await _copyDirNotify(
          dir,
          _assetsDir(loc, copy.id),
          'the new page',
          'the page',
          sourceLoc: loc,
          into: files,
        );
      }
      await _copyRefusal(files);
      writing = true;
      await _writeNewPage(loc, copy);
    } on Object catch (e) {
      await removeCreated(files, allow: () => !writing || !_pageMayBeIn(st.directory, copy.id));
      final out = _keptReport(e, [files]);
      if (out is NotebookException) throw out;
      debugPrint('Making a page of an unfinished save failed: $e');
      throw const NotebookException(
        "A page for the unfinished save couldn't be written, so it was left as it is.",
      );
    }
    _touch(loc);
    _metas[copy.id] = copy.meta;
    _loc[copy.id] = loc;
    _rebuildTree();
    final holds = _pageHolds(st.pathFor(copy.id), writePage(copy)).holds;
    if (!holds()) {
      throw const NotebookException(
        "The page made of the unfinished save couldn't be read back, so the save was left as it is.",
      );
    }
    _notices.add(
      'The title, lines or page settings of the unfinished save differ, so it was also added as a page of its own: '
      '"${Notebook._titleOrUntitled(copy.meta.title)}".',
    );
    return holds;
  }

  // The text is in the temp until the new file holds it.
  Future<void> _keepBesideDamaged(
    _Unfinished u,
    NotedPage page,
    PageStore st,
  ) async {
    if (_current?.page.id == u.pageId) {
      throw const NotebookException(
        "This page is open and its file can't be read. Open another page, then try again.",
      );
    }
    final copy = await _publishConflictCopy(st, page);
    if (copy == null) {
      throw const NotebookException(
        "The unfinished save couldn't be written beside the damaged file, so it was left as it is.",
      );
    }
    _pageCopies.add(copy);
    final text = writePage(page);
    if (!await _deleteTemp(u, stillRedundant: _pageHolds(copy, text).holds)) {
      debugPrint('An unfinished save stays beside the page made of it.');
    }
    await adoptUnlistedPageFile(copy, u.pageId, asked: false);
    // A check of the new file may have listed it first: the page is still read
    // from it, not from the damaged one.
    if (_pathId[Notebook._key(copy)] == u.pageId &&
        Notebook._key(st.pathFor(u.pageId)) != Notebook._key(copy)) {
      st.adopt(u.pageId, copy);
      _adoptedFiles[u.pageId] = copy;
    }
  }

  /// "Delete" on the unfinished save at [path]: after asking, deletes exactly
  /// what was listed then. True if it was deleted.
  Future<bool> deleteUnfinishedSave(String path) async {
    final u = await _unfinishedNow(path);
    if (!await _ask(
      UserQuestion.deleteUnfinishedSave,
      '"${Notebook._titleOrUntitled(_metas[u.pageId]?.title ?? u.title)}" on '
      '${UnfinishedSave._whenOf(DateTime.fromMicrosecondsSinceEpoch(u.micros))}',
    )) {
      return false;
    }
    // Another save may have been listed at that path while the question was open.
    if ((await _unfinishedNow(path)).identity != u.identity) {
      throw const NotebookException(
        'The unfinished save has changed, so it was left as it is.',
      );
    }
    final gone = await _deleteTemp(u);
    await _refreshUnfinished(u.loc);
    if (!gone) {
      throw const NotebookException(
        "The unfinished save couldn't be deleted. Try again in a moment.",
      );
    }
    return true;
  }
}
