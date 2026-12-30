// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The field and order rules of the page merge, shared by [mergePage] and by the
// replay of a landed page (recordLostEdits). Not exported.

import '../json/raw_json.dart';
import '../model/ids.dart';
import '../model/page.dart';
import 'conflict_copy.dart' show withConflictRecords;

/// Per field: theirs if mine is unchanged from base, else mine.
RawObject mergeFields(
  RawObject base,
  RawObject mine,
  RawObject theirs, {
  Set<String> skip = const {},
}) {
  var out = mine;
  final keys = <String>{
    for (final (k, _) in theirs.entries) k,
    for (final (k, _) in base.entries) k,
  };
  for (final k in keys) {
    if (skip.contains(k)) continue;
    if (mine[k] != base[k]) continue; // mine changed: keep mine
    final tv = theirs[k];
    if (tv == mine[k]) continue;
    out = tv == null ? out.remove(k) : out.set(k, tv);
  }
  return out;
}

PageMeta mergeMeta(PageMeta base, PageMeta mine, PageMeta theirs) {
  final fields = mergeFields(
    base.fields,
    mine.fields,
    theirs.fields,
    skip: const {'pageId', 'format'},
  );
  if (identical(fields, mine.fields)) return mine;
  return PageMeta.tryRead(fields) ?? mine;
}

RawObject mergeTop(RawObject base, RawObject mine, RawObject theirs) =>
    mergeFields(base, mine, theirs, skip: const {'nodes', 'noted'});

/// Whether [a] and [b] each name the other as the revision they were edited
/// from. Neither can be the other's ancestor then, so it proves nothing.
bool reciprocalBases(BoxRecord a, BoxRecord b) =>
    a.rev != null && b.rev != null && a.ancestorRev == b.rev && b.ancestorRev == a.rev;

/// Whether [child] was edited directly from [parent], by their revisions.
/// Never for a box based on its own revision ([BoxRecord.ancestorRev]), nor for
/// two that name each other ([reciprocalBases]).
bool directlyDescends(BoxRecord child, BoxRecord parent) =>
    parent.rev != null && child.ancestorRev == parent.rev && !reciprocalBases(child, parent);

/// The sealed keep rule (task 6), for two versions of one box of which
/// either is sealed: the version to keep is the one whose `rev` is its seal's
/// ([BoxRecord.isCertifiedSeal]), [mine] if both or neither are. The other
/// version's content is recorded, never written onto the kept one, and never
/// codec-merged.
BoxRecord sealedKeep(BoxRecord mine, BoxRecord other) =>
    mine.isCertifiedSeal || !other.isCertifiedSeal ? mine : other;

/// [kept] sealed when either it or [other] is (the seal is sticky): its own
/// seal, else [other]'s, byte for byte.
BoxRecord withStickySeal(BoxRecord kept, BoxRecord other) =>
    kept.isSealed || !other.isSealed ? kept : kept.withSealOf(other);

/// Whether [x] and [y] hold the same content: type, data version, the raw text
/// of `data` and the snapshot text. A merge helper shared with [mergePage], not
/// part of the Box API.
bool sameBoxContent(BoxRecord x, BoxRecord y) =>
    x.typeId == y.typeId &&
    x.dataVersion == y.dataVersion &&
    x.data == y.data &&
    x.snapshotText == y.snapshotText;

/// Whether [a] and [b] are the same version of a box: both revs present and
/// equal and the content equal too (another editor may change a box and keep
/// its `rev`), or a rev missing on either side and the same content. It says
/// nothing of a seal: whether a version is held is [holdsBoxVersion]. A merge
/// helper, not part of the Box API.
bool sameBoxVersion(BoxRecord a, BoxRecord b) =>
    a.rev != null && b.rev != null ? a.rev == b.rev && sameBoxContent(a, b) : sameBoxContent(a, b);

/// Whether [b] is a version its seal vouches for, or may: a certified sealed
/// record, or one whose seal can't be read here (kept as it is, 0128). Not one
/// changed after sealing.
bool isSealedVersion(BoxRecord b) => b.isSealed && (b.seal?.rev == null || b.seal!.rev == b.rev);

/// Whether [holder] stands for the version [wanted], so [wanted] may be let go.
/// A sealed version ([isSealedVersion]) is held only by a sealed box with its
/// revision, content and seal, the seal as written; any other by the same
/// version ([sameBoxVersion]).
bool holdsBoxVersion(BoxRecord holder, BoxRecord wanted) => !isSealedVersion(wanted)
    ? sameBoxVersion(holder, wanted)
    : holder.isSealed &&
          holder.rev == wanted.rev &&
          sameBoxContent(holder, wanted) &&
          holder.noted['seal']?.text == wanted.noted['seal']?.text;

/// The box [c] records; null when it records none that reads here.
BoxRecord? recordedBox(BoxConflict c) {
  final node = c.node;
  if (node == null || !node.isObject) return null;
  try {
    return BoxRecord.tryRead(RawObject.parse(node.text), node);
  } on FormatException {
    return null;
  }
}

/// Whether [box] records the sealed version [wanted] in its `conflicts`. False
/// for any other version: those are looked for by the node as written.
bool recordsVersion(BoxRecord box, BoxRecord wanted) =>
    isSealedVersion(wanted) &&
    box.conflicts.any((k) {
      final v = recordedBox(k);
      return v != null && holdsBoxVersion(v, wanted);
    });

