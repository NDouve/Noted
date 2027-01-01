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
/// it could run until its turn, their new questions to those of its folders that
/// answered late are held back (for [longest] at most while it still waits for an
/// answer).
///
/// Work that touches a folder after its question can hang there too ([during]):
/// from [limit] on the folder counts as silent for the looks until it returns.
class DriveGate {
  DriveGate({
    this.question = _typeOf,
    this.limit = const Duration(seconds: 3),
    Duration Function()? clock,
    DateTime Function()? wall,
  }) : _clock = clock ?? _running(),
       _wall = wall ?? DateTime.now;

  // The time now, from any fixed start; it never goes back, and may stand still
  // while the machine sleeps.
  final Duration Function() _clock;

  // The time of day: when it gained more than [_slept] on [_clock], the machine
  // slept, or somebody set it.
  final DateTime Function() _wall;
  static const _slept = Duration(seconds: 30);

  static Duration Function() _running() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  /// The question: a call on the folder that doesn't block the isolate. Any end
  /// of it is an answer, an error too: what follows meets the same error.
  Future<Object?> Function(String folder) question;

  /// How long a question may take before its folder is silent.
  Duration limit;

  /// The oldest an answer may be when the look that collected it runs. One from
  /// before the machine slept doesn't count at all.
  Duration longest = const Duration(minutes: 2);

  /// The oldest it may be at the look's turn, which can come a while later.
  Duration longestAtTurn = const Duration(minutes: 4);

  static Future<Object?> _typeOf(String folder) =>
      FileSystemEntity.type(folder);

  final Map<String, _Question> _out = {};
  final Set<String> _heard = {};
  final Map<String, _Kind> _kinds = {}; // by the last answer about the folder itself
  final Set<String> _late = {}; // whose last answer came after the limit
  final Set<DriveLook> _asking = {}; // within the limit
  final Set<_Work> _works = {}; // that has not returned
  final Map<String, DriveLook> _kept = {};
  final Map<String, DriveLook> _due = {}; // were kept, wait for their turn
  final Set<DriveLook> _holding = {};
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
  /// the folder is silent, and when the gate is disposed. With [hold] false the
  /// question is not held back for a look: what the user asked for waits for none.
  Future<bool> answers(String folder, {bool hold = true}) =>
      _disposed ? Future.value(false) : _ask(folder, hold: hold).inTime.future;

  /// Completes with true when [folder] answers, however late; with false when
  /// the gate is disposed first. Asked after that (a save left behind that starts
  /// late), it still waits for the answer. Never held back: a save may wait for it, and
  /// the turn of a look can wait for the save. [ask] is the question, when this is
  /// the one that asks: about the file the caller goes on to, in [folder].
  Future<bool> whenAnswered(String folder, [Future<Object?> Function()? ask]) {
    if (!_disposed) return _ask(folder, hold: false, ask: ask).answered.future;
    return Future.sync(ask ?? () => question(folder))
        .then((_) => true, onError: (Object _) => true);
  }

  /// Whether [folder] has a question that went unanswered for [limit], or work
  /// that hangs in it ([during]).
  bool isSilent(String folder) {
    final key = _keyOf(folder);
    return (_out[key]?.silent ?? false) || _hangs(key);
  }

  bool _hangs(String key) => _works.any((w) => w.folder == key && w.hangs);

  /// Runs [work], a save in [folder]. When it takes longer than [limit] the
  /// folder counts as silent for the looks until it returns, whatever the folder
  /// answers. [answers], [whenAnswered] and a look `pastHung` still go by the
  /// answer: what the user does is not stopped by a save that hangs.
  Future<T> during<T>(String folder, Future<T> Function() work) async {
    if (_disposed) return work();
    final w = _Work(_keyOf(folder));
    w.timer = Timer(limit, () => w.hangs = true);
    _works.add(w);
    try {
      return await work();
    } finally {
      w.timer.cancel();
      _works.remove(w);
      if (w.hangs) _returned(w.folder);
    }
  }

  /// The caller has left behind what runs in [folder] ([during]), which may never
  /// return: it doesn't stop the looks any more once the folder answers a question.
  void leftBehind(String folder) {
    final key = _keyOf(folder);
    final left = [for (final w in _works) if (w.folder == key) w];
    if (_disposed || left.isEmpty) return;
    unawaited(
      _ask(folder, hold: false).answered.future.then((answered) {
        if (!answered) return;
        for (final w in left) {
          w.timer.cancel();
          w.hangs = false;
        }
        _returned(key);
      }),
    );
  }

