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
/// A late answer stays good for as long as it took to come, up to [longestGood]: whoever waited for it
/// asks again and must not find the folder silent once more. An answer in time
/// is never reused: the next question notices a folder that fell silent since.
class DriveGate {
  DriveGate({
    this.question = _typeOf,
    this.limit = const Duration(seconds: 3),
    Duration Function()? clock,
  }) : clock = clock ?? _running();

  /// The time now, from any fixed start; it never goes back.
  Duration Function() clock;

  static Duration Function() _running() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  /// The question: a call on the folder that doesn't block the isolate. Any end
  /// of it is an answer, an error too: what follows meets the same error.
  Future<Object?> Function(String folder) question;

  /// How long a question may take before its folder is silent.
  Duration limit;

  /// The longest a late answer counts, a slower neighbour's time included (see
  /// [silentOf]). Folders that each take longer count as drives that don't answer.
  Duration longestGood = const Duration(minutes: 2);

  static Future<Object?> _typeOf(String folder) =>
      FileSystemEntity.type(folder);

  final Map<String, _Question> _out = {};
  final Set<String> _heard = {};
  // The last answer of each folder, if it came late.
  final Map<String, _Late> _late = {};
  final Map<String, _Kept> _kept = {};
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

  // Whether the last answer of [key] came late and still counts: for as long as it
  // took, or for [longest] if that is longer, and never past [longestGood]. Not once a newer question shows that
  // the folder is silent now.
  bool _good(String key, [Duration longest = Duration.zero]) {
    final a = _late[key];
    if (a == null || (_out[key]?.silent ?? false)) return false;
    final counts = a.took > longest ? a.took : longest;
    return clock() - a.at <= (counts < longestGood ? counts : longestGood);
  }

  /// True when [folder] answers within [limit], and at once while a late answer
  /// is good. False after [limit], at once while the folder is silent, and when
  /// the gate is disposed.
  Future<bool> answers(String folder) => _answers(folder, Duration.zero);

  Future<bool> _answers(String folder, Duration longest) {
    if (_disposed) return Future.value(false);
    if (_good(_keyOf(folder), longest)) return Future.value(true);
    return _ask(folder).inTime.future;
  }

  /// Asks all of [folders] at once: those that don't answer (see [answers]). The
  /// late answers among them count for as long as the slowest took (up to [longestGood]), so that
  /// folders of different speeds are all good at one time.
  Future<List<String>> silentOf(List<String> folders) async {
    var longest = Duration.zero;
    for (final f in folders) {
      final took = _late[_keyOf(f)]?.took ?? Duration.zero;
      if (took > longest) longest = took;
    }
    final ok = await Future.wait([
      for (final f in folders) _answers(f, longest),
    ]);
    return [
      for (final (i, f) in folders.indexed)
        if (!ok[i]) f,
    ];
  }

  /// Completes with true when [folder] answers, however late (at once while a
  /// late answer is good); with false when the gate is disposed first.
  Future<bool> whenAnswered(String folder) {
    if (_disposed) return Future.value(false);
    if (_good(_keyOf(folder))) return Future.value(true);
    return _ask(folder).answered.future;
  }

  /// Whether [folder] has a question that went unanswered for [limit].
  bool isSilent(String folder) => _out[_keyOf(folder)]?.silent ?? false;

  /// Whether [folder] has answered before and isn't silent now.
  bool heardFrom(String folder) =>
      _heard.contains(_keyOf(folder)) && !isSilent(folder);

  /// Runs [look] once, when all of [folders] have answered. A look already kept
  /// under [key] stays if its [rank] is higher; otherwise [look] takes its place.
  /// With [untilLeft] it doesn't wait for a folder that leaves the list (see
  /// [listed]).
  void keep(
    List<String> folders,
    String key,
    void Function() look, {
    int rank = 0,
    bool untilLeft = false,
  }) {
    if (_disposed || (_kept[key]?.rank ?? rank) > rank) return;
    final waits = folders.where((f) => !_good(_keyOf(f))).toList();
    _kept[key] = _Kept(
      {for (final f in waits) _keyOf(f)},
      rank,
      untilLeft,
      look,
    );
    waits.forEach(_ask);
    // All answered since they were asked: nothing to wait for.
    if (waits.isEmpty) scheduleMicrotask(() => _settle((_) => const []));
  }

  /// Whether [listed] has anything to do.
  bool get waitsForList => _kept.values.any((k) => k.untilLeft);

  /// Tells the gate which folders are in use now: the looks kept `untilLeft` wait
  /// for no other folder.
  void listed(Iterable<String> folders) {
    final keys = {for (final f in folders) _keyOf(f)};
    _settle(
      (k) => k.untilLeft
          ? k.folders.where((f) => !keys.contains(f)).toList()
          : const [],
    );
  }

  /// Ends every wait: no timer is left, and nothing kept runs.
  void dispose() {
    _disposed = true;
    _kept.clear();
    for (final q in _out.values) {
      q.end(false);
    }
    _out.clear();
  }

  _Question _ask(String folder) {
    final key = _keyOf(folder);
    final under = _out[key];
    if (under != null) return under;
    final q = _out[key] = _Question(limit);
    final since = clock();
    void answered(Object? _) {
      if (_disposed) return;
      _out.remove(key);
      _heard.add(key);
      if (q.silent) {
        final at = clock();
        final took = at - since;
        _late[key] = _Late(at, took > limit ? took : limit);
      } else {
        _late.remove(key);
      }
      q.end(true);
      _settle((_) => [key]);
    }

    unawaited(
      Future.sync(() => question(folder)).then(answered, onError: answered),
    );
    return q;
  }

  // Takes the folders [done] gives off each kept look, and runs those that wait
  // for none any more.
  void _settle(List<String> Function(_Kept k) done) {
    final looks = [
      for (final e in _kept.entries)
        if ((e.value.folders..removeAll(done(e.value))).isEmpty) e,
    ];
    for (final e in looks) {
      _kept.remove(e.key);
    }
    for (final e in looks) {
      try {
        e.value.look();
      } on Object catch (error) {
        debugPrint(
          'A look that waited for a folder failed: $error',
        ); // the others still run
      }
    }
  }
}

// One question that is out.
class _Question {
  _Question(Duration limit) {
    _limit = Timer(limit, () {
      silent = true;
      inTime.complete(false);
    });
  }

  final Completer<bool> inTime = Completer();
  final Completer<bool> answered = Completer();
  late final Timer _limit;
  bool silent = false;

  void end(bool answer) {
    _limit.cancel();
    if (!inTime.isCompleted) inTime.complete(answer);
    answered.complete(answer);
  }
}

// An answer that came after the limit: when, and how long it took.
class _Late {
  _Late(this.at, this.took);
  final Duration at;
  final Duration took;
}

class _Kept {
  _Kept(this.folders, this.rank, this.untilLeft, this.look);
  final Set<String> folders; // those it still waits for
  final int rank;
  final bool untilLeft;
  final void Function() look;
}
