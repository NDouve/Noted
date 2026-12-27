// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:math';

import 'package:noted_core/noted_core_read.dart';
// The core's read-only barrel leaves out storage code; two storage files are
// imported directly (invariant_test.dart allows exactly these two).
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart' show PublishAnswer, publicationStamp, publishAnswerOf, publishExclusive;
// ignore: implementation_imports
import 'package:noted_core/src/storage/dataless.dart' show hasStub, isDataless;
// ignore: implementation_imports
import 'package:noted_core/src/storage/drop_verified.dart' show dropVerified, isSharingViolation, verifiedSuffix;

import 'running_probe.dart' show LockGate, LockIdentity;

/// What happened to a page file given to [ClosedWriter.replacePage].
enum PageReplace {
  /// The new text is in place.
  done,

  /// The file's bytes were not the ones the caller read, or the page went
  /// away before it was moved aside (Noted's own save does that for a moment),
  /// so nothing was written. The caller may read again and retry.
  changed,

  /// The path is not a page file in a folder the writer was given, or the
  /// file could not be read or written. Nothing was changed.
  refused,

  /// Another writer put a file at the page's path while the replacement was
  /// under way, so the new text was not published. That file is untouched;
  /// the page's previous bytes are kept as a conflict copy beside it. The
  /// caller may retry later.
  busy,

  /// The new text was published, but the page's path could not be confirmed
  /// to hold exactly it when the aside was about to be dropped (R-2; discovery
  /// R-1, R-7): replaced again, unreadable, its identity changed or in
  /// doubt. The aside stays for Noted. The write may have landed: it is
  /// neither counted as landed nor retried. Also when the page could not be put
  /// back and nothing is at its path: only the aside holds it.
  unconfirmed,
}

/// The narrow writer (invariant 4, wording of run 2026-11-01-03): the only
/// code in the MCP server that writes a file. It can do exactly three things:
///
/// 1. append one line to the server's own access log, `ai-mcp-log.jsonl`
///    beside `ai-access.json` ([appendLog]);
/// 2. replace a page file (`*.canvas`) that is directly inside one of the
///    folders it was given, by move-aside publication: the new text goes to a
///    temporary file, the page file is moved to a conflict-copy-named file
///    beside it and the temporary file is published exclusively at the page's
///    path ([replacePage]). If another writer got there first, the aside is
///    kept as a conflict copy, never deleted; and
/// 3. create a new page file for a steward (invariant 4 (3), 0241)
///    ([createPage]): published exclusively, never over a file.
///
/// It never creates a folder, never deletes or renames anything but its own
/// temporary file and aside (the aside is deleted only after being renamed to a
/// fresh name and found, twice, to still hold the page's previous bytes, while
/// the page still holds the new text; in any doubt it stays for Noted's
/// sweep), and never follows a link out of the folders: the page file
/// must itself be a plain file (not a link) whose real folder is one of the
/// given folders' real paths. The invariant test checks that no other file in
/// the server (or the core it imports) calls a file-writing API.
final class ClosedWriter {
  /// [dataDir] is the app's data folder (where the log goes); [folders] are
  /// the page folders the server's library lists.
  ///
  /// [publish] is for tests only (the invariant test checks that no code
  /// outside the tests passes it): it stands in for [publishExclusive].
  ClosedWriter({
    required this.dataDir,
    required Iterable<String> folders,
    Future<bool> Function(File tmp, String target)? publish,
  }) : folders = List.unmodifiable(folders),
       publish = publish ?? publishExclusive;

  final Directory dataDir;
  final List<String> folders;

  /// Test seams: called after the previous bytes are verified and before the
  /// new file is published (where a sync writer could get in); and before the
  /// aside is deleted after publishing.
  Future<void> Function()? beforePublish;
  Future<void> Function(File aside)? beforeAsideDelete;

  /// Test seams for the aside's drop: with the path it was renamed to, before
  /// the final check and after the final read.
  Future<void> Function(String path)? beforeFinalCheck;
  Future<void> Function(String path)? afterFinalRead;

  /// A test seam: stands in for `publicationStamp`, the published page's
  /// identity around its final read (a stamp, `noStampsHere` where the volume
  /// gives none, or null for doubt).
  Object? Function(String path)? stampOf;

  /// The waits between the tries of the move aside while another process holds
  /// the page (a Windows sharing violation), and of putting it back: five tries
  /// in all. A test seam.
  List<Duration> sharingRetryDelays = const [
    Duration(milliseconds: 100),
    Duration(milliseconds: 200),
    Duration(milliseconds: 400),
    Duration(milliseconds: 800),
  ];

