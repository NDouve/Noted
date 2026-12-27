// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:flutter/foundation.dart' show compute, debugPrint;
import 'package:noted_core/noted_core.dart';

import 'device_storage.dart';
import 'recovery_store.dart' show recoveryLocationKey;

/// The folder of [KeptVersions]: `versions`, beside the recovery folder.
Directory versionsDirectoryBeside(Directory recovery) =>
    Directory('${recovery.absolute.parent.path}${Platform.pathSeparator}versions');

/// The order of the box versions ([PageLine]) of the pages saved on this device,
/// kept for 30 days (0315): one file per page, on this device only.
///
/// A file `<hash of folder and page id>.versions` is two lines of JSON. The first
/// says whose it is: `format`, `folder` (as recovery stores it), `id`, `savedAt`
/// (the last save here), `text` (the hash of the newest page text), `own`
/// (whether that text was written here) and `oldest` (when the longest replaced
/// version was). The second is [PageLine.toJson].
///
/// What can't be read is nothing known, never an error; a damaged file goes. Every file call is
/// asynchronous and runs in this store's own queue, which touches no page's
/// folder. With no [directory] everything is in memory only.
class KeptVersions {
  KeptVersions(this.directory, {required this.now, this.usable = _yes, this.timer = Timer.new});

  /// Null: nothing is written.
  final Directory? directory;

  /// The time, in ms since the epoch.
  final int Function() now;

  /// Whether this process may write the files (it owns recovery).
  final bool Function() usable;

  /// Makes the timer of a write that waits.
  final Timer Function(Duration, void Function()) timer;

  /// The least time between two writes of a page that is being edited.
  static const Duration writeEvery = Duration(seconds: 30);

  /// The most bytes all files hold; the page not saved here for longest goes first.
  static const int totalLimit = 50 * 1024 * 1024;

  /// A page with a longer text is kept in memory only.
  static const int pageLimit = 10 * 1024 * 1024;

  static const int _format = 1;
  static const String _ext = '.versions';
  static bool _yes() => true;

  final Map<String, _Record> _records = {}; // in memory, by file name without its ending
  final Map<String, _OnDisk> _files = {}; // by the same name
  final Set<String> _mustGo = {}; // paths of files that must not stay and could not be deleted

  // Folders that got another name (null: that are gone) before the files were
  // listed, as they are stored: what is found under the old one goes with it.
  final List<({String from, String? to})> _early = [];

  // The last job that changes each file, by name: only a read of that file waits.
  final Map<String, Future<void>> _changes = {};
  final Set<Future<void>> _reads = {};
  bool _listed = false;
  bool _disposed = false;
  int _jobs = 0;
  int _temps = 0;
  Future<void> _queue = Future<void>.value();

  bool get _stores => directory != null && usable();

  /// What is written or read now, or null.
  String? get busy => _jobs == 0 ? null : 'older versions being kept';

  /// The hash that [holds] compares a page's text by.
  static String hashOf(String text) => contentHash(utf8.encode(text)).substring(0, 32);

  // ---------------------------------------------------------------------------
  // What is known.

  /// Lists the files: what is past its limit goes, and so do temporary files a
  /// stop left, which may hold what must not stay. Nothing until this process may
  /// use them: called again then.
  Future<void> start() => _stores && !_listed ? _run(_list) : Future<void>.value();

  /// Whether the files are listed, so [pages] has all.
  bool get listed => _listed;

  /// The pages something is known of, and their folders.
  Set<({String folder, String id})> get pages => {
    for (final r in _records.values)
      if (r.line?.newest != null) (folder: resolveStoredPath(r.folder), id: r.id),
    for (final f in _files.values)
      if (f.folder case final folder?) (folder: resolveStoredPath(folder), id: f.id!),
  };

  /// Whether something is known of the page [id] in [folder].
  bool knows(String folder, String id) {
    final name = _nameOf(folder, id);
    return _records[name]?.line?.newest != null || _files[name]?.text != null;
  }

