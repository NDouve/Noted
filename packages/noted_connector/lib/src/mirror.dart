// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:noted_core/noted_core.dart' show ContentIdentity, FolderLocks;
// ignore: implementation_imports
import 'package:noted_core/src/storage/stored_read.dart' show StoredBytes, readStored;
import 'package:noted_sync/noted_sync.dart';

import 'binder_folders.dart';
import 'data_folder.dart';

/// The copies on this computer's disk, by the key of what each copies. One of a key
/// is used, the last one made. The others are ended: from then on no answer comes
/// from them, and their files are deleted when nothing uses them.
final class Copies {
  Copies(this._cache, this._isStopping) : _numbers = _cache.copies();

  final CacheFolder _cache;
  final bool Function() _isStopping;

  // Those that are not ended.
  final Map<String, List<int>> _numbers;
  final Map<String, int> _last = {};
  Future<void> _ending = Future.value();

  /// What the end of a copy left behind, since it isn't the pull's own or couldn't
  /// be deleted.
  final Set<String> left = {};

  Set<String> get keys => {..._numbers.keys};

  /// The copy of [key] that is used, when it is there.
  int? of(String key) => switch (_numbers[key]?.lastOrNull) {
    final n? when _cache.isThere(key, n) => n,
    _ => null,
  };

  ({Directory work, Directory state}) folders(String key, int number) => _cache.folders(key, number);

  /// Starts a new copy of [key], and ends those there were.
  int make(String key) {
    final before = _numbers[key] ?? const <int>[];
    final number = [_last[key] ?? 0, ...before].reduce((a, b) => a > b ? a : b) + 1;
    _cache.make(key, number);
    end(key);
    _last[key] = number;
    _numbers[key] = [number];
    return number;
  }

  /// Ends the copies of [key]: all of them, or with [butLast] those before the one
  /// that is used. [unused] completes when nothing reads or writes them any more.
  void end(String key, {bool butLast = false, Future<void>? unused}) {
    final all = _numbers.remove(key) ?? const <int>[];
    if (all.isEmpty) return;
    _last[key] = all.last;
    if (butLast) _numbers[key] = [all.last];
    final ended = butLast ? all.sublist(0, all.length - 1) : all;
    _ending = _ending.then((_) => unused).then((_) => _delete(key, ended));
  }

  // Never throws. What isn't done is done at the next start.
  Future<void> _delete(String key, List<int> numbers) async {
    for (final n in numbers) {
      if (_isStopping()) return;
      try {
        final (:work, :state) = _cache.folders(key, n);
        // One that was only half made, or half deleted, has nothing to go by.
        final kept = _cache.isThere(key, n) ? await retireCopy(workingCopy: work, stateDir: state) : const <String>[];
        if (_isStopping()) return;
        final isGone = _cache.dropEmpty(key, n);
        left.addAll(kept.isEmpty && !isGone ? ['$key/$n'] : kept);
      } on FileSystemException {
        left.add('$key/$n');
      }
    }
  }

  /// Completes when no file is being deleted.
  Future<void> get idle => _ending;
}

/// The copy of one binder folder on OneDrive, kept by a [PullEngine] of its own.
final class FolderMirror {
  FolderMirror({required this.item, required this.key, required this._label, required this._driveId, required this._graph, required this._copies, required this._clock}) {
    if (_copies.of(key) case final number?) _use(number);
  }

  /// The folder's id in the drive, and what stands for it here.
  final String item;
  final String key;
  final String _label;
  final String _driveId;
  final GraphClient _graph;
  final Copies _copies;
  final Clock _clock;

  PullEngine? _engine;
  int _number = 0;
  bool _stopped = false;
  bool _isDamaged = false;
  bool _listed = false;
  Future<void> _running = Future.value();

  // The versions a copy was made anew for, so that a disk that never keeps one
  // doesn't start it again and again.
  final Set<(String, String?)> _damagedOnce = {};

  // The files that were listed and not here, by the refresh that first found it so.
  Map<(String, String?), int> _awaited = {};

  /// Moves with everything that may change the copy's files.
  int get rounds => _rounds;
  int _rounds = 0;

  /// The number of the last refresh that was tried, and of the last that has shown
  /// what the folder holds.
  int triedAt = 0;
  int freshAt = 0;

  /// Whether the last refresh was refused for the sign-in.
  bool wasRefused = false;

  /// While the folder isn't on OneDrive: since when, and until when, that is known.
  ({DateTime since, DateTime until})? get gone => _gone;
  ({DateTime since, DateTime until})? _gone;

