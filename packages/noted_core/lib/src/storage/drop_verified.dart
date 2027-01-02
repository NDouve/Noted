// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

/// The ending of the aside file once its bytes were verified equal to what the
/// caller expected. Such a file is still never deleted because the target is
/// occupied: it may be the only durable copy of that version, so it is kept as a
/// conflict copy (see `sweepAsideFiles`).
const String verifiedSuffix = '.cas-verified';

/// The answer of a `stampOf` for a plain, downloaded file on a volume (or an
/// ABI) that gives no file identity at all: FAT, exFAT, some SMB shares. Only
/// this answer lets equal bytes confirm a publication. Null is doubt (missing,
/// a link, a folder, not downloaded, any failure) and never confirms one.
const Object noStampsHere = _NoStampsHere();

class _NoStampsHere {
  const _NoStampsHere();

  @override
  String toString() => 'noStampsHere';
}

/// The waits before each further try of [dropVerified]'s delete while another
/// process has the file open ([isSharingViolation]).
const List<Duration> _deleteDelays = [
  Duration(milliseconds: 50),
  Duration(milliseconds: 100),
  Duration(milliseconds: 200),
  Duration(milliseconds: 400),
];

/// The waits before each further try of [dropVerified]'s publication read while
/// it fails (a sync client or scanner holds the new file): 750 ms in all, over
/// the whole call.
const List<Duration> _publicationDelays = [
  Duration(milliseconds: 50),
  Duration(milliseconds: 100),
  Duration(milliseconds: 200),
  Duration(milliseconds: 400),
];

/// A test seam: true (or false) decides whether a failed delete in
/// [dropVerified] counts as a Windows sharing violation on any platform. Null
/// in production (the platform decides).
bool? debugDeleteSharingAsWindows;

/// What [dropVerified] did.
enum DropKind {
  /// The verified file was deleted.
  deleted,

  /// Nothing was there to drop (someone took it first).
  vanished,

  /// The file is in doubt (or a delete's copy stopped being redundant): keep it.
  keep,

  /// A rename or delete failed; the file is where [DropResult.file] says.
  failed,
}

class DropResult {
  const DropResult(
    this.kind, {
    this.file,
    this.late,
    this.error,
    this.publicationHeld,
    this.asideVerified = false,
  });

  final DropKind kind;

  /// The file to keep ([DropKind.keep]) or that is stuck ([DropKind.failed]).
  final File? file;

  /// A file found at the pre-drop name after the rename (a by-name write).
  final String? late;
  final Object? error;

  /// What `publicationHolds` answered, asked once on whichever way out was
  /// taken (again with each further try of the delete); false for a throw, or a
  /// read that kept failing. Null when no publication check was asked for.
  final bool? publicationHeld;

  /// [DropKind.keep] only: the kept file passed the final content check (and
  /// `stillRedundant`), so it still holds the verified bytes; it was kept only
  /// because the publication was in doubt or the drop was not allowed.
  final bool asideVerified;
}