  /// A test seam: true counts errno 32 and 33 (and 5, as the page is put back)
  /// as a sharing violation on any platform. Null: the platform decides.
  bool? sharingAsWindows;

  /// Publishes a finished file at a path without replacing.
  final Future<bool> Function(File tmp, String target) publish;

  /// A test seam: called after the first look at the page, before it is moved aside.
  Future<void> Function()? beforeAside;

  /// The extension of a page file.
  static const String pageExtension = '.canvas';

  static final String _sep = Platform.pathSeparator;

  File get _log => File('${dataDir.path}$_sep$aiMcpLogFileName');

  /// Appends [line] (one JSON object, no newline in it) and a newline to the
  /// access log, creating the file if it is not there. Never rewrites what is
  /// already in it. Returns false if it could not (the data folder is gone,
  /// say); a failed log never fails the request it records.
  Future<bool> appendLog(String line) async {
    if (line.contains('\n') || line.contains('\r')) return false;
    // The app may hold the file locked while it trims it: a few tries over
    // about a second, then give up quietly (the log is best effort).
    for (var attempt = 0; attempt < 5; attempt++) {
      if (attempt > 0) await Future<void>.delayed(const Duration(milliseconds: 250));
      try {
        if (!await dataDir.exists()) return false;
        // Never through a link: the log is a plain file or not there yet.
        final kind = await FileSystemEntity.type(_log.path, followLinks: false);
        if (kind != FileSystemEntityType.file && kind != FileSystemEntityType.notFound) return false;
        final raf = await _log.open(mode: FileMode.append);
        try {
          // The app's trim holds this same lock while it rewrites the file. A
          // non-blocking try, so a held lock never hangs the caller.
          await raf.lock(FileLock.exclusive);
          // The app may have shortened the file between the open and the
          // lock: write at its end now, not where it ended at open time.
          final length = await raf.length();
          // A torn last line (a crash mid-write) has no newline: start a new
          // line first so this entry never joins it. Only ever appends.
          var lead = '';
          if (length > 0) {
            await raf.setPosition(length - 1);
            if (await raf.readByte() != 0x0A) lead = '\n';
          }
          await raf.setPosition(length);
          await raf.writeString('$lead$line\n');
          await raf.flush();
          await raf.unlock();
        } finally {
          await raf.close();
        }
        return true;
      } on FileSystemException catch (e) {
        // Only a lock or sharing violation is worth another try.
        if (!_isLockViolation(e)) return false;
      } on Object {
        return false;
      }
    }
    return false;
  }

  // Windows: 32 sharing violation, 33 lock violation. POSIX: EAGAIN (11 Linux,
  // 35 macOS), as fcntl reports a lock held by another process. EACCES (13) is
  // left out: on POSIX it usually means the file really can't be written, and
  // retrying would only slow every logged request down.
  static bool _isLockViolation(FileSystemException e) {
    final code = e.osError?.errorCode;
    return Platform.isWindows ? (code == 32 || code == 33) : (code == 11 || code == 35);
  }

