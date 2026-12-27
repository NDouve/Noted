// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'notebook.dart';

// What the notebook asks and tells of the order of its pages' box versions
// (0315): an older file that sync puts back doesn't take the newer text away.
//
// The open page is merged as its file arrives. A closed page is taken as the
// file has it, and a repair is due a little later: a passing older file does
// nothing. A repair runs on the save chain and publishes only over the text it
// read; where it can't run now it waits for the next folder check.
class _Versions {
  _Versions(this._nb);

  final Notebook _nb;

  late final KeptVersions store = KeptVersions(
    _nb.versionsDirectory,
    now: () => _now,
    usable: () => _nb.recoveryLock?.held ?? true,
    timer: _timer,
  );

  // How long a closed page's repair waits: for a text written here, and for one
  // that another device wrote (it repairs its own first).
  static const Duration _wait = Duration(seconds: 10);
  static const Duration _waitForOthers = Duration(seconds: 60);

  // After this many repairs over one older file each further one waits, longer
  // each time.
  static const int _freeRepairs = 3;
  static const Duration _firstPause = Duration(minutes: 5);
  static const Duration _longestPause = Duration(hours: 1);

  // How long an open waits for the page's versions to be read. After that the page
  // opens as its file is, and what is read later is merged in ([_cameLate]):
  // nothing kept is lost, but an older file can be on screen until then.
  static const Duration _readLimit = Duration(seconds: 2);

  // How long a file that isn't downloaded is left alone, unless a change of it
  // is seen.
  static const Duration _awayFor = Duration(minutes: 10);

  // When each repair is due, by page id ([_clock]). One that is overdue waits for
  // the next folder check.
  final Map<String, int> _due = {};
  Timer? _next;

  // The pages whose file wasn't compared with what is known since the start, or
  // since their place was away.
  final Set<String> _unseen = {};

  // Until when the files that are not downloaded, or not there, are left alone, by
  // page id ([_clock]), and whether their pages could be written then.
  final Map<String, ({int until, bool writable})> _away = {};

  // The files looked at in places that can't be written, only for boxes encrypted
  // or sealed elsewhere: as they were then, by path.
  final Map<String, FileStamp> _purged = {};

  // What sync keeps putting back, by page id.
  final Map<String, _Pushed> _putBack = {};

  ({String folder, String id})? _pin; // the open page

  // The date and time, for what is kept; it can be set back or ahead. What waits is
  // measured by [_clock], in ms too.
  int get _now => _nb.now().millisecondsSinceEpoch;
  int get _clock => _nb.versionsClock();

  Timer _timer(Duration after, void Function() run) => _nb._spawnOutside(() => _nb.versionsTimer(after, run));

  String _folderOf(String loc) => loc == _standalone ? _nb.store.directory.path : loc;

  CodecRegistry _mergeCodecs(String id, Iterable<NotedPage> pages) => _nb._mergeCodecs(id, pages);

  // Whether page [id] is open to be edited: what is written to its file then
  // comes to its line through the page on screen.
  bool _edited(String id) {
    final c = _nb._current;
    return c != null && c.page.id == id && (!c.readOnly || _nb._leaving > 0) && _nb._preview == null;
  }

  // Starting and ending ------------------------------------------------------------

  Future<void>? _starting;

  Future<void> start() => _starting = check();

  Future<void> flush() => store.flush();

  void dispose() {
    _next?.cancel();
    store.dispose();
  }

  // The open page -------------------------------------------------------------------

  // Page [id] of [loc] is about to open: its line, read if need be, stays in
  // memory. Null when there is nothing to wait for.
  Future<void>? opening(String loc, String id) {
    final folder = _folderOf(loc);
    if (_pin != (folder: folder, id: id)) {
      _unpin();
      _pin = (folder: folder, id: id);
      store.pin(folder, id);
    }
    final line = store.read(folder, id);
    return line is Future<PageLine?> ? _inTime(line) : null;
  }

