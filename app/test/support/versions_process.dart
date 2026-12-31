// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// One process of the versions model: every file operation of what runs in it is
// done at once and answered on the next turn of the event loop, in the order it
// was asked for, and every timer runs on a clock the test holds. So a run is the
// same each time, no wait depends on the machine, and the process can be ended
// at any file operation: from there on nothing it asks for is done or answered.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

final class VersionsProcess {
  VersionsProcess(this.clock) {
    final zone = Zone.current.fork(
      specification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, f) =>
            duration <= Duration.zero ? _soon(f) : _HeldTimer(this, clock.now.add(duration), (_) => f(), null),
        createPeriodicTimer: (self, parent, zone, period, f) =>
            _HeldTimer(this, clock.now.add(period), f, period),
        handleUncaughtError: (self, parent, zone, error, stack) => uncaught.add('$error\n$stack'),
        print: (self, parent, zone, line) => prints.add(line),
      ),
    );
    _zone = zone.run(() => IOOverrides.runWithIOOverrides(() => Zone.current, _Io(this)));
  }

  final HeldClock clock;
  late final Zone _zone;
  final List<String> uncaught = [];
  final List<String> prints = [];

  /// The timers that wait for the clock.
  final List<_HeldTimer> _timers = [];
  int _asked = 0;
  int _soonCount = 0;

  bool get isDead => _isDead;
  bool _isDead = false;
  int? _left;
  bool _doesLast = false;

  /// Whether a write to a path fails, as in a folder that can't be written.
  bool Function(String path)? refusesWrite;

  /// Whether a write to a path never gets an answer, as in a folder on a server
  /// that went away.
  bool Function(String path)? hangsWrite;

  /// The time a file written in the process gets; null: the machine's own.
  DateTime? Function(String path)? timeOfWrite;

  void _stamp(File f) {
    final time = timeOfWrite?.call(f.path);
    if (time != null && f.existsSync()) f.setLastModifiedSync(time);
  }

  /// Ends the process [operations] file operations from now. [doesLast]: the
  /// last one is done, though its answer never comes.
  void dieAfter(int operations, {required bool doesLast}) {
    _left = operations;
    _doesLast = doesLast;
  }

  /// Runs [job] in the process. An error it throws comes back as an error here;
  /// null when the process ended first ([isDead]).
  Future<T?> run<T>(Future<T> Function() job) async {
    Object? error;
    StackTrace? trace;
    T? value;
    var done = false;
    _zone.run(() {
      Future<T>.sync(job).then(
        (v) {
          value = v;
          done = true;
        },
        onError: (Object e, StackTrace s) {
          error = e;
          trace = s;
          done = true;
        },
      );
    });
    await settle(() => done ? null : 'the job runs');
    if (error != null) Error.throwWithStackTrace(error!, trace!);
    if (!done && !_isDead) throw StateError('a job never ended');
    return value;
  }

  /// Runs [job], which waits for nothing, in the process.
  T sync<T>(T Function() job) => _zone.run(job);

  /// Lets everything asked for be answered, then moves the clock from timer to
  /// timer while [busy] says there is work left. Returns what is left when
  /// nothing more can happen, else null.
  Future<String?> settle(String? Function() busy) async {
    final end = clock.now.add(const Duration(minutes: 20));
    while (true) {
      await drain();
      if (_isDead) return null;
      final what = busy();
      if (what == null) return null;
      if (_timers.isEmpty) return what;
      if (clock.now.isAfter(end)) return 'still after 20 minutes: $what';
      _fireNext();
    }
  }

  /// Lets [by] pass, and every timer that falls in it.
  Future<void> pass(Duration by) async {
    final end = clock.now.add(by);
    while (true) {
      await drain();
      if (_isDead) return;
      if (_timers.isEmpty || _next.due.isAfter(end)) break;
      _fireNext();
    }
    if (end.isAfter(clock.now)) clock.now = end;
  }

  _HeldTimer get _next => _timers.reduce((a, b) => b.due.isBefore(a.due) ? b : a);

  void _fireNext() {
    final t = _next;
    if (t.due.isAfter(clock.now)) clock.now = t.due;
    t._fire();
  }

  /// Waits until every file operation asked for is answered.
  Future<void> drain() async {
    var quiet = 0;
    while (quiet < 2) {
      final c = Completer<void>();
      Zone.root.createTimer(Duration.zero, c.complete);
      await c.future;
      quiet = _asked == 0 && _soonCount == 0 ? quiet + 1 : 0;
    }
  }

  /// Forgets every timer: the process is gone.
  void end() {
    _isDead = true;
    _timers.clear();
  }

  Timer _soon(void Function() f) {
    _soonCount++;
    return _SoonTimer(this, f);
  }

  // Asks for a file operation: [job] is done and answered in turn.
  Future<T> _ask<T>(T Function() job) {
    final c = Completer<T>();
    _asked++;
    Zone.root.createTimer(Duration.zero, () {
      _asked--;
      if (_isDead) return;
      final left = _left;
      if (left != null) {
        if (left <= 0) {
          _isDead = true;
          if (!_doesLast) return;
        }
        _left = left - 1;
      }
      final T value;
      try {
        value = job();
      } on Object catch (e, s) {
        if (!_isDead) c.completeError(e, s);
        return;
      }
      if (!_isDead) c.complete(value);
    });
    return c.future;
  }

  void _checkWrite(String path) {
    if (refusesWrite?.call(path) ?? false) {
      throw FileSystemException('Cannot write', path, const OSError('Permission denied', 13));
    }
  }
}

