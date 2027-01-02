// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import '../ai/ai_access.dart';
import '../format/flow/flow_proposals.dart';
import '../model/box_types.dart';
import '../storage/coordination.dart';
import '../storage/dataless.dart';
import '../storage/exclusive_publish.dart';
import '../storage/replace_if_unchanged.dart';
import '../storage/stored_read.dart';
import 'binder.dart';

/// The result of reading a folder's binder file.
sealed class BinderRead {
  const BinderRead();
}

final class BinderFound extends BinderRead {
  const BinderFound(this.binder);

  final Binder binder;
}

/// The folder has no binder file.
final class BinderMissing extends BinderRead {
  const BinderMissing();
}

/// The binder file couldn't be read. It is never overwritten.
final class BinderUnreadable extends BinderRead {
  const BinderUnreadable(this.reason);

  final String reason;
}

/// The [BinderRefused.reason] of [BinderRefusal.unconfirmed].
const String binderUnconfirmedText =
    'The change may have been saved, but the binder file changed meanwhile. Check the binder before trying again';

/// Why [BinderStore.update] wrote nothing, or can't say that it wrote.
enum BinderRefusal {
  /// The binder file is not there.
  gone,

  /// The file is damaged, from a newer app, or has no binder id.
  unreadable,

  /// The file belongs to another binder (a different `binderId`).
  otherBinder,

  /// The temporary file couldn't be written.
  cantWrite,

  /// The binder file is read-only.
  readOnly,

  /// Every try found the file changed again.
  keepsChanging,

  /// The file, or a binder-file aside of a replace in progress, is there but
  /// can't be read or replaced now.
  inUse,

  /// The caller's `stillAllowed` said no at the publish (the steward's code
  /// was withdrawn while the write waited). Not tried again.
  denied,

  /// The change was published by one of the tries, and the file doesn't hold
  /// it as published now, or can't be read: it may have been saved (another
  /// device may have it). Never told as "not saved"; the caller reads the file
  /// again.
  unconfirmed,
}

// Thrown by [BinderStore.update]'s move-aside check when the caller's
// `stillAllowed` says no before the rename: nothing has moved.
final class _BinderMoveDenied implements Exception {
  const _BinderMoveDenied();
}

/// A temporary file [BinderStore.update] wrote beside the binder file. It is
/// removed only by [BinderStore.removeTemps], or by the user.
final class BinderTemp {
  const BinderTemp(this.path, this.bytes, this.binderId);

  final String path;

  /// What the file holds.
  final List<int> bytes;

  /// The id of the binder whose file the change was made on.
  final String binderId;
}

/// What kind of change a [BinderDelta] is.
enum BinderDeltaKind {
  /// Title, description, owner or color.
  cover,

  /// AI access, a box type or attachment storage.
  setting,
}

/// The AI field a setting delta changes, for the rule that a stricter value
/// found on disk is kept ([BinderStore.update], step U3).
sealed class BinderField {
  const BinderField();
}

/// The binder's AI access: [request] is what the delta sets; [base] is the
/// screen value it was changed from.
final class BinderAiField extends BinderField {
  const BinderAiField({required this.base, required this.request});

  final AiAccess? base;
  final AiAccess? request;
}

/// One box type of the binder: [request] is what the delta sets; [base] is the
/// screen value it was changed from.
final class BinderBoxTypeField extends BinderField {
  const BinderBoxTypeField(this.typeId, {required this.base, required this.request});

  final String typeId;
  final bool? base;
  final bool? request;
}

/// A change to a binder, kept until it lands (or is refused or dropped). It is
/// reapplied to the file as it is on disk, never to a copy.
final class BinderDelta {
  BinderDelta({
    required this.binderId,
    required this.apply,
    required this.kind,
    this.field,
    List<BinderTemp>? temps,
    this.expect,
  }) : temps = temps ?? <BinderTemp>[];

  /// The coordination check the caller decided on (0189). When given,
  /// [BinderStore.update]'s replace and [BinderStore.removeTemps]'s deletes ask
  /// it, and a no is a [StorageBusy] with nothing written.
  final CoordinationCheck? expect;

  /// The id of the binder the change is for, or null while none is known (a
  /// delta recorded where no id was recorded). [BinderStore.update] needs one.
  String? binderId;

  /// Makes the change on a binder.
  final Binder Function(Binder onDisk) apply;
  final BinderDeltaKind kind;

  /// For an AI or box-type setting.
  final BinderField? field;

  /// The temporary files written for this delta so far.
  final List<BinderTemp> temps;

  /// The ids of tracker proposals this delta adds to the binder file. When
  /// the change is refused (or never lands), its temporary file holds records
  /// the file never had; [BinderStore.removeTemps] leaves these out of the
  /// check that the file holds the temp's records.
  final Set<String> filedProposalIds = <String>{};
}