  // [line] once it is read, or null after [_readLimit]: its disk may not answer.
  Future<PageLine?> _inTime(FutureOr<PageLine?> line) {
    if (line is! Future<PageLine?>) return Future.value(line);
    final done = Completer<PageLine?>();
    final limit = _timer(_readLimit, () {
      if (!done.isCompleted) done.complete(null);
    });
    unawaited(
      line.then((line) {
        limit.cancel();
        if (!done.isCompleted) done.complete(line);
      }),
    );
    return done.future;
  }

  // The open page whose versions were not read when it opened, until they are
  // merged in, or that could not be merged with them: its saves are told as made
  // from the file.
  _Late? _late;

  // The page [late] is about took [file] in without its versions: the line hears of
  // it first when it is read, before what is saved after it.
  void _tookLate(String loc, _Late late, NotedPage file) {
    final at = _now;
    store.tell(_folderOf(loc), late.id, (line) {
      _nb._spawnOutside(() => unawaited(_cameLate(late)));
      final newest = line.newest;
      if (newest == null) return false;
      final merge = line.repair(file, _mergeCodecs(late.id, [newest, file]), fileTime: at)!;
      if (merge.lost != null) return false;
      late.merge = merge;
      return line.took(merge, at: at);
    });
  }

  // As [took], of a file that the open page took in without its line.
  void tookUntold(NotedPage file) {
    final late = _late, loc = _nb._loc[file.id];
    if (late == null || late.id != file.id || loc == null) return;
    late.failed ? purge(file) : _tookLate(loc, late, file);
  }

  // The versions of the page [late] is about were read. As a job of the save chain:
  // a save that runs was made without them.
  Future<void> _cameLate(_Late late) => _nb._inFlight(
    'older versions',
    () => _nb._afterSaves(() async {
      final c = _nb._current;
      if (_nb._disposed || late.failed || !identical(_late, late) || c == null || c.page.id != late.id) return;
      shown(c);
    }, what: 'the older versions of page ${late.id}', pages: {late.id}),
  );

  // The open page was left.
  void closed() {
    final p = _pin;
    _untold = false;
    // Its file wasn't compared with them.
    if (_late case final late?) _unseen.add(late.id);
    _late = null;
    if (p == null) return;
    _unpin();
    if (_putBack[p.id]?.until case final until?) _plan(p.id, until);
  }

  void _unpin() {
    final p = _pin;
    _pin = null;
    if (p != null) store.unpin(p.folder, p.id);
  }

  // The page in [c] is on screen as its file, dated by [stamp], has it, or as it
  // was taken in while it was read-only. When its versions here are newer, they
  // are merged in and saved like an edit. Called before anything can be typed: a
  // version typed over that the line was never told of would take the newest
  // one's place (0315).
  void shown(CanvasController c, [FileStamp? stamp]) {
    final page = c.page, id = page.id, loc = _nb._loc[id];
    if (loc == null) return;
    if (c.readOnly) {
      _untold = true;
      purge(page);
      return;
    }
    _untold = false;
    final line = store.line(_folderOf(loc), id);
    if (line == null) {
      if (_late?.id == id) return;
      _tookLate(loc, _late = _Late(id), page);
      return;
    }
    final late = _late?.id == id ? _late : null;
    if (late?.failed ?? false) return;
    _late = null;
    final newest = line.newest;
    if (newest == null) return;
    _unseen.remove(id);
    _due.remove(id);
    try {
      if (_nb.mergeOpenFailsForTest?.call() ?? false) throw StateError('test');
      final time = stamp == null ? _now : stamp.modifiedNs ~/ Duration.microsecondsPerSecond;
      if (late?.merge case final merge?) {
        // Changed here since: merged like a file that arrives.
        final file = merge.theirs, theirs = merge.page;
        final merged = mergePage(file, page, theirs, _mergeCodecs(id, [file, page, theirs]), theirsTime: time).page;
        final why = mergeLosesRecord(base: file, mine: page, theirs: theirs, merged: merged);
        if (why != null) throw StateError(why);
        if (writePage(merged) != writePage(page)) _nb._applyMerged(c, merged);
        return;
      }
      if (writePage(newest) == writePage(page)) return;
      final merge = line.repair(page, _mergeCodecs(id, [newest, page]), fileTime: time)!;
      if (merge.lost case final why?) throw StateError(why);
      final save = took(loc, merge);
      if (_isWorthWriting(merge)) _nb._applyMerged(c, merge.page, save: save);
    } on Object catch (e) {
      // The page stays as its file has it, and what is kept stays kept.
      debugPrint('Merging page $id with its newer versions failed: $e');
      _late = _Late(id)..failed = true;
    }
  }

