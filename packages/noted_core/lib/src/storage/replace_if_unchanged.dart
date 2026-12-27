// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto show Digest, sha256;

import '../attachments/attachments.dart';
import '../merge/conflict_copy.dart';
import 'coordination.dart';
import 'dataless.dart';
import 'drop_verified.dart';
import 'exclusive_publish.dart' show PublishAnswer, PublishRefused, definitelyRefused, publishForAnswerUncoordinated;
import 'file_stamp.dart' show publicationIdentity;
import 'stored_read.dart';

export 'drop_verified.dart' show debugSharingAsWindows, isSharingViolation, verifiedSuffix;

/// The ending of the unique name a file is moved to while it is being replaced.
/// [PageStore.scan] puts any such file left behind back (see [sweepAsideFiles]).
const String asideSuffix = '.cas-old';

/// A test seam: awaited by [replaceIfUnchanged] right after it renamed the target
/// to its aside name and before the replacement is published (the target path
/// is the argument; nothing is at it meanwhile). Null in production. Not part
/// of any Box API; tests set it. (No `@visibleForTesting`: `package:meta` is
/// not a dependency of this package.)
Future<void> Function(String target)? debugAfterMoveAside;

/// The waits between the tries when a file is held by another process (a
/// Windows sharing violation, [isSharingViolation]): at the read-and-compare and
/// the move aside, and at the publish. The aside step tries once more than
/// there are waits. Production waits 100, 200, 400 and 800 ms at the aside
/// step, and 50, 100, 200 and 400 ms at the publish (one more try, five in
/// all). A test seam: tests set this to zero waits. Null in production.
List<Duration>? debugSharingRetryDelays;

/// A test seam: called with the target right before each read-and-compare of
/// [replaceIfUnchanged] and [deleteFileIfMatches] (a throw there is the read
/// failing). Null in production.
void Function(String target)? debugBeforeCompare;

/// A test seam: awaited by [sweepAsideFiles] right after its `exists()` of the
/// folder and before it decides whether the folder is coordinated. Null in
/// production.
Future<void> Function()? debugSweepExists;

const List<Duration> _asideDelays = [
  Duration(milliseconds: 100),
  Duration(milliseconds: 200),
  Duration(milliseconds: 400),
  Duration(milliseconds: 800),
];
const List<Duration> _publishDelays = [
  Duration(milliseconds: 50),
  Duration(milliseconds: 100),
  Duration(milliseconds: 200),
  Duration(milliseconds: 400),
];

bool _sharing(FileSystemException e) => isSharingViolation(e, windows: debugSharingAsWindows);

/// Whether the publish [e] failed on Windows with an error code that couldn't
/// be read ([OSError.noErrorCode]: the runtime can overwrite it before the
/// read): it may be a sharing violation. With the target's folder gone (told by
/// looking) it is not.
bool _codeLost(FileSystemException e) {
  final path = e.path;
  return (debugSharingAsWindows ?? Platform.isWindows) &&
      e.osError?.errorCode == OSError.noErrorCode &&
      path != null &&
      File(path).parent.existsSync();
}

/// Waits and says true when [e] is a sharing violation and try number
/// [attempt] (1 is the first) was not the last: the caller starts over. False:
/// the caller rethrows [e] as it is.
Future<bool> _waitToRetry(FileSystemException e, int attempt, List<Duration> schedule) async {
  if (!_sharing(e)) return false;
  return _waitForTry(attempt, schedule);
}

/// The wait of [_waitToRetry] after try number [attempt]; false: it was the last.
Future<bool> _waitForTry(int attempt, List<Duration> schedule) async {
  final delays = debugSharingRetryDelays ?? schedule;
  if (attempt > delays.length) return false;
  await Future<void>.delayed(delays[attempt - 1]);
  return true;
}

/// What [replaceIfUnchanged] did.
enum ReplaceOutcome {
  /// The target held exactly the expected bytes and now holds the new file.
  replaced,

  /// The target did not hold the expected bytes (it changed, or it is gone
  /// while bytes were expected, or it exists while absence was expected). The
  /// new file was not published and the target was not touched (or was put
  /// back, byte for byte). The caller should reread and retry.
  changed,

  /// The target did not hold the expected bytes, and while it was set aside a
  /// newer file appeared at the target. The newer file is untouched, and the
  /// file that was set aside is kept at [ReplaceResult.keptPath].
  changedKept,

  /// The target held the expected bytes, and while it was set aside a newer
  /// file appeared at the target, so the new file was not published. The newer
  /// file is untouched; the set-aside copy of the expected version is never
  /// deleted: it is kept as a conflict copy of the target (a name that
  /// [conflictCopyOriginalNames] recognises) at [ReplaceResult.keptPath], or,
  /// if even that failed, under its set-aside name for [sweepAsideFiles].
  supersededKept,

  /// The new file was published, but the target could not be confirmed to hold
  /// exactly what was published at the aside's final check: replaced again,
  /// gone, unreadable, not downloaded, or its identity changed or in doubt. (On
  /// a volume that gives no identity at all, the published bytes confirm it.)
  /// The publication may or may not have landed: the caller neither counts the write as landed nor as certainly not landed
  /// (it reads the target again) and never applies its change again by itself:
  /// what is there now may be a newer version. The aside is kept as for [supersededKept]
  /// (a changed one as a `-recovered-` copy; null [ReplaceResult.keptPath]
  /// when it vanished).
  publishedUnconfirmed,
}

class ReplaceResult {
  const ReplaceResult(this.outcome, [this.keptPath, this.alsoKept = const []]) : refused = false, mayBeInstalled = false;

  final ReplaceOutcome outcome;

  /// A file left behind under its own name. After [ReplaceOutcome.supersededKept]
  /// that is usually a conflict copy of the target (`<stem>-conflict-<hex><ext>`,
  /// see [conflictCopyName]); otherwise it ends in [asideSuffix] (or
  /// [verifiedSuffix] if no conflict copy could be made), and the next
  /// [PageStore.scan] turns it back into a page or a conflict copy. Null when
  /// nothing was left behind.
  ///
  /// After [ReplaceOutcome.replaced] it is set when the set-aside file could not
  /// be deleted (it keeps its name), or when the final check before the delete
  /// found it changed, or a file arrived at the set-aside name: such a file is
  /// kept as `<id>-recovered-<hex>.canvas` (it may hold a version a sync client
  /// wrote into the aside, which the caller never saw).
  final String? keptPath;

  /// Further files kept for the same reason when more than one was (the first is
  /// [keptPath]); a caller that merges kept copies passes these on too.
  final List<String> alsoKept;

  /// Nothing was replaced because the caller's `stillAllowed` said no at the
  /// final check (see [replaceIfUnchanged]): the target is as it was (the
  /// outcome is [ReplaceOutcome.changed], or [ReplaceOutcome.changedKept] when
  /// the original could not be put back where it was). It is not a change of
  /// the file: the caller should not reread and retry.
  final bool refused;

  /// With [refused] or [ReplaceOutcome.supersededKept]: an earlier OS call of the
  /// same publish failed in a way that does not rule out that it installed the
  /// new file (see [PublishNotInstalled]), whatever is at the target now. False
  /// for every other outcome.
  final bool mayBeInstalled;

  /// The write was refused by `stillAllowed`; the original is kept at
  /// [keptPath] only when it could not be put back.
  const ReplaceResult.refused([String? keptPath, this.mayBeInstalled = false])
    : outcome = keptPath == null ? ReplaceOutcome.changed : ReplaceOutcome.changedKept,
      keptPath = keptPath,
      alsoKept = const [],
      refused = true;

  /// [ReplaceOutcome.supersededKept], with the original at [keptPath].
  const ReplaceResult.superseded(this.keptPath, {this.mayBeInstalled = false})
    : outcome = ReplaceOutcome.supersededKept,
      alsoKept = const [],
      refused = false;