// What one [BinderStore.update] did so far: the files kept, and the text a try
// published without being able to confirm it.
final class _UpdateRun {
  final List<String> kept = [];
  String? published;
  List<int>? from; // what [published] was put over
}

/// The result of [BinderStore.update].
sealed class BinderUpdate {
  const BinderUpdate(this.kept);

  /// Files an aside or conflict copy was kept at during this call.
  final List<String> kept;
}

/// The binder file holds [binder] now, as the text [written]. [wrote] is false
/// when the change made no difference and nothing was written.
final class BinderUpdated extends BinderUpdate {
  const BinderUpdated(this.binder, this.written, {required this.wrote, List<String> kept = const []})
    : super(kept);

  final Binder binder;
  final String written;
  final bool wrote;
}

/// Nothing was written, or, for [BinderRefusal.unconfirmed], the change may have
/// been. [reason] is a sentence for the user.
final class BinderRefused extends BinderUpdate {
  const BinderRefused(this.kind, this.reason, {List<String> kept = const []}) : super(kept);

  final BinderRefusal kind;
  final String reason;
}

/// The result of [BinderStore.create].
enum BinderCreated {
  /// The new binder file was published.
  created,

  /// The folder has a binder file; it was not touched.
  exists,
}

/// A file beside the binder file whose name starts with `noted-binder`: a
/// temporary file, an aside, a conflict or sync-client copy.
final class BinderCopy {
  const BinderCopy(this.path, this.bytes, this.binder, this.modified);

  final String path;

  /// What it holds, or null when it couldn't be read.
  final List<int>? bytes;

  /// It parsed as a binder of a format this build reads; null otherwise.
  final Binder? binder;

  final DateTime? modified;

  String get name => path.split(RegExp(r'[\\/]')).last;

  /// A temporary file written by a binder update (`<name>.<micros>-<n>.tmp`) or
  /// an older build's fixed `.tmp`.
  bool get isTemp => isBinderTempName(name);
}

/// What [BinderStore.sweepLeftovers] found.
final class BinderSweep {
  const BinderSweep({
    this.restored = const [],
    this.copies = const [],
    this.hasBinderAside = false,
  });

  /// Paths asides were restored to (see [sweepAsideFiles]).
  final List<String> restored;

  /// Every `noted-binder*` file except the binder file, never deleted.
  final List<BinderCopy> copies;

  /// A set-aside copy of the binder file (a replace in progress) is there.
  final bool hasBinderAside;
}

/// Whether [name] is the name of a binder temporary file: `noted-binder.json.`
/// then anything, ending in `.tmp` (the current names are
/// `noted-binder.json.<micros>-<n>.tmp`; older builds used the fixed
/// `noted-binder.json.tmp`).
bool isBinderTempName(String name) =>
    name.startsWith('$binderFileName.') && name.endsWith('.tmp');

final RegExp _binderAside = RegExp(
  '^${RegExp.escape(binderFileName)}\\.\\d+-[0-9a-f]+-[0-9a-f]+'
  '(${RegExp.escape(asideSuffix)}|${RegExp.escape(verifiedSuffix)})\$',
);

/// Whether [name] is exactly a set-aside copy of the binder file, as
/// [replaceIfUnchanged] names it: `noted-binder.json.<pid>-<hex>-<hex>` and
/// `.cas-old` or `.cas-verified`. Asides of a temporary file or of a conflict
/// copy are not.
bool isBinderFileAsideName(String name) => _binderAside.hasMatch(name);

/// The binder file of one folder.
///
/// Writes to an existing file are [update]s: the file is read, the change
/// reapplied to those bytes, and the file compared and replaced with
/// [replaceIfUnchanged]. Call them under the folder lock.
class BinderStore {
  BinderStore(
    this.directory, {
    this.retryDelay = const Duration(milliseconds: 100),
    this.tries = 5,
  });

  final Directory directory;

  /// The wait between two tries of [update] after an I/O error.
  final Duration retryDelay;

  /// How many times [update] reads the file and tries to replace it.
  final int tries;

  /// Test seams of the final re-check of [removeTemps]'s and the failed-write
  /// cleanup's deletes (see [deleteFileIfMatches]'s `beforeFinalCheck` and
  /// `afterFinalRead`).
  Future<void> Function(String path)? beforeFinalCheck;
  Future<void> Function(String path)? afterFinalRead;

  static int _tmpCounter = 0;

  File get file => File('${directory.path}${Platform.pathSeparator}$binderFileName');

  /// A new unique temporary file name beside the binder file, never reused.
  /// Public so tests can make the temporary write fail.
  File newTempFile() =>
      File('${file.path}.${DateTime.now().microsecondsSinceEpoch}-${_tmpCounter++}.tmp');