  /// Replaces the page file [path] with [text] if its bytes are still
  /// [expected] (what the caller read). Returns [PageReplace.done],
  /// [PageReplace.changed] if the file differs from [expected] or went away
  /// after the first look (nothing written), [PageReplace.busy] or [PageReplace.refused].
  ///
  /// Move-aside publication (run 2026-11-03-01): the full text is written
  /// first to a temporary file beside the page (not a `.canvas` name). The page
  /// file is then moved to a unique aside name with the shape of a sync
  /// client's conflict copy (`<page>-NOTED-MCP-<random>.canvas`, which the
  /// app's scanner reads) and its bytes there are checked against [expected].
  /// The temporary file is published at the page's path with
  /// [publishExclusive], which never replaces a file. Nothing is ever written
  /// at the page's path after the move aside.
  ///
  /// If a file is at the page's path at that point (another writer, such as a
  /// sync client, put one there), it is untouched, the aside stays as a
  /// conflict copy holding the page's previous bytes, and the answer is
  /// [PageReplace.busy], or [PageReplace.unconfirmed] unless the publish is
  /// known not to have landed. The server never deletes a kept copy; after a
  /// successful publish it deletes the aside only if it still verifies. If publishing
  /// fails, the aside is put back the same exclusive way (kept as a conflict
  /// copy if that is not possible) and the answer is [PageReplace.refused],
  /// unless the new text is at the page's path all the same, or what is there
  /// can't be read: then it goes on as after a publish. An aside that can't be
  /// read before the publish is put back too. One that can't be put back, with no
  /// file at the page's path, answers [PageReplace.unconfirmed].
  ///
  /// [stillRedundant] (rollover, task 8) is asked synchronously right before the
  /// verified aside is unlinked; false or a throw keeps it as a conflict copy,
  /// and the answer is still [PageReplace.done].
  ///
  /// Right after that, with nothing awaited before the unlink, the page's path
  /// is read again synchronously and must hold exactly [text] (R-2): not a
  /// link, a stub or a file that is not downloaded, not the running-lock file,
  /// and the same type, size and time before and after the read. Otherwise the
  /// aside is left for Noted and the answer is [PageReplace.busy].
  Future<PageReplace> replacePage(
    String path, {
    required List<int> expected,
    required List<int> text,
    bool Function()? alive,
    bool Function()? mayCommit,
    void Function()? abandonCommit,
    bool Function()? stillRedundant,
  }) async {
    bool up() => alive == null || alive();
    File? tmp;
    try {
      final file = await _checked(path);
      if (file == null) {
        // A page that is missing with its stub beside it is there, not
        // downloaded: busy, never absent.
        final missing = await FileSystemEntity.type(path, followLinks: false) == FileSystemEntityType.notFound;
        return missing && path.endsWith(pageExtension) && hasStub(path) ? PageReplace.busy : PageReplace.refused;
      }
      if (!up()) return PageReplace.busy;
      // A page that is not downloaded is never read.
      if (isDataless(path) || hasStub(path)) return PageReplace.busy;
      final first = await file.readAsBytes();
      if (!up()) return PageReplace.busy;
      if (!_same(first, expected)) return PageReplace.changed;
      final name = path.split(RegExp(r'[\\/]')).last;
      final stem = name.substring(0, name.length - pageExtension.length);
      // A random name, created exclusively: two writers never share a file.
      final made = File('${file.parent.path}$_sep.$name.noted_mcp-$pid-${_suffix()}.tmp');
      await made.create(exclusive: true);
      tmp = made;
      if (!up()) return PageReplace.busy;
      await tmp.writeAsBytes(text, flush: true);
      if (!up()) return PageReplace.busy;
      // Probe: can this volume publish exclusively at all (hard links on
      // POSIX)? Publishing the finished file to a second temporary name finds
      // out with the page untouched; if it throws, the answer is `refused`
      // (the outer handler) and nothing has moved. The probed name is then
      // the file to publish.
      final probe = File('${file.parent.path}$_sep.$name.noted_mcp-$pid-${_suffix()}.tmp');
      if (!await publish(tmp, probe.path)) return PageReplace.refused;
      tmp = probe;
      if (!up()) return PageReplace.busy;
      final aside = File('${file.parent.path}$_sep$stem-NOTED-MCP-${_suffix()}$pageExtension');
      if (beforeAside != null) await beforeAside!();
      // Another process may hold the page for a moment (a Windows sharing
      // violation): the move aside is tried again, each time from the top.
      // Nothing has moved yet, so each try asks `up()` again, reads the page
      // again and compares it with [expected], then asks `mayCommit()`: a hold
      // that ended meanwhile, or a page that changed, gives busy or changed.
      for (var attempt = 1;; attempt++) {
        try {
          if (attempt > 1) {
            if (!up()) return PageReplace.busy;
            if (isDataless(path) || hasStub(path)) return PageReplace.busy;
            if (!_same(await file.readAsBytes(), expected)) return PageReplace.changed;
          }
          // The last step before the page changes: the caller says whether the hold still stands.
          if (mayCommit != null && !mayCommit()) return PageReplace.busy;
          await file.rename(aside.path);
          break;
        } on FileSystemException catch (e) {
          // The page went away since the last look (Noted's own save moves it
          // aside for a moment, and may have it back by now): it is not what
          // the caller read.
          if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound || e is PathNotFoundException) {
            return PageReplace.changed;
          }
          if (!isSharingViolation(e, windows: sharingAsWindows) || attempt > sharingRetryDelays.length) rethrow;
          // The page did not change: the caller's commit is taken back before
          // the wait and the reread, so its time limit applies again.
          abandonCommit?.call();
          await Future<void>.delayed(sharingRetryDelays[attempt - 1]);
        }
      }
      // From here the aside holds the page's previous bytes: it is removed
      // only after the new text is published, and otherwise put back or kept.
      // An aside that is not downloaded is not read: put it back, then busy.
      if (isDataless(aside.path)) {
        return await _putBack(aside, file) ? PageReplace.busy : _notPutBack(path);
      }
      final bool same;
      try {
        same = _same(await aside.readAsBytes(), expected);
        if (same && beforePublish != null) await beforePublish!();
      } on Object {
        // Nothing was published: the page goes back under its name.
        return await _putBack(aside, file) ? PageReplace.refused : _notPutBack(path);
      }
      if (!same) {
        // The page changed after the first look: put it back, as it was.
        return await _putBack(aside, file) ? PageReplace.changed : _notPutBack(path);
      }
      final sent = tmp;
      bool published;
      try {
        published = await publish(tmp, file.path);
        if (published) tmp = null;
      } on Object {
        published = false;
        // The new text may be there all the same (a network folder that lost
        // the answer): refused only when it is seen not to be.
        if (!_unanswered(sent, path) && _landed(path, text) == false) {
          if (await _putBack(aside, file)) return PageReplace.refused;
          if (_notPutBack(path) == PageReplace.unconfirmed) return PageReplace.unconfirmed;
        }
      }
      if (!published) {
        // There, or a file that can't be read: the drop below confirms it or
        // leaves it in doubt, and never counts a guess as landed.
        if (_landed(path, text) != false) {
          published = true;
        } else if (_unanswered(sent, path)) {
          // It may have landed and been replaced since: never "not written",
          // which the caller would write again. With nothing seen there, the
          // old page goes back.
          if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound) {
            await _putBack(aside, file);
          }
          return PageReplace.unconfirmed;
        }
      }
      // Another file is at the page's path: it stays, and so does the aside.
      if (!published) return PageReplace.busy;
      // R-2: the aside may be the only copy of the previous bytes while the
      // page's path does not hold exactly what was published.
      bool stillPublished() => _holdsSync(path, text);
      // The aside is dropped only if, renamed to a name no one else knows, it
      // still holds the previous bytes (a sync client may have written into or
      // replaced it). In doubt it stays, as a conflict copy for Noted's sweep.
      try {
        final drop = '${aside.path}.$pid-${_suffix()}-${_suffix()}$verifiedSuffix';
        final dropped = await dropVerified(
          aside,
          drop,
          (f) async => !isDataless(f.path) && _same(await f.readAsBytes(), expected),
          (f) => !isDataless(f.path) && _same(f.readAsBytesSync(), expected),
          beforeRename: beforeAsideDelete == null ? null : (_) => beforeAsideDelete!(aside),
          beforeFinalCheck: beforeFinalCheck,
          afterFinalRead: afterFinalRead,
          late: false,
          // Rollover (task 8): the old live bytes are dropped only while the
          // archive file still holds the copy; a throw counts as false.
          stillRedundant: stillRedundant == null
              ? null
              : () {
                  try {
                    return stillRedundant();
                  } on Object {
                    return false;
                  }
                },
          publicationHolds: stillPublished,
          // Discovery R-1: the same file identity before and after that read
          // and at the unlink. Doubt keeps the aside; on a volume with no
          // identities the bytes decide.
          publicationPath: path,
          stampOf: stampOf ?? publicationStamp,
        );
        // Not confirmed: the aside stays for Noted, and the write is neither
        // counted as landed nor as not landed.
        if (dropped.publicationHeld == false) return PageReplace.unconfirmed;
      } on Object {
        // Published; the aside stays as a conflict copy. Its bytes alone don't
        // confirm the publication.
        return PageReplace.unconfirmed;
      }
      return PageReplace.done;
    } on Object {
      return PageReplace.refused;
    } finally {
      if (tmp != null) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } on Object {
          // Left behind at worst; it is not a page file.
        }
      }
    }
  }

  // Whether the last publish of [sent], which failed or found a file at [path],
  // leaves open that it landed: nothing says that it didn't, and what is there
  // may have replaced it.
  bool _unanswered(File sent, String path) => switch (publishAnswerOf(sent)) {
    PublishAnswer.taken => false,
    PublishAnswer.landed || PublishAnswer.unknown => true,
    null => FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound,
  };

  // Whether a publish of [text] at [path] that failed, or found a file there,
  // landed all the same. Null: it can't be told (the file can't be read or isn't
  // downloaded, or its folder is gone).
  bool? _landed(String path, List<int> text) {
    try {
      if (_holdsSync(path, text)) return true;
      if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound) {
        return File(path).parent.existsSync() ? false : null;
      }
      return isDataless(path) ? null : false;
    } on Object {
      return null;
    }
  }

  // Whether the page file at [path] holds exactly [text] now (R-2), read
  // synchronously: a plain file (never through a link), not a stub or a file
  // that is not downloaded, not the running-lock file (POSIX, checked before
  // the read), and the same type, size and time before and after the read. Any
  // doubt is false; a read that fails is thrown, for [dropVerified] to try again.
  bool _holdsSync(String path, List<int> text) {
    try {
      if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) return false;
      if (isDataless(path) || hasStub(path)) return false;
      if (!Platform.isWindows) {
        final lock = LockGate.lockPath(dataDir);
        if (FileSystemEntity.typeSync(lock) != FileSystemEntityType.notFound &&
            FileSystemEntity.identicalSync(path, File(lock).resolveSymbolicLinksSync())) {
          return false;
        }
      }
      final f = File(path);
      final before = f.statSync();
      if (before.type != FileSystemEntityType.file || before.size != text.length) return false;
      final bytes = f.readAsBytesSync();
      final after = f.statSync();
      if (after.type != FileSystemEntityType.file || after.size != before.size || after.modified != before.modified) {
        return false;
      }
      return _same(bytes, text);
    } on FileSystemException {
      rethrow;
    } on Object {
      return false;
    }
  }

  // Puts [aside] back as [file] without replacing anything. False if it could
  // not be (a file is at the path, or the move failed): the aside then stays
  // beside the page as a conflict copy. Another process may hold it for a moment
  // (a Windows sharing violation, or access denied): it is tried again, and the
  // caller's hold stands meanwhile, as the page has changed.
  Future<bool> _putBack(File aside, File file) async {
    for (var attempt = 1;; attempt++) {
      try {
        return await publish(aside, file.path);
      } on FileSystemException catch (e) {
        final held =
            isSharingViolation(e, windows: sharingAsWindows) ||
            ((sharingAsWindows ?? Platform.isWindows) && e.osError?.errorCode == 5);
        if (!held || attempt > sharingRetryDelays.length) return false;
        await Future<void>.delayed(sharingRetryDelays[attempt - 1]);
      } on Object {
        return false;
      }
    }
  }

  // The answer when the aside could not be put back at [path]. With another file
  // there, that is the page now: busy. With none, the page is only in the aside,
  // so "nothing was changed" would be untrue.
  PageReplace _notPutBack(String path) {
    try {
      final there = FileSystemEntity.typeSync(path, followLinks: false);
      return there == FileSystemEntityType.notFound ? PageReplace.unconfirmed : PageReplace.busy;
    } on Object {
      return PageReplace.unconfirmed;
    }
  }

  // The file at [path] if it may be replaced: a page file name, a plain file
  // (not a link), directly in a listed folder, judged by real paths.
  Future<File?> _checked(String path) async {
    if (!path.endsWith(pageExtension)) return null;
    if (await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.file) return null;
    // A hard link to the running-lock file (POSIX): never opened by this server.
    if (await (await LockIdentity.of(dataDir)).isLock(path)) return null;
    final file = File(path);
    final realParent = _norm(await file.parent.resolveSymbolicLinks());
    for (final f in folders) {
      try {
        if (_norm(await Directory(f).resolveSymbolicLinks()) == realParent) return file;
      } on FileSystemException {
        continue;
      }
    }
    return null;
  }

  /// Creates the page file `<id>.canvas` holding [text] directly inside
  /// [folder], which must be one of the listed folders (by real path), for a
  /// steward's new page (0239). The text goes to a temporary file created
  /// exclusively in that folder and is published with [publishExclusive],
  /// which never replaces: a file already at the name is left untouched
  /// ([PageCreate.taken], or [PageCreate.unconfirmed] unless the new page is
  /// known not to have landed there before it). [mayCommit] is asked right before the publish
  /// (the hold and the code's expiry); false publishes nothing. No other file
  /// is written, and the parent page's file never is.
  Future<PageCreate> createPage(
    String folder,
    String id,
    List<int> text, {
    bool Function()? alive,
    bool Function()? mayCommit,
  }) async {
    bool up() => alive == null || alive();
    if (!RegExp(r'^[0-9a-f]{16}$').hasMatch(id)) return PageCreate.refused;
    File? tmp;
    try {
      final dir = Directory(folder);
      final real = _norm(await dir.resolveSymbolicLinks());
      var listed = false;
      for (final f in folders) {
        try {
          if (_norm(await Directory(f).resolveSymbolicLinks()) == real) listed = true;
        } on FileSystemException {
          continue;
        }
      }
      if (!listed) return PageCreate.refused;
      final target = '${dir.path}$_sep$id$pageExtension';
      if (await FileSystemEntity.type(target, followLinks: false) != FileSystemEntityType.notFound || hasStub(target)) {
        return PageCreate.taken;
      }
      if (!up()) return PageCreate.busy;
      final made = File('${dir.path}$_sep.$id$pageExtension.noted_mcp-$pid-${_suffix()}.tmp');
      await made.create(exclusive: true);
      tmp = made;
      await made.writeAsBytes(text, flush: true);
      if (!up()) return PageCreate.busy;
      if (mayCommit != null && !mayCommit()) return PageCreate.busy;
      Future<PageCreate> put() async {
        if (!await publish(made, target)) return PageCreate.taken;
        return PageCreate.done;
      }

      var end = PageCreate.refused;
      try {
        end = await put();
      } on Object {
        // Looked at below.
      }
      if (end == PageCreate.done) return end;
      // The new page may be there all the same: a second one is made only when
      // it is seen not to be.
      var landed = _landed(target, text);
      for (final wait in sharingRetryDelays) {
        if (landed != null) break;
        await Future<void>.delayed(wait);
        landed = _landed(target, text);
      }
      return switch (landed) {
        true => PageCreate.done,
        false => _unanswered(made, target) ? PageCreate.unconfirmed : end,
        null => PageCreate.unconfirmed,
      };
    } on Object {
      return PageCreate.refused;
    } finally {
      if (tmp != null) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } on Object {
          // Left behind at worst; it is not a page file.
        }
      }
    }
  }

  /// A test seam: called with the path right after [archiveHoldsFileSync] read
  /// the archive's bytes, before they are validated.
  static void Function(String path)? archiveReadHookForTest;

  /// A test seam: called with the path right after [archiveHoldsFileSync]
  /// validated those bytes, before the identity is taken again.
  static void Function(String path)? archiveValidatedHookForTest;

  /// Whether the archive page file at [path] holds the rollover copy now
  /// (task 8): read directly, synchronously, outside any lock or coordination;
  /// a lock, a missing file or any error is false (it fails closed). The read
  /// and the check of its bytes are bracketed by the file's identity
  /// (verification R-1, VR-1): a file replaced meanwhile, or an identity in
  /// doubt, is false. On a volume that gives no identity, both times, the bytes
  /// decide.
  static bool archiveHoldsFileSync(
    String path, {
    required String pageId,
    required String boxId,
    required String typeId,
    required List<Object?> blocks,
    required String rollover,
  }) {
    try {
      final before = publicationStamp(path);
      if (before == null) return false;
      final bytes = File(path).readAsBytesSync();
      archiveReadHookForTest?.call(path);
      final holds = archiveHoldsBytes(bytes, pageId: pageId, boxId: boxId, typeId: typeId, blocks: blocks, rollover: rollover);
      archiveValidatedHookForTest?.call(path);
      return holds && publicationStamp(path) == before;
    } on Object {
      return false;
    }
  }

  static final Random _random = Random.secure();

  static String _suffix() => [for (var i = 0; i < 8; i++) _random.nextInt(256).toRadixString(16).padLeft(2, '0')].join();

  static String _norm(String p) {
    var s = p;
    while (s.length > 1 && (s.endsWith('/') || s.endsWith('\\'))) {
      s = s.substring(0, s.length - 1);
    }
    return Platform.isWindows ? s.replaceAll('/', '\\').toLowerCase() : s;
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// How [ClosedWriter.createPage] ended.
enum PageCreate {
  /// The new page file is published.
  done,

  /// A file is already at that name: nothing was written (one retry with a new
  /// id, then refused).
  taken,

  /// The hold ended or the code expired before the publish: nothing was
  /// written.
  busy,

  /// The folder isn't listed, the id isn't a page id, or the volume can't
  /// publish: nothing was written.
  refused,

  /// The publish failed or found a file at the name, and that file can't be
  /// read, so it may be the new page. Neither counted as written nor retried.
  unconfirmed,
}