  bool get replaced => outcome == ReplaceOutcome.replaced;

  @override
  String toString() => 'ReplaceResult($outcome, $keptPath)';
}

final Random _random = Random.secure();

String _baseName(String path) => path.split(RegExp(r'[\\/]')).last;

/// The ending of [name] that [conflictCopyName] keeps: `.canvas`, or whatever
/// follows the last dot (empty when there is none).
String _extensionOf(String name) {
  if (name.endsWith('.canvas')) return '.canvas';
  final dot = name.lastIndexOf('.');
  return dot <= 0 ? '' : name.substring(dot);
}

/// Moves [file] (which holds data that must not be lost) to a conflict-copy
/// name beside [target], never over anything. Returns the new path, or null if
/// that failed (the file then stays where it is, under its set-aside name).
///
/// [allowed], when given, is asked synchronously right before each OS call
/// (and before the drop of a POSIX leftover link); a no stops here with the
/// file kept under its name (t2c, R-10).
Future<String?> _keepAsConflictCopy(
  File file,
  String target,
  String label, {
  bool Function()? allowed,
}) async {
  final name = _baseName(target);
  final ext = _extensionOf(name);
  final dir = folderOf(target);
  final sep = Platform.pathSeparator;
  for (var attempt = 0; attempt < 8; attempt++) {
    final path = '$dir$sep${conflictCopyName(name, label: label, extension: ext, random: _random)}';
    try {
      if (await _publishKept(file, path, _refuseUnless(allowed))) {
        await _dropLeftoverLink(file, path, target, allowed: allowed);
        return path;
      }
    } on PublishRefused {
      return null;
    } on FileSystemException {
      if (attempt >= 3) return null;
      await Future<void>.delayed(Duration(milliseconds: 25 * (attempt + 1)));
    }
  }
  return null;
}

/// Publishes [file], a set-aside or kept file, at [target]. Also true when it
/// went there without an answer and something else is there by now: nothing is
/// left to put anywhere. False when the name is taken and [file] stays.
Future<bool> _publishKept(File file, String target, void Function()? hook) async {
  final answer = await publishForAnswerUncoordinated(file, target, beforeOsCall: hook);
  if (answer != PublishAnswer.unknown) return answer == PublishAnswer.landed;
  if (FileSystemEntity.typeSync(target, followLinks: false) == FileSystemEntityType.notFound) {
    throw FileSystemException('Could not publish the file', target);
  }
  return FileSystemEntity.typeSync(file.path, followLinks: false) == FileSystemEntityType.notFound;
}

/// A `beforeOsCall` hook that refuses ([PublishRefused]) unless [allowed] says
/// yes at that moment; null when there is nothing to ask.
void Function()? _refuseUnless(bool Function()? allowed) =>
    allowed == null ? null : () {
      if (!allowed()) throw const PublishRefused();
    };

/// [hook] first, then the refusal of [expect] (R-10): for the seams that run
/// right before an OS call of a put-back.
void Function()? _hookAndCheck(void Function()? hook, CoordinationCheck? expect) {
  if (expect == null) return hook;
  return () {
    hook?.call();
    if (!expect.holds()) throw const PublishRefused();
  };
}

/// Throws [StorageBusy] when [expect] no longer holds: nothing has been
/// displaced yet.
void _requireHolds(CoordinationCheck? expect, String target) {
  if (expect != null && !expect.holds()) {
    throw StorageBusy(StorageBusyReason.coordination, [target], 'The folder\'s coordination changed');
  }
}

/// On POSIX [publishExclusive] can rarely leave the source as a second hard link
/// to the published file. Remove it, but only if it still holds the same bytes
/// as the published file (so it is our link, not something that took the name
/// since). The source is first moved to a drop name built from [target] (the
/// original target, not the source's name) and re-checked there, as in
/// [_dropAside] but without the late-arrival step; a file that doesn't verify
/// stays under the drop name, where the sweep finds the target taken and keeps it
/// as a `-conflict-` copy. There is no recursion into [_keepAsConflictCopy].
Future<void> _dropLeftoverLink(
  File source,
  String published,
  String target, {
  bool Function()? allowed,
}) async {
  try {
    if (!await source.exists()) return;
    if (isDataless(source.path)) return;
    final read = await readStored(published);
    if (read is! StoredBytes) return;
    await _dropAside(
      source,
      target,
      bytes: read.bytes,
      late: false,
      stillAllowed: allowed,
      // The link is dropped only while the copy it doubles still holds those
      // bytes under its published name (R-2).
      publicationHolds: () => _matchesSync(File(published), read.bytes, null),
      publicationPath: published,
      stampOf: publicationIdentity,
    );
  } on FileSystemException {
    // Leave it; the sweep treats it as a leftover and finds the target taken.
  }
}

/// The shared tail of [replaceIfUnchanged] and [deleteFileIfMatches] (V1 to V5
/// of the aside re-check, in `dropVerified`): deletes the verified [aside] only
/// if, under a name no one else knows, it still holds [bytes] or [identity], and
/// (for a delete) the copy [stillRedundant] speaks for still does. On any doubt
/// the file is kept.
///
/// With [readInTurns] (and [identity]), the full reads of the aside and of the
/// file at [publicationPath], which must hold [publishing], are made
/// asynchronously before the last check, which then only asks whether each still
/// has the identity, size and time it was read with. A file that hasn't, or a
/// volume that gives no identity, is read whole there as always.
Future<DropResult> _dropAside(
  File aside,
  String target, {
  List<int>? bytes,
  ContentIdentity? identity,
  bool Function()? stillRedundant,
  Future<void> Function(String path)? beforeAsideDelete,
  Future<void> Function(String path)? beforeFinalCheck,
  Future<void> Function(String path)? afterFinalRead,
  bool late = true,
  bool Function()? stillAllowed,
  bool Function()? publicationHolds,
  String? publicationPath,
  Object? Function(String path)? stampOf,
  bool readInTurns = false,
  ContentIdentity? publishing,
}) {
  Object? published, dropped;
  FileSystemException? busy; // why the published file couldn't be read in turns
  bool still(String path, Object? read) => read != null && publicationIdentity(path) == read;
  return dropVerified(
    aside,
    _dropName(target),
    (f) async {
      if (readInTurns) {
        published = busy = null;
        try {
          if (publishing != null) published = await _stampHolding(publicationPath!, publishing);
        } on StorageBusy {
          // Not downloaded: the last check says so.
        } on FileSystemException catch (e) {
          busy = e;
        }
        dropped = await _stampHolding(f.path, identity!);
        if (dropped != null) return true;
      }
      return !isDataless(f.path) && await _matches(f, bytes, identity);
    },
    (f) => still(f.path, dropped) || _matchesSync(f, bytes, identity),
    stillRedundant: stillRedundant,
    stillAllowed: stillAllowed,
    publicationHolds: publicationHolds == null
        ? null
        : () {
            if (publicationPath != null && still(publicationPath, published)) return true;
            if (busy != null) throw busy!;
            try {
              return publicationHolds();
            } on StorageBusy {
              return false; // not downloaded
            }
          },
    publicationPath: publicationPath,
    stampOf: stampOf,
    beforeRename: beforeAsideDelete,
    beforeFinalCheck: beforeFinalCheck,
    afterFinalRead: afterFinalRead,
    late: late,
  );
}

// The stamp of the file at [path] when it was the same before and after a read
// that found [content]; null otherwise, and where there are no stamps.
Future<Object?> _stampHolding(String path, ContentIdentity content) async {
  final before = publicationIdentity(path);
  if (before == null || before == noStampsHere) return null;
  if (await ContentIdentity.ofFile(path) != content) return null;
  return publicationIdentity(path) == before ? before : null;
}