  /// Writes [bytes] to [temp], flushed. Public so tests can make the write
  /// fail, or stop part way.
  Future<void> writeTemp(File temp, List<int> bytes) => temp.writeAsBytes(bytes, flush: true);

  /// Reads the folder's binder file.
  Future<BinderRead> read() async {
    final f = file;
    try {
      // Not downloaded (or only its stub): present, never read, never missing.
      switch (await readStored(f.path)) {
        case StoredNotDownloaded():
          return const BinderUnreadable(stillDownloading);
        case StoredMissing():
          return const BinderMissing();
        case StoredFailed(:final error):
          return BinderUnreadable(error.message);
        case final StoredBytes b:
          return BinderFound(Binder.parse(b.text));
      }
    } on BinderFormatException catch (e) {
      return BinderUnreadable(e.message);
    } on FileSystemException catch (e) {
      return BinderUnreadable(e.message);
    }
  }

  /// Applies [d] to the binder file as it is on disk now, never to a copy the
  /// caller holds, and replaces the file only if it is unchanged since it was
  /// read. Up to [tries] tries; call it under the folder lock.
  ///
  /// Each try:
  /// - U2 reads the file strictly. A missing file is [BinderRefusal.inUse]
  ///   when a binder-file aside stands (a replace is in progress), else
  ///   [BinderRefusal.gone]; a damaged, newer or id-less one is
  ///   [BinderRefusal.unreadable]; another binder's is
  ///   [BinderRefusal.otherBinder]. Nothing is written then. An I/O error is
  ///   tried again after [retryDelay].
  /// - U3 reapplies the change to what was read. For an AI or box-type field,
  ///   a value on disk that is stricter than the delta's base is kept.
  ///   An equal result writes nothing.
  /// - U4 refuses a read-only file ([BinderRefusal.readOnly]), then writes a
  ///   temporary file (reusing one of [BinderDelta.temps] with the same bytes)
  ///   and adds it to [BinderDelta.temps].
  /// - U5 replaces the file with [replaceIfUnchanged]. A changed file is read
  ///   again; a replacement that appeared while the file was set aside is left
  ///   as it is and the set-aside copy kept (listed in `kept`).
  ///
  /// A change that was published is never applied again: if the file can't be
  /// confirmed to hold it, what is there may be newer. The file is read once
  /// more, and unless it holds the change as published the answer is
  /// [BinderRefusal.unconfirmed].
  ///
  /// Of the files kept with equal contents one stays ([dropEqualKept]).
  ///
  /// Temporary files are never deleted here; see [removeTemps].
  ///
  /// [stillAllowed], when given, is asked once, synchronously, right before the
  /// publish (see [replaceIfUnchanged]; it must not await or throw): when it
  /// says no, nothing is written and the result is [BinderRefusal.denied], with
  /// no further try. The temporary file written for the change stays (in
  /// [BinderDelta.temps]) until [removeTemps] runs for it. It is for a write made on someone's authority (a steward's)
  /// that may have been withdrawn while the write waited.
  ///
  /// When both [stillAllowed] and [BinderDelta.expect] are given, [stillAllowed]
  /// is also asked synchronously before every rename (after [beforeMoveAside]):
  /// a no is [BinderRefusal.denied] with the file not moved.
  ///
  /// [beforeMoveAside], [afterRead], [beforePublish] and [beforeRestore] are
  /// the seams of [replaceIfUnchanged], run on every try.
  Future<BinderUpdate> update(
    BinderDelta d, {
    bool Function()? stillAllowed,
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore,
  }) async {
    final id = d.binderId;
    if (id == null) throw ArgumentError('the delta has no binder id');
    final run = _UpdateRun();
    var r = await _update(
      d,
      id,
      run,
      stillAllowed: stillAllowed,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforePublish: beforePublish,
      beforeRestore: beforeRestore,
    );
    if (run.published != null && r is BinderRefused) r = await _lookAgain(run, d.expect);
    await dropEqualKept(run.kept, expect: d.expect);
    return r;
  }

  // The answer of a [run] that published its change and then ended in a refusal.
  Future<BinderUpdate> _lookAgain(_UpdateRun run, CoordinationCheck? expect) async {
    try {
      final r = await readStored(file.path);
      if (r is StoredBytes) {
        final text = utf8.decode(r.bytes);
        if (text == run.published) {
          await _dropReplaced(run, r.bytes, expect);
          return BinderUpdated(Binder.parse(text), text, wrote: true, kept: run.kept);
        }
      }
    } on Exception {
      // Not known.
    }
    return BinderRefused(BinderRefusal.unconfirmed, binderUnconfirmedText, kept: run.kept);
  }