  /// Whether [text] is the page in its newest versions here; null when nothing
  /// is known of it. False while that isn't read yet, but told more.
  bool? holds(String folder, String id, String text) {
    final name = _nameOf(folder, id);
    if (_records[name]?.line case final line?) {
      final page = line.newest;
      return page == null ? null : writePage(page) == text;
    }
    final kept = _files[name]?.text;
    if (_records[name] case final r? when r.waiting.isNotEmpty) return false; // the file is behind
    return kept == null ? null : kept == hashOf(text);
  }

  /// Whether the newest text of the page was written on this device.
  bool isOwn(String folder, String id) {
    final name = _nameOf(folder, id);
    return _records[name]?.own ?? _files[name]?.own ?? false;
  }

  /// The line of the page when it is in memory, as for a page that is [pin]ned.
  PageLine? line(String folder, String id) => _records[_nameOf(folder, id)]?.line;

  /// The line of a [pin]ned page, read if need be, before what waits for other
  /// files; null when the page ended meanwhile, or when its file can't be read now:
  /// that is tried again, and what is [tell]d waits for it.
  FutureOr<PageLine?> read(String folder, String id) {
    final r = _record(folder, id);
    if (r.line case final line?) return line;
    final c = Completer<PageLine?>();
    r.readers.add(c);
    _load(r, again: true);
    return c.future;
  }

  /// Keeps the page's line in memory, from now or once it is read, until as many
  /// [unpin]s: the open page.
  void pin(String folder, String id) {
    final r = _record(folder, id)..pins += 1;
    if (r.line == null) _load(r);
  }

  /// Ends a [pin]; the page was left, so what is not written yet is written.
  void unpin(String folder, String id) {
    final r = _records[_nameOf(folder, id)];
    if (r == null || r.pins == 0) return;
    r.pins--;
    if (r.dirty) {
      _writeSoon(r);
    } else {
      _rest(r);
    }
  }

  /// Tells the page's line of a save or of a file taken in, now if it is in
  /// memory, else in order once it is read. [change] returns whether bytes were
  /// forgotten that must not stay in the file either (it is then written at
  /// once). [own]: whether the newest text is this device's now; null: as it was.
  /// Null: it changed nothing, so nothing is written. Never throws and never waits.
  void tell(String folder, String id, bool? Function(PageLine line) change, {bool? own}) =>
      replace(folder, id, (line) => (change(line), line), own: own);

  /// As [tell], for a change that gives another line in place of this one.
  void replace(String folder, String id, (bool?, PageLine) Function(PageLine line) change, {bool? own}) {
    final r = _record(folder, id);
    void run(PageLine line) {
      final before = line.newest;
      var must = false;
      try {
        final (forgot, next) = change(line);
        if (forgot == null) return;
        must = forgot;
        r.line = next;
      } on Object catch (e) {
        // Nothing is known then, on disk neither.
        debugPrint('Keeping the older versions of page $id failed: ${e.runtimeType}');
        r.line = PageLine();
        _dropFile(r.name);
        return;
      }
      if (own != null && (own || !identical(before, r.line?.newest))) r.own = own;
      _changed(r, must: must);
    }

    if (r.line case final line?) {
      run(line);
    } else {
      r.waiting.add(run);
      _load(r);
    }
  }

  // ---------------------------------------------------------------------------
  // A page that moves or ends.

  /// The page [id] is in the folder [to] now, with what is known of it.
  void move(String from, String to, String id) {
    final name = _nameOf(from, id), next = _nameOf(to, id);
    if (name == next) return;
    if (_records[name] == null && _files[name] == null && (_listed || !_stores)) return;
    final r = _record(from, id);
    if (r.line == null) _load(r);
    _records.remove(name);
    _files.remove(name);
    _files.remove(next);
    final there = _records.remove(next);
    if (there != null) {
      there.close();
      r.pins += there.pins;
    }
    r
      ..folder = _stored(to)
      ..name = next
      ..dirty = true;
    _records[next] = r;
    if (r.line != null) _writeMoved(r); // else once it is read
  }

