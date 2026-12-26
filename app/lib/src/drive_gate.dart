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
class DriveGate {
  DriveGate({this.question = _typeOf, this.limit = const Duration(seconds: 3)});

  /// The question: a call on the folder that doesn't block the isolate. Any end
  /// of it is an answer, an error too: what follows meets the same error.
  Future<Object?> Function(String folder) question;

  /// How long a question may take before its folder is silent.
  Duration limit;

  static Future<Object?> _typeOf(String folder) =>
      FileSystemEntity.type(folder);

  final Map<String, _Question> _out = {};
  final Set<String> _heard = {};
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

  /// True when [folder] answers within [limit]. False after that, at once while
  /// it is silent, and when the gate is disposed.
  Future<bool> answers(String folder) =>
      _disposed ? Future.value(false) : _ask(folder).inTime.future;

  /// Completes with true when [folder] answers, however late; with false when
  /// the gate is disposed first.
  Future<bool> whenAnswered(String folder) =>
      _disposed ? Future.value(false) : _ask(folder).answered.future;

  /// Whether [folder] has a question that went unanswered for [limit].
  bool isSilent(String folder) => _out[_keyOf(folder)]?.silent ?? false;

  /// Whether [folder] has answered before and isn't silent now.
  bool heardFrom(String folder) =>
      _heard.contains(_keyOf(folder)) && !isSilent(folder);

  /// Runs [look] once, when [folder] answers. A look already kept under [key]
  /// stays if its [rank] is higher; otherwise [look] takes its place. With
  /// [untilLeft] it also runs when the folder leaves the list (see [listed]).
  void keep(
    String folder,
    String key,
    void Function() look, {
    int rank = 0,
    bool untilLeft = false,
  }) {
    if (_disposed || (_kept[key]?.rank ?? rank) > rank) return;
    _kept[key] = _Kept(_keyOf(folder), rank, untilLeft, look);
    _ask(folder);
  }

  /// Whether [listed] has anything to do.
  bool get waitsForList => _kept.values.any((k) => k.untilLeft);

  /// Tells the gate which folders are in use now: the looks kept `untilLeft` for
  /// any other folder run.
  void listed(Iterable<String> folders) {
    final keys = {for (final f in folders) _keyOf(f)};
    _run((k) => k.untilLeft && !keys.contains(k.folder));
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
    void answered(Object? _) {
      if (_disposed) return;
      _out.remove(key);
      _heard.add(key);
      q.end(true);
      _run((k) => k.folder == key);
    }

    unawaited(
      Future.sync(() => question(folder)).then(answered, onError: answered),
    );
    return q;
  }

  void _run(bool Function(_Kept k) which) {
    final looks = [
      for (final e in _kept.entries)
        if (which(e.value)) e,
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

class _Kept {
  _Kept(this.folder, this.rank, this.untilLeft, this.look);
  final String folder;
  final int rank;
  final bool untilLeft;
  final void Function() look;
}