  // The file holds what [run] published ([now]) after all: the kept copy of the
  // file it was put over goes, as it does when that is confirmed at once.
  Future<void> _dropReplaced(_UpdateRun run, List<int> now, CoordinationCheck? expect) async {
    final from = run.from;
    if (from == null) return;
    for (final path in List.of(run.kept)) {
      try {
        final r = await deleteFileIfMatches(path, bytes: from, stillRedundant: () => _holds(file.path, now), expect: expect);
        if (r.outcome == DeleteOutcome.changed) continue;
        run.kept.remove(path);
        run.kept.addAll([?r.keptPath, ...r.alsoKept]);
      } on FileSystemException {
        // Kept, and listed.
      }
    }
  }

  Future<BinderUpdate> _update(
    BinderDelta d,
    String id,
    _UpdateRun run, {
    required bool Function()? stillAllowed,
    required void Function()? beforeMoveAside,
    required void Function()? afterRead,
    required void Function()? beforePublish,
    required void Function()? beforeRestore,
  }) async {
    final kept = run.kept;
    BinderRefused last = BinderRefused(
      BinderRefusal.keepsChanging,
      'The binder file keeps changing',
      kept: kept,
    );
    BinderRefused inUse(FileSystemException e) => BinderRefused(
      BinderRefusal.inUse,
      'The binder file is in use by another program${_reasonOf(e)}',
      kept: kept,
    );
    for (var attempt = 1; attempt <= tries; attempt++) {
      // U2. Read.
      final f = file;
      final read = await readStored(f.path);
      final List<int> bytes;
      switch (read) {
        case StoredNotDownloaded():
          return BinderRefused(
            BinderRefusal.inUse,
            'The binder file is still downloading',
            kept: kept,
          );
        case StoredMissing():
          if (hasBinderAsideSync()) {
            return BinderRefused(
              BinderRefusal.inUse,
              'The binder file is being replaced',
              kept: kept,
            );
          }
          return hasStub(f.path)
              ? BinderRefused(BinderRefusal.inUse, 'The binder file is still downloading', kept: kept)
              : BinderRefused(BinderRefusal.gone, 'The binder file is missing', kept: kept);
        case StoredFailed(:final error):
          last = inUse(error);
          if (attempt < tries) await Future<void>.delayed(retryDelay);
          continue;
        case StoredBytes(bytes: final b):
          bytes = b;
      }
      final Binder parsed;
      final String text;
      try {
        text = utf8.decode(bytes);
        parsed = Binder.parse(text);
      } on BinderFormatException catch (e) {
        return BinderRefused(
          BinderRefusal.unreadable,
          "The binder file can't be read (${e.message})",
          kept: kept,
        );
      } on FormatException {
        return BinderRefused(
          BinderRefusal.unreadable,
          "The binder file can't be read (not valid UTF-8 text)",
          kept: kept,
        );
      }
      if (parsed.id != id) {
        return BinderRefused(
          BinderRefusal.otherBinder,
          'The binder file in this folder belongs to another binder',
          kept: kept,
        );
      }
      // U3. Reapply.
      final next = _reapply(d, parsed);
      final written = next.write();
      // A change that hands back the object it was given is no change, whatever the
      // file's own spelling (an indented file is not rewritten compactly for it).
      if (identical(next, parsed) || written == text) {
        return BinderUpdated(next, text, wrote: false, kept: kept);
      }
      // U4. Temporary file.
      if (!_isWritable(f.path)) {
        return BinderRefused(BinderRefusal.readOnly, 'The binder file is read-only', kept: kept);
      }
      final out = utf8.encode(written);
      File? tmp;
      for (final t in d.temps) {
        if (_same(t.bytes, out) && _holds(t.path, out)) {
          tmp = File(t.path);
          break;
        }
      }
      if (tmp == null) {
        final fresh = newTempFile();
        try {
          await writeTemp(fresh, out);
        } on FileSystemException catch (e) {
          await _afterFailedWrite(fresh, out, d, parsed.id, kept);
          return BinderRefused(
            BinderRefusal.cantWrite,
            "The binder file couldn't be written${_reasonOf(e)}",
            kept: kept,
          );
        }
        d.temps.add(BinderTemp(fresh.path, out, parsed.id));
        tmp = fresh;
      }
      // U5. Replace.
      final ReplaceResult r;
      var tried = false; // whether the publish was
      try {
        r = await replaceIfUnchanged(
          tmp,
          f.path,
          bytes,
          // With a coordination check and an authority both given, the authority
          // is asked again right before every rename, after the caller's seam.
          beforeMoveAside: d.expect != null && stillAllowed != null
              ? () {
                  beforeMoveAside?.call();
                  // A lapsed coordination is busy, not a refusal: the primitive's
                  // own check right after this callback says so.
                  if (d.expect!.holds() && !stillAllowed()) {
                    throw const _BinderMoveDenied();
                  }
                }
              : beforeMoveAside,
          afterRead: afterRead,
          beforePublish: () {
            beforePublish?.call();
            tried = true;
          },
          beforeRestore: beforeRestore,
          beforeFinalCheck: beforeFinalCheck,
          afterFinalRead: afterFinalRead,
          stillAllowed: stillAllowed,
          expect: d.expect,
        );
      } on _BinderMoveDenied {
        // Refused before the rename: the file was never moved, no retry.
        return BinderRefused(BinderRefusal.denied, 'This change is no longer allowed', kept: kept);
      } on StorageBusy {
        // The folder's coordination refused: nothing was written. Not "in use
        // by another program", and not tried again here (C2).
        return BinderRefused(BinderRefusal.inUse, 'The folder is busy; try again', kept: kept);
      } on FileSystemException catch (e) {
        // A failed publish may have put the file there, and another one is there
        // now: in doubt, as below.
        if (tried && e is! PublishNotInstalled && !_notFound(f.path) && !_holds(f.path, bytes)) {
          run.published = written;
          return last;
        }
        if (!_isWritable(f.path)) {
          return BinderRefused(BinderRefusal.readOnly, 'The binder file is read-only', kept: kept);
        }
        last = inUse(e);
        if (attempt < tries) await Future<void>.delayed(retryDelay);
        continue;
      }
      // A refusal by [stillAllowed] first: the file is as it was (or, when the
      // original couldn't be put back, kept), and it is not a change to retry.
      // Kept after a try that may have landed: in doubt, as below.
      if (r.refused && !(r.mayBeInstalled && r.keptPath != null)) {
        if (r.keptPath != null) kept.add(r.keptPath!);
        kept.addAll(r.alsoKept);
        return BinderRefused(BinderRefusal.denied, 'This change is no longer allowed', kept: kept);
      }
      switch (r.outcome) {
        case ReplaceOutcome.replaced:
          final path = tmp.path;
          d.temps.removeWhere((t) => t.path == path);
          if (r.keptPath != null) kept.add(r.keptPath!);
          kept.addAll(r.alsoKept);
          return BinderUpdated(next, written, wrote: true, kept: kept);
        case ReplaceOutcome.changed:
          if (attempt >= tries && _notFound(f.path)) {
            return hasStub(f.path)
                ? BinderRefused(BinderRefusal.inUse, 'The binder file is still downloading', kept: kept)
                : BinderRefused(BinderRefusal.gone, 'The binder file is missing', kept: kept);
          }
          last = BinderRefused(
            BinderRefusal.keepsChanging,
            'The binder file keeps changing',
            kept: kept,
          );
        case ReplaceOutcome.publishedUnconfirmed:
          // The temporary file became the binder file, whatever is there now:
          // no further try. [update] answers from what the file holds.
          run.published = written;
          run.from = bytes;
          final path = tmp.path;
          d.temps.removeWhere((t) => t.path == path);
          if (r.keptPath != null) kept.add(r.keptPath!);
          kept.addAll(r.alsoKept);
          return last;
        case ReplaceOutcome.changedKept || ReplaceOutcome.supersededKept:
          if (r.keptPath != null) kept.add(r.keptPath!);
          kept.addAll(r.alsoKept);
          if (r.mayBeInstalled) {
            // A try that failed may have put the change there: in doubt, as above.
            run.published = written;
            run.from = bytes;
            return last;
          }
          last = BinderRefused(
            BinderRefusal.keepsChanging,
            'The binder file keeps changing',
            kept: kept,
          );
      }
    }
    return last;
  }

