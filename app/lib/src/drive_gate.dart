// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;

/// Asks a folder whether its drive answers before anything touches it (0316):
/// a hung drive then holds one of Dart's I/O threads, not the window.
///
/// One question per folder is under way at a time; whoever asks meanwhile waits
/// for the same one. A folder is **silent** from the moment a question went
/// unanswered for [limit] until its answer comes. Silence says nothing of
/// whether the folder exists.
///
/// Whatever touches folders does it as a [look]. It asks all its folders at
/// once and collects the answers itself; an answer counts for no other look. One
/// that must wait longer than [limit] is **kept**, once per key, and runs when
/// the last folder it waits for has answered. At its turn ([turn]) a folder that
/// fell silent since puts it off: it waits for that folder and keeps the rest.
///
/// Put off once, a look is not put off by other looks for ever: from the moment
/// it could run until its turn, their new questions to its folders are held back
/// (for [longest] at most while it still waits for an answer).
class DriveGate {
  DriveGate({
    this.question = _typeOf,
    this.limit = const Duration(seconds: 3),
    Duration Function()? clock,
  }) : _clock = clock ?? _running();

  // The time now, from any fixed start; it never goes back.
  final Duration Function() _clock;

  static Duration Function() _running() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  /// The question: a call on the folder that doesn't block the isolate. Any end
  /// of it is an answer, an error too: what follows meets the same error.
  Future<Object?> Function(String folder) question;

  /// How long a question may take before its folder is silent.
  Duration limit;

  /// The oldest an answer may be when the look that collected it runs.
  Duration longest = const Duration(minutes: 2);

  static Future<Object?> _typeOf(String folder) =>
      FileSystemEntity.type(folder);

  final Map<String, _Question> _out = {};
  final Set<String> _heard = {};
  final Set<DriveLook> _asking = {}; // within the limit
  final Map<String, DriveLook> _kept = {};
  final Map<String, DriveLook> _due = {}; // were kept, run, wait for their turn
  final Set<DriveLook> _holding = {};
  int _resumes = 0;
  bool _disposed = false;

