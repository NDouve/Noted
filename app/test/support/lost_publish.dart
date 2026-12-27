// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/src/storage/exclusive_move.dart' show debugMoveAnswer;
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugPublishAsAndroid, nonLinkPublisher;

import 'user_move.dart';

/// How a publish that lost its answer ended on the disk.
enum Lost {
  /// The file is there.
  landed,

  /// It was there, and a newer version has replaced it before anything looked.
  replaced,

  /// It never got there.
  notLanded,
}

/// Puts [text] at [path] as a sync client does: another file, moved over it.
void putTheirs(String path, String text) => File('$path.theirs')
  ..writeAsStringSync(text)
  ..renameSync(path);

/// [putTheirs] over a page the notebook may be reading at that moment, which
/// Windows refuses: tried again as a sync client does (see [whenFree]).
Future<void> putTheirsWhenFree(String path, String text, {bool? windows}) =>
    whenFree(() => putTheirs(path, text), from: '$path.theirs', to: path, windows: windows);

/// The next publish onto a path that [at] accepts ends as [how] and gives no
/// answer: it throws, or with [saysTaken] says that a file is at the name.
/// [newer] makes the version that replaces it. Returns what was published
/// there, by path, this one and any later one, until the test ends. With
/// [keepsSource] the source stays under its name too. [then] runs right after
/// it, before anything can look.
List<String> loseNextPublish(
  bool Function(String to) at,
  Lost how, {
  bool saysTaken = false,
  bool keepsSource = false,
  String Function(String mine)? newer,
  void Function()? then,
}) {
  final sent = <String>[];
  var done = false;
  debugPublishAsAndroid = true;
  nonLinkPublisher = (from, to, hook, {bool retainLink = false}) {
    hook?.call();
    if (FileSystemEntity.typeSync(to) != FileSystemEntityType.notFound) return false;
    final lose = !done && at(to);
    if (at(to)) sent.add(to);
    if (!lose) {
      File(from).renameSync(to);
      return true;
    }
    done = true;
    if (how != Lost.notLanded) {
      keepsSource ? File(from).copySync(to) : File(from).renameSync(to);
      if (how == Lost.replaced) putTheirs(to, newer == null ? 'theirs' : newer(File(to).readAsStringSync()));
    }
    then?.call();
    if (saysTaken && how != Lost.notLanded) return false;
    throw FileSystemException('lost', to, const OSError('lost', 64));
  };
  addTearDown(keepAnswers);
  return sent;
}

/// The next move onto a path that [at] accepts ends as [how] and fails with a
/// network error, or with [saysTaken] says that something is at the name;
/// [replace] puts the newer version there. Returns what was moved there, by path, this one and any later one, until the test ends.
List<String> loseNextMove(bool Function(String to) at, Lost how, {bool saysTaken = false, void Function(String to)? replace}) {
  final moves = <String>[];
  var done = false;
  debugMoveAnswer = (code, from, to) {
    if (code != 0 || !at(to)) return code;
    moves.add(to);
    if (done) return code;
    done = true;
    if (how == Lost.replaced) (replace ?? (p) => putTheirs(p, 'theirs'))(to);
    if (how == Lost.notLanded) {
      FileSystemEntity.isDirectorySync(to) ? Directory(to).renameSync(from) : File(to).renameSync(from);
    }
    if (saysTaken) return Platform.isWindows ? 183 : 17;
    return Platform.isWindows ? 64 : 110;
  };
  addTearDown(keepAnswers);
  return moves;
}

/// Publishes and moves answer again.
void keepAnswers() {
  debugMoveAnswer = null;
  debugPublishAsAndroid = null;
  nonLinkPublisher = null;
}
