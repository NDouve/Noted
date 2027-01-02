// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:noted_core/noted_core_read.dart';
// The core's read-only barrel leaves out storage code; two storage files are
// imported directly (invariant_test.dart allows exactly these two).
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart' show PublishAnswer, folderIdentity, publicationStamp, publishAnswerOf, publishExclusive;
// ignore: implementation_imports
import 'package:noted_core/src/storage/dataless.dart' show hasStub, isDataless;
// ignore: implementation_imports
import 'package:noted_core/src/storage/drop_verified.dart' show definitelyRefused, dropVerified, isSharingViolation, noStampsHere, verifiedSuffix;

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
  /// file could not be read or written. Nothing was changed, or the page was
  /// put back.
  refused,

  /// Another writer put a file at the page's path while the replacement was
  /// under way, another folder took the place of the page's, or the page could
  /// not be put back, so the new text was not published. That file or folder is
  /// untouched; the page's previous bytes are kept as a conflict copy where it
  /// was. The caller may retry later. A page that could not be put back with
  /// nothing at its path is [unconfirmed].
  busy,

  /// The new text was published, but the page's path could not be confirmed
  /// to hold exactly it when the aside was about to be dropped (R-2; discovery
  /// R-1, R-7): replaced again, unreadable, its identity changed or in
  /// doubt. The aside stays for Noted. The write may have landed: it is
  /// neither counted as landed nor retried. Also when a page could not be put back
  /// and nothing is at its path: only the aside holds it. For an inbox, which
  /// counts this answer as written, only when publishing failed.
  unconfirmed,
}

