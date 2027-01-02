// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The marks of merged copies (0183): what this app knows of a conflict copy a
// merge consumed, and of its own changes of the page since. The notebook keeps
// the marks, their entries and their timers.

import 'dart:async';

import 'package:noted_core/noted_core.dart';

import 'recovery_store.dart';

/// A conflict copy that a merge consumed and that is kept as recovery entry
/// [gen] until a read of its page file shows the merge holds (copy retire).
class ConsumedCopy {
  ConsumedCopy(this.gen, this.pageId, this.copyTime, this.since, this.page);

  /// The mark of the exact copy [gen] of [e] (a merged copy's entry): the
  /// record [rec] of the entry it was copied from, with the wait and state of
  /// [source], that entry's mark; without one the copy's wait starts [now].
  factory ConsumedCopy.carried(ConsumedCopy? source, RecoveryConsumed rec, RecoveryEntry e, String gen, DateTime now) {
    final c = ConsumedCopy(gen, e.pageId, rec.copyTime, source?.since ?? now, e.page)
      ..deleting = source?.deleting ?? false
      ..takeOwn(rec)
      ..changedHere = source?.changedHere ?? false;
    if (source != null) {
      c
        ..ownEnds.addAll(source.ownEnds)
        ..settledOn.addAll(source.settledOn)
        ..rounds = source.rounds
        ..parked = source.parked
        ..unparked = source.unparked
        ..failed = source.failed
        ..decideNow = source.decideNow;
    }
    return c;
  }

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
  // versions they resolved away, the copy's version that gave way to another,
  // and landed markers they dismissed. A redo and "held" leave them out, as
  // for [touched].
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

  // The shortest wait before a mark is looked at again.
  static const Duration _minWait = Duration(milliseconds: 250);

  /// How long until this mark is due, at [now], a mark being due [after] its
  /// merge or last redo; for one already due that is waiting (the page open, a
  /// delete holding it, a lock problem), [after] again. Never under 250 ms.
  Duration wait(DateTime now, Duration after) {
    final left = after - now.difference(since);
    final wait = left > Duration.zero ? left : after;
    return wait > _minWait ? wait : _minWait;
  }

  /// Counts a redo made at [now]. After the third, sync keeps putting an older
  /// file back: no more redos until a change of the file (once) or a restart.
  void redone(DateTime now) {
    failed = false;
    since = now;
    rounds++;
    if (rounds >= 3) parked = true;
  }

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

  /// Takes in the user's own changes [o] of the page ([ownEditsOf]).
  void takeEdits(OwnEdits o) {
    touched
      ..removeAll(o.kept)
      ..addAll(o.deleted);
    for (final n in o.mineBoxes) {
      final r = resolved[n.id];
      final base = o.baseBoxes[n.id], held = settledOn[n.id];
      // Followed only from the version it is, so never to a file put back.
      final follows = r == null || base != null && held != null && sameBoxVersion(base, held);
      if (r != null) r.removeAll(recordsStillOpen(r, n, o.mineBoxes));
      // The version shown before Keep the other is settled where the copy holds
      // it as a direct edit of the one kept: merging it again would take the kept
      // one away. Any other redo records it beside the kept one, which stays,
      // and is what brings it back when another device chose it: a file doesn't
      // say yet that a choice was made.
      final gave = o.gaveWay[n.id], copied = page.node(n.id);
      final s = [
        ...?o.settled[n.id],
        if (gave != null && copied is BoxRecord && sameBoxVersion(copied, base!) && n.rev != null && copied.ancestorRev == n.rev) gave,
      ];
      if (s.isNotEmpty) (resolved[n.id] ??= {}).addAll(s);
      if (resolved[n.id]?.isEmpty ?? false) resolved.remove(n.id);
      if (!resolved.containsKey(n.id)) {
        settledOn.remove(n.id);
      } else if (follows) {
        settledOn[n.id] = n;
      }
      if (n.landed != null) dismissed.remove(n.id);
    }
    dismissed.addAll(o.cleared);
    if (!o.header) return;
    if (o.ai == copyAi) {
      headerTouched = false;
      userAi = null;
    } else {
      headerTouched = true;
      userAi = o.ai;
    }
  }