  // The open page took a file in while it was read-only: [shown] merges it once
  // it can be typed in.
  bool _untold = false;

  void tookReadOnly() => _untold = true;

  // The page in [c] can be typed in again.
  void editable(CanvasController c) {
    if (_untold) shown(c);
  }

  // The line that a file arriving at the open page [id] is merged by, or null.
  PageLine? lineOf(String id) {
    final loc = _nb._loc[id];
    return loc == null || _late?.id == id ? null : store.line(_folderOf(loc), id);
  }

  // [merge] was taken in by the open page. Whether it is saved now: not when sync
  // keeps putting this file back.
  bool took(String loc, LineMerge merge) {
    final id = merge.page.id, at = _now;
    final pause = _isWorthWriting(merge) ? _pauseOf(id, merge) : null;
    store.tell(_folderOf(loc), id, (line) => line.took(merge, at: at), own: merge.differs ? null : false);
    if (pause == null) return true;
    _plan(id, _clock + pause.inMilliseconds);
    return false;
  }

  // What was written -------------------------------------------------------------

  // The open page was saved as [page] over [base] (null: over no file).
  void saved(String loc, NotedPage? base, NotedPage page) {
    if (_nb._loc[page.id] != loc) return; // it was deleted, or its folder removed
    final at = _now;
    _due.remove(page.id);
    _landed(page);
    // Not made from the newest versions, which weren't read yet.
    final late = _late?.id == page.id && base != null;
    store.tell(
      _folderOf(loc),
      page.id,
      (line) => late ? _wroteFrom(line, base, page, at) : line.saved(base, page, at: at),
      own: true,
    );
  }

  // This app wrote [page] to a page file that isn't open, over the text [over]
  // (null: a new file). Changes kept in recovery were [madeFrom] another page: with
  // nothing saved here since, they are the newest.
  void wrote(String loc, NotedPage page, String? over, {NotedPage? madeFrom}) {
    if (_edited(page.id)) return;
    final NotedPage? from;
    try {
      from = over == null ? null : readPage(over);
    } on Object {
      return; // nothing is known of what it was made from
    }
    final at = _now;
    _putBack.remove(page.id);
    _due.remove(page.id); // now: the line may hear of it after the next file came
    store.tell(_folderOf(loc), page.id, (line) {
      if (from == null) return line.saved(null, page, at: at);
      final was = line.newest;
      final isNext = madeFrom != null && was != null && writePage(was) == writePage(madeFrom);
      return _wroteFrom(line, isNext ? madeFrom : from, page, at);
    }, own: true);
  }

  // [page] was written over the file [from], which may not hold the newest
  // versions.
  bool _wroteFrom(PageLine line, NotedPage from, NotedPage page, int at) {
    final was = line.newest;
    var must = false;
    if (was != null && writePage(was) != writePage(from)) {
      // The file may be a newer one that nobody has looked at yet: taken in first,
      // or this write would be of versions with no known origin.
      try {
        final seen = line.repair(from, _mergeCodecs(page.id, [was, from]), fileTime: at)!;
        if (seen.lost == null && !_isWorthWriting(seen)) must = line.took(seen, at: at);
      } on Object catch (e) {
        debugPrint('Looking at the file under a write of page ${page.id} failed: $e');
      }
    }
    must = line.wrote(from, page, at: at) || must;
    // Made from a file without the newest versions: the repair merges it.
    if (line.newest case final newest? when writePage(newest) != writePage(page) && !_edited(page.id)) {
      must = (line.passing(page, at: at) ?? false) || must;
      _plan(page.id, _clock + _wait.inMilliseconds);
    }
    return must;
  }