/// The narrow writer (invariant 4, wording of run 2026-11-01-03): the only
/// code in the MCP server that writes a file. It can do exactly four things:
///
/// 1. append one line to the server's own access log, `ai-mcp-log.jsonl`
///    beside `ai-access.json` ([appendLog], and [holdLog] for several in one
///    hold of its lock);
/// 2. replace a page file (`*.canvas`) that is directly inside one of the
///    folders it was given, by move-aside publication: the new text goes to a
///    temporary file, the page file is moved to a conflict-copy-named file
///    beside it and the temporary file is published exclusively at the page's
///    path ([replacePage]). If another writer got there first, the aside is
///    kept as a conflict copy, never deleted;
/// 3. create a new page file for a steward (invariant 4 (3), 0241)
///    ([createPage]): published exclusively, never over a file; and
/// 4. the same with one more name, `Inbox.md` directly inside a folder it was
///    given (invariant 4 (4)): replace it ([replaceInbox]), create it when it is
///    missing ([createInbox]), and put back the one an interrupted replacement
///    left moved aside ([restoreInbox]).
///
/// It never creates a folder, never deletes or renames anything but its own
/// temporary file and aside (the aside is deleted only after being renamed to a
/// fresh name and found, twice, to still hold the page's previous bytes, while
/// the page still holds the new text; in any doubt it stays for Noted's
/// sweep; the temporary file is moved and deleted only while it is the very file
/// made here, with the bytes written to it, and stays in any doubt; and once
/// another folder is where its own was it touches nothing there), and never follows a link out of the folders: the page file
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

  /// Whether a folder is one the caller may write in now (the folder the user
  /// chose), asked in the step a temporary file is made. Null: any it was given.
  bool Function(String folder)? isGranted;

  /// Test seams for the temporary file: called before it is made; once it holds
  /// the text of a replacement, before it is first moved; and, with the path it
  /// was renamed to, before the last check of its delete.
  Future<void> Function()? beforeStaging;
  Future<void> Function()? beforeProbe;
  Future<void> Function(String path)? beforeStagedCheck;

  /// A test seam: called after the first look at the page, before it is moved aside.
  Future<void> Function()? beforeAside;

  /// A test seam: called once the file is moved aside, before it is read there.
  Future<void> Function(File aside)? afterAside;

  /// A test seam: called once the text of a new file is written, before it is
  /// published.
  Future<void> Function()? beforeCreate;

  /// The extension of a page file.
  static const String pageExtension = '.canvas';

  static final String _sep = Platform.pathSeparator;

  File get _log => File('${dataDir.path}$_sep$aiMcpLogFileName');

  // Whose turn it is at each log in this process: on POSIX a lock belongs to the
  // process, so it keeps out no other user of the file here, and closing any
  // handle on the file gives it up.
  static final Map<String, Future<void>> _logTurns = {};

  // Null when it wasn't given within [limit]; the next one then waits for the
  // turn before this one.
  static Future<void Function()?> _logTurn(Directory dataDir, [Duration? limit]) async {
    final key = _norm(dataDir.absolute.path);
    final before = _logTurns[key];
    final turn = Completer<void>();
    _logTurns[key] = turn.future;
    void done() {
      if (identical(_logTurns[key], turn.future)) _logTurns.remove(key);
      turn.complete();
    }

    if (before != null) {
      if (limit == null) {
        await before;
      } else if (!await before.then((_) => true).timeout(limit, onTimeout: () => false)) {
        unawaited(before.then((_) => done()));
        return null;
      }
    }
    return done;
  }

  /// Runs [read], which opens the access log in [dataDir] and closes it, while
  /// no writer of this process holds the log. Throws a [TimeoutException] when one
  /// still does after [within].
  static Future<T> readingLog<T>(Directory dataDir, Future<T> Function() read, {Duration? within}) async {
    final done = await _logTurn(dataDir, within);
    if (done == null) throw TimeoutException('the access log is in use', within);
    try {
      return await read();
    } finally {
      done();
    }
  }

  /// Appends [line] (one JSON object, no newline in it) and a newline to the
  /// access log, creating the file if it is not there. Never rewrites what is
  /// already in it. Returns false if it could not (the data folder is gone,
  /// say); a failed log never fails the request it records.
  Future<bool> appendLog(String line) async {
    final held = await holdLog();
    if (held == null) return false;
    try {
      return held.append(line);
    } finally {
      await held.release();
    }
  }

  /// Holds the access log, created if it is not there: until it is released, no
  /// other server and no trim by the app gets between its lines. The app or
  /// another server may hold it now: it is tried for again each quarter of a
  /// second, then null, as when it can't be opened. [within] is the limit of the
  /// whole wait. Null: as long as this process uses the log, and a second more.
  Future<LogHold?> holdLog({Duration? within}) async {
    final waited = Stopwatch()..start();
    final done = await _logTurn(dataDir, within);
    if (done == null) return null;
    if (within == null) waited.reset();
    final limit = within ?? const Duration(seconds: 1);
    const pause = Duration(milliseconds: 250);
    LogHold? held;
    try {
      for (var first = true; held == null; first = false) {
        if (!first) {
          if (waited.elapsed + pause > limit) break;
          await Future<void>.delayed(pause);
        }
        try {
          if (!await dataDir.exists()) return null;
          // Never through a link: the log is a plain file or not there yet.
          final kind = await FileSystemEntity.type(_log.path, followLinks: false);
          if (kind != FileSystemEntityType.file && kind != FileSystemEntityType.notFound) return null;
          final raf = await _log.open(mode: FileMode.append);
          try {
            // The app's trim holds this same lock while it rewrites the file. A
            // non-blocking try, so a held lock never hangs the caller.
            await raf.lock(FileLock.exclusive);
          } on Object {
            await raf.close();
            rethrow;
          }
          held = LogHold._(raf, () async {
            try {
              await raf.unlock();
            } on FileSystemException {
              // Closing it gives the lock up too.
            }
            try {
              await raf.close();
            } finally {
              done();
            }
          });
        } on FileSystemException catch (e) {
          // Only a lock or sharing violation is worth another try.
          if (!_isLockViolation(e)) return null;
        }
      }
      return held;
    } on Object {
      return null;
    } finally {
      if (held == null) done();
    }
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
  /// unless the new text may be at the page's path all the same:
  /// [PageReplace.unconfirmed]. Any other failure after the move aside puts it
  /// back too; if it can't, the answer is [PageReplace.busy], or
  /// [PageReplace.unconfirmed] with nothing at the page's path. [abandonCommit] takes
  /// back [mayCommit]'s yes when the page is known to be as it was: nothing was
  /// moved aside, or the aside is back at the page's path because it could not be
  /// read, [mayPublish] said no, the temporary file is no longer the writer's or
  /// the system refused the publish.
  ///
  /// [mayPublish] is asked with the aside right before the new text is published:
  /// false puts the page back ([PageReplace.busy]).
  ///
  /// The page's folder is checked, by its identity, right before each of these
  /// steps: nothing is moved, published or deleted in another folder that took
  /// its place.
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
    bool Function(File aside)? mayPublish,
    void Function()? abandonCommit,
    bool Function()? stillRedundant,
  }) => _replace(
    path,
    pageExtension,
    expected: expected,
    text: text,
    alive: alive,
    mayCommit: mayCommit,
    mayPublish: mayPublish,
    abandonCommit: abandonCommit,
    stillRedundant: stillRedundant,
  );

  /// Replaces `Inbox.md` of [folder] by the steps of [replacePage], with an aside
  /// named `Inbox-NOTED-MCP-<random>.md`. [mayCommit] is asked right before the
  /// file is moved aside, each time that is tried, and again right before the new
  /// text is published: false then puts the file back ([PageReplace.busy]).
  ///
  /// Beyond [replacePage], a failure that leaves open whether the text was
  /// published is [PageReplace.unconfirmed]; an inbox that can't be put back with
  /// nothing published is [PageReplace.busy].
  Future<PageReplace> replaceInbox(
    String folder, {
    required List<int> expected,
    required List<int> text,
    required bool Function() mayCommit,
  }) => _replace('$folder$_sep$inboxFileName', _inboxExtension, expected: expected, text: text, mayCommit: mayCommit);

  // Both of the above, for a file name that ends with [extension].
  Future<PageReplace> _replace(
    String path,
    String extension, {
    required List<int> expected,
    required List<int> text,
    bool Function()? alive,
    bool Function()? mayCommit,
    bool Function(File aside)? mayPublish,
    void Function()? abandonCommit,
    bool Function()? stillRedundant,
  }) async {
    bool up() => alive == null || alive();
    final inbox = extension == _inboxExtension;
    File? away;
    _Staged? tmp;
    final at = _Home.of(File(path).parent.path);
    try {
      final file = await _checked(path, extension);
      if (file == null) {
        // A page that is missing with its stub beside it is there, not
        // downloaded: busy, never absent.
        final missing = await FileSystemEntity.type(path, followLinks: false) == FileSystemEntityType.notFound;
        return missing && path.endsWith(extension) && hasStub(path) ? PageReplace.busy : PageReplace.refused;
      }
      if (!up()) return PageReplace.busy;
      // A page that is not downloaded is never read.
      if (isDataless(path) || hasStub(path)) return PageReplace.busy;
      // Which folder it is can't be told now, on a volume that would say.
      if (!at.isKnown && publicationStamp(path) != noStampsHere) return PageReplace.busy;
      final first = await file.readAsBytes();
      if (!up()) return PageReplace.busy;
      if (!_same(first, expected)) return PageReplace.changed;
      final name = path.split(RegExp(r'[\\/]')).last;
      final stem = name.substring(0, name.length - extension.length);
      if (beforeStaging != null) await beforeStaging!();
      if (!up() || isGranted?.call(file.parent.path) == false) return PageReplace.busy;
      final staged = tmp = _Staged(File(_tempPath(file.parent.path, name)), at);
      if (!staged.make(text)) return PageReplace.busy;
      if (beforeProbe != null) await beforeProbe!();
      if (!up()) return PageReplace.busy;
      // Probe: can this volume publish exclusively at all (hard links on
      // POSIX)? Publishing the finished file to a second temporary name finds
      // out with the page untouched; if it throws, the answer is `refused`
      // (the outer handler) and nothing has moved. The probed name is then
      // the file to publish.
      final probe = File(_tempPath(file.parent.path, name));
      if (!staged.stands) return PageReplace.busy;
      if (!await publish(staged.file, probe.path)) return PageReplace.refused;
      staged.file = probe;
      if (!up()) return PageReplace.busy;
      final aside = File('${file.parent.path}$_sep$stem-NOTED-MCP-${_suffix()}$extension');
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
          // Asked after the caller, whose look at the files takes time (R-4).
          if (!staged.stands) {
            // Nothing has moved: the commit is taken back.
            abandonCommit?.call();
            return PageReplace.busy;
          }
          await file.rename(aside.path);
          break;
        } on FileSystemException catch (e) {
          // The page went away since the last look (Noted's own save moves it
          // aside for a moment, and may have it back by now): it is not what
          // the caller read.
          if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound || e is PathNotFoundException) {
            return PageReplace.changed;
          }
          if (!isSharingViolation(e, windows: sharingAsWindows)) {
            // Refused by the system for another reason (access denied), the page
            // still at its path: it never moved, and the commit is taken back.
            if (definitelyRefused(e, windows: sharingAsWindows) &&
                FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.file) {
              abandonCommit?.call();
            }
            rethrow;
          }
          // The page did not change: the caller's commit is taken back before
          // the wait and the reread, so its time limit applies again; after the
          // last try too, so the caller knows that nothing was written.
          abandonCommit?.call();
          if (attempt > sharingRetryDelays.length) rethrow;
          await Future<void>.delayed(sharingRetryDelays[attempt - 1]);
        }
      }
      // From here the aside holds the page's previous bytes: it is removed
      // only after the new text is published, and otherwise put back or kept.
      away = aside;
      if (afterAside != null) await afterAside!(aside);
      // An aside that is not downloaded is not read: put it back, then busy.
      if (isDataless(aside.path)) {
        away = null;
        return await _putBack(aside, file, at) ? PageReplace.busy : _notPutBack(path, inbox);
      }
      final List<int> moved;
      try {
        moved = await aside.readAsBytes();
      } on Object {
        // Back as it was, with nothing published: the commit is taken back.
        away = null;
        if (!await _putBack(aside, file, at)) return _notPutBack(path, inbox);
        abandonCommit?.call();
        return PageReplace.refused;
      }
      if (!_same(moved, expected)) {
        // The page changed after the first look: put it back, as it was.
        away = null;
        return await _putBack(aside, file, at) ? PageReplace.changed : _notPutBack(path, inbox);
      }
      if (beforePublish != null) await beforePublish!();
      final withdrawn = mayPublish?.call(aside) == false || inbox && !mayCommit!();
      away = null;
      // What is published is the text this writer wrote: asked after the caller, whose look at the files takes time (R-4).
      if (withdrawn || !staged.isOwn()) {
        if (!await _putBack(aside, file, at)) return _notPutBack(path, inbox);
        abandonCommit?.call();
        return PageReplace.busy;
      }
      // Another folder is there now: the aside stays where it was moved.
      if (!at.stands) return _notPutBack(path, inbox);
      bool published;
      try {
        published = await publish(staged.file, file.path);
      } on Object catch (e) {
        published = false;
        bool nothingThere() => FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound;
        if (!at.stands) return inbox ? PageReplace.unconfirmed : _notPutBack(path, inbox);
        // The new text may be there all the same (a network folder that lost
        // the answer): refused only when it is seen not to be. With nothing
        // seen there, the old page goes back.
        final open = _unanswered(staged.file, path) || _landed(path, text) != false, nothingSeen = nothingThere();
        final back = nothingSeen && await _putBack(aside, file, at);
        if (open) return PageReplace.unconfirmed;
        if (back) {
          // The system refused the publish, nothing came to the page's path and the
          // previous bytes are back there: the commit is taken back, as above.
          if (e is FileSystemException && definitelyRefused(e, windows: sharingAsWindows)) abandonCommit?.call();
          return PageReplace.refused;
        }
        if (nothingThere()) return PageReplace.unconfirmed;
      }
      if (!published) {
        // There, or a file that can't be read: the drop below confirms it or
        // leaves it in doubt, and never counts a guess as landed.
        if (_landed(path, text) != false) {
          published = true;
        } else if (switch (publishAnswerOf(staged.file)) {
          PublishAnswer.landed || PublishAnswer.unknown => true,
          // In another folder that took its place, a file says nothing of this one.
          _ => at.stands && _unanswered(staged.file, path),
        }) {
          // It may have landed and been replaced since: never "not written",
          // which the caller would write again. With nothing seen there, the
          // old page goes back.
          if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound) {
            await _putBack(aside, file, at);
          }
          return PageReplace.unconfirmed;
        }
      }
      // Another file is at the page's path: it stays, and so does the aside.
      if (!published) return _notPutBack(path, inbox);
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
          stillAllowed: () => at.stands,
        );
        // An inbox kept under the name of its last check: Noted looks for
        // conflict copies there and for nothing else.
        if (dropped.file case final kept? when inbox && kept.path != aside.path) await _nameAsCopy(kept, aside, at);
        // Not confirmed: the aside stays for Noted, and the write is neither
        // counted as landed nor as not landed. In another folder than the page
        // was in, what it holds confirms nothing.
        if (dropped.publicationHeld == false || !await at.standsSoon()) return PageReplace.unconfirmed;
      } on Object {
        // Published; the aside stays as a conflict copy. Its bytes alone don't
        // confirm the publication.
        return PageReplace.unconfirmed;
      }
      return PageReplace.done;
    } on Object {
      // Not put back: nothing was published, and the aside is a conflict copy.
      if (away != null && !await _putBack(away, File(path), at)) return _notPutBack(path, inbox);
      return PageReplace.refused;
    } finally {
      if (tmp != null) await _cleanUp(tmp);
    }
  }

  // The path of a new temporary file for [name] in [folder]: a random name, so
  // two writers never share a file. It is not a page file.
  static String _tempPath(String folder, String name) => '$folder$_sep.$name.noted_mcp-$pid-${_suffix()}.tmp';

  // Deletes the temporary file [tmp] while it is this writer's own and unchanged,
  // in the folder it was made in. Any other file, and one in doubt, stays.
  Future<void> _cleanUp(_Staged tmp) async {
    try {
      if (!await tmp.home.standsSoon() || !tmp.isOwn()) return;
      final name = tmp.file.path, drop = '$name.$pid-${_suffix()}.tmp';
      final dropped = await dropVerified(
        tmp.file,
        drop,
        (f) async => tmp.isOwn(f.path),
        (f) => tmp.holds(f.path),
        beforeFinalCheck: beforeStagedCheck,
        late: false,
        stillAllowed: () => tmp.home.stands && (tmp.isOwn(drop) || tmp.isOwn(name)),
      );
      // Someone else's after all: under its own name again.
      if (dropped.file?.path == drop && await tmp.home.standsSoon()) await publish(File(drop), name);
    } on Object {
      // Left behind.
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

  // Puts [aside] back as [file] without replacing anything, in the folder [home]
  // was made of. False if it could not be (a file is at the path, another folder
  // is there, or the move failed): the aside then stays beside the page as a
  // conflict copy. Another process may hold it for a moment (a Windows sharing
  // violation, or access denied): it is tried again, and the caller's hold stands
  // meanwhile, as the page has changed.
  Future<bool> _putBack(File aside, File file, _Home home) async {
    for (var attempt = 0; ; attempt++) {
      try {
        return await home.standsSoon() && await publish(aside, file.path);
      } on FileSystemException catch (e) {
        final held =
            isSharingViolation(e, windows: sharingAsWindows) ||
            ((sharingAsWindows ?? Platform.isWindows) && e.osError?.errorCode == 5);
        if (!held || attempt >= sharingRetryDelays.length) return false;
        await Future<void>.delayed(sharingRetryDelays[attempt]);
      } on Object {
        return false;
      }
    }
  }

  // The answer when the aside was not put back at [path], and nothing published.
  // With another file there, that is the page now: busy. With none, the page is
  // only in the aside, so "nothing was changed" would be untrue. An inbox is busy
  // either way: its entry would count as written.
  PageReplace _notPutBack(String path, bool inbox) {
    if (inbox) return PageReplace.busy;
    try {
      final there = FileSystemEntity.typeSync(path, followLinks: false);
      return there == FileSystemEntityType.notFound ? PageReplace.unconfirmed : PageReplace.busy;
    } on Object {
      return PageReplace.unconfirmed;
    }
  }

  // Gives [kept], left by the drop under a name of its own, the name of [aside]
  // again, or a new one like it when a file has taken that. Never over a file.
  Future<void> _nameAsCopy(File kept, File aside, _Home home) async {
    try {
      final folder = aside.parent.path;
      for (final name in [aside.path, '$folder${_sep}Inbox-NOTED-MCP-${_suffix()}$_inboxExtension']) {
        if (!await home.standsSoon() || await publish(kept, name)) return;
      }
    } on Object {
      // It keeps its name; [restoreInbox] knows it.
    }
  }

  // The file at [path] if it may be replaced: a page file name or exactly the
  // inbox's, a plain file (not a link), directly in a listed folder, judged by
  // real paths.
  Future<File?> _checked(String path, String extension) async {
    final inbox = extension == _inboxExtension;
    if (inbox ? !(await inboxNames(File(path).parent.path)).isExact : !path.endsWith(pageExtension)) return null;
    if (await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.file) return null;
    // A hard link to the running-lock file (POSIX): never opened by this server.
    if (await (await LockIdentity.of(dataDir)).isLock(path)) return null;
    final file = File(path);
    return await _isListed(file.parent.path) ? file : null;
  }

  /// Creates the page file `<id>.canvas` holding [text] directly inside
  /// [folder], which must be one of the listed folders (by real path), for a
  /// steward's new page (0239). The text goes to a temporary file created
  /// exclusively in that folder and is published with [publishExclusive],
  /// which never replaces: a file already at the name is left untouched
  /// ([PageCreate.taken], or [PageCreate.unconfirmed] unless the new page is
  /// known not to have landed there before it). [mayCommit] is asked right before the publish
  /// (the hold and the code's expiry); false publishes nothing. [abandonCommit]
  /// takes its yes back when nothing was published for certain. No other file
  /// is written, and the parent page's file never is.
  Future<PageCreate> createPage(
    String folder,
    String id,
    List<int> text, {
    bool Function()? alive,
    bool Function()? mayCommit,
    void Function()? abandonCommit,
  }) async {
    if (!RegExp(r'^[0-9a-f]{16}$').hasMatch(id)) return PageCreate.refused;
    return _create(folder, '$id$pageExtension', text, alive: alive, mayCommit: mayCommit, abandonCommit: abandonCommit);
  }

  static const String _inboxExtension = '.md';
  // Also under the name its last check gave it, where a writer that ended left it.
  static final RegExp _inboxAside = RegExp(r'^Inbox-NOTED-MCP-[0-9a-f]{16}\.md(\.[0-9]+-[0-9a-f]+-[0-9a-f]+\.cas-verified)?$');

  /// The names in [folder] that are the inbox's: exactly `Inbox.md` and nothing
  /// else, or also one in another case, and the files a replacement moved aside.
  /// Throws when the folder can't be listed.
  static Future<InboxNames> inboxNames(String folder) async {
    final found = <String>{}, asides = <String>[];
    await for (final e in Directory(folder).list(followLinks: false)) {
      final name = e.path.split(RegExp(r'[\\/]')).last;
      if (name.toLowerCase() == inboxFileName.toLowerCase()) found.add(name);
      if (_inboxAside.hasMatch(name)) asides.add(name);
    }
    return InboxNames._(isExact: found.length == 1 && found.single == inboxFileName, isMissing: found.isEmpty, asides: asides);
  }

  /// Creates `Inbox.md` holding [text] in [folder], as [createPage] does a page:
  /// never over a file, and not while one in another case or one moved aside is
  /// there ([PageCreate.taken]).
  Future<PageCreate> createInbox(String folder, List<int> text, {required bool Function() mayCommit}) async {
    try {
      final names = await inboxNames(folder);
      if (!names.isMissing || names.asides.isNotEmpty) return PageCreate.taken;
    } on FileSystemException {
      return PageCreate.busy;
    }
    return _create(folder, inboxFileName, text, mayCommit: mayCommit);
  }

  /// Puts the one `Inbox-NOTED-MCP-<random>.md` of [folder] back as `Inbox.md`,
  /// which a writer that ended between its two steps had moved aside. Never over
  /// a file. False when there isn't exactly one, `Inbox.md` is there in any
  /// case, or the file may not or can't be moved.
  Future<bool> restoreInbox(String folder, {required bool Function() mayCommit}) async {
    try {
      final home = _Home.of(folder);
      if (!home.isKnown) return false;
      final names = await inboxNames(folder);
      if (!names.isMissing || names.asides.length != 1) return false;
      final aside = File('$folder$_sep${names.asides.single}'), file = File('$folder$_sep$inboxFileName');
      if (await FileSystemEntity.type(aside.path, followLinks: false) != FileSystemEntityType.file) return false;
      if (hasStub(file.path) || isDataless(aside.path) || !await _isListed(folder)) return false;
      if (await (await LockIdentity.of(dataDir)).isLock(aside.path)) return false;
      return mayCommit() && await _putBack(aside, file, home);
    } on Object {
      return false;
    }
  }

  // Whether [folder] is one the writer was given, by real path. Throws when it
  // isn't there.
  Future<bool> _isListed(String folder) async {
    final real = _norm(await Directory(folder).resolveSymbolicLinks());
    for (final f in folders) {
      try {
        if (_norm(await Directory(f).resolveSymbolicLinks()) == real) return true;
      } on FileSystemException {
        continue;
      }
    }
    return false;
  }

  // Creates the file [name] in [folder] for [createPage] and [createInbox].
  Future<PageCreate> _create(
    String folder,
    String name,
    List<int> text, {
    bool Function()? alive,
    bool Function()? mayCommit,
    void Function()? abandonCommit,
  }) async {
    bool up() => alive == null || alive();
    _Staged? tmp;
    final home = _Home.of(folder);
    try {
      final dir = Directory(folder);
      if (!await _isListed(folder)) return PageCreate.refused;
      final target = '${dir.path}$_sep$name';
      if (await FileSystemEntity.type(target, followLinks: false) != FileSystemEntityType.notFound || hasStub(target)) {
        return PageCreate.taken;
      }
      if (beforeStaging != null) await beforeStaging!();
      if (!up() || isGranted?.call(folder) == false) return PageCreate.busy;
      final staged = tmp = _Staged(File(_tempPath(dir.path, name)), home);
      if (!staged.make(text)) return PageCreate.busy;
      if (beforeCreate != null) await beforeCreate!();
      if (!up()) return PageCreate.busy;
      if (mayCommit != null && !mayCommit()) return PageCreate.busy;
      // Asked after the caller, whose look at the files takes time (R-4).
      if (!staged.stands) {
        abandonCommit?.call();
        return PageCreate.busy;
      }
      Future<PageCreate> put() async {
        if (!await publish(staged.file, target)) return PageCreate.taken;
        return PageCreate.done;
      }

      var end = PageCreate.refused;
      var failed = false, isRefusal = false;
      try {
        end = await put();
      } on Object catch (e) {
        // Looked at below.
        failed = true;
        isRefusal = e is FileSystemException && definitelyRefused(e, windows: sharingAsWindows);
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
      if (landed == true) return failed ? PageCreate.unconfirmed : PageCreate.done;
      if (landed == null || _unanswered(staged.file, target)) return PageCreate.unconfirmed;
      // The system refused the file and nothing came to its path.
      if (isRefusal && FileSystemEntity.typeSync(target, followLinks: false) == FileSystemEntityType.notFound) {
        abandonCommit?.call();
      }
      return end;
    } on Object {
      return PageCreate.refused;
    } finally {
      if (tmp != null) await _cleanUp(tmp);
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
  /// decide. [allowedAbove]: as [archiveHolds] asks it, before the decode.
  static bool archiveHoldsFileSync(
    String path, {
    required String pageId,
    required String boxId,
    required String typeId,
    required List<Object?> blocks,
    required String rollover,
    required bool Function(PageMeta header) allowedAbove,
  }) {
    try {
      final before = publicationStamp(path);
      if (before == null) return false;
      final bytes = File(path).readAsBytesSync();
      archiveReadHookForTest?.call(path);
      final holds = archiveHoldsBytes(bytes, pageId: pageId, boxId: boxId, typeId: typeId, blocks: blocks, rollover: rollover, allowedAbove: allowedAbove);
      archiveValidatedHookForTest?.call(path);
      return holds && publicationStamp(path) == before;
    } on Object {
      return false;
    }
  }

  /// [typeAllowedAbove] with each file read directly, as [archiveHoldsFileSync]
  /// reads the archive's. A file that is online only counts as unreadable:
  /// reading it here would wait for its download.
  static bool typeAllowedAboveFileSync(
    PageMeta page,
    String typeId, {
    required Iterable<String> Function(String id) filesOf,
    required String? binderFile,
  }) => typeAllowedAbove(
    page,
    typeId,
    filesOf: filesOf,
    binderFile: binderFile,
    read: (path) => isDataless(path) ? throw FileSystemException('Not downloaded', path) : File(path).readAsBytesSync(),
  );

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

// The folder a write is in, by its identity: a sync may put another one, with the
// same files, in its place.
final class _Home {
  _Home.of(this._path) : _identity = _now(_path);

  final String _path;
  final String? _identity;

  /// Whether the folder has an identity. Not where the volume gives none (FAT,
  /// exFAT): a replaced folder isn't noticed there.
  bool get isKnown => _identity != null;

  /// Whether the folder at the path is still that one.
  bool get stands => !isKnown || _now(_path) == _identity;

  /// [stands], asked a few times when it can't be told.
  Future<bool> standsSoon() async {
    for (var attempt = 0; isKnown && attempt < 4; attempt++) {
      if (_now(_path) case final now?) return now == _identity;
      await Future<void>.delayed(Duration(milliseconds: 25 * (attempt + 1)));
    }
    return stands;
  }

  static String? _now(String path) {
    if (folderIdentity(path) case final own?) return own;
    try {
      return folderIdentity(Directory(path).resolveSymbolicLinksSync());
    } on FileSystemException {
      return null;
    }
  }
}

// A temporary file of the writer: which file it is and what it holds, so that no
// other file at its name is ever filled, moved or deleted in its place.
final class _Staged {
  _Staged(this.file, this.home);

  // Where it is now.
  File file;

  // The folder it is made in.
  final _Home home;

  // Its identity (null: not made, or in doubt), and its bytes.
  Object? _stamp;
  List<int> _text = const [];

  // Makes it with [text], in one step with a look at the folder. False when
  // another folder is there or it can't be told which file or folder this is.
  bool make(List<int> text) {
    if (!home.stands) return false;
    file.createSync(exclusive: true);
    final made = _stamp = publicationStamp(file.path);
    if (made == null || !home.isKnown && made != noStampsHere) return false;
    final raf = file.openSync(mode: FileMode.writeOnlyAppend);
    var full = false;
    try {
      // Written through the handle, once that is known to be of the file made.
      if (!home.stands || publicationStamp(file.path) != made) return false;
      _stamp = null;
      try {
        raf.writeFromSync(text);
        raf.flushSync();
        full = true;
      } finally {
        // A disk that is full: nothing of it stays.
        if (!full) raf.truncateSync(0);
      }
    } finally {
      raf.closeSync();
      _stamp ??= publicationStamp(file.path);
    }
    _text = text;
    return isOwn();
  }

  // Whether the file at [path] is this one with its bytes. Throws when it can't
  // be read now.
  bool holds(String path) {
    if (_stamp == null || publicationStamp(path) != _stamp) return false;
    return ClosedWriter._same(File(path).readAsBytesSync(), _text) && publicationStamp(path) == _stamp;
  }

  // [holds], at its own name without [path]; false when it can't be read.
  bool isOwn([String? path]) {
    try {
      return holds(path ?? file.path);
    } on FileSystemException {
      return false;
    }
  }

  // Whether it may be moved now.
  bool get stands => isOwn() && home.stands;
}

/// The access log, held by [ClosedWriter.holdLog].
final class LogHold {
  LogHold._(this._raf, this._release);

  final RandomAccessFile _raf;
  final Future<void> Function() _release;

  /// All of it, read through the handle that holds the lock. Throws when it
  /// can't be read.
  List<int> read() {
    final length = _raf.lengthSync();
    _raf.setPositionSync(0);
    final bytes = _raf.readSync(length);
    if (bytes.length != length) throw const FileSystemException('The access log ended early');
    return bytes;
  }

  /// Appends [line] and a newline. It is on the disk when this returns true.
  bool append(String line) {
    if (line.contains('\n') || line.contains('\r')) return false;
    try {
      // The app may have shortened the file between the open and the lock: write
      // at its end now, not where it ended at open time.
      final length = _raf.lengthSync();
      // A torn last line (a crash mid-write) has no newline: start a new line
      // first so this entry never joins it. Only ever appends.
      var lead = '';
      if (length > 0) {
        _raf.setPositionSync(length - 1);
        if (_raf.readByteSync() != 0x0A) lead = '\n';
      }
      _raf.setPositionSync(length);
      _raf.writeStringSync('$lead$line\n');
      _raf.flushSync();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// Gives the log up. The hold is used no more.
  Future<void> release() => _release();
}

/// What [ClosedWriter.inboxNames] found.
final class InboxNames {
  const InboxNames._({required this.isExact, required this.isMissing, required this.asides});

  /// Whether `Inbox.md` is there and no other spelling of it.
  final bool isExact;

  /// Whether no spelling of it is there.
  final bool isMissing;

  /// The names of the files moved aside.
  final List<String> asides;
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