/// Those of the records of [mine] that hold, at any depth, a sealed version that
/// [theirs] neither shows nor records at any depth.
List<BoxConflict> sealedRecordsMissing(BoxRecord mine, BoxRecord theirs) {
  Iterable<BoxRecord> versions(BoxConflict k) => [?recordedBox(k), for (final i in k.inner) ...versions(i)];
  final there = [theirs, for (final k in theirs.conflicts) ...versions(k)];
  return [
    for (final k in mine.conflicts)
      if (versions(k).any((v) => isSealedVersion(v) && !there.any((h) => holdsBoxVersion(h, v)))) k,
  ];
}

// The fields of a box node, and of its `noted`, that this build knows: those
// that make the version, and those that say where the box is, how it is named,
// that it landed and what it records.
const _nodeVersion = {'id', 'type', 'text'};
const _nodeOther = {'x', 'y', 'width', 'height', 'noted'};
const _notedVersion = {'type', 'v', 'rev', 'baseRev', 'data', 'device', 'at', 'seal'};
const _notedOther = {'fixedHeight', 'layout', 'label', 'landed', 'conflicts'};

/// Whether the sealed version [v], recorded on a box, says nothing that [box]
/// doesn't: it has only known fields and differs from [box] at most in its
/// place and size, its label, its landed marker and what it records.
bool saysNoMoreThan(BoxRecord box, BoxRecord v) {
  if (!holdsBoxVersion(box, v)) return false;
  bool same(RawObject a, RawObject b, Set<String> version, Set<String> other) =>
      b.entries.every((e) => version.contains(e.$1) || other.contains(e.$1)) &&
      version.every((k) => a[k]?.text == b[k]?.text);
  return same(box.fields, v.fields, _nodeVersion, _nodeOther) && same(box.noted, v.noted, _notedVersion, _notedOther);
}

/// Whether [k] records only the sealed version that [box] is itself: nothing
/// is lost with it. An entry with a field this build doesn't know, one that says
/// more than [box] ([saysNoMoreThan]), or one with versions recorded inside it,
/// is more than that.
bool recordsOwnVersion(BoxRecord box, BoxConflict k) {
  final v = recordedBox(k);
  if (v == null || k.deleted || !isSealedVersion(v) || v.hasRecordedConflicts) return false;
  const known = {'node', 'at', 'device', 'deleted'};
  if (RawObject.parse(k.raw.text).entries.any((e) => !known.contains(e.$1))) return false;
  return saysNoMoreThan(box, v);
}

/// The node to record for the sealed version [b], whose own records are combined
/// into the box that records it: without them, so two devices that record each
/// other never nest. With them while one can't be read here.
RawJson sealedNode(BoxRecord b) =>
    b.hasRecordedConflicts && conflictsAllReadable(b) ? b.withoutConflicts().toRaw() : b.toRaw();

/// Whether [box] still has to record [other], as [node].
bool lacksRecord(BoxRecord box, BoxRecord other, RawJson node) =>
    !box.conflicts.any((k) => k.node == node) && !(conflictsAllReadable(other) && recordsVersion(box, other));

/// [c] under a new id, where a node that isn't a box has its own. A seal that
/// names the old id no longer certifies the box, and is never rewritten: the box
/// then records the sealed version as it was (saved at [at]). [id]: the new id,
/// when it is known.
BoxRecord underNewId(BoxRecord c, {required int at, String? id}) {
  final moved = c.withId(id ?? newId());
  if (holdsBoxVersion(moved, c)) return moved;
  BoxConflict record(RawJson node) => BoxConflict.other(node: node, at: at, device: c.device);
  final out = withConflictRecords(moved, [record(c.withoutConflicts().toRaw())]);
  // A `conflicts` that isn't a list takes no entry: it stays inside the record.
  return identical(out, moved) ? moved.withoutConflicts().withConflict(record(c.toRaw())) : out;
}

/// The stored label a three-way merge keeps, like `fixedHeight`: theirs if
/// mine is unchanged from [base] (null: no base), else mine.
RawJson? mergedLabel(BoxRecord? base, BoxRecord mine, BoxRecord theirs) =>
    base != null && mine.rawLabel?.text == base.rawLabel?.text ? theirs.rawLabel : mine.rawLabel;

bool sameIds(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Puts the nodes of [out] whose ids are in [common] in the order [order]
/// (the ids of [common], in the wanted order). Each node that isn't common
/// follows the nearest common node before it in [out] (its anchor) and moves
/// with it; nodes before the first common node stay first. The nodes after the
/// last common node (the newest boxes, on top) stay last, after every common
/// node (0132).
void reorderLike(List<CanvasNode> out, Set<String> common, List<String> order) {
  final byId = {for (final n in out) n.id: n};
  final atStart = <CanvasNode>[];
  final after = <String, List<CanvasNode>>{};
  String? anchor;
  for (final n in out) {
    if (common.contains(n.id)) {
      anchor = n.id;
    } else if (anchor == null) {
      atStart.add(n);
    } else {
      (after[anchor] ??= []).add(n);
    }
  }
  final last = anchor;
  out
    ..clear()
    ..addAll(atStart);
  for (final id in order) {
    out.add(byId[id]!);
    if (id != last) out.addAll(after[id] ?? const []);
  }
  if (last != null) out.addAll(after[last] ?? const []);
}