  /// Follows each box of the copy through this app's own change of the page,
  /// [from] to [to] ([ownEnds]). Never for a change that came from a file.
  void follow(NotedPage from, NotedPage to) {
    for (final n in to.nodes) {
      if (n is! BoxRecord) continue;
      final was = from.node(n.id);
      final copied = page.node(n.id);
      if (was is! BoxRecord || copied is! BoxRecord || identical(was, n)) continue;
      final end = nextOwnEnd(copied: copied, end: ownEnds[n.id], from: was, to: n);
      if (end == null) {
        ownEnds.remove(n.id);
      } else {
        ownEnds[n.id] = end;
      }
    }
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

  /// What the file must hold, and what a redo merges: the [copy] without the
  /// nodes this app deleted since and without the conflicts and landed
  /// markers the user settled (0120), and with the user's own last AI access
  /// when they changed it (after a revert the disk's is the pre-merge one).
  /// One the file holds all the same (another writer put it back) is taken as
  /// the file has it: it stands for itself, never for a missing box of the copy,
  /// and the redo leaves it alone.
  /// It depends on the page it is asked of ([of]): a redo asks again of the one
  /// it reads. [codecs] is asked only when something was changed here.
  NotedPage requiredOf(NotedPage copy, NotedPage of, CodecRegistry Function() codecs) {
    var redo = copy;
    if (touched.isNotEmpty || resolved.isNotEmpty || dismissed.isNotEmpty) {
      final types = codecs();
      redo = NotedPage.fromParts(redo.top, redo.meta, [
        for (final n in redo.nodes)
          ?((touched.contains(n.id) ? null : settledOf(n, of, types)) ?? of.node(n.id)),
      ]);
    }
    if (headerTouched) {
      final raw = userAi;
      final fields = raw == null ? redo.meta.fields.remove(aiAccessKey) : redo.meta.fields.set(aiAccessKey, raw);
      redo = redo.withMeta(PageMeta.tryRead(fields) ?? redo.meta);
    }
    return redo;
  }
}

/// The own changes of a page between two versions of it, as a consumed copy's
/// mark takes them ([ConsumedCopy.takeEdits]).
typedef OwnEdits = ({
  Set<String> kept,
  Set<String> deleted,
  Map<String, List<BoxConflict>> settled,
  Map<String, BoxConflict> gaveWay, // the version shown before Keep the other
  Set<String> cleared,
  Map<String, BoxRecord> baseBoxes,
  List<BoxRecord> mineBoxes,
  RawJson? ai,
  bool header,
});

/// What changing [base] into [mine] means for the marks of the page: pure, so
/// the first write of a mark can hold it.
OwnEdits ownEditsOf(NotedPage base, NotedPage mine) {
  final kept = {for (final n in mine.nodes) n.id};
  final ids = {
    for (final n in base.nodes)
      if (!kept.contains(n.id)) n.id,
  };
  // Issues the user settled (0120): a recorded version in base's box and not
  // in mine's, the version base showed when the other one was kept, and a
  // landed marker base's box has and mine doesn't. Back in mine: no longer
  // settled.
  final baseBoxes = {for (final n in base.nodes) if (n is BoxRecord) n.id: n};
  final settled = <String, List<BoxConflict>>{};
  final gaveWay = <String, BoxConflict>{};
  final cleared = <String>{};
  final mineBoxes = [for (final n in mine.nodes) if (n is BoxRecord) n];
  for (final n in mineBoxes) {
    final b = baseBoxes[n.id];
    if (b == null) continue;
    if (b.landed != null && n.landed == null) cleared.add(n.id);
    // Only a plain "keep mine" settles a record: the box is still base's
    // version, which records the other one no more, at any depth, and no box
    // of mine holds it (Place both, a merged result or Keep theirs carry it
    // forward, so it stays required: after a revert it may be recorded
    // again, but it is never lost).
    if (sameBoxVersion(n, b)) {
      settled[n.id] = recordsSettledBetween(b, n, mineBoxes);
      continue;
    }
    // Keep the other version: a record left the box, and the version it showed
    // is neither shown nor recorded.
    if (!b.conflicts.any((k) => recordsStillOpen([k], n, const []).isEmpty)) continue;
    final shown = BoxConflict.other(node: b.withoutConflicts().toRaw(), at: 0);
    if (recordsStillOpen([shown], n, mineBoxes).isEmpty) gaveWay[n.id] = shown;
  }
  final ai = mine.meta.rawAiAccess;
  return (kept: kept, deleted: ids, settled: settled, gaveWay: gaveWay, cleared: cleared, baseBoxes: baseBoxes, mineBoxes: mineBoxes, ai: ai, header: base.meta.rawAiAccess != ai);
}
