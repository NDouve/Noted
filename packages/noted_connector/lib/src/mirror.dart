// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:noted_core/noted_core.dart' show ContentIdentity, FolderLocks, isBinderFolderFile;
// ignore: implementation_imports
import 'package:noted_core/src/storage/stored_read.dart' show StoredBytes, readStored;
import 'package:noted_sync/noted_sync.dart';

import 'data_folder.dart';

/// The copies on this computer's disk, by the key of what each copies. One of a key
/// is used, the last one made that isn't beside another. The others are ended: from
/// then on no answer comes from them, and their files are deleted when nothing uses
/// them.
final class Copies {
  Copies(this._cache, this._isStopping) {
    for (final MapEntry(:key, value: all) in _cache.copies().entries) {
      if (_cache.isRefused(key)) _refusedAt[key] = 0;
      if (all.isEmpty) continue;
      _last[key] = all.last;
      for (final n in all) {
        final isUsable = _cache.isThere(key, n) && !_cache.isBeside(key, n);
        ((isUsable ? _numbers : _halfMade)[key] ??= []).add(n);
      }
    }
  }

  final CacheFolder _cache;
  final bool Function() _isStopping;

  // Those that are not ended, those of them that are not whole yet, and what an
  // earlier run of the server left half made or half deleted.
  final Map<String, List<int>> _numbers = {}, _beside = {}, _halfMade = {};
  final Map<String, int> _last = {};
  Future<void> _ending = Future.value();

  /// What the end of a copy left behind, since it isn't the pull's own or couldn't
  /// be deleted.
  final Set<String> left = {};

  Set<String> get keys => {..._numbers.keys, ..._beside.keys, ..._halfMade.keys};

  /// The copy of [key] that is used, when it is there.
  int? of(String key) => switch (_numbers[key]?.lastOrNull) {
    final n? when _cache.isThere(key, n) => n,
    _ => null,
  };

  ({Directory work, Directory state}) folders(String key, int number) => _cache.folders(key, number);

  // When a folder was last refused, in the order these answers came in: 0 before this
  // run of the server.
  final Map<String, int> _refusedAt = {};
  int _observed = 0;

  /// Whether Microsoft refused to list the folder of [key], and hasn't listed it for a
  /// copy since. It holds for every copy of it, also one made later.
  bool isRefused(String key) => _refusedAt.containsKey(key);

  /// How often a folder that was let in was refused.
  int get refusals => _refusals;
  int _refusals = 0;

  /// Records that the folder of [key] was refused just now: here in any case, and on
  /// the disk for a restart. Whether it is on the disk.
  bool refuse(String key) {
    if (!isRefused(key)) _refusals++;
    _refusedAt[key] = ++_observed;
    return keepRefusal(key);
  }