  /// Removes the temporary files of [d] one by one, each only while the same
  /// binder's file is present and readable at the moment it is deleted
  /// (see [deleteFileIfMatches]'s `stillRedundant`). The id is [d]'s
  /// `binderId`, else what [currentId] says now, else the temp's own.
  /// Paths a delete kept a copy under (not at the temp's own path) are added to
  /// [kept].
  /// Returns the temps that stayed; removed ones leave [BinderDelta.temps].
  ///
  /// A temp that holds tracker proposal records ([appliedAt] and [now] as in
  /// [fileHoldsTrackerRecordsSync]) goes only while the binder file holds them
  /// too, except those [BinderDelta.filedProposalIds] names: the change that
  /// would have added them didn't land.
  Future<List<BinderTemp>> removeTemps(
    BinderDelta d, {
    String? Function()? currentId,
    List<String>? kept,
    Map<String, int> appliedAt = const {},
    int Function()? clock,
  }) async {
    final stayed = <BinderTemp>[];
    for (final t in List<BinderTemp>.of(d.temps)) {
      try {
        final r = await deleteFileIfMatches(
          t.path,
          bytes: t.bytes,
          stillRedundant: () {
            final id = d.binderId ?? currentId?.call() ?? t.binderId;
            return fileHoldsBinderSync(id) &&
                fileHoldsCopyRecordsSync(
                  id,
                  t.bytes,
                  appliedAt: appliedAt,
                  now: (clock ?? () => DateTime.now().millisecondsSinceEpoch)(),
                  except: d.filedProposalIds,
                );
          },
          beforeFinalCheck: beforeFinalCheck,
          afterFinalRead: afterFinalRead,
          expect: d.expect,
        );
        if (r.outcome == DeleteOutcome.deleted || r.outcome == DeleteOutcome.absent) {
          d.temps.remove(t);
        } else {
          stayed.add(t);
          // A copy the delete kept elsewhere (a newer file took its path) is
          // reported in [kept], when given.
          if (kept != null) {
            if (r.keptPath != null) kept.add(r.keptPath!);
            kept.addAll(r.alsoKept);
          }
        }
      } on FileSystemException {
        stayed.add(t);
      }
    }
    return stayed;
  }