  // [r] has another name than the file it was read from ([_Record.source]), which
  // goes once the new one is written.
  void _writeMoved(_Record r) {
    final name = r.name;
    if (!_stores) {
      r.source = name;
      return;
    }
    unawaited(
      _run(() async {
        if (!identical(_records[name], r) || r.source == name) return;
        await _write(r);
        _rest(r);
      }, of: [r.source, name]),
    );
  }

  /// [move]s every page of the folder [from] to [to]: the folder has another name.
  void moveFolder(String from, String to) {
    if (_stores && !_listed) _early.add((from: _stored(from), to: _stored(to)));
    for (final id in _idsIn(from)) {
      move(from, to, id);
    }
  }

  /// Forgets the page [id] of [folder]: it was deleted here.
  void end(String folder, String id) {
    final name = _nameOf(folder, id);
    final r = _records.remove(name);
    if (r != null) {
      r.close();
      // Still open: it starts again.
      if (r.pins > 0) {
        _records[name] = _Record(name, r.folder, id)
          ..pins = r.pins
          ..line = PageLine();
      }
    }
    if (r != null || _files.containsKey(name) || !_listed) _dropFile(name);
    if (r != null && r.source != name) _dropFile(r.source);
  }

  /// Forgets every page of [folder]: Noted doesn't list it any more.
  void endFolder(String folder) {
    if (_stores && !_listed) _early.add((from: _stored(folder), to: null));
    for (final id in _idsIn(folder)) {
      end(folder, id);
    }
  }

  Set<String> _idsIn(String folder) {
    final key = _keyOf(_stored(folder));
    return {
      for (final r in _records.values)
        if (_keyOf(r.folder) == key) r.id,
      for (final f in _files.values)
        if (f.folder != null && _keyOf(f.folder!) == key) f.id!,
    };
  }

  // ---------------------------------------------------------------------------
  // Writing.

  /// Writes what is not written yet: the app is hidden or quits.
  Future<void> flush() async {
    _writeAll();
    await _queue;
    for (final r in _records.values.toList()) {
      if (r.line == null && r.waiting.isNotEmpty) _load(r, again: true);
    }
    await Future.wait(_reads.toList());
    _writeAll(); // what was told while it was read
    await _queue;
  }

  /// Ends the timers: what is not written yet is written now.
  void dispose() {
    _disposed = true;
    _writeAll();
  }

  void _writeAll() {
    for (final r in _records.values.toList()) {
      r.timer?.cancel();
      r.timer = null;
      if (r.dirty) _writeSoon(r);
    }
  }

  void _changed(_Record r, {required bool must}) {
    r.dirty = true;
    if (!_stores) return _forgetOld();
    r.must |= must;
    final last = r.wroteAt;
    final wait = last == null ? 0 : last + writeEvery.inMilliseconds - now();
    if (r.must || _disposed || wait <= 0 || wait > writeEvery.inMilliseconds) {
      _writeSoon(r);
    } else {
      r.timer ??= timer(Duration(milliseconds: wait), () => _writeSoon(r));
    }
  }

  void _writeSoon(_Record r) {
    r.timer?.cancel();
    r.timer = null;
    if (!_stores || r.queued) return;
    r.queued = true;
    unawaited(
      _run(() async {
        r.queued = false; // a change from here on is another write
        if (!identical(_records[r.name], r) || !r.dirty) return;
        await _write(r);
        await _clean();
        _rest(r);
      }, of: [r.name]),
    );
  }