  // Merges by the page's line: the sync engine's [theirs] into [mine], both made
  // from [base]. [mine] is the file of a page that isn't open, which may lack
  // newer versions. Null when nothing is known, or it can't be done; [told] is
  // for the merge once it stands: written, as the page [as], or null if the file
  // had it all.
  Future<({NotedPage page, void Function({NotedPage? as}) told})?> mergeClosed(
    String loc,
    NotedPage base,
    NotedPage mine,
    NotedPage theirs,
    int time,
  ) async {
    final folder = _folderOf(loc), id = mine.id;
    if (!store.knows(folder, id)) return null;
    store.pin(folder, id);
    try {
      final line = await _inTime(store.read(folder, id));
      final newest = line?.newest;
      if (line == null || newest == null) return null;
      LineMerge? first;
      var by = line, page = mine;
      if (writePage(newest) != writePage(mine)) {
        first = line.repair(mine, _mergeCodecs(id, [newest, mine]), fileTime: time);
        if (first == null || first.lost != null) return null;
        // On a copy: this line is told once the merge stands.
        by = PageLine.tryRead(line.toJson())!..took(first, at: _now);
        page = first.page;
      }
      final merge = by.merge(base, page, theirs, _mergeCodecs(id, [base, page, theirs]), theirsTime: time);
      if (merge.lost != null) return null;
      return (
        page: merge.page,
        told: ({NotedPage? as}) {
          final at = _now;
          _due.remove(id);
          store.tell(folder, id, (line) {
            final must = first != null && line.took(first, at: at);
            return line.took(merge, at: at, written: as != null) || must;
          }, own: merge.differs ? null : false);
          if (as != null && !identical(as, merge.page)) wrote(loc, as, writePage(merge.page));
        },
      );
    } on Object catch (e) {
      debugPrint('Merging what sync brought by the versions of page $id failed: $e');
      return null;
    } finally {
      store.unpin(folder, id);
    }
  }

  // As [mergeClosed], for the open page; the merge is [took] once it stands.
  LineMerge? mergeOpen(NotedPage base, NotedPage mine, NotedPage theirs, int time) {
    final line = lineOf(mine.id);
    if (line?.newest == null) return null;
    final merge = line!.merge(base, mine, theirs, _mergeCodecs(mine.id, [base, mine, theirs]), theirsTime: time);
    return merge.lost == null ? merge : null;
  }

  // A page that moves or goes ----------------------------------------------------

  // Page [id] is about to be listed in [to].
  void move(String id, String to) {
    final from = _nb._loc[id];
    if (from == null) return;
    store.move(_folderOf(from), _folderOf(to), id); // it was closed for that
  }

  void moveFolder(String from, String to) {
    store.moveFolder(from, to);
  }

  // Page [id] of [loc] was deleted here.
  void end(String loc, String id) {
    _forget(id);
    store.end(_folderOf(loc), id);
  }

  // Noted doesn't list the folder [path] any more, whose pages were [ids].
  void endFolder(String path, Iterable<String> ids) {
    ids.forEach(_forget);
    store.endFolder(path);
  }

  void _forget(String id) {
    _due.remove(id);
    _putBack.remove(id);
    _unseen.remove(id);
  }

  // A closed page -------------------------------------------------------------------

  // The file of a page that isn't open holds [file] now.
  void arrived(String loc, NotedPage file) {
    final folder = _folderOf(loc), id = file.id;
    _unseen.remove(id);
    _away.remove(id);
    if (!store.knows(folder, id)) return;
    if (store.holds(folder, id, writePage(file)) ?? true) {
      _due.remove(id);
      return;
    }
    _passes(folder, file);
    _due[id] ?? _plan(id, _clock + (store.isOwn(folder, id) ? _wait : _waitForOthers).inMilliseconds);
  }

