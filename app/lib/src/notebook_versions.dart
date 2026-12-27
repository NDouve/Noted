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

  // How long an open waits for the page's versions to be read. After that nothing
  // is known of it: told later, they could be merged over what was typed meanwhile.
  static const Duration _readLimit = Duration(seconds: 2);

  // When each repair is due (ms), by page id. One that is overdue waits for the
  // next folder check.
  final Map<String, int> _due = {};
  Timer? _next;

  // The pages whose file wasn't compared with what is known since the start, or
  // since their place was away.
  final Set<String> _unseen = {};

  // What sync keeps putting back, by page id.
  final Map<String, _Pushed> _putBack = {};

  ({String folder, String id})? _pin; // the open page

  int get _now => _nb.now().millisecondsSinceEpoch;

  Timer _timer(Duration after, void Function() run) => _nb._spawnOutside(() => _nb.versionsTimer(after, run));

  String _folderOf(String loc) => loc == _standalone ? _nb.store.directory.path : loc;

  // Whether page [id] is open to be edited: what is written to its file then
  // comes to its line through the page on screen.
  bool _edited(String id) {
    final c = _nb._current;
    return c != null && c.page.id == id && (!c.readOnly || _nb._leaving > 0) && _nb._preview == null;
  }

  // Starting and ending ------------------------------------------------------------

  Future<void>? _starting;

  Future<void> start() => _starting = _start();

  Future<void> _start() async {
    await store.start();
    _unseen.addAll(store.ids);
    await check();
  }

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
    if (line is! Future<PageLine?>) return null;
    return line.timeout(
      _readLimit,
      onTimeout: () {
        debugPrint('Reading the older versions of page $id took too long');
        store.end(folder, id);
        return null;
      },
    );
  }

  // The open page was left.
  void closed() {
    final p = _pin;
    _untold = false;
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
      return;
    }
    _untold = false;
    final line = store.line(_folderOf(loc), id);
    final newest = line?.newest;
    if (newest == null) return;
    _unseen.remove(id);
    _due.remove(id);
    if (writePage(newest) == writePage(page)) return;
    try {
      final time = stamp == null ? _now : stamp.modifiedNs ~/ Duration.microsecondsPerSecond;
      final merge = line!.repair(page, _nb._mergeCodecs(id, [newest, page]), fileTime: time)!;
      if (merge.lost case final why?) throw StateError(why);
      final save = took(loc, merge);
      if (_isWorthWriting(merge)) _nb._applyMerged(c, merge.page, save: save);
    } on Object catch (e) {
      // Nothing is known then, as for a page never saved here.
      debugPrint('Merging page $id with its newer versions failed: $e');
      store.end(_folderOf(loc), id);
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
    return loc == null ? null : store.line(_folderOf(loc), id);
  }

  // [merge] was taken in by the open page. Whether it is saved now: not when sync
  // keeps putting this file back.
  bool took(String loc, LineMerge merge) {
    final id = merge.page.id, at = _now;
    final pause = _isWorthWriting(merge) ? _pauseOf(id, merge) : null;
    store.tell(_folderOf(loc), id, (line) => line.took(merge, at: at), own: merge.differs ? null : false);
    if (pause == null) return true;
    _plan(id, at + pause.inMilliseconds);
    return false;
  }

  // What was written -------------------------------------------------------------

  // The open page was saved as [page] over [base] (null: over no file).
  void saved(String loc, NotedPage? base, NotedPage page) {
    if (_nb._loc[page.id] != loc) return; // it was deleted, or its folder removed
    final at = _now;
    _due.remove(page.id);
    if (_putBack[page.id] case final p? when p.over != writePage(page)) _putBack.remove(page.id);
    store.tell(_folderOf(loc), page.id, (line) => line.saved(base, page, at: at), own: true);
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
      final was = line.newest;
      final isNext = madeFrom != null && was != null && writePage(was) == writePage(madeFrom);
      var must = false;
      if (from != null && was != null && !isNext && writePage(was) != writePage(from)) {
        // The file may be a newer one that nobody has looked at yet: taken in first,
        // or this write would be of versions with no known origin.
        final seen = line.repair(from, _nb._mergeCodecs(page.id, [was, from]), fileTime: at)!;
        if (seen.lost == null && !_isWorthWriting(seen)) must = line.took(seen, at: at);
      }
      must = (from == null ? line.saved(null, page, at: at) : line.wrote(isNext ? madeFrom : from, page, at: at)) || must;
      // Made from a file without the newest versions: the repair merges it.
      if (line.newest case final newest? when writePage(newest) != writePage(page)) {
        _plan(page.id, at + _wait.inMilliseconds);
      }
      return must;
    }, own: true);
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
      final line = await store.read(folder, id);
      final newest = line?.newest;
      if (line == null || newest == null) return null;
      LineMerge? first;
      var by = line, page = mine;
      if (writePage(newest) != writePage(mine)) {
        first = line.repair(mine, _nb._mergeCodecs(id, [newest, mine]), fileTime: time);
        if (first == null || first.lost != null) return null;
        // On a copy: this line is told once the merge stands.
        by = PageLine.tryRead(line.toJson())!..took(first, at: _now);
        page = first.page;
      }
      final merge = by.merge(base, page, theirs, _nb._mergeCodecs(id, [base, page, theirs]), theirsTime: time);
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
    final merge = line!.merge(base, mine, theirs, _nb._mergeCodecs(mine.id, [base, mine, theirs]), theirsTime: time);
    return merge.lost == null ? merge : null;
  }

  // A page that moves or goes ----------------------------------------------------

  // Page [id] is about to be listed in [to].
  void move(String id, String to) {
    final from = _nb._loc[id];
    if (from == null) return;
    store.move(_folderOf(from), _folderOf(to), id);
    if (_pin == (folder: _folderOf(from), id: id)) _pin = (folder: _folderOf(to), id: id);
  }

  void moveFolder(String from, String to) {
    store.moveFolder(from, to);
    if (_pin case (:final folder, :final id) when folder == from) _pin = (folder: to, id: id);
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
    if (!store.knows(folder, id)) return;
    if (store.holds(folder, id, writePage(file)) ?? true) {
      _due.remove(id);
      return;
    }
    if (file.nodes.any((n) => n is BoxRecord && _isClosedBox(n))) _forgetPlain(folder, file);
    _due[id] ?? _plan(id, _now + (store.isOwn(folder, id) ? _wait : _waitForOthers).inMilliseconds);
  }

  static bool _isClosedBox(BoxRecord box) => box.isSealed || isEncryptedBox(box);

  // A box that arrives encrypted or sealed takes its earlier bytes out of the
  // line now, not when the repair runs, which may wait for long.
  void _forgetPlain(String folder, NotedPage file) {
    final id = file.id, at = _now;
    store.tell(folder, id, (line) {
      final newest = line.newest;
      final plain =
          newest != null &&
          file.nodes.any((n) {
            final was = newest.node(n.id);
            return n is BoxRecord && _isClosedBox(n) && was is BoxRecord && !_isClosedBox(was);
          });
      if (!plain) return false;
      final json = line.toJson()!;
      final merge = line.repair(file, _nb._mergeCodecs(id, [newest, file]), fileTime: at)!;
      // A write from an older file waits for its repair: the line can't take a
      // file in before it, so nothing is known from here on.
      if (merge.lost != null || json['behind'] != null || json['lacked'] != null) {
        throw StateError('taken as the file has it');
      }
      return line.took(merge, at: at);
    });
  }

  // Each folder check: what could not be repaired or compared before.
  Future<void> check() => _nb._inFlight('older versions', () async {
    for (final id in store.ids) {
      final loc = _nb._loc[id];
      if (loc == null || _nb._isLocked(loc)) _unseen.add(id);
    }
    for (final id in _unseen.toList()) {
      if (_nb._disposed) return;
      final loc = _nb._loc[id];
      if (loc == null || _nb._isLocked(loc) || _nb.currentId == id) continue;
      if (!store.knows(_folderOf(loc), id)) {
        _unseen.remove(id);
        continue;
      }
      await _atFile(loc, id, () async {
        final seen = await _read(id, loc);
        if (seen?.page case final page? when _nb._loc[id] == loc && _nb.currentId != id) arrived(loc, page);
      });
    }
    await _runDue();
  });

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
    await Notebook._driveAnswers(path);
    try {
      if (Notebook.placeholderMarksForTest.isNotEmpty
          ? Notebook._isPlaceholder(path)
          : await compute(placeholderState, path) == PlaceholderState.placeholder) {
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
    final now = _now;
    final later = _due.values.where((at) => at > now);
    if (later.isEmpty) return;
    _next = _timer(
      Duration(milliseconds: later.reduce(min) - now),
      () => unawaited(_nb._inFlight('older versions', _runDue)),
    );
  }

  Future<void> runAllForTest() async {
    await _starting;
    _due.updateAll((_, _) => _now);
    await _nb._inFlight('older versions', _runDue);
  }

  Future<void> _runDue() async {
    final now = _now;
    for (final id in [
      for (final e in _due.entries)
        if (e.value <= now) e.key,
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
      await store.read(folder, id);
      if (_nb._disposed) return;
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
      _putBack[id]?.until = null;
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
    final newest = line?.newest;
    if (text == null || file == null || newest == null) {
      _due.remove(id);
      return;
    }
    final merge = line!.repair(file, _nb._mergeCodecs(id, [newest, file]), fileTime: seen.time)!;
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
    if (_pauseOf(id, merge) case final pause?) return _plan(id, at + pause.inMilliseconds);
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
    if (_nb._isLocked(loc) || _nb._heldAt(loc) || _nb._isBusy(id) || _nb._deleteHolds(id)) return true;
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
  // sync put back [_freeRepairs] times over the same page.
  Duration? _pauseOf(String id, LineMerge merge) {
    final file = KeptVersions.hashOf(writePage(merge.theirs));
    final now = _now;
    var p = _putBack[id];
    if (p == null || p.file != file || p.over != writePage(merge.mine)) {
      p = _putBack[id] = _Pushed(file, writePage(merge.page));
      return null;
    }
    p.over = writePage(merge.page);
    if (p.until case final until?) {
      if (now < until) return Duration(milliseconds: until - now);
      p.until = null;
      return null;
    }
    if (++p.times <= _freeRepairs) return null;
    final minutes = _firstPause.inMinutes << min(p.times - _freeRepairs - 1, 4);
    final pause = Duration(minutes: min(minutes, _longestPause.inMinutes));
    p.until = now + pause.inMilliseconds;
    if (p.times == _freeRepairs + 1 && !_nb._notices.isClosed) {
      _nb._notices.add(
        'Sync keeps putting back an older version of ${Notebook._titleOrUntitled(merge.page.meta.title)}.',
      );
    }
    return pause;
  }
}

// An older file that sync put back over a page.
class _Pushed {
  _Pushed(this.file, this.over);

  final String file; // the older file, by hash
  String over; // the page as it was written over it
  int times = 1;
  int? until; // when the next write may be made
}
