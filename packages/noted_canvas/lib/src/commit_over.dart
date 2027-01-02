// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

import 'canvas_controller.dart';

final Expando<Map<String, BoxRecord>> _moduleEdits = Expando('moduleEdits');

/// The boxes of [c] whose module wrote them through the controller since they
/// were built last, by id, each as it was written. The controller tells nobody of
/// a [CanvasController.commit], so the box host asks here what its module holds.
Map<String, BoxRecord> moduleEditsOf(CanvasController c) => _moduleEdits[c] ??= {};

final Expando<Map<String, EditOver>> _editsOver = Expando('editsOver');

/// The last edit over an outside change ([commitOver]) of each box of [c] whose
/// module commits through the box host, by box id.
Map<String, EditOver> editsOverOf(CanvasController c) => _editsOver[c] ??= {};

// What was typed over a box that came marked encrypted ([commitOverMarked]), by
// that box's id: the new box it is in, until its module is given other data.
final Expando<Map<String, BoxRecord>> _typedApart = Expando('typedApart');

/// The module of box [id] of [c] is given other data: what is typed next is
/// another edit.
void forgetTypedApart(CanvasController c, String id) => _typedApart[c]?.remove(id);

/// Whether [box] came marked encrypted without being of an encrypted type: it is
/// never written, nor is anything recorded in it.
bool staysAsMarked(BoxRecord box) => hasEncryptionMark(box) && !hasEncryptedType(box);

/// What a module committed over an outside change, from its first commit until it
/// is built with that change.
class EditOver {
  EditOver(this.theirs, this.result);

  /// The box as the outside change left it, where outside changes put it since.
  BoxRecord theirs;

  /// The box as the edit left it.
  BoxRecord result;

  /// Whether another version was recorded with it since.
  bool hasMoreVersions = false;

  /// Whether the module still hasn't been built since.
  bool isOpen = true;

  /// Its undo step, if the module asked for one.
  PageChange? step;
}

/// Puts [mine], an edit of [base], in the page of [c], whose box was replaced
/// since [base] (a sync, an AI write) by one [mine] doesn't know. It is merged as
/// another device's change is: both changes, or this one with the replacement
/// recorded as a conflict (0051). Nothing happens when the replacement holds the
/// same content already.
///
/// A box with a recorded version this build can't read, which the merge would
/// drop (invariant 2), stays as it is, with [mine] beside it as Place both puts
/// it: that copy is returned, else null. [placed] is the copy returned for the
/// edit before this one.
///
/// So does a box that came marked encrypted ([staysAsMarked]), with [mine] in one
/// new box, which takes the next edits too.
///
/// With [endContentHistory], no Undo or Redo goes back over [mine] where the box
/// took it (a passphrase change; [CanvasController.commit]).
BoxRecord? commitOver(
  CanvasController c,
  BoxRecord base,
  BoxRecord mine,
  BoxCodec<Object?> codec, {
  required int now,
  BoxRecord? placed,
  bool endContentHistory = false,
}) {
  final before = c.page;
  var page = before;
  final theirs = page.node(base.id)! as BoxRecord;
  if (staysAsMarked(theirs)) {
    final apart = _typedApart[c] ??= {}, last = apart[base.id];
    final isOpen = last != null && identical(before.node(last.id), last);
    if (_sameData(base, mine) || !isOpen && _sameData(theirs, mine)) return null;
    final copy = _placeBeside(c, theirs, mine, codec, now, last);
    if (copy != null) apart[base.id] = copy;
    return copy;
  }
  // A sealed box records the module's last commit, which this one holds too.
  final last = theirs.isSealed ? _lastCommitIn(theirs, base) : null;
  if (last != null) page = page.replaceNode(_without(theirs, last));
  if (_sameData(theirs, mine)) {
    if (endContentHistory || !identical(page, before)) c.commitMerged(page, endContentHistoryOf: endContentHistory ? base.id : null);
    return null;
  }
  final from = page.replaceNode(base);
  final edited = page.replaceNode(mine);
  final merged = mergePage(
    from,
    edited,
    page,
    c.modules.codecs,
    theirsTime: theirs.editedAt ?? now,
    markLanded: false,
  ).page;
  // Against the box as it came: only [last] may be gone, as settled there.
  final known = last == null ? from : before.replaceNode(base.withRawConflicts([...?base.rawConflicts, last]));
  if (mergeLosesRecord(base: known, mine: edited, theirs: before, merged: merged) != null) {
    return _placeBeside(c, theirs, mine, codec, now, placed);
  }
  final live = merged.node(base.id);
  final took = live is BoxRecord && !_sameData(live, theirs);
  c.commitMerged(merged, endContentHistoryOf: endContentHistory && took ? base.id : null);
  return null;
}