/// A fresh name for a verified file about to be dropped. It ends in
/// [verifiedSuffix], so a leftover is swept like any other verified aside.
String _dropName(String target) =>
    '$target.$pid-${_random.nextInt(1 << 32).toRadixString(16)}-'
    '${_random.nextInt(1 << 32).toRadixString(16)}$verifiedSuffix';

String _asideName(String target) =>
    '$target.$pid-${_random.nextInt(1 << 32).toRadixString(16)}-'
    '${_random.nextInt(1 << 32).toRadixString(16)}$asideSuffix';

/// Replaces the file at [target] with the finished file [tmp], only if the
/// target holds exactly [expected] when it is replaced; [expected] null means
/// no file is expected there (the same as [publishExclusive]). Instead of
/// [expected], give [identity] to compare by length and SHA-256, as
/// [deleteFileIfMatches] does; giving both throws an [ArgumentError].
///
/// When [expected] is null, or the target plainly differs from it, nothing is
/// moved. Otherwise the target is moved aside to a unique name (which captures
/// exactly the file being replaced), its bytes are compared with [expected]
/// again, and only then is [tmp] published with [publishExclusive], which never
/// replaces. The aside file is deleted only after its bytes were verified equal
/// to [expected]; one that is not equal is put back with [publishExclusive],
/// never over anything, retrying a few times on transient errors. If a newer
/// file appeared at [target] in the meantime, it is left alone and the aside
/// file stays under its own name ([ReplaceResult.keptPath]).
///
/// Limits. Between moving aside and publishing, [target] is briefly absent; a
/// reader that opens it in that moment finds no page and should retry. On
/// POSIX the move captures the file by name, so a writer that already holds the
/// old file open and keeps writing into it in place (rather than replacing it
/// the way sync clients and this class do) is not detected; its later writes go
/// to the set-aside file.
///
/// [tmp] is consumed when replaced and left in place on every other path,
/// including a throw, for the caller to remove. A [FileSystemException] means
/// "retry later": the target is in use by another process (for example a sync
/// client or virus scanner has it open on Windows), is not a plain file, or the
/// platform can't publish exclusively. Nothing has changed then, unless the
/// message says the original is kept under another name, in which case the next
/// [PageStore.scan] puts it back.
///
/// Test seams, each run at the named point: [beforeMoveAside] just before the
/// target is moved aside, [afterRead] after the aside file's bytes were read
/// (the target is absent then), [beforePublish] just before [tmp] is published,
/// and [beforeRestore] just before the aside file is put back.
///
/// Once published, the verified aside is deleted only after a re-check (see
/// [_dropAside]): it is renamed to a fresh name, read again and compared, and
/// deleted only if it still holds the verified bytes. A file that fails the
/// re-check, or one that arrived at the old name meanwhile, is kept as a
/// `-recovered-` conflict copy and reported in [ReplaceResult.keptPath] with the
/// outcome [ReplaceOutcome.replaced]. The asynchronous seams [beforeAsideDelete]
/// (before the rename), [beforeFinalCheck] (before the re-check, given the new
/// name) and [afterFinalRead] (after the re-check's read) are for tests. Known
/// gap: between the last check and the unlink (microseconds) a writer that
/// follows the file to its new name, or writes it in place, is not detected.
///
/// When a file is displaced, the length and SHA-256 of [tmp] are taken before
/// anything is moved, and the aside is dropped only if, synchronously before the
/// aside's final read and with the same file identity before, after and at the
/// unlink, the target still holds exactly that (R-2). Otherwise the aside is kept and the outcome is
/// [ReplaceOutcome.publishedUnconfirmed]: a later file at the target, even one
/// that contains this write, is not proof that it landed, nor that it didn't.
///
/// [stillAllowed], when given, is asked once, synchronously, immediately before
/// the OS call that publishes [tmp] (after [beforePublish], with no await
/// between it and the call, on every platform's publish). When it says no,
/// nothing is published: the target is put back as it was (the way a failed
/// publish does) and the result is [ReplaceResult.refused]. It must not await
/// or throw.
///
/// [stillRedundant], when given (task 8, rollover), is asked synchronously
/// right before the verified set-aside is unlinked once the new file landed.
/// False (or a throw) keeps the set-aside as a `-recovered-` conflict copy.
///
/// [expect], when given, is the [CoordinationCheck] the caller decided on. It
/// is asked synchronously before every step that displaces or publishes (each
/// compare-and-move-aside try, each sharing-violation retry, the publish, every
/// put-back, the aside drop): a no before the target was moved aside is a
/// [StorageBusy] (nothing changed); after, the original is put back as for any
/// refused publish, and if that is refused too it stays under its aside name
/// for the next sweep (never deleted).
///
/// With [retainLink], a publish by hard link (POSIX) leaves [tmp] in place as a
/// second link to the published file, for the caller to drop with
/// [deleteFileIfMatches]; without it the link is removed unchecked. Windows
/// moves and Android renames consume [tmp] either way.
///
/// [readInTurns], with [identity], is for a file that may be very large and is
/// neither a page, a binder file nor a recovery file: nothing holds the isolate
/// while the files are hashed. The last check before the aside goes then compares
/// identities, sizes and times with those the files were read with, so a rewrite in
/// place that also puts the time back is not seen.
///
/// It is one coordinated call (see `coordination.dart`): a write on the
/// target's folder and a move of the target. A [StorageBusy] means nothing was
/// written.
Future<ReplaceResult> replaceIfUnchanged(
  File tmp,
  String target,
  List<int>? expected, {
  ContentIdentity? identity,
  void Function()? beforeMoveAside,
  void Function()? afterRead,
  void Function()? beforePublish,
  void Function()? beforeRestore,
  Future<void> Function(String path)? beforeAsideDelete,
  Future<void> Function(String path)? beforeFinalCheck,
  Future<void> Function(String path)? afterFinalRead,
  bool Function()? stillAllowed,
  bool Function()? stillRedundant,
  CoordinationCheck? expect,
  bool retainLink = false,
  bool readInTurns = false,
}) async {
  if (readInTurns && identity == null) throw ArgumentError('readInTurns needs an identity');
  if (expected != null && identity != null) {
    throw ArgumentError('give at most one of expected and identity');
  }
  return coordinated(
    CoordinatedWrite([
      CoordinationIntent(folderOf(target), CoordinationKind.write),
      CoordinationIntent(target, CoordinationKind.move),
    ]),
    () => _replaceIfUnchanged(
      tmp,
      target,
      expected,
      identity,
      beforeMoveAside,
      afterRead,
      beforePublish,
      beforeRestore,
      beforeAsideDelete,
      beforeFinalCheck,
      afterFinalRead,
      stillAllowed,
      stillRedundant,
      expect,
      retainLink,
      readInTurns,
    ),
    expect: expect,
  );
}

/// [publishForAnswerUncoordinated] with the retries of a replace, and with
/// [stillAllowed] asked right before the OS call. Null: refused, nothing
/// published. False: not known to be published, and something is at [target];
/// [tries] says whether it surely wasn't. Each failed try is noted in [tries] as it fails, so nothing that
/// ends the call later loses it.
Future<bool?> _publishAllowed(
  File tmp,
  String target,
  void Function()? beforePublish,
  bool Function()? stillAllowed,
  bool retainLink,
  _PublishTries tries,
) async {
  if (stillAllowed == null) {
    return _retry(
      () => tries.noting(
        target,
        () => publishForAnswerUncoordinated(tmp, target, beforeOsCall: beforePublish, retainLink: retainLink),
      ),
    );
  }
  var refused = false;
  final ok = await _retry(() async {
    try {
      return await tries.noting(
        target,
        () => publishForAnswerUncoordinated(
          tmp,
          target,
          beforeOsCall: () {
            beforePublish?.call();
            if (!stillAllowed()) throw const PublishRefused();
          },
          retainLink: retainLink,
        ),
      );
    } on PublishRefused {
      refused = true;
      return false;
    }
  });
  return refused ? null : ok;
}