  static bool _isClosedBox(BoxRecord box) => box.isSealed || isEncryptedBox(box);

  // The file of a page holds [file], which isn't merged now: the page can't be
  // written here. Only the store changes.
  void purge(NotedPage file) {
    if (_nb._loc[file.id] case final loc?) _passes(_folderOf(loc), file);
  }

  // [file] is on disk and isn't merged now. Another file may come before it is, so
  // what is new in it is kept in the store at once.
  void _passes(String folder, NotedPage file) {
    _forgetPlain(folder, file);
    if (!store.knows(folder, file.id)) return;
    final at = _now;
    store.tell(folder, file.id, (line) => line.passing(file, at: at));
  }

  // A box that arrives encrypted or sealed takes its earlier bytes out of the
  // line now, not when the page is repaired, which may wait for long. Nothing else
  // of the page is taken from [file].
  void _forgetPlain(String folder, NotedPage file) {
    final id = file.id, at = _now;
    final closed = [
      for (final n in file.nodes)
        if (n is BoxRecord && _isClosedBox(n)) n,
    ];
    if (closed.isEmpty || !store.knows(folder, id)) return;
    store.replace(folder, id, (line) {
      final newest = line.newest;
      if (newest == null) return (false, line);
      var page = newest;
      for (final box in closed) {
        final was = newest.node(box.id);
        if (was is BoxRecord && !_isClosedBox(was)) page = page.replaceNode(box);
      }
      if (identical(page, newest)) return (false, line);
      final before = line.toJson()!;
      final merge = line.repair(page, _mergeCodecs(id, [newest, page]), fileTime: at)!;
      final forgot = merge.lost == null ? line.took(merge, at: at) : line.saved(newest, page, at: at);
      // A write from an older file still waits for its repair, for the other boxes.
      final ids = {for (final box in closed) box.id};
      final behind = {...?before['behind'] as Map<String, Object?>?}..removeWhere((id, _) => ids.contains(id));
      final lacked = [...?before['lacked'] as List<Object?>?]..removeWhere(ids.contains);
      if (behind.isEmpty && lacked.isEmpty) return (forgot, line);
      final kept = PageLine.tryRead({...line.toJson()!, 'behind': behind, 'lacked': lacked});
      return (forgot, kept ?? line);
    });
  }

  bool _looking = false;
  bool _lookAgain = false;

  // Each folder check, beside it: nothing there waits for this one.
  void checkSoon() => _nb._spawnOutside(() => unawaited(check()));

  // What could not be repaired or compared before.
  Future<void> check() => _nb._inFlight('older versions', () async {
    if (_looking) {
      _lookAgain = true;
      return;
    }
    _looking = true;
    try {
      do {
        _lookAgain = false;
        await _lookAtFiles();
        await _runDue();
      } while (_lookAgain && !_nb._disposed);
    } finally {
      _looking = false;
    }
  });

  static const int _batch = 50;

  Future<void> _lookAtFiles() async {
    // Later than the start when another process had the files then.
    if (!store.listed) {
      await store.start();
      if (store.listed) _unseen.addAll([for (final p in store.pages) p.id]);
    }
    final looks = <String, List<_Look>>{};
    final now = _clock;
    for (final (:folder, :id) in store.pages) {
      final loc = _nb._loc[id];
      final here = loc != null && Notebook._key(_folderOf(loc)) == Notebook._key(folder);
      final writable = here && !_nb._isLocked(loc);
      if (!writable && (here || loc == null)) _unseen.add(id);
      if (_away[id] case final a? when a.until > now && a.writable == writable) continue;
      if (writable ? !_unseen.contains(id) || _nb.currentId == id : !_nb._mayTouch(here ? loc : folder)) continue;
      (looks[folder] ??= []).add((id: id, path: _pathOf(folder, here ? loc : null, id), loc: writable ? loc : null));
    }
    // Each folder on its own: a file that can't be read holds up no other folder.
    final runs = [
      for (final MapEntry(key: folder, value: all) in looks.entries)
        if (_lookingIn.add(folder))
          _nb._inFlight('older versions', () => _lookIn(folder, all)).whenComplete(() => _lookingIn.remove(folder)),
    ];
    final over = Completer<void>();
    final limit = _timer(_lookLimit, () => over.isCompleted ? null : over.complete());
    unawaited(Future.wait(runs).then<void>((_) {}, onError: (Object _) {}).whenComplete(() => over.isCompleted ? null : over.complete()));
    await over.future;
    limit.cancel();
  }