  // The same folder under any spelling of its separators (and case, on Windows).
  static String _keyOf(String folder) {
    if (!Platform.isWindows) {
      return folder.length > 1 && folder.endsWith('/')
          ? folder.substring(0, folder.length - 1)
          : folder;
    }
    final p = folder.replaceAll(r'\', '/').toLowerCase();
    return p.length > 3 && p.endsWith('/') ? p.substring(0, p.length - 1) : p;
  }

  /// True when [folder] answers within [limit]. False after that, at once while
  /// the folder is silent, and when the gate is disposed.
  Future<bool> answers(String folder) =>
      _disposed ? Future.value(false) : _ask(folder).inTime.future;

  /// Completes with true when [folder] answers, however late; with false when
  /// the gate is disposed first. Never held back: a save may wait for it, and
  /// the turn of a look can wait for the save.
  Future<bool> whenAnswered(String folder) => _disposed
      ? Future.value(false)
      : _ask(folder, hold: false).answered.future;

  /// Whether [folder] has a question that went unanswered for [limit].
  bool isSilent(String folder) => _out[_keyOf(folder)]?.silent ?? false;

  /// Whether [folder] has answered before and isn't silent now.
  bool heardFrom(String folder) =>
      _heard.contains(_keyOf(folder)) && !isSilent(folder);

  /// Asks all of [folders] at once. When they answer within [limit], completes
  /// with the look, which the caller then runs; [turn] says whether it still may.
  ///
  /// Otherwise completes with null: the look is kept, and the gate calls [run]
  /// when it may run. While one is kept under [key], or waits for its turn after
  /// it, asking again does nothing, except that a higher [rank] takes the place
  /// of a look that still waits. With [once] nothing is done either while one
  /// of the same key asks.
  ///
  /// [folders] is read again as the look goes on (see [listed]).
  Future<DriveLook?> look(
    String key,
    List<String> Function() folders,
    Future<void> Function(DriveLook look) run, {
    int rank = 0,
    bool once = false,
  }) async {
    if (_disposed || (once && _asking.any((l) => l.key == key))) return null;
    final look = DriveLook._(key, folders, run, rank, _resumes);
    if (_takenBy(look)) return null;
    _asking.add(look);
    await Future.wait([for (final q in _askMissing(look)) q.inTime.future]);
    _asking.remove(look);
    if (_disposed) return null;
    if (look._waits.isEmpty) return look;
    _keep(look);
    return null;
  }

  /// Whether [look] may go on now that its turn has come: none of its folders is
  /// silent and each has answered it. If not, it is kept again: it waits for the
  /// folders that are silent or joined since, and runs from its start. With
  /// [more] another turn follows.
  bool turn(DriveLook look, {bool more = false}) {
    if (_disposed) return false;
    final folders = look._read();
    if (look._resumes != _resumes) look._answers.clear();
    look._answers.removeWhere((f, _) => _out[f]?.silent ?? false);
    final go = folders.keys.every(look._answers.containsKey);
    if (!go || !more) _over(look);
    if (go) return true;
    look._putOff = true;
    _keep(look);
    return false;
  }

  /// The folders in use changed: a kept look doesn't wait for one that left its
  /// list, and asks one that joined.
  void listed() {
    for (final look in _kept.values.toList()) {
      look._read();
      _goOn(look);
    }
  }

  /// The device may have slept: no answer collected before now counts.
  void resumed() {
    _resumes++;
    for (final look in [..._asking, ..._kept.values]) {
      look
        .._answers.clear()
        .._resumes = _resumes;
      _askMissing(look);
    }
  }

  /// Ends every wait: no timer is left, and nothing kept runs.
  void dispose() {
    _disposed = true;
    for (final look in _holding) {
      look._holdEnds?.cancel();
    }
    for (final q in _out.values) {
      q.end(false);
    }
    _holding.clear();
    _asking.clear();
    _kept.clear();
    _due.clear();
    _out.clear();
  }

  // Asks the folders [look] has no answer of; it waits for these.
  List<_Question> _askMissing(DriveLook look) {
    final hold = !_holding.contains(look);
    final asked = <_Question>[];
    look._waits.clear();
    for (final MapEntry(key: f, value: folder) in look._read().entries) {
      if (look._answers.containsKey(f)) continue;
      look._waits.add(f);
      asked.add(_ask(folder, hold: hold));
    }
    return asked;
  }

  // Whether a look of the same key makes [look] needless. One that still waits
  // does what the higher rank of the two does.
  bool _takenBy(DriveLook look) {
    if ((_due[look.key]?._rank ?? -1) >= look._rank) return true;
    final kept = _kept[look.key];
    if (kept == null) return false;
    kept._putOff |= look._putOff;
    if (look._rank > kept._rank) {
      kept
        .._rank = look._rank
        .._run = look._run;
    }
    return true;
  }

  void _keep(DriveLook look) {
    if (_takenBy(look)) return;
    _kept[look.key] = look;
    _askMissing(look);
    if (look._waits.isEmpty) _goOn(look); // the list changed since it was asked
  }

  // Runs [look] if it waits for nothing more, or asks what it still has to.
  void _goOn(DriveLook look) {
    look._waits.removeWhere(look._answers.containsKey);
    if (look._waits.isEmpty) {
      final now = _clock();
      final old = [
        for (final MapEntry(key: f, value: at) in look._answers.entries)
          if (now - at > longest) f,
      ];
      if (old.isNotEmpty) {
        // Only the old ones; the next time all, together. Folders that answer
        // within [longest] could otherwise take turns at being too old.
        if (look._renewed) {
          look._answers.clear();
        } else {
          old.forEach(look._answers.remove);
        }
        look._renewed = !look._renewed;
      }
      if (look._putOff && !_holding.contains(look)) {
        // A question that is out can put it off once more, so it waits for that.
        look._answers.removeWhere((f, _) => _out[f]?.sent ?? false);
        _holding.add(look);
        look._holdEnds = Timer(longest, () => _release(look));
      } else if (old.isNotEmpty && _holding.contains(look)) {
        look._holdEnds?.cancel();
        look._holdEnds = Timer(longest, () => _release(look));
      }
    }
    _askMissing(look);
    if (look._waits.isNotEmpty) return;
    look._holdEnds?.cancel();
    _kept.remove(look.key);
    _due[look.key] = look;
    final run = ++look._runs;
    unawaited(
      Future.sync(() => look._run(look))
          .catchError(
            (Object e) =>
                debugPrint('A look that waited for a folder failed: $e'),
          )
          .whenComplete(() {
            if (look._runs == run) _over(look);
          }),
    );
  }

  // [look] had its turn, or will have none.
  void _over(DriveLook look) {
    if (identical(_due[look.key], look)) _due.remove(look.key);
    if (!identical(_kept[look.key], look)) _release(look);
  }

  // Sends the questions that only [look] held back.
  void _release(DriveLook look) {
    look._holdEnds?.cancel();
    if (!_holding.remove(look)) return;
    look._renewed = false;
    for (final MapEntry(key: f, value: q) in _out.entries.toList()) {
      if (!q.sent && !_isHeld(f)) _send(f, q);
    }
  }

  bool _isHeld(String key) => _holding.any((l) => l._folders.contains(key));

  // The question to [folder] that is out, or a new one. Unless [hold] is false
  // it isn't sent while a look holds questions to the folder back.
  _Question _ask(String folder, {bool hold = true}) {
    final key = _keyOf(folder);
    final q = _out[key] ??= _Question(folder);
    if (!q.sent && !(hold && _isHeld(key))) _send(key, q);
    q.wait(limit);
    return q;
  }

  void _send(String key, _Question q) {
    q.send(limit);
    void answered(Object? _) {
      if (_disposed) return;
      _out.remove(key);
      _heard.add(key);
      q.end(true);
      final at = _clock();
      for (final look in [..._asking, ..._kept.values]) {
        if (look._folders.contains(key)) look._answers[key] = at;
        look._waits.remove(key);
      }
      for (final look in _kept.values.toList()) {
        if (look._waits.isEmpty) _goOn(look);
      }
    }

    unawaited(
      Future.sync(() => question(q.folder)).then(answered, onError: answered),
    );
  }
}

/// One look at some folders, see [DriveGate.look].
class DriveLook {
  DriveLook._(this.key, this._list, this._run, this._rank, this._resumes);