/// What the failed tries of one publish say together.
class _PublishTries {
  /// A try failed without a definite refusal by the OS, or gave no answer
  /// ([PublishAnswer.unknown]): it may have installed the file. Never taken back.
  bool uncertain = false;

  /// A try gave no answer.
  bool unanswered = false;

  Future<bool> noting(String target, Future<PublishAnswer> Function() attempt) async {
    try {
      final answer = await attempt();
      if (answer != PublishAnswer.unknown) return answer == PublishAnswer.landed;
      uncertain = unanswered = true;
      if (FileSystemEntity.typeSync(target, followLinks: false) != FileSystemEntityType.notFound) return false;
      throw FileSystemException('Could not publish the file', target);
    } on PublishRefused {
      rethrow; // asked before the OS call: nothing was tried
    } on Object catch (e) {
      if (e is! FileSystemException || !definitelyRefused(e.osError?.errorCode)) uncertain = true;
      rethrow;
    }
  }
}

Future<ReplaceResult> _replaceIfUnchanged(
  File tmp,
  String target,
  List<int>? expected,
  ContentIdentity? identity,
  void Function()? beforeMoveAside,
  void Function()? afterRead,
  void Function()? beforePublish,
  void Function()? beforeRestore,
  Future<void> Function(String path)? beforeAsideDelete,
  Future<void> Function(String path)? beforeFinalCheck,
  Future<void> Function(String path)? afterFinalRead,
  bool Function()? stillAllowed,
  bool Function()? stillRedundant,
  CoordinationCheck? expect,
  bool retainLink,
  bool readInTurns,
) async {
  // R-10: the caller's coordination check rides with every OS call below.
  beforeRestore = _hookAndCheck(beforeRestore, expect);
  final holds = expect?.holds;
  if (holds != null) {
    final callers = stillAllowed;
    stillAllowed = () => holds() && (callers?.call() ?? true);
  }
  final tries = _PublishTries();
  if (expected == null && identity == null) {
    // One attempt, no retry, when the caller asked for no last check.
    final bool? ok = stillAllowed == null
        ? await tries.noting(
            target,
            () => publishForAnswerUncoordinated(tmp, target, beforeOsCall: beforePublish, retainLink: retainLink),
          )
        : await _publishAllowed(tmp, target, beforePublish, stillAllowed, retainLink, tries);
    if (ok == null) {
      // Nothing was displaced: a lapsed coordination is busy, as at the entry.
      _requireHolds(expect, target);
      return ReplaceResult.refused(null, tries.uncertain);
    }
    if (!ok && tries.uncertain) return const ReplaceResult(ReplaceOutcome.publishedUnconfirmed);
    return ReplaceResult(ok ? ReplaceOutcome.replaced : ReplaceOutcome.changed);
  }
  // R-2: what is published, taken from the finished file before anything is
  // displaced (a failure here moves nothing). The aside is dropped only while
  // the target still holds exactly this.
  final publishing = readInTurns ? await ContentIdentity.ofFile(tmp.path) : ContentIdentity.ofFileSync(tmp.path);
  var aside = File(_asideName(target));
  // The compare and the move aside, tried again from the compare while another
  // process holds the file (nothing has moved yet, so each try starts clean).
  for (var attempt = 1;; attempt++) {
    // A file that is not downloaded (or a stub with no file) is never read, and
    // is never absent or changed: the call is busy. Asked on every try, so a
    // file that turned dataless during a wait is busy too.
    _requireDownloaded(target);
    _requireHolds(expect, target);
    // Don't move anything when it plainly can't match.
    try {
      debugBeforeCompare?.call(target);
      if (!await _matches(File(target), expected, identity)) {
        return const ReplaceResult(ReplaceOutcome.changed);
      }
    } on FileSystemException catch (e) {
      if (FileSystemEntity.typeSync(target, followLinks: false) ==
          FileSystemEntityType.notFound) {
        _requireDownloaded(target);
        return const ReplaceResult(ReplaceOutcome.changed);
      }
      if (await _waitToRetry(e, attempt, _asideDelays)) continue;
      rethrow;
    }

    try {
      beforeMoveAside?.call();
      // Immediately before the rename, nothing awaited in between.
      _requireHolds(expect, target);
      await File(target).rename(aside.path);
      break;
    } on FileSystemException catch (e) {
      // Not found: it vanished or was replaced since the read above.
      if (isNotFoundError(e)) {
        _requireDownloaded(target);
        return const ReplaceResult(ReplaceOutcome.changed);
      }
      if (await _waitToRetry(e, attempt, _asideDelays)) continue;
      rethrow;
    }
  }

  final afterMoveAside = debugAfterMoveAside;
  if (afterMoveAside != null) {
    try {
      await afterMoveAside(target);
    } catch (_) {
      await _putBack(aside, target, beforeRestore);
      rethrow;
    }
  }

  // The aside file is exactly what was at the target. Compare it, unless it
  // is not downloaded: then put it back and refuse.
  final stuck = await _putBackIfDataless(aside, target, beforeRestore);
  if (stuck != null) return ReplaceResult(ReplaceOutcome.changedKept, stuck.kept);
  final bool equal;
  try {
    equal = await _matches(aside, expected, identity);
    afterRead?.call();
  } catch (_) {
    await _putBack(aside, target, beforeRestore);
    rethrow;
  }
  if (!equal) {
    return _restore(aside, target, beforeRestore, ReplaceOutcome.changed);
  }

  // Mark it verified (a unique name, so this never replaces). The mark records
  // that the bytes equal what the caller held; it does not make the file
  // disposable. The sweep keeps a verified leftover as a conflict copy when the
  // target is occupied. Trade-off: a crash after our own publish succeeded
  // leaves the verified aside beside our new file, and the sweep turns it into a
  // conflict copy of the older version, so a box deleted in that save can come
  // back after the merge. That is preferred to losing the only copy. If the
  // rename fails the original is put back and the error is the caller's.
  try {
    // Asked right before the rename (R-3): the aside already has a name and a
    // refusal here keeps it under that name (the put-back below is refused too).
    _requireHolds(expect, target);
    final base = aside.path.substring(0, aside.path.length - asideSuffix.length);
    aside = await aside.rename('$base$verifiedSuffix');
  } catch (e) {
    // A lapsed check says so as the refused publish does: the original is kept
    // under its aside name and the error names it.
    if (e is StorageBusy) await _putBackOrThrow(aside, target, beforeRestore, e);
    await _putBack(aside, target, beforeRestore);
    rethrow;
  }

  final bool? published;
  try {
    published = await _publishAllowed(tmp, target, beforePublish, stillAllowed, retainLink, tries);
  } catch (e) {
    // Only three things together say the new file never got there: a definite
    // refusal by the OS of every try, nothing seen at the target after them, and
    // the original put back there without replacing anything. "Nothing seen" may
    // be a target that couldn't be asked (a share that dropped after the
    // rename), and an empty target a new file that sync took away again.
    final nothingSeen =
        e is FileSystemException &&
        e is! StorageBusy &&
        FileSystemEntity.typeSync(target, followLinks: false) == FileSystemEntityType.notFound;
    final kept = await _putBack(aside, target, beforeRestore);
    if (!tries.uncertain && nothingSeen && kept == null) throw PublishNotInstalled(e.message, e.path, e.osError);
    // Another file came to the name after a try that gave no answer: never a
    // plain failure, which the caller would take for "not written".
    if (tries.unanswered &&
        e is! StorageBusy &&
        kept != null &&
        FileSystemEntity.typeSync(target, followLinks: false) != FileSystemEntityType.notFound) {
      return ReplaceResult.superseded(kept, mayBeInstalled: true);
    }
    rethrow;
  }
  // The caller no longer wants the write: the original goes back as it was.
  if (published == null) {
    final back = await _restore(aside, target, beforeRestore, ReplaceOutcome.changed);
    return ReplaceResult.refused(back.keptPath, tries.uncertain);
  }
  final ok = published;
  // Not published because a newer file is at the target. The verified file is
  // never deleted here: the caller only held a copy in memory, and the file may
  // be the one durable copy of that version (0128). It is kept as a conflict
  // copy next to the target, which the conflict-copy merge picks up.
  if (!ok) {
    final copy = await _keepAsConflictCopy(aside, target, 'conflict', allowed: holds);
    return ReplaceResult.superseded(copy ?? aside.path, mayBeInstalled: tries.uncertain);
  }
  // Verified equal to what the caller expected: drop it, re-checked under a
  // name only this call knows (see [_dropAside]); anything in doubt is kept.
  final drop = await _dropAside(
    aside,
    target,
    bytes: expected,
    identity: identity,
    stillAllowed: holds,
    beforeAsideDelete: beforeAsideDelete,
    beforeFinalCheck: beforeFinalCheck,
    afterFinalRead: afterFinalRead,
    // Task 8: false keeps the set-aside (a conflict copy); a throw counts as
    // false and never escapes a publish that already landed.
    stillRedundant: stillRedundant == null
        ? null
        : () {
            try {
              return stillRedundant();
            } on Object {
              return false;
            }
          },
    // R-2: the target must still hold exactly what was published, read
    // synchronously between two identity stamps before the aside's final
    // read; a read that fails is tried again for a moment.
    publicationHolds: () => ContentIdentity.ofFileSync(target) == publishing,
    publicationPath: target,
    stampOf: publicationIdentity,
    readInTurns: readInTurns,
    publishing: publishing,
  );
  // The publication can't be confirmed (replaced, gone, unreadable, not
  // downloaded): the version set aside may be the only durable copy (0128), so
  // the call is not a replacement. That takes precedence over the aside's own
  // trouble; the verified aside is a conflict copy of the target, a changed or
  // late file a recovered one.
  final unconfirmed = drop.publicationHeld == false;
  final kept = <String>[];
  switch (drop.kind) {
    case DropKind.deleted || DropKind.vanished:
      break;
    case DropKind.failed:
      kept.add(drop.file!.path);
    case DropKind.keep:
      final label = unconfirmed && drop.asideVerified ? 'conflict' : 'recovered';
      kept.add(await _keepAsConflictCopy(drop.file!, target, label, allowed: holds) ?? drop.file!.path);
  }
  if (drop.late != null) {
    kept.add(await _keepAsConflictCopy(File(drop.late!), target, 'recovered', allowed: holds) ?? drop.late!);
  }
  if (unconfirmed) {
    return ReplaceResult(ReplaceOutcome.publishedUnconfirmed, kept.firstOrNull, kept.skip(1).toList());
  }
  if (kept.isEmpty) return const ReplaceResult(ReplaceOutcome.replaced);
  return ReplaceResult(ReplaceOutcome.replaced, kept.first, kept.sublist(1));
}