/// The time in every process of a run.
final class HeldClock {
  HeldClock(this.now);

  DateTime now;
}

final class _SoonTimer implements Timer {
  _SoonTimer(this._p, void Function() f) {
    _t = Zone.root.createTimer(Duration.zero, () {
      _p._soonCount--;
      if (!_p._isDead) f();
    });
  }

  final VersionsProcess _p;
  late final Timer _t;

  @override
  void cancel() {
    if (_t.isActive) _p._soonCount--;
    _t.cancel();
  }

  @override
  bool get isActive => _t.isActive;

  @override
  int get tick => _t.tick;
}

final class _HeldTimer implements Timer {
  _HeldTimer(this._p, this.due, this._f, this._period) {
    _p._timers.add(this);
  }

  final VersionsProcess _p;
  DateTime due;
  final void Function(Timer) _f;
  final Duration? _period;

  @override
  int tick = 0;

  void _fire() {
    tick++;
    final period = _period;
    if (period == null) {
      _p._timers.remove(this);
    } else {
      due = due.add(period);
    }
    _f(this);
  }

  @override
  void cancel() => _p._timers.remove(this);

  @override
  bool get isActive => _p._timers.contains(this);
}

base class _Io extends IOOverrides {
  _Io(this._p);

  final VersionsProcess _p;

  @override
  File createFile(String path) => _File(super.createFile(path), _p);

  @override
  Directory createDirectory(String path) => _Folder(super.createDirectory(path), _p);

  @override
  Future<FileStat> stat(String path) => _p._ask(() => super.statSync(path));

  @override
  Future<FileSystemEntityType> fseGetType(String path, bool followLinks) =>
      _p._ask(() => super.fseGetTypeSync(path, followLinks));
}

// A file whose slow operations are done at once and answered in turn. A write is
// never forced to the disk: the folders live as long as the run.
class _File implements File {
  _File(this._f, this._p);

  final File _f;
  final VersionsProcess _p;

  Future<T> _write<T>(T Function() job, [String? target]) {
    if (_p.hangsWrite?.call(target ?? _f.path) ?? false) return Completer<T>().future;
    return _p._ask(() => _writeSync(job, target));
  }

  T _writeSync<T>(T Function() job, [String? target]) {
    _p._checkWrite(target ?? _f.path);
    return job();
  }

  // As [_writeSync], for a job that writes the text of a file.
  T _fillSync<T>(T Function() job, [File? target]) => _writeSync(() {
    final out = job();
    _p._stamp(target ?? _f);
    return out;
  }, target?.path);

  @override
  String get path => _f.path;
  @override
  Uri get uri => _f.uri;
  @override
  bool get isAbsolute => _f.isAbsolute;
  @override
  File get absolute => _File(_f.absolute, _p);
  @override
  Directory get parent => _Folder(_f.parent, _p);

