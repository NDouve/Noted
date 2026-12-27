// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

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
      if (!(windows ?? Platform.isWindows) || !codes.contains(e.osError?.errorCode)) rethrow;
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

/// The texts of [files], which were listed a moment ago: one that went since (errno 2 or 3)
/// is left out. Synchronous, for a condition that is polled: it waits out a brief hold on
/// Windows itself, for at most a second a file. Any other failure is thrown.
///
/// [windows] is for the helper's own tests.
List<String> textsStillThere(Iterable<File> files, {bool? windows}) => [for (final f in files) ?_textIfThere(f, windows ?? Platform.isWindows)];

String? _textIfThere(File file, bool windows) {
  for (var left = 40; ; left--) {
    try {
      return file.readAsStringSync();
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      if (code == 2 || code == 3) return null;
      if (!windows || !heldFileCodes.contains(code) || left == 0) rethrow;
      sleep(const Duration(milliseconds: 25));
    }
  }
}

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