/// Puts back every file in [directory] that a crashed or failed
/// [replaceIfUnchanged] left under an [asideSuffix] or [verifiedSuffix] name,
/// without ever replacing anything: each is published to the file it was moved
/// from if that name is free. When the name is occupied (a newer file was
/// written there), the leftover is renamed to a conflict-copy name beside the
/// target (see [conflictCopyName]; `<id>-recovered-<random>.canvas` for an
/// [asideSuffix] leftover, `<id>-conflict-<random>.canvas` for a verified
/// one), which [PageStore.scan] reports as a conflict copy of the page when
/// the ids match, or as an unreadable file otherwise. A leftover is never
/// deleted, verified or not: it may be the only durable copy of its version.
/// A leftover whose target does not end in [extension] is not touched;
/// [PageStore.scan] lists it (pass `extension: ''` to sweep any file, as for
/// an attachments folder). [only], when given, is asked for each leftover's
/// target file name and must say yes for it to be touched. Returns the paths now
/// holding the recovered files. A leftover that can't be moved now is left for
/// the next call.
///
/// Don't run it while a [replaceIfUnchanged] on the same folder is in flight;
/// it would take that call's aside file.
///
/// One coordinated call (a write on the folder, a move of each leftover it
/// will consume) when a leftover is listed. A [StorageBusy] is caught here:
/// nothing is consumed and it returns normally.
Future<List<String>> sweepAsideFiles(
  Directory directory, {
  String extension = '.canvas',
  bool Function(String targetName)? only,
  CoordinationCheck? expect,
  bool Function()? stillAllowed,
}) async {
  final out = <String>[];
  // The caller decided to sweep, and how (coordinated or not), with [expect];
  // the sweep asks it, and [stillAllowed], again after each await and
  // immediately before each OS call (t2c). A no is not an error: the leftover
  // stays under its name and the next scan sweeps it under the coordination
  // that holds then.
  bool allowed() => (expect?.holds() ?? true) && (stillAllowed?.call() ?? true);
  if (!await directory.exists()) return out;
  await debugSweepExists?.call();
  if (!allowed()) return out;
  // Nothing registered, or the folder is under no registered root: one
  // listing and one pass, as before the hook existed.
  if (!underCoordination([directory.path])) {
    await _sweepNamed(directory, extension, null, only, out, () {}, allowed);
    return out;
  }
  // Listed first (metadata only); the coordinated call is made only if a
  // leftover will be consumed.
  final named = await _listLeftovers(directory, extension, only);
  if (named.isEmpty || !allowed()) return out;
  var started = false;
  try {
    await coordinated(
      CoordinatedWrite([
        CoordinationIntent(directory.path, CoordinationKind.write),
        for (final f in named) CoordinationIntent(f.path, CoordinationKind.move),
      ]),
      () => _sweepNamed(
        directory,
        extension,
        {for (final f in named) f.path},
        null,
        out,
        () => started = true,
        allowed,
      ),
      expect: expect,
    );
  } on StorageBusy {
    // Refused before the body started: nothing was consumed. After it
    // started, [out] holds what was consumed so far. Either way the leftover
    // is listed by the scan like any file it couldn't handle.
    if (!started) out.clear();
  } on FileSystemException {
    // The coordinator failed after the body started (it is no longer a
    // StorageBusy): keep what was consumed; a scan must not throw for it.
    if (!started) rethrow;
  }
  return out;
}

/// The leftovers of [directory] a sweep would consume now.
Future<List<File>> _listLeftovers(
  Directory directory,
  String extension,
  bool Function(String targetName)? only,
) async {
  final out = <File>[];
  await for (final f in directory.list(followLinks: false)) {
    if (f is! File) continue;
    final t = _leftoverTarget(f.path, extension);
    if (t == null) continue;
    if (only != null && !only(t.name)) continue;
    out.add(f);
  }
  return out;
}

/// The name a leftover goes back to, and whether it was verified; null when
/// [path] is not a leftover or is not a page file ([PageStore.scan] lists it).
({String name, bool verified})? _leftoverTarget(String path, String extension) {
  if (!path.endsWith(asideSuffix) && !path.endsWith(verifiedSuffix)) return null;
  final name = path.split(RegExp(r'[\\/]')).last;
  final verified = name.endsWith(verifiedSuffix);
  final body = name.substring(
    0,
    name.length - (verified ? verifiedSuffix : asideSuffix).length,
  );
  final dot = body.lastIndexOf('.');
  if (dot <= 0) return null;
  final targetName = body.substring(0, dot);
  if (!targetName.endsWith(extension)) return null;
  return (name: targetName, verified: verified);
}