  Future<void> _write(_Record r) async {
    final line = r.line;
    if (line == null) return; // what waits for it writes
    final name = r.name, must = r.must;
    line.prune(now());
    final json = line.toJson();
    r
      ..dirty = false
      ..must = false
      ..wroteAt = now();
    final source = r.source;
    // The file it had before a move.
    Future<void> dropSource() async {
      if (source == name) return;
      await _deleteFile(source);
      if (r.source == source) r.source = name;
    }

    if (json == null) return dropSource();
    final text = writePage(line.newest!);
    if (r.large = text.length > pageLimit) {
      await dropSource();
      return _deleteFile(name);
    }
    final file = _OnDisk(r.folder, r.id, line.savedAt, null, r.own, _oldestIn(json));
    r.writing = true;
    try {
      await _put(name, file, json, text);
      if (identical(_records[name], r)) _files[name] = file;
      await dropSource();
    } on Object catch (e) {
      debugPrint('Writing the older versions of page ${r.id} failed: $e');
      r.dirty = true;
      // Bytes that must not stay: then the file goes, and is tried until it does.
      if (must) {
        await dropSource();
        await _deleteFile(name);
      }
      if (!_disposed) r.timer ??= timer(writeEvery, () => _writeSoon(r));
    } finally {
      r.writing = false;
    }
  }

