// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:noted/src/notebook.dart' show Notebook;
import 'package:noted_core/noted_core.dart' show debugSharingAsWindows;
import 'package:noted_core/src/storage/drop_verified.dart' show debugDeleteSharingAsWindows;

import 'io_trace.dart';

/// Two probes for faults that only a slow Windows runner shows, to be run by hand on
/// any system. Both are off, and nothing here is reached, unless a variable is set:
///
///     NOTED_IO_HOLD=30 flutter test -j4      # in app/: Windows' rule, reads take 30 ms more
///     NOTED_IO_SLOW=200 flutter test -j4     # every asynchronous file step takes 200 ms more
///
/// `NOTED_IO_HOLD`: a file that is open, or a folder with one, can't be deleted or
/// renamed by anyone, as on Windows. Dart opens a file there with `_wopen`, which shares
/// reading and writing and not deleting: a delete, or a rename of the open file, fails
/// with errno 32; a rename onto it, or of a folder with it, with 5. A write over it is
/// allowed. Try 5 as well: some orders need a short read.
///
/// Which moment a background check reads at is chance, so the test's own delete or
/// rename is refused once as well in the [_soon] after Noted has read the file, while a
/// notebook is live: the next read can come at any time. A step of the user goes through
/// `whenFree`, `userMove` or `userDelete`, which wait. Noted's own steps are refused
/// only by a file that is open.
///
/// `NOTED_IO_SHARE=<n>`: in each test, another process has the file of the n-th step
/// open at which Noted tries again (a delete or a move aside in noted_core): that file is
/// refused with errno 32 three times, `<n>:<times>` for another number. The third try
/// waits 200 ms or more, which a test clock takes for the app's own time: a test that
/// hangs then waits for file work and doesn't let that pause end. Run it for 1, 2, 3, ...
/// Only that file is refused, so io_trace's test of a file that is being read fails, and
/// so do a few that count what is there right after a step (binder_writes, recovery).
///
/// A few tests do too much work for the time they are given and fail for that alone:
/// from 30 ms on newer_entry_lost, hung_* and reload_equivalence, on a disk slower by
/// 50 ms also sidebar_tree with 400 rows and one of copied_binder. At 200 ms Noted's own
/// limits (5 s for a save when leaving) are reached, and it says so.
///
/// Not seen: files moved by a system call of noted_core's own (`moveExclusive`), work in
/// another isolate, and a test's own IOOverrides that makes plain files.
IoProbe? ioProbeOf(Map<String, String> environment) {
  final hold = int.tryParse(environment['NOTED_IO_HOLD'] ?? '');
  final slow = int.tryParse(environment['NOTED_IO_SLOW'] ?? '');
  final share = [for (final s in (environment['NOTED_IO_SHARE'] ?? '').split(':')) ?int.tryParse(s)];
  if (hold == null && slow == null && share.isEmpty) return null;
  return IoProbe(
    share: share.isEmpty ? null : (step: share.first, times: share.length > 1 ? share[1] : 3),
    hold: hold == null ? null : Duration(milliseconds: hold),
    slow: Duration(milliseconds: slow ?? 0),
  );
}

class IoProbe implements IoRules {
  IoProbe({this.hold, this.slow = Duration.zero, this.share});

  /// The step of each test at which another process has the file open, and how many
  /// tries it refuses; null: none.
  final ({int step, int times})? share;

  // The steps so far, the file that is held and the refusals that are left.
  int _steps = 0, _left = 0;
  String? _shared;

  /// How many tries [share] has refused in this test.
  int refusals = 0;

  /// How much longer a read has its file open; null: nothing is refused.
  final Duration? hold;

  /// How much longer every asynchronous step takes.
  final Duration slow;

  // The open files, once for each time.
  final List<String> _open = [];

  static const Duration _soon = Duration(milliseconds: 300);
  final Stopwatch _clock = Stopwatch()..start();

  // When Noted last read a file.
  final Map<String, Duration> _read = {};

  @override
  bool get refuses => hold != null || share != null;

  /// For the start of each test: noted_core takes errno 32 for what it is on Windows.
  void sharingAsWindows() {
    _steps = _left = refusals = 0;
    _shared = null;
    if (refuses) debugSharingAsWindows = debugDeleteSharingAsWindows = true;
  }