/// The sweep's body. Inside a coordinated call it lists again and handles only
/// the leftovers [named] in the call's intents (one that appeared since waits
/// for the next sweep); with [named] null it handles every leftover [only]
/// accepts. Results go to [out], so a stop part way keeps what was consumed.
Future<void> _sweepNamed(
  Directory directory,
  String extension,
  Set<String>? named,
  bool Function(String targetName)? only,
  List<String> out,
  void Function() onStart,
  bool Function() allowed,
) async {
  onStart();
  final sep = Platform.pathSeparator;
  final leftovers = <File>[];
  await for (final f in directory.list(followLinks: false)) {
    if (f is File && (named == null || named.contains(f.path))) leftovers.add(f);
  }
  for (final f in leftovers) {
    // Asked again for each leftover and right before each OS call: a root
    // released or a folder closed meanwhile stops the sweep, what it left
    // stays under its name.
    if (!allowed()) return;
    final t = _leftoverTarget(f.path, extension);
    if (t == null) continue;
    if (named == null && only != null && !only(t.name)) continue;
    final targetName = t.name;
    final verified = t.verified;
    final dir = f.parent.path;
    try {
      if (await _publishKept(f, '$dir$sep$targetName', _refuseUnless(allowed))) {
        out.add('$dir$sep$targetName');
        continue;
      }
      // A newer file is at the target. Even a verified leftover is kept: it may
      // be the only durable copy of the version it holds (0128).
      final kept = await _keepAsConflictCopy(
        f,
        '$dir$sep$targetName',
        verified ? 'conflict' : 'recovered',
        allowed: allowed,
      );
      if (kept != null) out.add(kept);
    } on PublishRefused {
      return; // the coordination changed: the rest stay under their names
    } on StorageBusy {
      return; // stop; what was consumed so far is in [out]
    } on FileSystemException {
      // Locked for now; the next scan tries again. It stays under its name.
    }
  }
}

/// Whether [f] holds exactly [bytes] or has the content [identity] (give one).
/// The length is cheap to compare before hashing.
Future<bool> _matches(File f, List<int>? bytes, ContentIdentity? identity) async {
  if (bytes != null) {
    final r = await readStored(f.path);
    if (r is StoredFailed) throw r.error;
    if (r is StoredMissing) throw _gone(f.path);
    return r is StoredBytes && _same(r.bytes, bytes);
  }
  if (await f.length() != identity!.length) return false;
  switch (await openStoredRead(f.path)) {
    case StoredOpened(:final value):
      return await contentHashOfStream(value) == identity.sha256;
    case StoredRefused(result: StoredFailed(:final error)):
      throw error;
    case StoredRefused(result: StoredMissing()):
      throw _gone(f.path);
    case StoredRefused():
      return false;
  }
}

/// The final full-content read of [dropVerified], synchronous and through the
/// stored-read funnel. Missing, not downloaded, unreadable-for-good and
/// different content are all "no" (the file is kept); only a [StoredFailed]
/// whose error is neither "not found" nor dataless is rethrown, so the drop
/// tries again before keeping.
bool _matchesSync(File f, List<int>? bytes, ContentIdentity? identity) {
  if (bytes != null) {
    final r = readStoredSync(f.path);
    if (r is StoredFailed && !isNotFoundError(r.error) && !isDataless(f.path)) {
      throw r.error;
    }
    return r is StoredBytes && _same(r.bytes, bytes);
  }
  try {
    return ContentIdentity.ofFileSync(f.path) == identity;
  } on StorageBusy {
    return false;
  } on FileSystemException catch (e) {
    if (isNotFoundError(e) || isDataless(f.path)) return false;
    rethrow;
  }
}

FileSystemException _gone(String path) =>
    PathNotFoundException(path, const OSError('No such file or directory', 2));

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Runs [op], retrying a few times with short delays when it throws a
/// [FileSystemException] (another process may have the file open for a moment).
/// A false result is final.
/// A sharing violation ([isSharingViolation]: the fresh temporary file is held
/// by a scanner, say) gets five tries in all, waiting 50, 100, 200 and 400 ms.
/// So does a failure whose code was lost ([_codeLost]).
Future<bool> _retry(Future<bool> Function() op) async {
  // Counted apart: a sharing violation never uses up the other errors' tries.
  var sharingTries = 0, otherTries = 0;
  while (true) {
    try {
      return await op();
    } on PublishRefused {
      rethrow; // a refusal is final: asked again it would say no again
    } on FileSystemException catch (e) {
      if (_sharing(e) || _codeLost(e)) {
        if (!await _waitForTry(++sharingTries, _publishDelays)) rethrow;
        continue;
      }
      if (++otherTries >= 4) rethrow;
      await Future<void>.delayed(Duration(milliseconds: 25 * otherTries));
    }
  }
}

/// Throws [StorageBusy] (`dataless`) when the file at [path] is not downloaded,
/// is a stub with no file, or has a stub beside it (a second, undownloaded
/// version: nothing may be moved aside, because the stub would then refuse the
/// publish): nothing has been read or moved.
void _requireDownloaded(String path) {
  if (isDataless(path) || hasStub(path)) {
    throw StorageBusy(StorageBusyReason.dataless, [path]);
  }
}

/// The set-aside [aside] of [target] is not downloaded: it is put back, then
/// the call is busy. Returns null when [aside] is downloaded. When it could not
/// be put back where it was, nothing is thrown: the path it is kept at is
/// returned, and the caller reports that (a busy answer would claim nothing
/// was moved).
Future<({String? kept})?> _putBackIfDataless(
  File aside,
  String target,
  void Function()? hook,
) async {
  if (!isDataless(aside.path)) return null;
  final kept = await _putBack(aside, target, hook);
  if (kept == null) throw StorageBusy(StorageBusyReason.dataless, [target]);
  return (kept: kept);
}

/// Puts [aside] back at [target] without replacing anything.
Future<ReplaceResult> _restore(
  File aside,
  String target,
  void Function()? hook,
  ReplaceOutcome same,
) async {
  final bool ok;
  try {
    ok = await _retry(
      () => _publishKept(aside, target, hook),
    );
  } on FileSystemException catch (e) {
    throw FileSystemException(
      'Could not put the original back; it is kept as ${aside.path} '
      'and the next scan restores it: ${e.message}',
      target,
    );
  }
  if (ok) return ReplaceResult(same);
  return ReplaceResult(ReplaceOutcome.changedKept, aside.path);
}

/// Best-effort restore on an error path; the caller rethrows its own error. If
/// it fails the aside file stays, and the next scan puts it back.
/// Returns the path the file is kept at when it could not be put back at
/// [target], else null.
Future<String?> _putBack(File aside, String target, void Function()? hook) async {
  try {
    return (await _restore(aside, target, hook, ReplaceOutcome.changed)).keptPath;
  } catch (_) {
    return aside.path;
  }
}

/// A replace whose OS publish was definitely refused at every try
/// ([definitelyRefused]) with nothing at the target, and whose original was put
/// back there: the new file was never there. Any other failure of a replace, one
/// that left the original under its set-aside name included, does not say whether
/// the new file is or was at the target.
class PublishNotInstalled extends FileSystemException {
  const PublishNotInstalled(super.message, super.path, super.osError);
}

/// A [FileSystemException] from a delete that kept files it could not put back
/// where they were: [keptPaths] say where each one is (a conflict copy or the
/// file under its set-aside name).
class KeptFileSystemException extends FileSystemException {
  const KeptFileSystemException(super.message, super.path, this.keptPaths);

  final List<String> keptPaths;
}

/// What [deleteFileIfUnchanged] did.
enum DeleteOutcome {
  /// The target held exactly the expected bytes and is gone.
  deleted,

  /// There was no file at the target.
  absent,

  /// The target did not hold the expected bytes. It was not deleted (or was
  /// put back, byte for byte).
  changed,

  /// As [changed], but while the file was set aside something new appeared at
  /// the target. The new file is untouched, and the file that was set aside is
  /// kept at [DeleteResult.keptPath] under an [asideSuffix] name, which the
  /// next [PageStore.scan] turns into a page or a conflict copy.
  changedKept,
}