  /// Tries again to put what [refuse] recorded on the disk.
  bool keepRefusal(String key) {
    try {
      _cache.setRefused(key, true);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// The place in that order of a listing that came in just now.
  int observe() => ++_observed;

  /// Ends the refusal of [key] when the listing [at] came after it. It goes on when its
  /// mark can't be removed.
  void listed(String key, int at) {
    if (_refusedAt[key] case final refused? when refused < at) {
      _cache.setRefused(key, false);
      _refusedAt.remove(key);
    }
  }

  /// Starts a new copy of [key], and ends those there were.
  int make(String key) {
    final number = (_last[key] ?? 0) + 1;
    _cache.make(key, number);
    end(key);
    _last[key] = number;
    _numbers[key] = [number];
    return number;
  }

  /// Starts a new copy of [key] beside the one that is used, which stays so until
  /// [settle], over a restart too.
  int makeBeside(String key) {
    final number = (_last[key] ?? 0) + 1;
    _cache.make(key, number, isBeside: true);
    _last[key] = number;
    (_beside[key] ??= []).add(number);
    return number;
  }

  /// Whether the copy [number] made beside another can still take its place.
  bool isBeside(String key, int number) => _cache.isThere(key, number) && _cache.isBeside(key, number);

  /// Ends the copy [number], which was made beside another.
  void drop(String key, int number) {
    if (_beside[key]?.remove(number) ?? false) _ending = _ending.then((_) => _delete(key, [number]));
  }

  /// Uses the copy [number], made beside the others, and ends those.
  void settle(String key, int number) {
    _cache.settle(key, number);
    _beside[key]!.remove(number);
    end(key);
    _numbers[key] = [number];
  }

  /// Ends the copies of [key]: all of them, or with [butLast] those before the one
  /// that is used. [unused] completes when nothing reads or writes them any more.
  void end(String key, {bool butLast = false, Future<void>? unused}) {
    final all = _numbers.remove(key) ?? const <int>[];
    if (butLast && all.isNotEmpty) _numbers[key] = [all.last];
    final ended = [
      ...?_halfMade.remove(key),
      ...butLast && all.isNotEmpty ? all.take(all.length - 1) : all,
      if (!butLast) ...?_beside.remove(key),
    ];
    if (ended.isNotEmpty) _ending = _ending.then((_) => unused).then((_) => _delete(key, ended));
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

  /// Ends every copy of [key] there is on the disk, each one's journal first: none is
  /// a whole copy after a restart then, whatever else could be deleted. No engine may
  /// run on them. Whether that is done; if not, what is left can still be used.
  Future<bool> giveUp(String key) {
    final done = _ending.then((_) => _giveUp(key));
    _ending = done;
    return done;
  }

  // Never throws. An older one, which a file that isn't its own held back, would be
  // the last again after a restart: so the one that is used goes last.
  Future<bool> _giveUp(String key) async {
    try {
      for (final n in _cache.copies()[key] ?? const <int>[]) {
        if (_isStopping()) return false;
        final (:work, :state) = _cache.folders(key, n);
        final kept = _cache.isThere(key, n) ? await retireCopy(workingCopy: work, stateDir: state, journalFirst: true) : const <String>[];
        if (_isStopping() || _cache.isThere(key, n) && syncJournalFile(state).existsSync()) return false;
        final isGone = _cache.dropEmpty(key, n);
        left.addAll(kept.isEmpty && !isGone ? ['$key/$n'] : kept);
      }
    } on FileSystemException {
      return false;
    }
    for (final all in [_numbers, _beside, _halfMade]) {
      all.remove(key);
    }
    return true;
  }

  /// Completes when no file is being deleted.
  Future<void> get idle => _ending;
}

/// The copy of one binder folder on OneDrive, kept by a [PullEngine] of its own.
final class FolderMirror {
  FolderMirror({required this.item, required this.key, required this._label, required this._driveId, required this._graph, required this._copies, required this._clock}) {
    if (_copies.of(key) case final number?) _use(number);
  }

  // Whether the copy is made anew; until the new one, [_next], is whole, the old one
  // is served as it was, but for its damaged files.
  bool _isRenewing = false;
  ({PullEngine engine, int number})? _next;

  // Whether a round works on the copy that is served.
  bool _isChanging = false;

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
  // From the read that found damage to the end of the first try to make the copy
  // anew: no reader takes the first one's find for damage that stayed after a try.
  bool _isDamaged = false;
  // Whether the last round got its listing and when, and whether a 403 ended it.
  bool _listed = false, _isForbidden = false;
  int _listedAt = 0;
  Future<void> _running = Future.value();

  // While a copy is ended for a refusal that [refuse] couldn't put on the disk.
  Future<void>? _keeping;

  // The versions a copy was made anew for, and when; those of them that were read whole
  // since; and when it was last made anew for one of them again.
  final Map<(String, String?), DateTime> _madeAnewFor = {};
  final Set<(String, String?)> _wholeSince = {};
  DateTime? _madeAnewAgain;

  // How long a disk that keeps damaging the copy has to wait for the next one.
  static const Duration _pause = Duration(hours: 1);

  // Whether the copy is to be made anew for [file], which is damaged: the first time,
  // and again when that had helped, or after a pause.
  bool _takeDamage((String, String?) file) {
    final now = _clock.now(), before = _madeAnewFor[file];
    bool isRecent(DateTime? at) => at != null && now.difference(at).abs() < _pause;
    if (before != null) {
      if (_isRenewing || isRecent(_madeAnewAgain) || isRecent(before) && !_wholeSince.contains(file)) return false;
      _madeAnewAgain = now;
    }
    _madeAnewFor[file] = now;
    _wholeSince.remove(file);
    return true;
  }

  // The files that were listed and not here, by the refresh that first found it so.
  Map<(String, String?), int> _awaited = {};

  /// Moves with everything that may change the copy's files.
  int get rounds => _rounds;
  int _rounds = 0;

  /// The number of the last refresh that was tried, and of the last that has shown
  /// what the folder holds.
  int triedAt = 0;
  int freshAt = 0;

  /// Whether Microsoft refused to list the folder, and hasn't listed it since. Being
  /// out of reach is no refusal, and doesn't end one. Kept beside the copies.
  bool get isRefused => _copies.isRefused(key);

  /// Whether the last refresh was refused for the sign-in.
  bool isSignInRefused = false;

  /// While the folder isn't on OneDrive: since when, and until when, that is known.
  ({DateTime since, DateTime until})? get gone => _gone;
  ({DateTime since, DateTime until})? _gone;

  /// What the folder held when it was last listed, or null when that isn't here
  /// whole.
  BinderCopy? get copy => _stopped || _isDamaged || _gone != null ? null : _engine?.binderCopy;

  /// Its name for a person: where it was when it was chosen, and what it is called
  /// now.
  String get label => listedLabel ?? _label;

  /// As [label], only while there is a copy that says what it is called.
  String? get listedLabel => switch (copy?.name ?? '') {
    '' => null,
    final name => '${_label.substring(0, _label.lastIndexOf('/') + 1)}$name',
  };

  /// Brings the copy to what OneDrive holds now, as the refresh [number]. Never
  /// throws.
  Future<void> refresh(int number) => _stopped ? Future.value() : _running = _refresh(number);

  Future<void> _refresh(int number) async {
    _rounds++;
    isSignInRefused = false;
    if (_keeping case final keeping?) await keeping;
    if (_stopped) return;
    try {
      final asked = _clock.now();
      if (_engine == null || _copies.of(key) != _number) _renew();
      if (_isDamaged) _isRenewing = true;
      var engine = _engine!;
      if (!_isRenewing) {
        _isChanging = true;
        await _round(engine);
        _isChanging = false;
        _isRenewing = engine.status.state == SyncState.journalUnreadable;
      }
      if (_isRenewing && !_stopped) {
        if (_next case (engine: final next, :final number)
            when next.status.state == SyncState.journalUnreadable || !_copies.isBeside(key, number)) {
          next.dispose();
          _next = null;
          _copies.drop(key, number);
        }
        final (engine: next, :number) = _next ??= _makeBeside();
        engine = next;
        await _round(engine);
        final isWhole = _listed && !(engine.binderCopy?.files.any((f) => f.isAwaited && isBinderFolderFile(f.name)) ?? true);
        if (isWhole && !_stopped) {
          _copies.settle(key, number);
          _engine?.dispose();
          _use(number, engine);
        }
      }
      final state = engine.status.state;
      isSignInRefused = state == SyncState.signedOut;
      if (!_stopped) {
        if (isSignInRefused || state == SyncState.paused && !_listed && _isForbidden) _copies.refuse(key);
        if (_listed) _copies.listed(key, _listedAt);
      }
      switch (state) {
        case SyncState.signedOut:
          break;
        case SyncState.rootGone when !_stopped:
          _gone = (since: _gone?.since ?? _clock.now(), until: asked);
          freshAt = number;
          // What was in it isn't served any more, now or after a restart.
          try {
            _renew();
          } on FileSystemException {
            await _endGone();
          }
        default:
          if (_listed && engine == _engine && engine.binderCopy != null) {
            _gone = null;
            freshAt = number;
          }
      }
    } on FileSystemException {
      // The disk: the copy stays as it is, or isn't there.
    } finally {
      await _keepRefusal();
      _isChanging = false;
      if (_isRenewing) _isDamaged = false;
      triedAt = number;
      _rounds++;
    }
  }

  /// Takes up that Microsoft refused to list the folder just now, to somebody else than
  /// a refresh; [isSignIn] when it refused the sign-in.
  void refuse({bool isSignIn = false}) {
    if (isSignIn) isSignInRefused = true;
    if (_copies.refuse(key) || _stopped) return;
    _keeping = _running.then((_) async {
      _rounds++;
      _isChanging = true;
      await _keepRefusal();
      _isChanging = false;
      _rounds++;
    });
  }

  // Has a refusal outlast a restart: by the mark beside the copies, or where that can't
  // be written by ending them, for which a full disk has room. When neither can be
  // done, nothing is served as long as the server runs, and each refresh tries again.
  Future<void> _keepRefusal() async {
    if (_stopped || !isRefused || _copies.keepRefusal(key) || _engine == null) return;
    if (await _copies.giveUp(key)) _dropEngines();
  }

  // Ends the copies of a folder that is gone when there was no room for a new one, for
  // which a full disk has room, and starts that one in the room this makes. When they
  // can't be ended, [_gone] withholds them as long as the server runs, and the next
  // refresh that hears of it tries again. A read under way asks again meanwhile.
  Future<void> _endGone() async {
    if (_stopped) return;
    _rounds++;
    _isChanging = true;
    if (!await _copies.giveUp(key)) return;
    _dropEngines();
    _renew();
  }

  void _dropEngines() {
    _engine?.dispose();
    _next?.engine.dispose();
    _engine = null;
    _next = null;
  }

  // One round, and with it the answer to what the engine asks before it removes
  // many files: they are only copies, so they go.
  Future<void> _round(PullEngine engine) async {
    _listed = false;
    final error = (await engine.runRound()).error;
    _isForbidden = error is RemoteException && error.statusCode == 403;
    for (var i = 0; i < 10 && !_stopped; i++) {
      final question = engine.guardQuestion;
      if (question == null || await engine.answerGuard(question, remove: true) == null) return;
    }
  }

  // Starts from nothing: what was here isn't served any more, now or after a restart.
  void _renew() {
    if (_stopped) return;
    final number = _copies.make(key);
    _engine?.dispose();
    _use(number);
  }

  ({PullEngine engine, int number}) _makeBeside() {
    final number = _copies.makeBeside(key);
    return (engine: _engineOf(number), number: number);
  }

  void _use(int number, [PullEngine? engine]) {
    if (engine == null) _next?.engine.dispose();
    _next = null;
    _isRenewing = false;
    _isDamaged = false;
    _number = number;
    _engine = engine ?? _engineOf(number);
  }

  PullEngine _engineOf(int number) {
    final (:work, :state) = _copies.folders(key, number);
    return PullEngine(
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
        if (step == 'deltaFetched') {
          _listed = true;
          _listedAt = _copies.observe();
        }
      },
    );
  }

  /// The files of [copy] that count, each null when it can't be read. Null when one
  /// isn't what was put there, or was listed and isn't here yet: the next refresh
  /// tries again, and makes the copy anew when that didn't help ([_takeDamage]). While a
  /// round runs on the copy, a file that changed says nothing about it.
  Future<Map<String, List<int>?>?> read(BinderCopy copy) async {
    final before = _rounds;
    final awaited = {
      for (final f in copy.files)
        if (f.isAwaited && isBinderFolderFile(f.name)) (f.name, f.version): _awaited[(f.name, f.version)] ?? triedAt,
    };
    if (awaited.isNotEmpty && _isChanging) return null;
    _awaited = awaited;
    if (awaited.isNotEmpty) {
      for (final MapEntry(key: file, value: at) in awaited.entries) {
        if (at < triedAt && _takeDamage(file)) _isDamaged = true;
      }
      return null;
    }
    final out = <String, List<int>?>{};
    for (final f in copy.files) {
      if (!isBinderFolderFile(f.name)) continue;
      final path = f.path;
      final read = path == null ? null : await readStored(path);
      final bytes = read is StoredBytes ? read.bytes : null;
      if (path != null && (bytes == null || ContentIdentity.ofBytes(bytes) != f.identity)) {
        if (_rounds != before || _isChanging || _isDamaged) return null;
        if (_takeDamage((f.name, f.version))) {
          _isDamaged = true;
          return null;
        }
        out[f.name] = null;
        continue;
      }
      if (path != null && _madeAnewFor.containsKey((f.name, f.version))) _wholeSince.add((f.name, f.version));
      out[f.name] = bytes;
    }
    return out;
  }

  /// Ends it. When this completes nothing of it runs any more.
  Future<void> stop() async {
    _stopped = true;
    _rounds++;
    await _running;
    await _keeping;
    _engine?.dispose();
    _next?.engine.dispose();
  }
}