  // By recovery's rules: a file of its own, renamed over the last one, and never
  // through a link. [text] is the newest page in [json].
  Future<void> _put(String name, _OnDisk file, Map<String, Object?> json, String text) async {
    final dir = directory!;
    switch (await FileSystemEntity.type(dir.path, followLinks: false)) {
      case FileSystemEntityType.directory:
        break;
      case FileSystemEntityType.notFound:
        await dir.create(recursive: true);
      default:
        throw FileSystemException('the folder of older versions is not a folder', dir.path);
    }
    final target = _fileOf(name);
    final there = await FileSystemEntity.type(target.path, followLinks: false);
    if (there != FileSystemEntityType.file && there != FileSystemEntityType.notFound) {
      throw FileSystemException('something else is in its place', target.path);
    }
    // Off the window's isolate when it takes long.
    final all = (file.toJson(), json, text);
    final (hash, bytes) = text.length > _bigText ? await compute(_encoded, all) : _encoded(all);
    file
      ..text = hash
      ..size = bytes.length;
    final temp = File('${target.path}.${DateTime.now().microsecondsSinceEpoch}-${_temps++}.tmp');
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(target.path);
      _mustGo.remove(target.path);
    } on Object {
      await _deletePath(temp.path);
      rethrow;
    }
  }

  static const int _bigText = 256 * 1024;

  // The bytes of a file, and the hash of the page text that its first line has.
  static (String, Uint8List) _encoded((Map<String, Object?>, Map<String, Object?>, String) all) {
    final (head, json, text) = all;
    final hash = hashOf(text);
    return (hash, utf8.encode('${jsonEncode({...head, 'text': hash})}\n${jsonEncode(json)}\n'));
  }

  // The file of [name] goes in its turn.
  void _dropFile(String name) {
    _files.remove(name);
    if (_stores) unawaited(_run(() => _deleteFile(name), of: [name]));
  }

  Future<void> _deleteFile(String name) {
    _files.remove(name);
    return _deletePath(_fileOf(name).path);
  }

  Future<void> _deletePath(String path) async {
    try {
      if (await FileSystemEntity.type(path, followLinks: false) == FileSystemEntityType.file) await File(path).delete();
      _mustGo.remove(path);
    } on Object catch (e) {
      _mustGo.add(path); // tried again at each write
      debugPrint('Deleting older versions failed: $e');
    }
  }

  // What is past its limit goes.
  Future<void> _clean() async {
    for (final path in _mustGo.toList()) {
      await _deletePath(path);
    }
    if (_clockFits) {
      _forgetOld();
      final oldest = now() - PageLine.keepFor.inMilliseconds;
      for (final MapEntry(key: name, value: f) in _files.entries.toList()) {
        if (f.savedAt < oldest) {
          await _deleteFile(name);
        } else if ((f.oldest ?? oldest) < oldest) {
          await _writeAgain(name, f);
        }
      }
    }
    var bytes = _files.values.fold(0, (n, f) => n + f.size);
    if (bytes <= totalLimit) return;
    final order = _files.entries.toList()..sort((a, b) => a.value.savedAt.compareTo(b.value.savedAt));
    for (final MapEntry(key: name, value: f) in order) {
      if (bytes <= totalLimit) break;
      bytes -= f.size;
      await _deleteFile(name);
    }
  }

  // Whether something was saved here within a day before now. A clock that is far
  // ahead at one start would make every version look too old: nothing goes for its
  // age until the next save.
  bool get _clockFits {
    final since = now() - Duration.millisecondsPerDay;
    return _files.values.any((f) => f.folder != null && f.savedAt >= since) ||
        _records.values.any((r) => r.line?.newest != null && r.line!.savedAt >= since);
  }

  // Writes the file of [name] without the versions that are too old.
  Future<void> _writeAgain(String name, _OnDisk f) async {
    if (_records[name] case final r? when r.line != null) return _write(r);
    final PageLine? line;
    try {
      line = (await _readFile(name))?.line;
    } on FileSystemException {
      return; // the next time
    }
    if (line == null) return;
    line.prune(now());
    final json = line.toJson()!;
    final next = _OnDisk(f.folder, f.id, f.savedAt, null, f.own, _oldestIn(json));
    try {
      await _put(name, next, json, writePage(line.newest!));
      if (identical(_files[name], f)) _files[name] = next;
    } on Object catch (e) {
      debugPrint('Writing older versions again failed: $e');
    }
  }

  // Lines in memory of pages not saved here for too long.
  void _forgetOld() {
    for (final MapEntry(key: name, value: r) in _records.entries.toList()) {
      final line = r.line;
      if (line == null || line.newest == null || !line.expired(now())) continue;
      r
        ..line = PageLine()
        ..dirty = false;
      if (r.pins == 0) _records.remove(name);
    }
  }

  // A line that is written and that nobody holds leaves the memory.
  void _rest(_Record r) {
    if (r.pins > 0 || r.dirty || r.writing || r.line == null || !identical(_records[r.name], r)) return;
    if (r.line!.newest != null && (r.large || !_stores)) return;
    if (_stores && _mustGo.contains(_fileOf(r.name).path)) return;
    r.close();
    _records.remove(r.name);
  }

  // ---------------------------------------------------------------------------
  // Reading.

  _Record _record(String folder, String id) {
    final name = _nameOf(folder, id);
    return _records[name] ??= _Record(name, _stored(folder), id)..own = _files[name]?.own ?? false;
  }

  // A read that failed is tried again after [writeEvery], or with [again] now.
  void _load(_Record r, {bool again = false}) {
    if (r.line != null || r.loading || r.timer != null && !again) return;
    final name = r.source;
    if (!_stores) {
      r.apart = directory != null;
      return _loaded(r, PageLine());
    }
    if (_listed && !_files.containsKey(name)) return _loaded(r, PageLine());
    r.timer?.cancel();
    r
      ..timer = null
      ..loading = true;
    final early = [..._early.reversed];
    final read = _busyWith(() async {
      await _changes[name];
      ({PageLine line, bool own})? kept;
      try {
        kept = await _readFile(name);
        // Its folder got another name before the files were listed.
        for (final e in early) {
          if (kept != null || e.to == null || _keyOf(e.to!) != _keyOf(r.folder)) continue;
          final old = _nameOf(e.from, r.id);
          kept = await _readFile(old);
          if (kept != null) r.source = old;
        }
      } on FileSystemException catch (e) {
        // Its versions stay as they are, and nothing is written over them.
        debugPrint('Older versions could not be read: $e');
        r.loading = false;
        r.answer();
        if (!_disposed && identical(_records[r.name], r)) r.timer = timer(writeEvery, () => _load(r, again: true));
        return;
      }
      if (kept != null) r.own = kept.own;
      _loaded(r, kept?.line ?? PageLine());
    });
    _reads.add(read);
    unawaited(read.whenComplete(() => _reads.remove(read)));
  }

  void _loaded(_Record r, PageLine line) {
    r
      ..loading = false
      ..line = line;
    if (r.source != r.name && identical(_records[r.name], r)) _writeMoved(r);
    final waiting = [...r.waiting];
    r.waiting.clear();
    for (final change in waiting) {
      change(r.line!);
    }
    r.answer();
    _rest(r);
  }

  // The line in the file of [name]; null when it is gone, damaged, of another
  // format or another page's. Throws a [FileSystemException] when it can't be read.
  Future<({PageLine line, bool own})?> _readFile(String name) async {
    try {
      final file = _fileOf(name);
      if (await FileSystemEntity.type(file.path, followLinks: false) != FileSystemEntityType.file) return null;
      final text = utf8.decode(await file.readAsBytes());
      final cut = text.indexOf('\n');
      final head = _OnDisk.parse(cut < 0 ? '' : text.substring(0, cut));
      if (head.folder == null) throw const _NotOurs();
      final line = PageLine.tryRead(jsonDecode(text.substring(cut + 1)));
      final page = line?.newest;
      if (line == null ||
          page == null ||
          _nameOf(head.folder!, page.id) != name ||
          hashOf(writePage(page)) != head.text) {
        throw const FormatException('damaged');
      }
      return (line: line, own: head.own);
    } on PathNotFoundException {
      return null;
    } on FileSystemException {
      rethrow;
    } on Object catch (e) {
      debugPrint('Older versions could not be read: ${e is FormatException ? 'damaged' : e}');
      _files[name]?.text = null;
      // It may hold what must not stay, and nothing here can tell.
      if (e is FormatException) await _deleteFile(name);
      return null;
    }
  }

  Future<void> _list() async {
    final dir = directory!;
    if (await FileSystemEntity.type(dir.path, followLinks: false) == FileSystemEntityType.directory) {
      await for (final e in dir.list(followLinks: false)) {
        final name = e.path.split(RegExp(r'[\\/]')).last;
        if (e is! File) continue;
        if (name.endsWith('.tmp') && name.contains('$_ext.')) {
          await _deletePath(e.path);
        } else if (name.endsWith(_ext)) {
          final stem = name.substring(0, name.length - _ext.length);
          if (_files.containsKey(stem)) continue;
          final head = await _headOf(e, stem);
          head == null ? await _deletePath(e.path) : _files[stem] ??= head;
        }
      }
    }
    _listed = true;
    for (final (:from, :to) in _early) {
      for (final id in _idsIn(from)) {
        final here = to == null ? null : _records[_nameOf(to, id)];
        if (to == null) {
          end(from, id);
        } else if (here == null) {
          move(from, to, id);
        } else if (here.line != null && here.source == here.name) {
          end(from, id); // at its new place already: only the old file is left
        }
      }
    }
    _early.clear();
    // Told before this process could use the files: joined to what they hold.
    for (final r in _records.values.where((r) => r.apart).toList()) {
      r.apart = false;
      final page = r.line?.newest;
      if (page == null || !_files.containsKey(r.name)) {
        if (page != null) _writeSoon(r);
        continue;
      }
      r.line = null;
      tell(r.folder, r.id, (line) {
        final merge = line.repair(page, CodecRegistry(), fileTime: now());
        return merge == null ? line.saved(null, page, at: now()) : merge.lost == null && line.took(merge, at: now());
      }, own: r.own);
    }
    await _clean();
  }

  // What the first line of [f] says: null when it is damaged. A file that can't be
  // read, or of another format, goes 30 days after it was written.
  Future<_OnDisk?> _headOf(File f, String name) async {
    var size = 0, time = 0;
    try {
      final stat = await f.stat();
      size = stat.size;
      time = stat.modified.millisecondsSinceEpoch;
      final start = BytesBuilder(copy: false);
      await for (final part in f.openRead(0, 1 << 16)) {
        start.add(part);
      }
      final bytes = start.takeBytes();
      final cut = bytes.indexOf(10);
      final head = _OnDisk.parse(cut < 0 ? '' : utf8.decode(bytes.sublist(0, cut)));
      if (head.folder != null) return _nameOf(head.folder!, head.id!) == name ? (head..size = size) : null;
    } on FormatException {
      return null;
    } on Object catch (e) {
      debugPrint('Older versions could not be read: $e');
    }
    return _OnDisk(null, null, time, null, false, null)..size = size;
  }

  // ---------------------------------------------------------------------------

  // Runs [job] after those before it, one at a time. It changes the files [of].
  Future<void> _run(Future<void> Function() job, {List<String> of = const []}) {
    final before = _queue;
    final done = _queue = _busyWith(() => before.then((_) => job()));
    for (final name in of) {
      _changes[name] = done;
    }
    unawaited(done.whenComplete(() => _changes.removeWhere((_, last) => identical(last, done))));
    return done;
  }

  Future<void> _busyWith(Future<void> Function() job) async {
    _jobs++;
    try {
      await job();
    } on Object catch (e) {
      debugPrint('Keeping older versions failed: $e');
    } finally {
      _jobs--;
    }
  }

  // When the longest replaced version in a [PageLine.toJson] was replaced.
  static int? _oldestIn(Object? json) {
    int? oldest;
    void look(Object? v) {
      if (v is Map<String, Object?>) {
        if (v['replaced'] case final int at when at < (oldest ?? at + 1)) oldest = at;
        v.values.forEach(look);
      } else if (v is List<Object?>) {
        v.forEach(look);
      }
    }

    look(json);
    return oldest;
  }

  File _fileOf(String name) => File('${directory!.path}${Platform.pathSeparator}$name$_ext');

  static String _stored(String folder) => storedPath(resolveStoredPath(folder));

  static String _keyOf(String stored) =>
      isDocumentsForm(stored) ? (Platform.isWindows ? stored.toLowerCase() : stored) : recoveryLocationKey(stored);

  static String _nameOf(String folder, String id) => hashOf(jsonEncode([_keyOf(_stored(folder)), id]));
}

