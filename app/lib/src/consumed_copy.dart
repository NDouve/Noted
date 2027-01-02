// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:noted_core/noted_core.dart';

import 'recovery_store.dart';

/// A conflict copy that a merge consumed and that is kept as recovery entry
/// [gen] until a read of its page file shows the merge holds (copy retire).
class ConsumedCopy {
  ConsumedCopy(this.gen, this.pageId, this.copyTime, this.since, this.page);

  String gen; // moves with the entry when a move re-keys it
  final String pageId;
  final NotedPage page; // the copy, as kept in the entry
  RawJson? get copyAi => page.meta.rawAiAccess; // its own `ai` field, as written
  final int copyTime; // the copy's time, for the conflicts a redo records
  DateTime since; // the merge or the last redo: due [copyRetireAfter] after
  int rounds = 0; // redos made
  bool parked = false; // sync kept putting an older file back: no timer
  bool unparked = false; // a change of the file took it out of parked once
  bool deleting = true; // the copy file is still to be deleted
  bool failed = false; // the last redo or read failed: retried at the backoff
  bool decideNow = false; // due at once: a delete of the page was let go, or confirmed
  // This app's own changes of the page since the merge: the ids of nodes it
  // deleted, and the AI access the user chose ([userAi], raw; null: none, the
  // page follows its parent). A redo leaves them as they are.
  final Set<String> touched = {};
  bool headerTouched = false;
  RawJson? userAi;
  // The issues the user settled since the merge (0120), by box id: recorded
  // versions they resolved away, and landed markers they dismissed. A redo
  // and "held" leave them out, as for [touched].
  final Map<String, Set<BoxConflict>> resolved = {};
  final Set<String> dismissed = {};
  // The version this app's own edits of a box of the copy end at, by box id
  // ([nextOwnEnd]). Memory only: after a restart a box edited more than once
  // counts as another version, and the merge is redone.
  final Map<String, BoxRecord> ownEnds = {};
  // The box each of [resolved] was settled on, as this app last had it: its own
  // restrictions must outlive a revert too. Not saved with the entry: unknown
  // after a restart, when the settled versions alone say what must hold.
  final Map<String, BoxRecord> settledOn = {};
  Timer? timer;
  // This process changed [touched] and the rest itself (a process without the
  // recovery lock then keeps them when it reads the entry again).
  bool changedHere = false;

  // What the entry's `consumed` key holds for this mark.
  RecoveryConsumed get record => RecoveryConsumed(
    copyTime: copyTime,
    deleted: touched,
    hasAiAccess: headerTouched,
    aiAccess: userAi?.text,
    resolved: {
      for (final e in resolved.entries) e.key: {for (final k in e.value) k.raw.text},
    },
    dismissed: dismissed,
  );

  // Takes the own changes of a `consumed` key (a raw value that doesn't read is
  // left out; the key's reader has checked them already).
  void takeOwn(RecoveryConsumed c) {
    touched
      ..clear()
      ..addAll(c.deleted);
    headerTouched = c.hasAiAccess;
    userAi = c.aiAccess == null ? null : RawJson.parse(c.aiAccess!);
    resolved.clear();
    settledOn.clear();
    for (final e in c.resolved.entries) {
      final set = <BoxConflict>{
        for (final text in e.value) ?BoxConflict.tryRead(RawJson.parse(text)),
      };
      if (set.isNotEmpty) resolved[e.key] = set;
    }
    dismissed
      ..clear()
      ..addAll(c.dismissed);
  }

  // The copy's node [n] as the re-check requires it of the page [disk], without
  // what the user settled since the merge (0120): the landed marker they dismissed
  // and the versions they resolved away, [n] itself perhaps
  // ([withoutSettledRecords]), unless [disk]'s box lacks what those revoke. Null
  // when nothing of it is still open.
  CanvasNode? settledOf(CanvasNode n, NotedPage disk, CodecRegistry codecs) {
    if (n is! BoxRecord) return n;
    final b = dismissed.contains(n.id) && n.landed != null ? n.withoutLanded() : n;
    final r = resolved[n.id];
    if (r == null) return b;
    final on = disk.node(n.id);
    return withoutSettledRecords(b, r, disk, codec: codecs.codecFor(on is BoxRecord ? on.typeId : n.typeId), kept: settledOn[n.id]);
  }
}

