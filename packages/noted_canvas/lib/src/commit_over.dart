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
BoxRecord? commitOver(
  CanvasController c,
  BoxRecord base,
  BoxRecord mine,
  BoxCodec<Object?> codec, {
  required int now,
  BoxRecord? placed,
}) {
  final before = c.page;
  var page = before;
  final theirs = page.node(base.id)! as BoxRecord;
  // A sealed box records the module's last commit, which this one holds too: without
  // the versions it recorded itself, or whole; those stay (0320).
  if (theirs.isSealed) {
    final whole = base.toRaw(), plain = base.withoutConflicts().toRaw();
    bool isLast(BoxConflict k) => k.node == whole || k.node == plain;
    final rest = [
      for (final k in theirs.conflicts)
        if (!isLast(k))
          k
        else
          for (final open in k.inner)
            if (!theirs.conflicts.any((x) => x.node == open.node)) open,
    ];
    if (theirs.conflicts.any(isLast)) page = page.replaceNode(theirs.withConflicts(rest));
  }
  if (_sameData(theirs, mine)) {
    if (!identical(page, before)) c.commitMerged(page);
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
  if (mergeLosesRecord(base: from, mine: edited, theirs: page, merged: merged) != null) {
    return _placeBeside(c, theirs, mine, codec, now, placed);
  }
  c.commitMerged(merged);
  return null;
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
  page = placeBoth(
    page.replaceNode(theirs.withoutConflicts().withConflict(other)),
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