  // How long a check waits for its looks. A look that takes longer goes on.
  static const Duration _lookLimit = Duration(seconds: 5);

  // The folders whose files are looked at now.
  final Set<String> _lookingIn = {};

  Future<void> _lookIn(String folder, List<_Look> all) async {
    for (var i = 0; i < all.length; i += _batch) {
      if (_nb._disposed) return;
      final some = all.sublist(i, min(i + _batch, all.length));
      await _nb._look('versions:${Notebook._key(folder)}', () => [folder], (look) async {
        if (!_nb._gate.turn(look)) return false;
        await _lookAt(folder, some);
        return true;
      });
    }
  }

  String _pathOf(String folder, String? loc, String id) {
    try {
      if (loc != null) return _nb._storeOf(loc).pathFor(id);
    } on NotebookException {
      // Its place isn't available: by its usual name.
    }
    return '$folder${Platform.pathSeparator}$id${PageStore.extension}';
  }

  Future<void> _lookAt(String folder, List<_Look> looks) async {
    final states = await _statesOf([for (final l in looks) l.path]);
    for (final (i, (:id, :path, :loc)) in looks.indexed) {
      if (_nb._disposed) return;
      final (:away, :stamp) = states[i];
      if (away) {
        _leaveAlone(id, writable: loc != null);
        continue;
      }
      if (loc == null && stamp != null && _purged[path] == stamp) continue;
      final NotedPage? page;
      try {
        page = (await _nb._readClosedPage(id, path)).page;
      } on Object {
        continue; // the next time
      }
      if (page == null) _leaveAlone(id, writable: loc != null); // no file now
      if (page == null || page.id != id) continue;
      if (loc == null) {
        _forgetPlain(folder, page);
        if (stamp != null) _purged[path] = stamp;
      } else if (_nb._loc[id] == loc && _nb.currentId != id) {
        arrived(loc, page);
      }
    }
  }

  void _leaveAlone(String id, {required bool writable}) =>
      _away[id] = (until: _clock + _awayFor.inMilliseconds, writable: writable);

  // Whether each file isn't downloaded, and its stamp. Off the window's isolate: the
  // calls can take long.
  Future<List<({bool away, FileStamp? stamp})>> _statesOf(List<String> paths) async {
    _nb.versionFilesAskedForTest += paths.length;
    return Notebook.placeholderMarksForTest.isNotEmpty
        ? [for (final p in paths) (away: Notebook._isPlaceholder(p), stamp: fileStamp(p))]
        : await compute(_fileStates, paths);
  }

  static List<({bool away, FileStamp? stamp})> _fileStates(List<String> paths) => [
    for (final p in paths) (away: placeholderState(p) == PlaceholderState.placeholder, stamp: fileStamp(p)),
  ];

  // Runs [job] once the folder of page [id] has answered (0316).
  Future<void> _atFile(String loc, String id, Future<void> Function() job) =>
      _nb._look('versions:${Notebook._key(_folderOf(loc))}:$id', () => [_folderOf(loc)], (look) async {
        if (!_nb._gate.turn(look)) return false;
        await job();
        return true;
      });

  // The file of page [id], or null when it can't be read now. Reading one that
  // isn't downloaded would download it: that waits until something else does.
  Future<({String? text, NotedPage? page, int time})?> _read(String id, String loc) async {
    final path = _nb._storeOf(loc).pathFor(id);
    // For a limited time: this is a save-chain job, and saves in other folders wait.
    if (!await _nb._folderAnswers(_folderOf(loc))) return null;
    try {
      if ((await _statesOf([path])).single.away) {
        _leaveAlone(id, writable: true);
        return null;
      }
      return await _nb._readClosedPage(id, path);
    } on Object {
      return null;
    }
  }