class DeleteResult {
  const DeleteResult(this.outcome, [this.keptPath, this.alsoKept = const []]);

  final DeleteOutcome outcome;
  final String? keptPath;

  /// Further files kept when more than one was (the first is [keptPath]).
  final List<String> alsoKept;

  bool get deleted => outcome == DeleteOutcome.deleted;

  @override
  String toString() => 'DeleteResult($outcome, $keptPath)';
}

/// A file's content identity: its length and the SHA-256 of its bytes (the same
/// hash as [contentHash], which names attachments). For deleting a file that
/// is too big to hold in memory, or whose bytes the caller no longer has.
class ContentIdentity {
  const ContentIdentity(this.length, this.sha256);

  /// The identity of [bytes].
  factory ContentIdentity.ofBytes(List<int> bytes) =>
      ContentIdentity(bytes.length, contentHash(bytes));

  /// The identity of the file at [path], read as a stream.
  static Future<ContentIdentity> ofFile(String path) async {
    _requireDownloaded(path);
    final f = File(path);
    switch (await openStoredRead(path)) {
      case StoredOpened(:final value):
        // The stream is listened to first, so its handle is closed whatever the
        // length does.
        final hash = contentHashOfStream(value);
        final int length;
        try {
          length = await f.length();
        } on Object {
          await hash.then<void>((_) {}, onError: (Object _) {});
          rethrow;
        }
        return ContentIdentity(length, await hash);
      case StoredRefused(result: StoredFailed(:final error)):
        throw error;
      case StoredRefused(result: StoredMissing()):
        throw _gone(path);
      case StoredRefused():
        throw StorageBusy(StorageBusyReason.dataless, [path]);
    }
  }

  /// The synchronous form of [ofFile], read in chunks, so a check that must not
  /// await between its read and what follows can use it (a `stillRedundant`
  /// callback). Throws a [FileSystemException] if the file can't be read.
  static ContentIdentity ofFileSync(String path) {
    _requireDownloaded(path);
    final sink = _DigestSink();
    final input = crypto.sha256.startChunkedConversion(sink);
    final file = switch (openStoredFileSync(path)) {
      StoredOpened(:final value) => value,
      StoredRefused(result: StoredFailed(:final error)) => throw error,
      StoredRefused(result: StoredMissing()) => throw _gone(path),
      StoredRefused() => throw StorageBusy(StorageBusyReason.dataless, [path]),
    };
    var length = 0;
    try {
      final buffer = Uint8List(64 * 1024);
      while (true) {
        final n = file.readIntoSync(buffer);
        if (n <= 0) break;
        length += n;
        input.add(Uint8List.sublistView(buffer, 0, n));
      }
    } finally {
      file.closeSync();
    }
    input.close();
    return ContentIdentity(length, sink.value.toString());
  }

  final int length;

  /// Lowercase hex.
  final String sha256;

  @override
  bool operator ==(Object other) =>
      other is ContentIdentity && other.length == length && other.sha256 == sha256;

  @override
  int get hashCode => Object.hash(length, sha256);

  @override
  String toString() => 'ContentIdentity($length, $sha256)';
}

/// Deletes the file at [target] only if it holds exactly [expected] at the
/// moment of deleting; see [deleteFileIfMatches], which this calls.
Future<DeleteResult> deleteFileIfUnchanged(
  String target,
  List<int> expected, {
  void Function()? beforeMoveAside,
  void Function()? afterRead,
  Future<void> Function()? beforeDelete,
  void Function()? beforeRestore,
  Future<void> Function(String path)? beforeAsideDelete,
  Future<void> Function(String path)? beforeFinalCheck,
  Future<void> Function(String path)? afterFinalRead,
  CoordinationCheck? expect,
}) => deleteFileIfMatches(
  target,
  bytes: expected,
  beforeMoveAside: beforeMoveAside,
  afterRead: afterRead,
  beforeDelete: beforeDelete,
  beforeRestore: beforeRestore,
  beforeAsideDelete: beforeAsideDelete,
  beforeFinalCheck: beforeFinalCheck,
  afterFinalRead: afterFinalRead,
  expect: expect,
);

/// Of [kept], the files one run of tries kept beside its target, leaves one per
/// distinct content: a later one equal to an earlier one is deleted while the
/// earlier one still holds the same, and its path leaves the list. A file that
/// can't be read or deleted now stays, and stays listed.
Future<void> dropEqualKept(List<String> kept, {CoordinationCheck? expect}) async {
  final first = <ContentIdentity, String>{};
  for (final path in List.of(kept)) {
    try {
      final identity = await ContentIdentity.ofFile(path);
      final held = first.putIfAbsent(identity, () => path);
      if (held == path) continue;
      final r = await deleteFileIfMatches(
        path,
        identity: identity,
        stillRedundant: () {
          try {
            return ContentIdentity.ofFileSync(held) == identity;
          } on Object {
            return false;
          }
        },
        expect: expect,
      );
      if (r.outcome == DeleteOutcome.changed) continue;
      kept.remove(path);
      if (r.keptPath != null) kept.add(r.keptPath!);
      kept.addAll(r.alsoKept);
    } on FileSystemException {
      // Kept.
    }
  }
}

/// Deletes the file at [target] (any file: a page or an attachment) only if it
/// holds exactly [bytes], or has the content [identity], at the moment of
/// deleting; give exactly one. The file is first moved aside to a unique name
/// (which captures exactly the file being deleted) and compared; only a file
/// that matches is deleted. One that differs is put back with
/// [publishExclusive], never over anything; if a file appeared at [target] in
/// the meantime, the set-aside file stays under its [asideSuffix] name
/// ([DeleteResult.keptPath]). Limits and error behaviour are those of
/// [replaceIfUnchanged]: the target is briefly absent, and a
/// [FileSystemException] means "retry later" with the original kept (see
/// there). If the set-aside file can't be put back after an error, the thrown
/// [FileSystemException] names the path it is kept at; a file that isn't a page
/// is brought back only when the caller sweeps its folder with
/// [sweepAsideFiles] and `extension: ''`: [PageStore.scan] sweeps `.canvas`
/// files only and does not look inside assets folders, so whoever deletes
/// attachments must sweep them (the app does not do so yet).
///
/// Crash window: the file is only set aside, not yet deleted, between the
/// move-aside and the final delete. A crash there leaves it under its
/// [asideSuffix] name; the next [sweepAsideFiles] of the folder (run by [PageStore.scan] for
/// pages; the caller's job for other files) puts it back, so the page reappears (a duplicate of what the caller meant
/// to delete). Nothing is lost.
///
/// [stillRedundant], when given, runs synchronously just before the set-aside
/// file is deleted (after [beforeDelete]); when it returns false the file is put
/// back and the result is [DeleteOutcome.changed], as for a file that differs.
/// It lets a caller delete a copy only while something else still holds the
/// same data.
///
/// The final delete is re-checked as in [replaceIfUnchanged]: the verified file
/// is renamed to a fresh name, compared again, and [stillRedundant] is called
/// once more right before the unlink with nothing awaited in between; a copy
/// that fails either is put back like a file that differs (never over anything;
/// if the target is occupied, as a `-recovered-` conflict copy, result
/// [DeleteOutcome.changedKept]). A file someone took from the set-aside name
/// meanwhile reports [DeleteOutcome.absent] (or [DeleteOutcome.changed] if the
/// target is occupied again).
///
/// Test seams: [beforeMoveAside], [afterRead] (the target is absent), the
/// asynchronous [beforeDelete] (the verified file is still set aside),
/// [beforeRestore], and [beforeAsideDelete], [beforeFinalCheck] and
/// [afterFinalRead], as in [replaceIfUnchanged].
///
/// [readInTurns] is that of [replaceIfUnchanged]: for a file that may be very
/// large and is neither a page, a binder file nor a recovery file.
///
/// It is one coordinated call: a write on the target's folder and a delete of
/// the target. A [StorageBusy] means nothing was written.
Future<DeleteResult> deleteFileIfMatches(
  String target, {
  List<int>? bytes,
  ContentIdentity? identity,
  void Function()? beforeMoveAside,
  void Function()? afterRead,
  Future<void> Function()? beforeDelete,
  void Function()? beforeRestore,
  bool Function()? stillRedundant,
  Future<void> Function(String path)? beforeAsideDelete,
  Future<void> Function(String path)? beforeFinalCheck,
  Future<void> Function(String path)? afterFinalRead,
  CoordinationCheck? expect,
  bool readInTurns = false,
}) async {
  if ((bytes == null) == (identity == null)) {
    throw ArgumentError('give exactly one of bytes and identity');
  }
  if (readInTurns && identity == null) throw ArgumentError('readInTurns needs an identity');
  return coordinated(
    CoordinatedWrite([
      CoordinationIntent(folderOf(target), CoordinationKind.write),
      CoordinationIntent(target, CoordinationKind.delete),
    ]),
    () => _deleteFileIfMatches(
      target,
      bytes,
      identity,
      beforeMoveAside,
      afterRead,
      beforeDelete,
      beforeRestore,
      stillRedundant,
      beforeAsideDelete,
      beforeFinalCheck,
      afterFinalRead,
      expect,
      readInTurns,
    ),
    expect: expect,
  );
}