  @override
  Future<String> readAsString({Encoding encoding = utf8}) => _p._ask(() => _f.readAsStringSync(encoding: encoding));
  @override
  String readAsStringSync({Encoding encoding = utf8}) => _f.readAsStringSync(encoding: encoding);
  @override
  Future<Uint8List> readAsBytes() => _p._ask(_f.readAsBytesSync);
  @override
  Uint8List readAsBytesSync() => _f.readAsBytesSync();
  @override
  Future<List<String>> readAsLines({Encoding encoding = utf8}) => _p._ask(() => _f.readAsLinesSync(encoding: encoding));
  @override
  List<String> readAsLinesSync({Encoding encoding = utf8}) => _f.readAsLinesSync(encoding: encoding);
  @override
  Stream<List<int>> openRead([int? start, int? end]) => Stream.fromFuture(
    _p._ask(() {
      final all = _f.readAsBytesSync();
      return all.sublist(start ?? 0, end ?? all.length);
    }),
  );
  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      mode == FileMode.read ? _p._ask(() => _Open(_f.openSync(mode: mode), _p)) : _write(() => _Open(_f.openSync(mode: mode), _p, _f));
  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) =>
      _Open(_f.openSync(mode: mode), _p, mode == FileMode.read ? null : _f);

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => _write(() {
    _f.writeAsStringSync(contents, mode: mode, encoding: encoding);
    _p._stamp(_f);
    return this;
  });
  @override
  void writeAsStringSync(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => _fillSync(() => _f.writeAsStringSync(contents, mode: mode, encoding: encoding));
  @override
  Future<File> writeAsBytes(List<int> bytes, {FileMode mode = FileMode.write, bool flush = false}) => _write(() {
    _f.writeAsBytesSync(bytes, mode: mode);
    _p._stamp(_f);
    return this;
  });
  @override
  void writeAsBytesSync(List<int> bytes, {FileMode mode = FileMode.write, bool flush = false}) =>
      _fillSync(() => _f.writeAsBytesSync(bytes, mode: mode));

  @override
  Future<File> rename(String newPath) => _write(() => _File(_f.renameSync(newPath), _p), newPath);
  @override
  File renameSync(String newPath) => _writeSync(() => _File(_f.renameSync(newPath), _p), newPath);
  @override
  Future<File> copy(String newPath) => _write(() {
    final to = _f.copySync(newPath);
    _p._stamp(to);
    return _File(to, _p);
  }, newPath);
  @override
  File copySync(String newPath) => _fillSync(() => _File(_f.copySync(newPath), _p), File(newPath));
  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) => _write(() {
    _f.createSync(recursive: recursive, exclusive: exclusive);
    return this;
  });
  @override
  void createSync({bool recursive = false, bool exclusive = false}) =>
      _writeSync(() => _f.createSync(recursive: recursive, exclusive: exclusive));
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) => _write(() {
    _f.deleteSync(recursive: recursive);
    return this;
  });
  @override
  void deleteSync({bool recursive = false}) => _writeSync(() => _f.deleteSync(recursive: recursive));

  @override
  Future<int> length() => _p._ask(_f.lengthSync);
  @override
  int lengthSync() => _f.lengthSync();
  @override
  Future<DateTime> lastModified() => _p._ask(_f.lastModifiedSync);
  @override
  DateTime lastModifiedSync() => _f.lastModifiedSync();
  @override
  Future<void> setLastModified(DateTime time) => _write(() => _f.setLastModifiedSync(time));
  @override
  void setLastModifiedSync(DateTime time) => _f.setLastModifiedSync(time);
  @override
  Future<bool> exists() => _p._ask(_f.existsSync);
  @override
  bool existsSync() => _f.existsSync();
  @override
  Future<FileStat> stat() => _p._ask(_f.statSync);
  @override
  FileStat statSync() => _f.statSync();
  @override
  Future<String> resolveSymbolicLinks() => _p._ask(_f.resolveSymbolicLinksSync);
  @override
  String resolveSymbolicLinksSync() => _f.resolveSymbolicLinksSync();

  // Nothing else is used in a run: it would show as an operation that threw.
  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Folder implements Directory {
  _Folder(this._d, this._p);

  final Directory _d;
  final VersionsProcess _p;

  FileSystemEntity _wrap(FileSystemEntity e) => switch (e) {
    final File f => _File(f, _p),
    final Directory d => _Folder(d, _p),
    _ => e,
  };

  @override
  String get path => _d.path;
  @override
  Uri get uri => _d.uri;
  @override
  bool get isAbsolute => _d.isAbsolute;
  @override
  Directory get absolute => _Folder(_d.absolute, _p);
  @override
  Directory get parent => _Folder(_d.parent, _p);

  // Sorted: the order of a folder's files is the machine's.
  @override
  List<FileSystemEntity> listSync({bool recursive = false, bool followLinks = true}) => [
    for (final e in _d.listSync(recursive: recursive, followLinks: followLinks)..sort((a, b) => a.path.compareTo(b.path)))
      _wrap(e),
  ];
  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) =>
      Stream.fromFuture(_p._ask(() => listSync(recursive: recursive, followLinks: followLinks))).expand((l) => l);

  @override
  Future<Directory> create({bool recursive = false}) => _p._ask(() {
    _d.createSync(recursive: recursive);
    return this;
  });
  @override
  void createSync({bool recursive = false}) => _d.createSync(recursive: recursive);
  @override
  Future<Directory> rename(String newPath) => _p._ask(() => _Folder(_d.renameSync(newPath), _p));
  @override
  Directory renameSync(String newPath) => _Folder(_d.renameSync(newPath), _p);
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) => _p._ask(() {
    _d.deleteSync(recursive: recursive);
    return this;
  });
  @override
  void deleteSync({bool recursive = false}) => _d.deleteSync(recursive: recursive);
  @override
  Future<bool> exists() => _p._ask(_d.existsSync);
  @override
  bool existsSync() => _d.existsSync();
  @override
  Future<FileStat> stat() => _p._ask(_d.statSync);
  @override
  FileStat statSync() => _d.statSync();
  @override
  Future<String> resolveSymbolicLinks() => _p._ask(_d.resolveSymbolicLinksSync);
  @override
  String resolveSymbolicLinksSync() => _d.resolveSymbolicLinksSync();

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Open implements RandomAccessFile {
  _Open(this._f, this._p, [this._written]);

  final RandomAccessFile _f;

  // The file, when this can write it.
  final File? _written;
  final VersionsProcess _p;

  Future<RandomAccessFile> _self(void Function() job) => _p._ask(() {
    job();
    return this;
  });

  @override
  String get path => _f.path;
  @override
  Future<void> close() => _p._ask(closeSync);
  @override
  void closeSync() {
    _f.closeSync();
    if (_written case final f?) _p._stamp(f);
  }
  @override
  Future<Uint8List> read(int count) => _p._ask(() => _f.readSync(count));
  @override
  Uint8List readSync(int count) => _f.readSync(count);
  @override
  Future<int> readInto(List<int> buffer, [int start = 0, int? end]) =>
      _p._ask(() => _f.readIntoSync(buffer, start, end));
  @override
  int readIntoSync(List<int> buffer, [int start = 0, int? end]) => _f.readIntoSync(buffer, start, end);
  @override
  Future<RandomAccessFile> writeFrom(List<int> buffer, [int start = 0, int? end]) =>
      _self(() => _f.writeFromSync(buffer, start, end));
  @override
  void writeFromSync(List<int> buffer, [int start = 0, int? end]) => _f.writeFromSync(buffer, start, end);
  @override
  Future<RandomAccessFile> writeString(String string, {Encoding encoding = utf8}) =>
      _self(() => _f.writeStringSync(string, encoding: encoding));
  @override
  void writeStringSync(String string, {Encoding encoding = utf8}) => _f.writeStringSync(string, encoding: encoding);
  @override
  Future<int> length() => _p._ask(_f.lengthSync);
  @override
  int lengthSync() => _f.lengthSync();
  @override
  Future<int> position() => _p._ask(_f.positionSync);
  @override
  int positionSync() => _f.positionSync();
  @override
  Future<RandomAccessFile> setPosition(int position) => _self(() => _f.setPositionSync(position));
  @override
  void setPositionSync(int position) => _f.setPositionSync(position);
  @override
  Future<RandomAccessFile> truncate(int length) => _self(() => _f.truncateSync(length));
  @override
  void truncateSync(int length) => _f.truncateSync(length);
  @override
  Future<RandomAccessFile> flush() => _self(() {});
  @override
  void flushSync() {}
  @override
  Future<RandomAccessFile> lock([FileLock mode = FileLock.exclusive, int start = 0, int end = -1]) =>
      _self(() => _f.lockSync(mode, start, end));
  @override
  void lockSync([FileLock mode = FileLock.exclusive, int start = 0, int end = -1]) => _f.lockSync(mode, start, end);

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