  final String key;
  final List<String> Function() _list;
  Future<void> Function(DriveLook look) _run;
  int _rank;
  int _resumes; // of the gate, when the answers were collected
  Set<String> _folders = {}; // the keys of the list when it was last read
  final Map<String, Duration> _answers = {}; // and when they came
  final Set<String> _waits = {};
  int _runs = 0;
  bool _putOff = false; // at its turn, once
  bool _renewed = false; // asked again for answers that were too old
  Timer? _holdEnds;

  // Reads the list; what is known of a folder that left it goes.
  Map<String, String> _read() {
    final folders = {for (final f in _list()) DriveGate._keyOf(f): f};
    _folders = folders.keys.toSet();
    _answers.removeWhere((f, _) => !folders.containsKey(f));
    _waits.removeWhere((f) => !folders.containsKey(f));
    return folders;
  }
}

// One question that is out, or held back.
class _Question {
  _Question(this.folder);

  final String folder;
  final Completer<bool> inTime = Completer();
  final Completer<bool> answered = Completer();
  Timer? _silence;
  Timer? _limit;
  bool sent = false;
  bool silent = false;

  void send(Duration limit) {
    sent = true;
    _silence = Timer(limit, () => silent = true);
  }

  void wait(Duration limit) => _limit ??= Timer(limit, () {
    if (!inTime.isCompleted) inTime.complete(false);
  });

  void end(bool answer) {
    _silence?.cancel();
    _limit?.cancel();
    if (!inTime.isCompleted) inTime.complete(answer);
    if (!answered.isCompleted) answered.complete(answer);
  }
}