Future<DeleteResult> _deleteFileIfMatches(
  String target,
  List<int>? bytes,
  ContentIdentity? identity,
  void Function()? beforeMoveAside,
  void Function()? afterRead,
  Future<void> Function()? beforeDelete,
  void Function()? beforeRestore,
  bool Function()? stillRedundant,
  Future<void> Function(String path)? beforeAsideDelete,
  Future<void> Function(String path)? beforeFinalCheck,
  Future<void> Function(String path)? afterFinalRead,
  CoordinationCheck? expect,
  bool readInTurns,
) async {
  // R-10, as in the replace.
  beforeRestore = _hookAndCheck(beforeRestore, expect);
  final holds = expect?.holds;
  final aside = File(_asideName(target));
  // As in the replace: tried again from the compare while the file is held,
  // with the downloaded check on every try.
  for (var attempt = 1;; attempt++) {
    _requireDownloaded(target);
    _requireHolds(expect, target);
    try {
      debugBeforeCompare?.call(target);
      if (!await _matches(File(target), bytes, identity)) {
        return const DeleteResult(DeleteOutcome.changed);
      }
    } on FileSystemException catch (e) {
      if (FileSystemEntity.typeSync(target, followLinks: false) ==
          FileSystemEntityType.notFound) {
        _requireDownloaded(target);
        return const DeleteResult(DeleteOutcome.absent);
      }
      if (await _waitToRetry(e, attempt, _asideDelays)) continue;
      rethrow;
    }
    try {
      beforeMoveAside?.call();
      _requireHolds(expect, target);
      await File(target).rename(aside.path);
      break;
    } on FileSystemException catch (e) {
      if (isNotFoundError(e)) {
        _requireDownloaded(target);
        return const DeleteResult(DeleteOutcome.absent);
      }
      if (await _waitToRetry(e, attempt, _asideDelays)) continue;
      rethrow;
    }
  }
  final stuck = await _putBackIfDataless(aside, target, beforeRestore);
  if (stuck != null) return DeleteResult(DeleteOutcome.changedKept, stuck.kept);
  final bool equal;
  try {
    equal = await _matches(aside, bytes, identity);
    afterRead?.call();
  } catch (e) {
    await _putBackOrThrow(aside, target, beforeRestore, e);
    rethrow;
  }
  if (!equal) {
    final r = await _restore(aside, target, beforeRestore, ReplaceOutcome.changed);
    return r.keptPath == null
        ? const DeleteResult(DeleteOutcome.changed)
        : DeleteResult(DeleteOutcome.changedKept, r.keptPath);
  }
  try {
    if (beforeDelete != null) await beforeDelete();
    if (stillRedundant != null && !stillRedundant()) {
      final r = await _restore(aside, target, beforeRestore, ReplaceOutcome.changed);
      return r.keptPath == null
          ? const DeleteResult(DeleteOutcome.changed)
          : DeleteResult(DeleteOutcome.changedKept, r.keptPath);
    }
  } catch (e) {
    await _putBackOrThrow(aside, target, beforeRestore, e);
    rethrow;
  }
  final drop = await _dropAside(
    aside,
    target,
    bytes: bytes,
    identity: identity,
    stillRedundant: stillRedundant,
    stillAllowed: holds,
    beforeAsideDelete: beforeAsideDelete,
    beforeFinalCheck: beforeFinalCheck,
    afterFinalRead: afterFinalRead,
    readInTurns: readInTurns,
  );
  if (drop.kind == DropKind.failed) {
    // A file that arrived at the old name is newer data: it goes back first.
    final lateKept = drop.late == null
        ? null
        : (await _keepForDelete(File(drop.late!), target, beforeRestore, allowed: holds)).kept;
    final stuck = await _putBack(drop.file!, target, beforeRestore);
    final paths = [?stuck, ?lateKept];
    if (paths.isEmpty) throw drop.error!;
    throw KeptFileSystemException(
      'Could not put the original back; it is kept as ${paths.join(', ')} (${drop.error})',
      target,
      paths,
    );
  }
  var restored = false;
  final kept = <String>[];
  if (drop.kind == DropKind.keep) {
    final k = await _keepForDelete(drop.file!, target, beforeRestore, allowed: holds);
    restored = k.restored;
    if (k.kept != null) kept.add(k.kept!);
  }
  if (drop.late != null) {
    final k = await _keepForDelete(File(drop.late!), target, beforeRestore, allowed: holds);
    restored = restored || k.restored;
    if (k.kept != null) kept.add(k.kept!);
  }
  if (kept.isNotEmpty) {
    return DeleteResult(DeleteOutcome.changedKept, kept.first, kept.sublist(1));
  }
  if (restored) return const DeleteResult(DeleteOutcome.changed);
  if (drop.kind == DropKind.vanished) {
    // A stub at the name is a file that is there but not downloaded.
    return FileSystemEntity.typeSync(target, followLinks: false) ==
                FileSystemEntityType.notFound &&
            !hasStub(target)
        ? const DeleteResult(DeleteOutcome.absent)
        : const DeleteResult(DeleteOutcome.changed);
  }
  return const DeleteResult(DeleteOutcome.deleted);
}

/// Puts [file], which a delete found in doubt, back at [target] without
/// replacing anything; if the target is occupied (or the put-back fails) it is
/// kept as a `-recovered-` conflict copy, else under its own name.
Future<({bool restored, String? kept})> _keepForDelete(
  File file,
  String target,
  void Function()? hook, {
  bool Function()? allowed,
}) async {
  try {
    if (await _retry(() => _publishKept(file, target, hook))) {
      return (restored: true, kept: null);
    }
  } on FileSystemException {
    // Fall through to a conflict copy.
  }
  return (
    restored: false,
    kept: await _keepAsConflictCopy(file, target, 'recovered', allowed: allowed) ?? file.path,
  );
}

/// As [_putBack], but when the file could not be put back where it was (the
/// target is occupied, or the restore failed) throws a [FileSystemException]
/// naming the path it is kept at, so it is never lost silently.
Future<void> _putBackOrThrow(
  File aside,
  String target,
  void Function()? hook,
  Object cause,
) async {
  final kept = await _putBack(aside, target, hook);
  if (kept != null) {
    throw FileSystemException(
      'Could not put the original back; it is kept as $kept ($cause)',
      target,
    );
  }
}

class _DigestSink implements Sink<crypto.Digest> {
  late crypto.Digest value;

  @override
  void add(crypto.Digest data) => value = data;

  @override
  void close() {}
}