/// The shared tail of `replaceIfUnchanged`, `deleteFileIfMatches` and the MCP
/// server's page replacement (V1 to V5 of the aside re-check): deletes the
/// verified [aside] only if, renamed to [dropPath] (a name no one else knows),
/// it still satisfies [matches], and (for a delete) the copy [stillRedundant]
/// speaks for still does, checked immediately before the unlink with nothing
/// awaited in between. On any doubt the file is kept.
///
/// [matchesSync] is the final full-content read: it runs after the stat
/// comparison, synchronously, right before [stillRedundant] and the unlink, so
/// a rewrite of equal length with the time put back is seen. It answers false
/// for anything that is not the expected content (missing, not downloaded,
/// different); it throws a [FileSystemException] only for a failure worth
/// trying again (a lock), which redoes the whole check a few times.
///
/// A delete refused with a sharing violation is tried again a few times, each
/// after the whole check; then the file is [DropKind.failed], as for any other
/// error. [beforeFinalCheck] and [afterFinalRead] belong to the drop, not to a
/// delete's try: neither runs again on a further one. Every check does.
///
/// [publicationHolds] (R-2, 0128, 0210), when given, says synchronously whether
/// the target still holds exactly what was published over the aside. It is
/// asked once on every way out ([DropResult.publicationHeld]); on the delete
/// path first, before the drop's own final read and [stillRedundant], with
/// nothing awaited from there to the unlink. False, or a throw, keeps the file:
/// while the publication can't be confirmed the aside may be the only durable
/// copy of the version it holds. A [FileSystemException] other than "not found"
/// says nothing about the content: after a short wait the whole check is made
/// again, a few times over the call, and only then it is false. It must not
/// await. A yes counts only once the same try is through its last check: a throw
/// from [matchesSync] or [stillRedundant] after it makes it false.
///
/// [publicationPath] and [stampOf] (R-1, R-2 of the discovery review), when
/// given with [publicationHolds], bracket each publication read with the
/// file's identity: the stamp is taken before the read and must be the same,
/// and not null, after it and again right before the unlink. The drop's stamp
/// brackets [matchesSync] and [stillRedundant] the same way. A null stamp is
/// doubt and keeps the file (0128). [noStampsHere] every time (the volume gives
/// no identity) leaves the decision to the bytes; a file swapped for another
/// during a read is then not seen (a known limit). [noStampsHere] once and a
/// stamp another time, for the publication or for the drop beside it, is doubt.
Future<DropResult> dropVerified(
  File aside,
  String dropPath,
  Future<bool> Function(File file) matches,
  bool Function(File file) matchesSync, {
  bool Function()? stillRedundant,
  Future<void> Function(String path)? beforeRename,
  Future<void> Function(String path)? beforeFinalCheck,
  Future<void> Function(String path)? afterFinalRead,
  bool late = true,
  bool Function()? stillAllowed,
  bool Function()? publicationHolds,
  String? publicationPath,
  Object? Function(String path)? stampOf,
}) async {
  final stamped = stampOf != null && publicationHolds != null;
  Object? stamp(String path) {
    try {
      return stampOf!(path);
    } on Object {
      return null;
    }
  }

  // The publication's identity when it was last confirmed (stamped only);
  // [noStampsHere] when the bytes alone confirmed it.
  Object? published;
  // The aside is on the publication's volume: a stamp for one of them and
  // [noStampsHere] for the other can't both be right.
  bool contradicts(Object? publicationStamp, Object? asideStamp) =>
      publicationStamp != null &&
      asideStamp != null &&
      (publicationStamp == noStampsHere) != (asideStamp == noStampsHere);
  // Throws a [FileSystemException] for a read worth trying again.
  bool? held() {
    if (publicationHolds == null) return null;
    try {
      if (!stamped || publicationPath == null) return publicationHolds();
      final before = stamp(publicationPath);
      if (before == null) return false;
      if (!publicationHolds()) return false;
      final after = stamp(publicationPath);
      if (after == null || after != before) return false;
      if (contradicts(before, stamp(aside.path)) || contradicts(before, stamp(dropPath))) return false;
      published = before;
      return true;
    } on FileSystemException catch (e) {
      if (isNotFoundError(e)) return false;
      rethrow;
    } on Object {
      return false;
    }
  }

  // Waits before the next try of the publication's read; false when none is left.
  var heldTries = 0;
  Future<bool> waitForPublication() async {
    if (heldTries >= _publicationDelays.length) return false;
    await Future<void>.delayed(_publicationDelays[heldTries++]);
    return true;
  }

  // [held] where the file is kept or gone whatever it answers.
  Future<bool?> heldAfterWaits() async {
    while (true) {
      try {
        return held();
      } on FileSystemException {
        if (!await waitForPublication()) return false;
      }
    }
  }

  final drop = File(dropPath);
  // [stillAllowed] (the caller's coordination check) is asked synchronously
  // right before each rename and before the unlink: a no keeps the file where
  // it is, as a failed rename does.
  final denied = FileSystemException('the drop was refused', aside.path);
  // V1. Rename to a fresh name only this call knows.
  try {
    if (beforeRename != null) await beforeRename(aside.path);
    for (var attempt = 1;; attempt++) {
      try {
        if (stillAllowed != null && !stillAllowed()) throw denied;
        await aside.rename(dropPath);
        break;
      } on FileSystemException catch (e) {
        if (isNotFoundError(e) || attempt >= 4 || identical(e, denied)) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 25 * attempt));
      }
    }
  } on FileSystemException catch (e) {
    if (isNotFoundError(e)) return DropResult(DropKind.vanished, publicationHeld: await heldAfterWaits());
    return DropResult(DropKind.failed, file: aside, error: e, publicationHeld: await heldAfterWaits());
  } catch (e) {
    return DropResult(DropKind.failed, file: aside, error: e, publicationHeld: await heldAfterWaits());
  }
  // V5's look at the old name: a by-name write after V1 landed there. Taken on
  // every way out after V1, so a late file is never left unreported.
  String? lateOf() =>
      late &&
          FileSystemEntity.typeSync(aside.path, followLinks: false) !=
              FileSystemEntityType.notFound
      ? aside.path
      : null;
  var keep = false;
  // The drop still holds the verified bytes (it may be kept below only for the
  // publication's sake, or the caller's coordination).
  var verified = false;
  bool? publication;
  Object? failure;
  for (var removal = 0;; removal++) {
    keep = false;
    verified = false;
    publication = null;
    published = null;
    var asked = false;
    // V2 (re-check), V3 (redundancy again) and V4 (delete). The reads and stats
    // are tried again a few times on an I/O error (a sync client may hold the
    // file for a moment) before the file is kept.
    try {
      if (removal == 0 && beforeFinalCheck != null) await beforeFinalCheck(drop.path);
      // The last steps run synchronously, and nothing is awaited from there to
      // the unlink (a mitigation, not a guarantee across processes): the
      // publication's read, then the drop's, then [stillRedundant]. A throw from
      // the drop's read (a lock held for a moment) redoes the whole check, up to
      // the retry count, before the file is kept.
      for (var failedReads = 0;;) {
        final first = await _retryIo(drop.stat);
        if (first.type == FileSystemEntityType.notFound) {
          return DropResult(DropKind.vanished, late: lateOf(), publicationHeld: await heldAfterWaits());
        }
        if (first.type != FileSystemEntityType.file) {
          keep = true;
          break;
        }
        final equal = await _retryIo(() => matches(drop));
        if (removal == 0 && afterFinalRead != null) await afterFinalRead(drop.path);
        final second = await _retryIo(drop.stat);
        keep = !equal ||
            second.type != FileSystemEntityType.file ||
            second.size != first.size ||
            second.modified != first.modified;
        if (keep) break;
        // 1. The publication, read whole between two identity stamps.
        // Its answer counts only once this try is through step 3 (verification
        // R-2, VR-2): a throw before that (the final read, on the last try too,
        // or [stillRedundant]), and a retry that ends before its own check,
        // leave the publication unconfirmed.
        bool? confirmed;
        try {
          confirmed = held();
        } on FileSystemException {
          if (await waitForPublication()) continue;
          confirmed = false;
        }
        asked = true;
        publication = publicationHolds == null ? null : false;
        // 2. The drop: its stamp, its final read, then the redundancy check.
        final Object? dropStamp = stamped ? stamp(drop.path) : null;
        if (contradicts(published, dropStamp)) confirmed = false;
        try {
          keep = !matchesSync(drop);
        } on FileSystemException {
          if (++failedReads >= 4) {
            keep = true;
            break;
          }
          await Future<void>.delayed(Duration(milliseconds: 25 * failedReads));
          continue;
        }
        if (!keep && stillRedundant != null && !stillRedundant()) keep = true;
        if (!keep && stamped && dropStamp == null) keep = true;
        verified = !keep;
        // 3. Both identities once more, right before the unlink.
        if (stamped) {
          final dropNow = stamp(drop.path);
          if (confirmed == true &&
              publicationPath != null &&
              (stamp(publicationPath) != published || contradicts(published, dropNow))) {
            confirmed = false;
          }
          if (!keep && dropNow != dropStamp) {
            keep = true;
            verified = false;
          }
        }
        publication = confirmed;
        break;
      }
    } catch (_) {
      keep = true;
    }
    // Asked on every way out whatever the aside's own verdict, so the caller
    // learns about the target too.
    if (!asked) publication = await heldAfterWaits();
    if (publication == false) keep = true;
    if (!keep && stillAllowed != null && !stillAllowed()) keep = true;
    if (!keep) {
      try {
        drop.deleteSync();
      } on FileSystemException catch (e) {
        // Someone has the file open for a moment (a sweep reading it): after a
        // wait, the whole check again and then the delete.
        if (isSharingViolation(e, windows: debugDeleteSharingAsWindows) && removal < _deleteDelays.length) {
          await Future<void>.delayed(_deleteDelays[removal]);
          continue;
        }
        failure = e;
      }
    }
    break;
  }
  final lateFile = lateOf();
  if (failure != null) {
    return DropResult(DropKind.failed, file: drop, late: lateFile, error: failure, publicationHeld: publication);
  }
  if (keep) {
    return DropResult(DropKind.keep, file: drop, late: lateFile, publicationHeld: publication, asideVerified: verified);
  }
  return DropResult(DropKind.deleted, late: lateFile, publicationHeld: publication);
}