  /// Whether the binder file is present, readable and has id [binderId],
  /// read synchronously.
  bool fileHoldsBinderSync(String binderId) {
    try {
      final r = readStoredSync(file.path);
      if (r is! StoredBytes) return false;
      return Binder.parse(utf8.decode(r.bytes)).id == binderId;
    } on Object {
      return false;
    }
  }

  /// Whether the binder file is present, readable, has id [binderId] and holds
  /// every record of [copy] (the elements of a copy's `trackerProposals`) at
  /// the same or a later state ([binderHoldsTrackerRecords]), read
  /// synchronously: the check a copy's deletion passes to `stillRedundant`. A
  /// file that is missing, unreadable, another binder's, or whose member is not
  /// an array holds nothing, and neither does a null [copy] (a copy whose
  /// member can't be read). A record the file lacks is held only as
  /// [binderHoldsTrackerRecords] says, from [appliedAt] and [now].
  bool fileHoldsTrackerRecordsSync(
    String binderId,
    List<TrackerProposalEntry>? copy, {
    Map<String, int> appliedAt = const {},
    required int now,
  }) {
    try {
      final r = readStoredSync(file.path);
      if (r is! StoredBytes) return false;
      final b = Binder.parse(utf8.decode(r.bytes));
      if (b.id != binderId) return false;
      return binderHoldsTrackerRecords(b.trackerProposalEntries, copy, appliedAt: appliedAt, now: now);
    } on Object {
      return false;
    }
  }

  /// [fileHoldsTrackerRecordsSync] for a copy given as its [copyBytes]: the
  /// records of its `trackerProposals`, less those with an id in [except]. A
  /// copy with none to hold needs nothing of the file (so the only readable
  /// copy of a binder can still be deleted by the user); bytes that are no
  /// binder have none. A copy whose member can't be read holds a record the
  /// file can't be shown to have: it is kept.
  bool fileHoldsCopyRecordsSync(
    String binderId,
    List<int> copyBytes, {
    Map<String, int> appliedAt = const {},
    required int now,
    Set<String> except = const {},
  }) {
    final List<TrackerProposalEntry>? entries;
    try {
      entries = Binder.parse(utf8.decode(copyBytes)).trackerProposalEntries;
    } on Object {
      return true;
    }
    if (entries == null) return false;
    final owed = [
      for (final e in entries)
        if (e.record == null || !except.contains(e.record!.id)) e,
    ];
    if (owed.isEmpty) return true;
    return fileHoldsTrackerRecordsSync(binderId, owed, appliedAt: appliedAt, now: now);
  }

  /// Whether a set-aside copy of the binder file stands in the folder.
  bool hasBinderAsideSync() {
    try {
      for (final e in directory.listSync(followLinks: false)) {
        if (e is File && isBinderFileAsideName(_name(e.path))) return true;
      }
    } on FileSystemException {
      // Treated as none.
    }
    return false;
  }