  void _plan(String id, int at) {
    if (_nb._disposed) return;
    _due[id] = at;
    _arm();
  }

  // One timer, for the next repair that isn't overdue.
  void _arm() {
    _next?.cancel();
    _next = null;
    final now = _clock;
    final later = _due.values.where((at) => at > now);
    if (later.isEmpty) return;
    _next = _timer(
      Duration(milliseconds: later.reduce(min) - now),
      () => unawaited(_nb._inFlight('older versions', _runDue)),
    );
  }

  Future<void> runAllForTest() async {
    await _starting;
    _due.updateAll((_, _) => _clock);
    await _nb._inFlight('older versions', _runDue);
  }

  Future<void> _runDue() async {
    final now = _clock;
    for (final id in [
      for (final e in _due.entries)
        if (e.value <= now && (_away[e.key]?.until ?? now) <= now) e.key,
    ]) {
      if (_nb._disposed) return;
      final loc = _nb._loc[id];
      if (loc == null) {
        _due.remove(id);
        continue;
      }
      await _atFile(loc, id, () => _repair(loc, id));
    }
    if (!_nb._disposed) _arm();
  }

  // Writes the newest versions of page [id] over its file where it lacks them. A
  // repair that can't be made now stays due.
  Future<void> _repair(String loc, String id) async {
    final folder = _folderOf(loc);
    store.pin(folder, id);
    try {
      if (await _inTime(store.read(folder, id)) == null || _nb._disposed) return;
      await _nb._afterSaves(() => _repairNow(loc, folder, id), what: 'repair of page $id', pages: {id});
    } on Object catch (e) {
      debugPrint('Putting the newer versions of page $id back failed: $e');
    } finally {
      store.unpin(folder, id);
    }
  }

  // One save-chain job.
  Future<void> _repairNow(String loc, String folder, String id) async {
    if (_nb._disposed || _due[id] == null || _nb._loc[id] != loc) return;
    if (_edited(id)) {
      // On screen already: only its save was put off.
      _due.remove(id);
      _putBack[id]
        ?..until = null
        ..free = true;
      final page = _nb._current!.page;
      final known = _nb._known[Notebook._key(_nb._storeOf(loc).pathFor(id))];
      if (known == null || pageFileText(page, known) != known) _nb._pageChanged(page);
      return;
    }
    if (_mustWait(loc, id)) return;
    final seen = await _read(id, loc);
    final text = seen?.text, file = seen?.page;
    if (seen == null) return;
    final line = store.line(folder, id);
    if (line == null) return;
    final newest = line.newest;
    if (text == null || file == null || newest == null) {
      _due.remove(id);
      return;
    }
    final merge = line.repair(file, _mergeCodecs(id, [newest, file]), fileTime: seen.time)!;
    if (merge.lost case final why?) {
      debugPrint('The newer versions of page $id stay in the store: $why');
      _due.remove(id);
      return;
    }
    final at = _now;
    if (!_isWorthWriting(merge)) {
      _due.remove(id);
      store.tell(folder, id, (line) => line.took(merge, at: at), own: false);
      return;
    }
    if (_pauseOf(id, merge) case final pause?) return _plan(id, _clock + pause.inMilliseconds);
    await _nb._stewardBeforeSave(loc, merge.page, text);
    // Asked again: the lines above were awaited.
    if (_nb._disposed || _nb._loc[id] != loc || _mustWait(loc, id)) return;
    final w = await _nb._writeIfUnchangedFull(
      loc,
      merge.page,
      text,
      holdFor: id,
      onLanded: (written) {
        _due.remove(id);
        _landed(merge.page);
        store.tell(folder, id, (line) => line.took(merge, at: at, written: true));
        if (!identical(written, merge.page)) wrote(loc, written, writePage(merge.page)); // files embedded again
      },
    );
    // The file changed, the page is held, or nothing says whether it landed: the
    // next check reads the file, and works it out again from that.
    if (!w.landed) return;
    _nb._metas[id] = w.written!.meta;
    _nb._touch(loc);
    _nb._rebuildTree();
  }