/// Runs [op], trying again a few times with short delays when it throws a
/// [FileSystemException].
Future<T> _retryIo<T>(Future<T> Function() op) async {
  for (var attempt = 1;; attempt++) {
    try {
      return await op();
    } on FileSystemException {
      if (attempt >= 4) rethrow;
      await Future<void>.delayed(Duration(milliseconds: 25 * attempt));
    }
  }
}

/// Whether the OS said that this publish installed nothing ([refusedCode]).
/// [windows] is a test seam for the codes' platform. Not exported by the
/// package's libraries.
bool definitelyRefused(FileSystemException e, {bool? windows}) => refusedCode(e.osError?.errorCode, windows: windows);

/// Whether [code] says that a publish installed nothing. A short list, of
/// codes only the local file system gives before it changes anything: on
/// Windows access denied (5), write protected (19), sharing and lock violation
/// (32, 33) and disk full (39, 112); elsewhere EPERM (1), EACCES (13), ENOSPC
/// (28) and EROFS (30), the same numbers on Linux, Android and Apple. Network
/// errors, any other code and an error without a code (the POSIX and Android
/// publishers give none) say nothing. Not exported by the package's libraries.
bool refusedCode(int? code, {bool? windows}) {
  final codes = windows ?? Platform.isWindows ? const {5, 19, 32, 33, 39, 112} : const {1, 13, 28, 30};
  return codes.contains(code);
}

/// A test seam: true (or false) decides whether an error counts as a Windows
/// sharing violation on any platform. Null in production (the platform decides).
bool? debugSharingAsWindows;

/// True for a Windows sharing violation (32) or lock violation (33): another
/// process has the file open, which it will usually let go of in a moment. On
/// any other platform, and for any other error, false (errno 32 on POSIX is
/// EPIPE). [windows] replaces the platform check, for tests.
bool isSharingViolation(FileSystemException e, {bool? windows}) {
  if (!(windows ?? Platform.isWindows)) return false;
  final code = e.osError?.errorCode;
  return code == 32 || code == 33;
}

// 2: file not found (both platforms); 3: path not found (Windows).
bool isNotFoundError(FileSystemException e) {
  final code = e.osError?.errorCode;
  return code == 2 || (Platform.isWindows && code == 3);
}