/// A commit of [data] to [marked], a box of [c] that came marked encrypted
/// ([staysAsMarked]): as [commitOver], from the version its module last committed
/// or shows ([replaced]), or from an empty one when that isn't known. The box
/// itself never changes, so the answer is null.
Null commitOverMarked(CanvasController c, BoxRecord marked, BoxRecord? replaced, BoxCodec<Object?> codec, Object? data, int now) {
  final shown = moduleEditsOf(c)[marked.id] ?? replaced;
  final isKnown = shown != null && shown.typeId == codec.typeId && !shown.isSealed && !staysAsMarked(shown);
  final base = isKnown
      ? shown
      : BoxRecord.create(
          id: marked.id,
          typeId: codec.typeId,
          dataVersion: codec.dataVersion,
          bounds: marked.bounds,
          data: RawJson.encode(codec.encode(codec.create())),
          snapshotText: '',
          rev: newId(),
        );
  final mine = commitBox(base, codec, data, device: c.deviceName, at: c.deviceName == null ? null : now);
  commitOver(c, base, mine, codec, now: now);
  moduleEditsOf(c)[marked.id] = mine;
}

// The entry of [theirs] that records [base] and nothing this build can't read:
// without the versions [base] recorded itself, or whole. Null when there is none.
RawJson? _lastCommitIn(BoxRecord theirs, BoxRecord base) {
  final whole = base.toRaw(), plain = base.withoutConflicts().toRaw();
  const known = {'node', 'at', 'device'};
  for (final raw in theirs.rawConflicts ?? const <RawJson>[]) {
    final k = BoxConflict.tryRead(raw);
    if (k == null || k.node != whole && k.node != plain) continue;
    if (RawObject.parse(raw.text).entries.any((e) => !known.contains(e.$1))) continue;
    if (k.node == plain || conflictsAllReadable(base)) return raw;
  }
  return null;
}

// [box] without its entry [last]: the versions recorded inside that one take its
// place (0320), and every other entry stays as written.
BoxRecord _without(BoxRecord box, RawJson last) {
  final entries = box.rawConflicts!, at = entries.indexOf(last);
  return box.withRawConflicts([
    ...entries.take(at),
    for (final open in BoxConflict.tryRead(last)!.inner)
      if (!box.conflicts.any((x) => x.node == open.node)) open.raw,
    ...entries.skip(at + 1),
  ]);
}

bool _sameData(BoxRecord a, BoxRecord b) =>
    a.typeId == b.typeId && a.dataVersion == b.dataVersion && (a.data == b.data || jsonSame(a.data?.decode(), b.data?.decode()));

// Puts [mine] beside [theirs]. [last], the copy placed for the module's last
// commit, is replaced (this one holds that edit too), but only as it was placed:
// one the user changed since stays, and another is placed.
BoxRecord? _placeBeside(CanvasController c, BoxRecord theirs, BoxRecord mine, BoxCodec<Object?> codec, int now, BoxRecord? last) {
  var page = c.page;
  final again = last != null && identical(page.node(last.id), last);
  if (again) page = page.removeNode(last.id);
  final other = BoxConflict.other(node: mine.withoutConflicts().toRaw(), at: now);
  // A marked box isn't read, and the copy's codes are taken out by its codec.
  final kept = staysAsMarked(theirs) ? mine.withBounds(theirs.bounds) : theirs;
  page = placeBoth(
    page.replaceNode(kept.withoutConflicts().withConflict(other)),
    theirs.id,
    codec: codec,
  ).replaceNode(theirs);
  final at = page.indexOf(theirs.id) + 1;
  var copy = page.nodes[at] as BoxRecord;
  if (again) {
    page = page.removeNode(copy.id);
    copy = copy.withId(last.id);
    page = page.insertNode(copy, at);
  }
  c.commitMerged(page);
  final placed = c.page.node(copy.id);
  return placed is BoxRecord ? placed : null;
}

/// Whether two JSON values are the same, whatever the order of their keys.
bool jsonSame(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (!b.containsKey(e.key) || !jsonSame(e.value, b[e.key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!jsonSame(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