  // Whether page [id] can't be written now. Changes that wait in recovery and
  // merged conflict copies that are looked at again (0183) come first.
  bool _mustWait(String loc, String id) {
    if (_nb._current?.page.id == id || _nb._openingId == id || _nb._waitingAbsentId == id) return true;
    if (_nb._isLocked(loc) || _nb._isBusy(id)) return true;
    if (_nb._consumedCopies.values.any((m) => m.pageId == id && !m.parked)) return true;
    final rec = _nb._recovery;
    return rec != null && rec.entriesFor(_normalizePath(_folderOf(loc)), id).any((e) => _nb._waitingEntry(rec, e));
  }

  // Sync that keeps doing it ------------------------------------------------------

  // Whether [merge] has something its file lacks. Two devices that sealed one box
  // each keep their own seal, and would write it over the other's without end; the
  // format is told from the rest only by the next real save.
  static bool _isWorthWriting(LineMerge merge) {
    final file = merge.theirs;
    var page = merge.page;
    for (final n in page.nodes) {
      final f = file.node(n.id);
      if (n is BoxRecord && f is BoxRecord && n.isSealed && f.isSealed) page = page.replaceNode(f);
    }
    if (writePage(page.withMeta(file.meta)) != writePage(file)) return true;
    Map<String, String> fields(PageMeta m) => {
      for (final (k, v) in m.fields.entries)
        if (k != 'format') k: v.text,
    };
    return !mapEquals(fields(page.meta), fields(file.meta));
  }

  // How long the write of [merge] waits: null (it goes ahead) but for a file that
  // sync put back after [_freeRepairs] such writes over it landed.
  Duration? _pauseOf(String id, LineMerge merge) {
    final file = KeptVersions.hashOf(writePage(merge.theirs)), mine = writePage(merge.mine);
    final now = _clock;
    var p = _putBack[id];
    if (p == null || p.file != file || p.over != mine) p = _putBack[id] = _Pushed(file, mine);
    p.next = writePage(merge.page);
    if (p.free || p.times < _freeRepairs) return null;
    final minutes = _firstPause.inMinutes << min(p.times - _freeRepairs, 4);
    final until = p.until ??= now + Duration(minutes: min(minutes, _longestPause.inMinutes)).inMilliseconds;
    if (now >= until) {
      p
        ..until = null
        ..free = true;
      return null;
    }
    if (!p.said && !_nb._notices.isClosed) {
      p.said = true;
      _nb._notices.add(
        'Sync keeps putting back an older version of ${Notebook._titleOrUntitled(merge.page.meta.title)}.',
      );
    }
    return Duration(milliseconds: until - now);
  }

  // [page] is in its file.
  void _landed(NotedPage page) {
    final p = _putBack[page.id], text = p == null ? null : writePage(page);
    if (p == null) return;
    if (text != p.next) {
      if (text != p.over) _putBack.remove(page.id);
      return;
    }
    p
      ..over = text!
      ..next = null
      ..times += 1
      ..free = false
      ..until = null;
  }
}

// A page file to look at, of a page listed at [loc], or null where only what must
// not stay is looked for.
typedef _Look = ({String id, String path, String? loc});

// The open page while its versions are not merged in.
class _Late {
  _Late(this.id);

  final String id;
  bool failed = false; // they could not be merged
  LineMerge? merge; // the last file, merged once the versions were read
}

// An older file that sync put back over a page.
class _Pushed {
  _Pushed(this.file, this.over);

  final String file; // the older file, by hash
  String over; // the page as it is here, which the file lacks
  String? next; // the page to be written over it
  int times = 0; // how often that landed
  int? until; // when the next write may be made
  bool free = false; // that time has passed
  bool said = false;
}
