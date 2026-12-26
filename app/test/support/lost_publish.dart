// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugPublishAsAndroid, nonLinkPublisher;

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

/// The next publish onto a path that [at] accepts ends as [how] and gives no
/// answer: it throws, or with [saysTaken] says that a file is at the name.
/// [newer] makes the version that replaces it. Returns what was published
/// there, by path, this one and any later one, until the test ends.
List<String> loseNextPublish(bool Function(String to) at, Lost how, {bool saysTaken = false, String Function(String mine)? newer}) {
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
      File(from).renameSync(to);
      if (how == Lost.replaced) putTheirs(to, newer == null ? 'theirs' : newer(File(to).readAsStringSync()));
    }
    if (saysTaken && how != Lost.notLanded) return false;
    throw FileSystemException('lost', to, const OSError('lost', 64));
  };
  addTearDown(keepAnswers);
  return sent;
}

/// Publishes answer again.
void keepAnswers() {
  debugPublishAsAndroid = null;
  nonLinkPublisher = null;
}
