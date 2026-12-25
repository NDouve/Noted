// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:noted_core/noted_core.dart';

import 'journal.dart';

/// Deletes a working copy that nothing uses any more, with its state folder:
/// the copy is never the only copy. Returns the paths of what it left.
///
/// Only files the journal lists go, each only while it still holds the bytes the
/// engine put there, and with them what a round that was cut short leaves in the
/// state folder: a numbered download in `tmp`, and a kept copy named by its own
/// content. Then the folders that are empty. A link is never
/// followed; one at the place of a folder leaves everything behind it. An
/// unreadable journal leaves everything. A call that was cut short is simply
/// made again: the journal goes last.
///
/// With [journalFirst] it goes first, so that from then on no engine takes what
/// is left for a whole copy, however the call ends. One that can't be read goes
/// too, and leaves the rest; when it can't be deleted, everything stays.
///
/// No engine may be running on the folders, and nothing above them may be a
/// link: that is for the caller to check.
Future<List<String>> retireCopy({
  required Directory workingCopy,
  required Directory stateDir,
  bool journalFirst = false,
}) async {
  final sep = Platform.pathSeparator;
  final left = <String>[];
  FileSystemEntityType typeOf(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false);
  bool isFolder(String path) => typeOf(path) == FileSystemEntityType.directory;

  // A path in the journal is relative and made of usable names; a folder on
  // it that is a link holds what is under it back.
  bool isReached(String relative) {
    var at = workingCopy.path;
    if (!isFolder(at)) return false;
    final names = relative.split('/');
    for (final name in names.take(names.length - 1)) {
      at = '$at$sep$name';
      if (!isFolder(at)) return false;
    }
    return true;
  }

  String at(String relative) =>
      '${workingCopy.path}$sep${relative.replaceAll('/', sep)}';

  if (isFolder(stateDir.path)) {
    final store = JournalStore(stateDir);
    Journal? journal;
    if (typeOf(store.file.path) != FileSystemEntityType.link) {
      try {
        journal = await store.load() ?? Journal();
      } on JournalUnreadable {
        // Nothing is listed, so nothing goes.
      }
    }
    Future<void> dropJournal({required bool inUse}) async {
      if (!inUse) await store.file.delete();
    }

    final isFirst =
        journalFirst && typeOf(store.file.path) == FileSystemEntityType.file;
    if (isFirst) {
      try {
        await dropJournal(inUse: false);
      } on FileSystemException {
        // Everything stays, and is found below.
        journal = null;
      }
    }
    if (journal != null) {
      Future<void> drop(String path, ContentIdentity? identity) async {
        try {
          if (identity == null || typeOf(path) != FileSystemEntityType.file) {
            return;
          }
          if (await ContentIdentity.ofFile(path) == identity) {
            await File(path).delete();
          }
        } on FileSystemException {
          // Left, and found below.
        }
      }

      // The engine's own files in the state folder, by the names it gives them.
      Future<void> dropOwn(String folder, RegExp whole, RegExp partial) async {
        final dir = '${stateDir.path}$sep$folder';
        if (!isFolder(dir)) return;
        for (final e in Directory(dir).listSync(followLinks: false)) {
          final path = e.path, name = path.split(RegExp(r'[\\/]')).last;
          try {
            if (typeOf(path) != FileSystemEntityType.file) continue;
            if (partial.hasMatch(name) ||
                whole.hasMatch(name) &&
                    (await ContentIdentity.ofFile(path)).sha256 == name) {
              await File(path).delete();
            }
          } on FileSystemException {
            // Left, and found below.
          }
        }
      }

      for (final rec in journal.files.values) {
        if (isReached(rec.path)) await drop(at(rec.path), rec.base);
      }
      if (journal.moving case final moving?) {
        for (final path in [moving.oldPath, moving.newPath]) {
          if (isReached(path)) await drop(at(path), moving.identity);
        }
      }
      final blob = RegExp(r'^[0-9a-f]{64}$');
      final part = RegExp(r'^[0-9a-f]{64}\.part-\d+$');
      await dropOwn('base', blob, part);
      await dropOwn('keep', blob, part);
      await dropOwn('tmp', blob, RegExp(r'^\d+\.(dl|rs|cmp|rp)$'));
    }
    final beside = '${store.file.path}.tmp';
    try {
      if (journal != null) {
        if (typeOf(beside) == FileSystemEntityType.file) {
          await File(beside).delete();
        }
        // While a file it lists is still there, the next call needs it.
        final inUse = journal.files.values.any(
          (r) => isReached(r.path) && File(at(r.path)).existsSync(),
        );
        if (!isFirst) await dropJournal(inUse: inUse);
      }
    } on FileSystemException {
      // Left, and found below.
    }
  }

  // Not recursive: a folder that still holds something stays.
  Future<void> close(String path) async {
    if (!isFolder(path)) {
      if (typeOf(path) != FileSystemEntityType.notFound) left.add(path);
      return;
    }
    try {
      for (final e in Directory(path).listSync(followLinks: false)) {
        if (e is Directory) {
          await close(e.path);
        } else {
          left.add(e.path);
        }
      }
      if (Directory(path).listSync(followLinks: false).isEmpty) {
        await Directory(path).delete();
      }
    } on FileSystemException {
      left.add(path);
    }
  }

  await close(workingCopy.path);
  await close(stateDir.path);
  return left;
}