  static String _norm(String p) => File(p).absolute.path.replaceAll(r'\', '/').replaceAll(RegExp('/+'), '/').replaceAll(RegExp(r'/$'), '');

  bool _isOpen(String path) {
    final p = _norm(path);
    bool at(String o) => o == p || o.startsWith('$p/');
    if (_open.any(at)) return true;
    if (!IoTrace.calledByTest || Notebook.liveForTest.isEmpty) return false;
    final since = _clock.elapsed - _soon;
    final soon = [
      for (final e in _read.entries)
        if (e.value > since && at(e.key)) e.key,
    ];
    soon.forEach(_read.remove); // once for each read: a new try gets through
    return soon.isNotEmpty;
  }

  @override
  void Function() begin(String op, String path, {String? to}) {
    // A file that is aside already (`.cas-`) is renamed without another try.
    if (share case final share? when (op.startsWith('delete') || op.startsWith('rename') && !path.contains('.cas-')) && IoTrace.calledByRetry) {
      final p = _norm(path);
      if (++_steps == share.step) {
        _shared = p;
        _left = share.times;
      }
      if (p == _shared && _left > 0) {
        _left--;
        refusals++;
        throw _refused(op, path, 32);
      }
    }
    if (hold != null) {
      final folder = op.contains('Dir');
      if ((op.startsWith('delete') || op.startsWith('rename')) && _isOpen(path)) {
        throw _refused(op, path, folder && op.startsWith('rename') ? 5 : 32);
      }
      if (op.startsWith('rename') && !folder && _isOpen(to!)) throw _refused(op, to, 5);
    }
    if (!(op.startsWith('read') || op.startsWith('write') || op.startsWith('open') || op.startsWith('copy'))) return () {};
    final p = _norm(path);
    _open.add(p);
    final noted = hold != null && op.startsWith('read') && !IoTrace.calledByTest;
    return () {
      _open.remove(p);
      if (noted) _read[p] = _clock.elapsed;
    };
  }

  static PathAccessException _refused(String op, String path, int code) => PathAccessException(
    path,
    OSError(code == 5 ? 'Access is denied.' : 'The process cannot access the file because it is being used by another process.', code),
    'Cannot $op',
  );

  Duration _more(String op) => op == 'read' || op == 'openRead' ? slow + (hold ?? Duration.zero) : slow;

  // In the root zone, in real time, as the file step itself: a test whose own time
  // stands still would hold the file for ever.
  @override
  Future<T> run<T>(String op, String path, Future<T> Function() step, {String? to}) {
    final over = begin(op, path, to: to);
    // Of the caller's zone: an error does not cross zones in a future.
    final done = Completer<T>();
    Zone.root.run(() async {
      try {
        final r = await step();
        if (_more(op) > Duration.zero) await Future<void>.delayed(_more(op));
        over();
        done.complete(r);
      } catch (e, s) {
        over();
        done.completeError(e, s);
      }
    });
    return done.future;
  }

  @override
  Stream<List<int>> stream(String path, Stream<List<int>> bytes) async* {
    final over = begin('openRead', path);
    try {
      yield* bytes;
      await run('openRead', path, () async {});
    } finally {
      over();
    }
  }

  @override
  RandomAccessFile handle(RandomAccessFile f) => _Handle(f, this);
}

/// [TracingIoOverrides], with the questions that no file or folder object is asked.
base class ProbeIoOverrides extends TracingIoOverrides {
  Future<T> _slow<T>(Future<T> Function() f) => ioRules!.run('stat', '', f);

  @override
  Future<FileStat> stat(String path) => _slow(() => super.stat(path));
  @override
  Future<FileSystemEntityType> fseGetType(String path, bool followLinks) => _slow(() => super.fseGetType(path, followLinks));
}

// An open file, which is held until it is closed.
class _Handle implements RandomAccessFile {
  _Handle(this._f, this._of) : _end = _of.begin('open', _f.path);
  final RandomAccessFile _f;
  final IoProbe _of;
  final void Function() _end;

  Future<T> _slow<T>(Future<T> Function() f, [String op = 'handle']) => _of.run(op, path, f);

  @override
  Future<void> close() => _slow(() => _f.close().whenComplete(_end));
  @override
  void closeSync() {
    _f.closeSync();
    _end();
  }

  @override
  String get path => _f.path;
  @override
  Future<int> readByte() => _slow(() => _f.readByte());
  @override
  int readByteSync() => _f.readByteSync();
  @override
  Future<Uint8List> read(int count) => _slow(() => _f.read(count));
  @override
  Uint8List readSync(int count) => _f.readSync(count);
  @override
  Future<int> readInto(List<int> buffer, [int start = 0, int? end]) => _slow(() => _f.readInto(buffer, start, end));
  @override
  int readIntoSync(List<int> buffer, [int start = 0, int? end]) => _f.readIntoSync(buffer, start, end);
  @override
  Future<RandomAccessFile> writeByte(int value) => _slow(() => _f.writeByte(value)).then((_) => this);
  @override
  int writeByteSync(int value) => _f.writeByteSync(value);
  @override
  Future<RandomAccessFile> writeFrom(List<int> buffer, [int start = 0, int? end]) => _slow(() => _f.writeFrom(buffer, start, end)).then((_) => this);
  @override
  void writeFromSync(List<int> buffer, [int start = 0, int? end]) => _f.writeFromSync(buffer, start, end);
  @override
  Future<RandomAccessFile> writeString(String string, {Encoding encoding = utf8}) => _slow(() => _f.writeString(string, encoding: encoding)).then((_) => this);
  @override
  void writeStringSync(String string, {Encoding encoding = utf8}) => _f.writeStringSync(string, encoding: encoding);
  @override
  Future<int> position() => _slow(() => _f.position());
  @override
  int positionSync() => _f.positionSync();
  @override
  Future<RandomAccessFile> setPosition(int position) => _slow(() => _f.setPosition(position)).then((_) => this);
  @override
  void setPositionSync(int position) => _f.setPositionSync(position);
  @override
  Future<RandomAccessFile> truncate(int length) => _slow(() => _f.truncate(length)).then((_) => this);
  @override
  void truncateSync(int length) => _f.truncateSync(length);
  @override
  Future<int> length() => _slow(() => _f.length());
  @override
  int lengthSync() => _f.lengthSync();
  @override
  Future<RandomAccessFile> flush() => _slow(() => _f.flush()).then((_) => this);
  @override
  void flushSync() => _f.flushSync();
  @override
  Future<RandomAccessFile> lock([FileLock mode = FileLock.exclusive, int start = 0, int end = -1]) => _slow(() => _f.lock(mode, start, end)).then((_) => this);
  @override
  void lockSync([FileLock mode = FileLock.exclusive, int start = 0, int end = -1]) => _f.lockSync(mode, start, end);
  @override
  Future<RandomAccessFile> unlock([int start = 0, int end = -1]) => _slow(() => _f.unlock(start, end)).then((_) => this);
  @override
  void unlockSync([int start = 0, int end = -1]) => _f.unlockSync(start, end);
}