  /// What the folder held when it was last listed, or null when that isn't here
  /// whole.
  BinderCopy? get copy => _stopped || _isDamaged || _gone != null ? null : _engine?.binderCopy;

  /// Its name for a person: where it was when it was chosen, and what it is called
  /// now.
  String get label {
    final name = copy?.name ?? '';
    return name.isEmpty ? _label : '${_label.substring(0, _label.lastIndexOf('/') + 1)}$name';
  }

  /// Brings the copy to what OneDrive holds now, as the refresh [number]. Never
  /// throws.
  Future<void> refresh(int number) => _stopped ? Future.value() : _running = _refresh(number);

  Future<void> _refresh(int number) async {
    _rounds++;
    wasRefused = false;
    try {
      final asked = _clock.now();
      if (_engine == null || _isDamaged || _copies.of(key) != _number) _renew();
      await _round();
      if (_engine!.status.state == SyncState.journalUnreadable && !_stopped) {
        _renew();
        await _round();
      }
      switch (_engine!.status.state) {
        case SyncState.signedOut:
          wasRefused = true;
        case SyncState.rootGone when !_stopped:
          _gone = (since: _gone?.since ?? _clock.now(), until: asked);
          freshAt = number;
          // What was in it isn't served any more, now or after a restart.
          _renew();
        default:
          if (_listed && _engine!.binderCopy != null) {
            _gone = null;
            freshAt = number;
          }
      }
    } on FileSystemException {
      // The disk: the copy stays as it is, or isn't there.
    } finally {
      triedAt = number;
      _rounds++;
    }
  }

  // One round, and with it the answer to what the engine asks before it removes
  // many files: they are only copies, so they go.
  Future<void> _round() async {
    final engine = _engine!;
    _listed = false;
    await engine.runRound();
    for (var i = 0; i < 10 && !_stopped; i++) {
      final question = engine.guardQuestion;
      if (question == null || await engine.answerGuard(question, remove: true) == null) return;
    }
  }

  void _renew() {
    if (_stopped) return;
    _use(_copies.make(key));
  }

  void _use(int number) {
    _number = number;
    _isDamaged = false;
    final (:work, :state) = _copies.folders(key, number);
    _engine?.dispose();
    _engine = PullEngine(
      workingCopy: work,
      stateDir: state,
      locks: FolderLocks(),
      driver: GraphDriver(graph: _graph, driveId: _driveId, rootItemId: item, binderRoot: true),
      clock: _clock,
      binderRoot: true,
      onStep: (step) {
        // Not between a file's place in the copy and its line in the journal: what
        // isn't listed there stays behind.
        if (_stopped && (step == 'deltaFetched' || step == 'downloaded')) throw const FileSystemException('The copy is ended.');
        if (step == 'deltaFetched') _listed = true;
      },
    );
  }

  /// The files of [copy] that count, each null when it can't be read. Null when one
  /// isn't what was put there, or was listed and isn't here yet: the next refresh
  /// tries again, and makes the copy anew when that didn't help.
  Future<Map<String, List<int>?>?> read(BinderCopy copy) async {
    final before = _rounds;
    final awaited = {
      for (final f in copy.files)
        if (f.isAwaited && countsAsBinderFile(f.name)) (f.name, f.version): _awaited[(f.name, f.version)] ?? triedAt,
    };
    _awaited = awaited;
    if (awaited.isNotEmpty) {
      for (final MapEntry(key: file, value: at) in awaited.entries) {
        if (at < triedAt && _damagedOnce.add(file)) _isDamaged = true;
      }
      return null;
    }
    final out = <String, List<int>?>{};
    for (final f in copy.files) {
      if (!countsAsBinderFile(f.name)) continue;
      final path = f.path;
      final read = path == null ? null : await readStored(path);
      final bytes = read is StoredBytes ? read.bytes : null;
      if (path != null && (bytes == null || ContentIdentity.ofBytes(bytes) != f.identity)) {
        if (_rounds != before) return null;
        if (_damagedOnce.add((f.name, f.version))) {
          _isDamaged = true;
          return null;
        }
        out[f.name] = null;
        continue;
      }
      out[f.name] = bytes;
    }
    return out;
  }

  /// Ends it. When this completes nothing of it runs any more.
  Future<void> stop() async {
    _stopped = true;
    _rounds++;
    await _running;
    _engine?.dispose();
  }
}