  // Work that hung in the folder [key] is back, or left behind: what waits for it
  // is asked now, unless more hangs there.
  void _returned(String key) {
    if (_disposed || _hangs(key)) return;
    for (final look in _kept.values.toList()) {
      if (look._waits.contains(key)) _goOn(look);
    }
  }

  /// Whether [folder] has answered before and isn't silent now.
  bool heardFrom(String folder) =>
      _heard.contains(_keyOf(folder)) && !isSilent(folder);

  /// Whether [folder] is a folder, by its last answer: false when there is none.
  /// Null when it never answered, or the answer said neither. A question about a
  /// file in it ([whenAnswered]) says nothing of it.
  bool? isFolder(String folder) => _kinds[_keyOf(folder)]?.folder;

  /// Whether [folder] said within the last [limit] that it is a folder, and isn't
  /// silent: a call that blocks may be made on it.
  bool isFolderNow(String folder) {
    final kind = _kinds[_keyOf(folder)];
    return kind != null &&
        kind.folder == true &&
        !isSilent(folder) &&
        !_isOld(kind.answer, limit);
  }

  /// Asks all of [folders] at once. When they answer within [limit], completes
  /// with the look, which the caller then runs; [turn] says whether it still may.
  ///
  /// Otherwise completes with null: the look is kept, and the gate calls [run]
  /// when it may run. While one is kept under [key], or waits for its turn after
  /// it, asking again does nothing, except that a higher [rank] takes the place
  /// of a look that still waits. From its first turn on it may have missed what
  /// the caller knows of, so asking again is a new look. With [once] nothing is
  /// done either while one of the same key asks, or while one that was kept runs.
  /// With [pastHung] work that hangs in a folder ([during]) doesn't stop the look.
  /// With [ofFolder] a question about a file ([whenAnswered]) doesn't answer it: the
  /// look then asks about the folder itself ([isFolder]).
  ///
  /// [folders] is read again as the look goes on (see [listed]).
  Future<DriveLook?> look(
    String key,
    List<String> Function() folders,
    Future<void> Function(DriveLook look) run, {
    int rank = 0,
    bool once = false,
    bool pastHung = false,
    bool ofFolder = false,
  }) async {
    if (_disposed || (once && _asking.any((l) => l.key == key))) return null;
    final look = DriveLook._(key, folders, run, rank, once, pastHung, ofFolder);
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
  /// silent and each has answered it, not too long ago. If not, it is kept again:
  /// it waits for the other folders and runs from its start. With [more] another
  /// turn follows.
  bool turn(DriveLook look, {bool more = false}) {
    if (_disposed) return false;
    final folders = look._read();
    look._answers.removeWhere(
      (f, a) =>
          (_out[f]?.silent ?? false) ||
          (_hangs(f) && !look._pastHung) ||
          _isOld(a, longestAtTurn),
    );
    final go = folders.keys.every(look._answers.containsKey);
    if (!go || !look._once) _leaveDue(look);
    if (!go || !more) _release(look);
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

  /// Ends every wait: no timer is left, and nothing kept runs.
  void dispose() {
    _disposed = true;
    for (final look in _holding) {
      look._holdEnds?.cancel();
    }
    for (final q in _out.values) {
      q.end(false);
    }
    for (final w in _works) {
      w.timer.cancel();
    }
    _works.clear();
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

  bool _isOld(_Answer a, [Duration? most]) {
    final since = _clock() - a.at;
    return since > (most ?? longest) || _wall().difference(a.wall) - since > _slept;
  }

  // Runs [look] if it waits for nothing more, or asks what it still has to.
  void _goOn(DriveLook look) {
    look._waits.removeWhere(look._answers.containsKey);
    if (look._waits.isEmpty) {
      final old = [
        for (final MapEntry(key: f, value: a) in look._answers.entries)
          if (_isOld(a)) f,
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
            if (look._runs != run) return;
            _leaveDue(look);
            if (!identical(_kept[look.key], look)) _release(look);
          }),
    );
  }

  void _leaveDue(DriveLook look) {
    if (identical(_due[look.key], look)) _due.remove(look.key);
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

  // A folder that answers in time can't put a look off, so nobody waits for it.
  bool _isHeld(String key) =>
      _late.contains(key) && _holding.any((l) => l._folders.contains(key));

  // The question to [folder] that is out, or a new one. Unless [hold] is false
  // it isn't sent while a look holds questions to the folder back.
  _Question _ask(
    String folder, {
    bool hold = true,
    Future<Object?> Function()? ask,
  }) {
    final key = _keyOf(folder);
    final q = _out[key] ??= _Question(folder, ask);
    if (!q.sent && !(hold && _isHeld(key))) _send(key, q);
    q.wait(limit);
    return q;
  }

  void _send(String key, _Question q) {
    q.send(limit);
    void answered(Object? said) {
      if (_disposed) return;
      _out.remove(key);
      _heard.add(key);
      q.silent ? _late.add(key) : _late.remove(key);
      q.end(true);
      final a = _Answer(_clock(), _wall());
      if (q.ask == null) {
        _kinds[key] = _Kind(
          said is FileSystemEntityType
              ? said == FileSystemEntityType.directory
              : null,
          a,
        );
      }
      for (final look in [..._asking, ..._kept.values, ..._due.values]) {
        // The others ask again when what hangs there returns.
        if (_hangs(key) && !look._pastHung) continue;
        if (q.ask != null && look._ofFolder) continue; // asks once more, below
        if (look._folders.contains(key)) look._answers[key] = a;
        look._waits.remove(key);
      }
      for (final look in _kept.values.toList()) {
        final more = q.ask != null && look._ofFolder && look._waits.contains(key);
        if (look._waits.isEmpty || more) _goOn(look);
      }
    }

    unawaited(
      Future.sync(q.ask ?? () => question(q.folder))
          .then(answered, onError: answered),
    );
  }
}

/// One look at some folders, see [DriveGate.look].
class DriveLook {
  DriveLook._(
    this.key,
    this._list,
    this._run,
    this._rank,
    this._once,
    this._pastHung,
    this._ofFolder,
  );

  final String key;
  final List<String> Function() _list;
  Future<void> Function(DriveLook look) _run;
  int _rank;
  final bool _once;
  final bool _pastHung;
  final bool _ofFolder;
  Set<String> _folders = {}; // the keys of the list when it was last read
  final Map<String, _Answer> _answers = {};
  final Set<String> _waits = {};
  int _runs = 0;
  bool _putOff = false; // at its turn, once
  bool _renewed = false; // asked again for answers that were too old
  Timer? _holdEnds;

  /// Whether [folder] has answered this look.
  bool covers(String folder) => _answers.containsKey(DriveGate._keyOf(folder));

  // Reads the list; what is known of a folder that left it goes.
  Map<String, String> _read() {
    final folders = {for (final f in _list()) DriveGate._keyOf(f): f};
    _folders = folders.keys.toSet();
    _answers.removeWhere((f, _) => !folders.containsKey(f));
    _waits.removeWhere((f) => !folders.containsKey(f));
    return folders;
  }
}

// Work that runs in a folder; [hangs] from the limit on.
class _Work {
  _Work(this.folder);
  final String folder;
  late final Timer timer;
  bool hangs = false;
}

// What the last answer said of a folder: whether it is one, or null.
class _Kind {
  _Kind(this.folder, this.answer);
  final bool? folder;
  final _Answer answer;
}

// When an answer came, on both clocks.
class _Answer {
  _Answer(this.at, this.wall);
  final Duration at;
  final DateTime wall;
}

// One question that is out, or held back.
class _Question {
  _Question(this.folder, this.ask);

  final String folder;
  final Future<Object?> Function()? ask;
  Completer<bool> inTime = Completer();
  final Completer<bool> answered = Completer();
  Timer? _silence;
  Timer? _limit;
  bool sent = false;
  bool silent = false;

  void send(Duration limit) {
    sent = true;
    _silence = Timer(limit, () => silent = true);
    // The time it was held back for doesn't count: who asks now has the whole limit.
    if (_limit == null) return;
    _limit!.cancel();
    _limit = null;
    if (inTime.isCompleted) inTime = Completer();
    wait(limit);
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
