// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:noted_core/noted_core.dart' show isSharingViolation;

import 'io_trace.dart' show openFilesStay;

/// Windows: "access denied" (5) and "in use" (32, or 33 for a locked part), met
/// while the app still holds or replaces a file.
const heldFileCodes = {5, 32, 33};

/// Runs [op], trying again while Windows reports one of [codes], for at most
/// [limit]. Anything else (a missing file among them) is thrown at once, as is
/// everything off Windows. Giving up throws the last error, of the same type,
/// with its path and the number of attempts in the message.
///
/// [windows], [now] and [wait] are for the helper's own tests.
Future<T> retryWhileHeld<T>(
  Future<T> Function() op, {
  Set<int> codes = heldFileCodes,
  Duration limit = const Duration(seconds: 5),
  String? path,
  bool? windows,
  DateTime Function() now = DateTime.now,
  Future<void> Function(Duration) wait = Future<void>.delayed,
}) async {
  final end = now().add(limit);
  var attempts = 0;
  while (true) {
    attempts++;
    try {
      return await op();
    } on FileSystemException catch (e, stack) {
      if (!(windows ?? openFilesStay) || !codes.contains(e.osError?.errorCode)) rethrow;
      if (now().isAfter(end)) {
        Error.throwWithStackTrace(_gaveUp(e, path, '${e.message} (still held after $attempts attempts)'), stack);
      }
      await wait(const Duration(milliseconds: 25));
    }
  }
}

/// [e] again with [message], still of its own type. A held file is
/// [PathAccessException] for errno 5 and the base type for 32 and 33.
FileSystemException _gaveUp(FileSystemException e, String? path, String message) {
  final at = e.path ?? path;
  return switch (e) {
    PathAccessException() => PathAccessException(at ?? '', e.osError!, message),
    PathExistsException() => PathExistsException(at ?? '', e.osError!, message),
    _ => FileSystemException(message, at, e.osError),
  };
}

/// [retryWhileHeld] for what a test does to files the watching notebook reads
/// at the same moment (a rename or delete over a file being read is refused),
/// or to a folder a finishing save is still writing into (145, "directory not
/// empty"). Gives up after 20 seconds.
Future<T> busyRetry<T>(Future<T> Function() op, {bool? windows}) =>
    retryWhileHeld(op, codes: const {5, 32, 145}, limit: const Duration(seconds: 20), windows: windows);

/// The text of [file], read past a short hold on it.
Future<String> readStringWhenFree(File file) => retryWhileHeld(file.readAsString, path: file.path);

/// The bytes of [file], read past a short hold on it.
Future<List<int>> readBytesWhenFree(File file) => retryWhileHeld(file.readAsBytes, path: file.path);

/// [file] decoded as JSON. Content that isn't JSON fails at once.
Future<Object?> readJsonWhenFree(File file) async => jsonDecode(await readStringWhenFree(file));

/// Deletes [folder] and what is in it at tear-down, if it is there. A test that
/// owns a notebook uses `deleteTestFolder`, which settles it first.
Future<void> deleteFolderWhenFree(Directory folder) async {
  if (!folder.existsSync()) return;
  await retryWhileHeld(() => folder.delete(recursive: true), codes: {...heldFileCodes, 145}, path: folder.path);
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

/// The text of [file], which was listed a moment ago, or null when it went since (errno 2 or
/// 3). Synchronous, for a condition that is polled: it waits out a brief hold on Windows
/// itself, for at most a second. Any other failure is thrown.
///
/// [windows] is for the helper's own tests.
String? textIfThere(File file, {bool? windows}) {
  for (var left = 40; ; left--) {
    try {
      return file.readAsStringSync();
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      if (code == 2 || code == 3) return null;
      if (!(windows ?? openFilesStay) || !const {5, 32, 33}.contains(code) || left == 0) rethrow;
      sleep(const Duration(milliseconds: 25));
    }
  }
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
