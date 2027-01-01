// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:noted_core/noted_core.dart' show isSharingViolation;

/// Runs [op], trying again while Windows reports the file as in use (the
/// watching notebook reads these files at the same moment, and a rename or
/// delete over a file being read is refused), or reports a folder being deleted
/// as not empty (a save that was still finishing wrote into it). Gives up after
/// a deadline.
Future<T> busyRetry<T>(Future<T> Function() op) async {
  final end = DateTime.now().add(const Duration(seconds: 20));
  while (true) {
    try {
      return await op();
    } on FileSystemException catch (e) {
      // Only "access denied" (5), "in use" (32) and "directory not empty"
      // (145, a save that was still finishing wrote into a folder being
      // deleted) on Windows are transient here; anything else is a real
      // failure and is reported at once.
      final code = e.osError?.errorCode;
      final busy = Platform.isWindows && (code == 5 || code == 32 || code == 145);
      if (!busy || DateTime.now().isAfter(end)) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }
}

// Reads that run beside the app's own writes. They try again for what such a
// write does for a moment, and for nothing else: Windows refuses to open a file
// another one is being renamed over (a sharing violation), and a page or binder
// file isn't there between being set aside and the new one being published.

/// What [read] gives, tried again while the file is in use (at most 2 s).
/// Blocks, which is enough for a file that is renamed over ([savedText]): that
/// rename is under way outside Dart. A file that is set aside first needs the
/// event loop to come back: [readNow] in a poll, [textWhenThere] elsewhere.
T readInUse<T>(T Function() read) {
  final end = DateTime.now().add(const Duration(seconds: 2));
  while (true) {
    try {
      return read();
    } on FileSystemException catch (e) {
      if (!isSharingViolation(e) || DateTime.now().isAfter(end)) rethrow;
      sleep(const Duration(milliseconds: 5));
    }
  }
}

/// The text of binders.json, or another [file] the app saves by renaming
/// `<name>.tmp` over it. Windows refuses that rename while the file is open, so a
/// read at that moment makes the app's save fail. The app starts the rename from
/// the event loop, which this read blocks: with no `.tmp` there, none is under
/// way. One that stays (a write that isn't done, or a save that failed) is
/// waited for only as long as a rename takes.
String savedText(File file) {
  final tmp = File('${file.path}.tmp');
  final end = DateTime.now().add(const Duration(milliseconds: 200));
  while (tmp.existsSync() && DateTime.now().isBefore(end)) {
    sleep(const Duration(milliseconds: 1));
  }
  return readInUse(file.readAsStringSync);
}

/// What [read] gives for one look of a poll, or null while the file isn't there.
T? readNow<T>(T Function() read) {
  try {
    return readInUse(read);
  } on PathNotFoundException {
    return null;
  }
}

/// The text of [file], waiting until it is there (at most 10 s). Not for a
/// widget test, where the app's write goes on only with the frames: pump
/// between looks with [readNow] there.
Future<String> textWhenThere(File file) async {
  final end = DateTime.now().add(const Duration(seconds: 10));
  while (DateTime.now().isBefore(end)) {
    if (readNow(file.readAsStringSync) case final text?) return text;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  return readInUse(file.readAsStringSync);
}