// A page's line in memory.
class _Record {
  _Record(this.name, this.folder, this.id) : source = name;

  String name;
  String source; // the name of the file that has it: the one before a move, until it is written
  bool apart = false; // made while this process might not use the files
  String folder; // as it is stored
  final String id;
  PageLine? line; // null until its file was read
  bool own = false;
  bool loading = false;
  final List<void Function(PageLine line)> waiting = [];
  final List<Completer<PageLine?>> readers = [];
  int pins = 0;
  bool dirty = false;
  bool must = false; // the file holds bytes that must not stay
  bool queued = false;
  bool writing = false;
  bool large = false;
  int? wroteAt;
  Timer? timer; // of the next write, or read

  void close() {
    timer?.cancel();
    timer = null;
    waiting.clear();
    line = null;
    answer();
  }

  void answer() {
    final all = [...readers];
    readers.clear();
    for (final c in all) {
      c.complete(line);
    }
  }
}

// What the first line of a file says. Without a folder: it says nothing.
class _OnDisk {
  _OnDisk(this.folder, this.id, this.savedAt, this.text, this.own, this.oldest);

  final String? folder;
  final String? id;
  final int savedAt;
  String? text;
  final bool own;
  final int? oldest;
  int size = 0;

  Map<String, Object?> toJson() => {
    'format': KeptVersions._format,
    'folder': folder,
    'id': id,
    'savedAt': savedAt,
    'text': text,
    'own': own,
    'oldest': ?oldest,
  };

  // Throws a [FormatException] for a damaged one; one of another format says nothing.
  static _OnDisk parse(String text) {
    final o = jsonDecode(text);
    if (o is Map<String, Object?> && o['format'] is int && o['format'] != KeptVersions._format) {
      return _OnDisk(null, null, 0, null, false, null);
    }
    return switch (o) {
      {
        'format': KeptVersions._format,
        'folder': final String folder,
        'id': final String id,
        'savedAt': final int at,
        'text': final String hash,
      } =>
        _OnDisk(folder, id, at, hash, o['own'] == true, o['oldest'] is int ? o['oldest']! as int : null),
      _ => throw const FormatException('damaged'),
    };
  }
}

class _NotOurs implements Exception {
  const _NotOurs();
  @override
  String toString() => 'of another format';
}