  /// Publishes a new binder file for [binder], never replacing: a folder that
  /// has one gives [BinderCreated.exists], and that file is left as it is.
  /// Throws [FileSystemException] if the folder or the drive can't take it (a
  /// volume without hard links can't publish safely). The temporary file this
  /// call wrote and didn't publish is deleted by its bytes.
  ///
  /// [beforePublish] is a test seam, run after the temporary file is written.
  /// [beforeOsCall] runs inside the publish's coordination, synchronously
  /// right before the OS call: a [FileSystemException] it throws publishes
  /// nothing, is rethrown as it is, and the temporary file is deleted by its
  /// bytes.
  /// [expect] is the caller's coordination check (t2c): a no is a [StorageBusy]
  /// with nothing published. Throws [PublicationUnconfirmed] when the file may
  /// have been published and another is there now.
  ///
  /// With [createFolder] false (host only) a missing folder is never made: it
  /// throws a [FileSystemException], so a folder that vanished is not re-made.
  ///
  /// [stillAllowed] (host only) runs synchronously immediately before the OS
  /// call that publishes (after [beforeOsCall]), with the temporary file this
  /// call wrote: false publishes nothing, deletes that temporary file by its
  /// bytes and throws a [FileSystemException] ("The folder changed").
  Future<BinderCreated> create(
    Binder binder, {
    void Function()? beforePublish,
    void Function()? beforeOsCall,
    CoordinationCheck? expect,
    bool createFolder = true,
    bool Function(File tmp)? stillAllowed,
  }) async {
    if (await file.exists() || isDataless(file.path)) return BinderCreated.exists;
    // One coordinated write on the folder that holds it (N4): a refusal is a
    // StorageBusy with nothing made, never a failure to fall back from.
    if (!await directory.exists()) {
      if (!createFolder) throw FileSystemException('The folder is missing', directory.path);
      await coordinated(
        CoordinatedWrite([CoordinationIntent(folderOf(directory.path), CoordinationKind.write)]),
        () async {
          await directory.create(recursive: true);
        },
        expect: expect,
      );
    }
    final tmp = newTempFile();
    final bytes = utf8.encode(binder.write());
    // The caller's own error from [beforeOsCall], told from the OS call's.
    Object? hookError;
    final hook = beforeOsCall;
    try {
      await writeTemp(tmp, bytes);
      beforePublish?.call();
      final bool published;
      // Set when [stillAllowed] refused: a platform's publisher may wrap what the hook throws.
      var refused = false;
      void lastCheck() {
        try {
          hook?.call();
        } on FileSystemException catch (e) {
          hookError = e;
          rethrow;
        }
        if (stillAllowed != null && !stillAllowed(tmp)) {
          refused = true;
          throw FileSystemException('The folder changed', directory.path);
        }
      }

      try {
        published = await publishNew(
          tmp,
          file.path,
          beforeOsCall: hook == null && stillAllowed == null ? null : lastCheck,
          expect: expect,
        );
      } on StorageBusy {
        // A refusal is not a drive that can't publish safely (C2).
        rethrow;
      } on FileSystemException catch (e) {
        if (identical(e, hookError)) rethrow;
        // Nothing was published: the temp goes by its bytes below.
        if (refused) throw FileSystemException('The folder changed', directory.path);
        throw FileSystemException(
          "This folder's drive can't create a binder safely",
          file.path,
          e.osError,
        );
      }
      if (!published) {
        // Our own temp, never published, and the binder's content is still in
        // memory: deleted by its bytes, without asking what the file holds.
        await _deleteQuiet(tmp, bytes);
        return BinderCreated.exists;
      }
      return BinderCreated.created;
    } on FileSystemException {
      await _deleteQuiet(tmp, bytes);
      rethrow;
    } on PublicationUnconfirmed {
      await _deleteQuiet(tmp, bytes);
      rethrow;
    }
  }

  /// Under the folder lock: with [restore], puts back every set-aside file
  /// whose target name starts with `noted-binder` (see [sweepAsideFiles]; one
  /// whose name is taken becomes a `-recovered-` or `-conflict-` copy). Then
  /// lists every `noted-binder*` file except the binder file. It never
  /// deletes anything.
  Future<BinderSweep> sweepLeftovers({required bool restore}) async {
    // Taken before the first await: the sweep keeps to the coordination that
    // held when this call decided to sweep (t2c).
    final check = captureCoordinationCheck([directory.path]);
    if (!await directory.exists()) return const BinderSweep();
    var restored = const <String>[];
    if (restore) {
      try {
        restored = await sweepAsideFiles(
          directory,
          extension: '',
          only: (name) => name.startsWith('noted-binder'),
          expect: check,
        );
      } on FileSystemException {
        // Left for the next call.
      }
    }
    final copies = <BinderCopy>[];
    var aside = false;
    try {
      await for (final listed in directory.list(followLinks: false)) {
        if (listed is! File) continue;
        // A stub is listed as the file it stands for, not downloaded.
        var e = listed;
        var stubbed = false;
        final target = stubTargetName(_name(e.path));
        if (target != null) {
          e = File('${directory.path}${Platform.pathSeparator}$target');
          if (e.existsSync()) continue;
          stubbed = true;
        }
        final name = _name(e.path);
        if (!name.startsWith('noted-binder') || name == binderFileName) continue;
        if (isBinderFileAsideName(name)) aside = true;
        List<int>? bytes;
        Binder? binder;
        DateTime? modified;
        try {
          if (!stubbed) {
            final r = await readStored(e.path);
            if (r is StoredBytes) {
              modified = e.lastModifiedSync();
              bytes = r.bytes;
              binder = Binder.parse(utf8.decode(bytes));
            }
          }
        } on Object {
          // Unreadable or not a binder.
        }
        copies.add(BinderCopy(e.path, bytes, binder, modified));
      }
    } on FileSystemException {
      // A folder that can't be listed has nothing to show.
    }
    copies.sort((a, b) => a.path.compareTo(b.path));
    return BinderSweep(restored: restored, copies: copies, hasBinderAside: aside);
  }