/// What a conflict copy that is not merged yet is waiting for (A1). The kind
/// is read from the exception's type where the failure is caught, never from
/// the words of a message.
enum PendingKind { transient, versionsPending, dataless, stillDownloading, duplicate, permanent }

/// Why a permanent item is permanent.
enum PendingCause { none, copyBad, dropsData, originalBad }

/// What makes the app look at a pending copy again.
enum RetryOn { originalChanged, folderCheck, copyChanged, duplicateResolved }

/// A conflict copy (or an open page's own-file merge) that is not merged, with
/// the durable content it owns (the copy file) and what retries it.
class PendingReconcile {
  PendingReconcile({
    required this.kind,
    required this.cause,
    required this.reason,
    required this.ownedCopy,
    required this.triggers,
    this.originalPath,
    this.lastError = '',
    this.attemptSeq = 0,
    this.failedSeq = 0,
    this.originalStamp,
    this.attempts = 1,
    this.retries = 1,
    this.copyHash = 0,
    this.own = false,
    this.waitsForOriginalDownload = false,
    this.pageId,
  });

  final PendingKind kind;
  final PendingCause cause;

  /// The text of the row (display only).
  final String reason;

  /// The copy file, whose bytes hold the content that is not merged yet.
  final String ownedCopy;
  final Set<RetryOn> triggers;
  final String? originalPath;

  /// The runtime type of the exception of the last attempt.
  final String lastError;

  /// The value of the merge-attempt counter when the last attempt began.
  final int attemptSeq;

  /// The value of the counter when this failure was recorded: a harness writer's
  /// write noted with a value below it was made before the failure (it may be its
  /// cause, not a reason to expect a later retry to differ).
  final int failedSeq;

  /// The original's size and time when the last attempt failed.
  final String? originalStamp;

  /// Failed attempts since the copy's or the original's bytes last changed.
  final int attempts;

  /// Every failed attempt of this copy, never reset.
  final int retries;
  final int copyHash;

  /// The open page's own file is this copy: kept as the page's file, not listed.
  final bool own;

  /// The copy waits for its original to be downloaded (selected at the folder
  /// check only once it is).
  final bool waitsForOriginalDownload;

  /// The page whose conflict copy this is, when its original is the page's file
  /// and the copy is not merged into it yet (a sibling listed when a page was
  /// given back to its original). A failed retry keeps it.
  final String? pageId;

  /// This item as the next attempt after [prev] (the same copy): [retries]
  /// keeps counting; [attempts] starts again when the copy's or the original's
  /// bytes are not those of the last attempt.
  PendingReconcile after(PendingReconcile? prev, {required int failedSeq}) {

    final same = prev != null && prev.copyHash == copyHash && prev.originalStamp == originalStamp;
    return PendingReconcile(
      kind: kind,
      cause: cause,
      reason: reason,
      ownedCopy: ownedCopy,
      triggers: triggers,
      originalPath: originalPath,
      lastError: lastError,
      attemptSeq: attemptSeq,
      failedSeq: failedSeq,
      originalStamp: originalStamp,
      attempts: same ? prev.attempts + 1 : 1,
      retries: (prev?.retries ?? 0) + 1,
      copyHash: copyHash,
      own: own,
      waitsForOriginalDownload: waitsForOriginalDownload,
      pageId: pageId ?? prev?.pageId,
    );
  }

  @override
  String toString() => '$kind${cause == PendingCause.none ? '' : '/${cause.name}'} $ownedCopy ($reason) on ${triggers.map((t) => t.name).join('+')}, retries $retries, last $lastError';
}