  Binder _reapply(BinderDelta d, Binder parsed) {
    switch (d.field) {
      case BinderAiField(:final base, :final request):
        final read = parsed.aiAccess;
        if (_aiRank(read) > _aiRank(base)) {
          return parsed.withAiAccess(_aiRank(read) >= _aiRank(request) ? read : request);
        }
      case BinderBoxTypeField(:final typeId, :final base, :final request):
        final read = parsed.boxTypeChoice(typeId);
        if (_boxRank(read) > _boxRank(base)) {
          return parsed.withBoxType(typeId, _boxRank(read) >= _boxRank(request) ? read : request);
        }
      case null:
        break;
    }
    return d.apply(parsed);
  }

  // Open < Privileged < Guarded, with null as Guarded.
  static int _aiRank(AiAccess? v) => (v ?? AiAccess.guarded).strictness;

  // `false` is stricter than `null` or `true`.
  static int _boxRank(bool? v) => v == false ? 1 : 0;

  // A write that threw: read the temp back. A complete one is a temp of the
  // delta; a part-written one is deleted by its own bytes (the binder file is
  // known to be this binder's); an unreadable one is kept and listed.
  Future<void> _afterFailedWrite(
    File temp,
    List<int> wanted,
    BinderDelta d,
    String binderId,
    List<String> kept,
  ) async {
    final List<int> back;
    try {
      final r = await readStored(temp.path);
      if (r is StoredMissing) return;
      if (r is! StoredBytes) {
        kept.add(temp.path);
        return;
      }
      back = r.bytes;
    } on FileSystemException {
      kept.add(temp.path);
      return;
    }
    if (_same(back, wanted)) {
      d.temps.add(BinderTemp(temp.path, wanted, binderId));
      return;
    }
    // Only our own part-written file is deleted: bytes that are a prefix of what
    // this write sent, or nothing. Anything else was put there by someone else
    // and is kept, listed with the other copies.
    if (back.length > wanted.length || !_same(back, wanted.sublist(0, back.length))) {
      kept.add(temp.path);
      return;
    }
    try {
      final r = await deleteFileIfMatches(
        temp.path,
        bytes: back,
        stillRedundant: () => fileHoldsBinderSync(binderId),
        beforeFinalCheck: beforeFinalCheck,
        afterFinalRead: afterFinalRead,
        expect: d.expect,
      );
      if (r.outcome != DeleteOutcome.deleted && r.outcome != DeleteOutcome.absent) {
        // The copy is at its own path, or (a newer file took the path) at the
        // path the delete kept it under.
        kept.add(r.keptPath ?? temp.path);
        kept.addAll(r.alsoKept);
      }
    } on FileSystemException {
      kept.add(temp.path);
    }
  }

  static Future<void> _deleteQuiet(File f, List<int> bytes) async {
    try {
      await deleteFileIfMatches(f.path, bytes: bytes);
    } on FileSystemException {
      // Listed by the sweep.
    }
  }

  static bool _holds(String path, List<int> bytes) {
    try {
      final r = readStoredSync(path);
      return r is StoredBytes && _same(r.bytes, bytes);
    } on FileSystemException {
      return false;
    }
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static String _name(String path) => path.split(RegExp(r'[\\/]')).last;

  static bool _notFound(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound;

  /// Whether the file has the owner write permission (on Windows, doesn't have
  /// the read-only attribute). A file that can't be examined counts as
  /// writable: the next step reports the real error.
  static bool _isWritable(String path) {
    try {
      final stat = FileStat.statSync(path);
      if (stat.type == FileSystemEntityType.notFound) return true;
      return stat.mode & 0x80 != 0;
    } on FileSystemException {
      return true;
    }
  }

  static String _reasonOf(FileSystemException e) {
    final m = e.osError?.message.trim() ?? '';
    return m.isEmpty ? '' : ' ($m)';
  }
}
