// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../ai/box_settings.dart';
import '../box_api/box_codec.dart';
import '../box_api/codec_registry.dart';
import '../json/raw_json.dart';
import '../model/bounds.dart';
import '../model/ids.dart';
import '../model/page.dart';
import 'conflict_copy.dart' show sameBoxVersion;

/// Whether [a] and [b] share a rectangle of positive area. Edges that only
/// touch don't overlap.
bool boundsOverlap(Bounds a, Bounds b) =>
    a.x < b.right &&
    b.x < a.right &&
    a.y < b.bottom &&
    b.y < a.bottom &&
    a.width > 0 &&
    a.height > 0 &&
    b.width > 0 &&
    b.height > 0;

/// The nodes of [nodes] that [side] couldn't see in their place: those it
/// doesn't have, or has with other bounds. A box arriving from [side] that
/// overlaps one of these landed by surprise; overlapping a box [side] has in
/// the same place was the other device's own doing.
List<CanvasNode> nodesUnseenBy(Iterable<CanvasNode> nodes, NotedPage side) {
  return [
    for (final n in nodes)
      if (side.node(n.id)?.bounds != n.bounds) n,
  ];
}

/// Marks [arriving], a box that came from the other side of a merge, as
/// landed if its bounds overlap any of [existing] (the nodes already on the
/// page). The marker takes the arriving version's device and time when it
/// has them, else [mergeTime] (ms since the epoch). A box that doesn't
/// overlap anything, or already carries a marker, is returned as it is;
/// nodes without bounds never count.
BoxRecord markLandedIfOverlapping(
  BoxRecord arriving,
  Iterable<CanvasNode> existing, {
  required int mergeTime,
}) {
  if (arriving.landed != null || arriving.noted.containsKey('landed')) {
    return arriving;
  }
  final b = arriving.bounds;
  for (final n in existing) {
    final nb = n.bounds;
    if (nb == null || n.id == arriving.id) continue;
    if (boundsOverlap(b, nb)) {
      return arriving.withLanded(
        BoxLanded(at: arriving.editedAt ?? mergeTime, device: arriving.device),
      );
    }
  }
  return arriving;
}

/// What is wrong with a box, to be settled by the user.
enum PageIssueKind {
  /// The box arrived from another device and landed on top of another box.
  landed,

  /// Both sides changed the box; the other version is recorded.
  conflict,

  /// The other side deleted the box while this one edited it.
  deleteConflict,

  /// A conflict on a box this device can't open: settled without decoding it.
  unreadableConflict,
}

/// One issue on one box of a page, until the user resolves it.
final class PageIssue {
  const PageIssue({
    required this.boxId,
    required this.kind,
    this.conflict,
    this.landed,
    this.otherPlaceable = false,
  });

  /// Whether the recorded other version is a Noted box that [keepOther] and
  /// [placeBoth] can use. False for a deletion, for landed, and when the
  /// recorded node isn't a Noted box (offer only keep mine then).
  final bool otherPlaceable;

  final String boxId;
  final PageIssueKind kind;

  /// The conflict record this issue is about ([nextBoxConflict]); null for
  /// [PageIssueKind.landed].
  final BoxConflict? conflict;

  /// The landed marker; set for [PageIssueKind.landed].
  final BoxLanded? landed;

  @override
  bool operator ==(Object other) =>
      other is PageIssue &&
      other.boxId == boxId &&
      other.kind == kind &&
      other.conflict == conflict &&
      other.landed == landed &&
      other.otherPlaceable == otherPlaceable;

  @override
  int get hashCode =>
      Object.hash(boxId, kind, conflict, landed, otherPlaceable);
}

/// The issues on [page], in reading order: top to bottom, then left to right
/// by the box's top-left corner, ties by id.
///
/// A box yields one issue for its conflicts (about [nextBoxConflict]; once
/// that is resolved the next shows) and, separately, one for a `landed`
/// marker. The conflict comes first, then landed. [canOpen] says whether this
/// device can open the box's module; a conflict on a box it can't open is
/// [PageIssueKind.unreadableConflict]. Boxes are never decoded here.
List<PageIssue> pageIssues(
  NotedPage page, {
  required bool Function(BoxRecord) canOpen,
}) {
  final boxes = [
    for (final n in page.nodes)
      if (n is BoxRecord && (n.isConflicted || n.landed != null)) n,
  ];
  boxes.sort((a, b) {
    final c = a.bounds.y.compareTo(b.bounds.y);
    if (c != 0) return c;
    final d = a.bounds.x.compareTo(b.bounds.x);
    return d != 0 ? d : a.id.compareTo(b.id);
  });
  final out = <PageIssue>[];
  for (final box in boxes) {
    final c = nextBoxConflict(box);
    if (c != null) {
      out.add(
        PageIssue(
          boxId: box.id,
          kind: c.deleted
              ? PageIssueKind.deleteConflict
              : canOpen(box)
              ? PageIssueKind.conflict
              : PageIssueKind.unreadableConflict,
          conflict: c,
          otherPlaceable:
              c.node != null &&
              readNode(c.node!, fallbackId: box.id) is BoxRecord,
        ),
      );
    }
    final l = box.landed;
    if (l != null) {
      out.add(PageIssue(boxId: box.id, kind: PageIssueKind.landed, landed: l));
    }
  }
  return out;
}

// Resolutions. Each returns the page with one issue settled and is a no-op
// (the same page) if the box or the conflict isn't there. They work on raw
// nodes, so they never decode a box's data and are safe for unreadable boxes.
// Only the resolved conflict record is removed: others recorded on the box
// remain, a version recorded inside the resolved one takes its place
// ([_recordsOnceSettled]), and they show as the next issue.

/// The gap placed between the two boxes by [placeBoth].
const double placeBothGap = 24;

/// [placeBoth] puts the other version below when beside would pass this x.
const double placeBothMaxRight = 2400;

BoxRecord? _box(NotedPage page, String boxId) {
  final n = page.node(boxId);
  return n is BoxRecord ? n : null;
}

/// The recorded conflict of [box] to settle next (0120): the first other
/// version in stored order, else the first deletion, else null. A deletion
/// shows only once every other version is settled, so Delete it never
/// discards a version the user hasn't seen (storage R-2).
BoxConflict? nextBoxConflict(BoxRecord box) {
  final all = box.conflicts;
  for (final c in all) {
    if (!c.deleted) return c;
  }
  return all.isEmpty ? null : all.first;
}

// The record a settling choice settles, or null (nothing is settled) when it
// isn't recorded on [box] or an entry there doesn't read.
BoxConflict? _pick(BoxRecord box, BoxConflict? conflict) {
  if (!conflictsAllReadable(box)) return null;
  if (conflict == null) return nextBoxConflict(box);
  return box.conflicts.contains(conflict) ? conflict : null;
}

// The records of [box] on [page] once [c] is settled: the others as they were
// and, in [c]'s place, those of the version [c] recorded, as written, so a
// choice never drops one it didn't show. In [c]'s place, not at the end: the
// result is then the same in whatever order two devices settle. [live]: the
// versions the choice shows and keeps, as they were before it. Left out: a
// plain deletion, which holds nothing, and a version already there
// ([_isThere]), whose own records are carried all the same.
List<BoxConflict> _recordsOnceSettled(NotedPage page, BoxRecord box, BoxConflict c, {required List<BoxRecord> live}) {
  final there = <CanvasNode>[
    ...live,
    for (final n in page.nodes)
      if (n.id != box.id) n,
  ];
  final all = box.conflicts;
  final recorded = [
    for (final x in all)
      if (x != c) x,
  ];
  final carried = <BoxConflict>[];
  void carry(BoxConflict from) {
    for (final k in from.inner) {
      final node = k.node;
      if (node == null) continue;
      if (_isThere(node, box.id, there, [...recorded, ...carried])) {
        carry(k);
      } else {
        carried.add(k);
      }
    }
  }

  carry(c);
  final at = all.indexOf(c);
  return [...recorded.take(at), ...carried, ...recorded.skip(at)];
}

// Whether the version [node], recorded for box [boxId], is one of [nodes]
// (live or placed) or [records] already: the same version for a Noted box
// ([sameBoxVersion]: `rev` and content, 0199), the same bytes for any other.
bool _isThere(RawJson node, String boxId, Iterable<CanvasNode> nodes, Iterable<BoxConflict> records) {
  final version = readNode(node, fallbackId: boxId);
  bool same(CanvasNode n) =>
      n.toRaw() == node || version is BoxRecord && n is BoxRecord && sameBoxVersion(version, n);
  return nodes.any(same) ||
      records.any((k) => k.node != null && same(readNode(k.node!, fallbackId: boxId)));
}

// The decoded data of [box] through [codec], or null when it isn't decoded
// here: another type, a newer data version, or data the codec can't read.
Object? _decoded(BoxRecord? box, BoxCodec<Object?> codec) {
  if (box == null || box.typeId != codec.typeId || box.dataVersion > codec.dataVersion) return null;
  try {
    return codec.decode(box.data?.decode(), box.dataVersion);
  } on Object {
    return null;
  }
}

// The settings both versions of a conflicted box merge to when the conflict is
// settled (0239): a union of codes and tombstones, the restrictive value where
// they differ. Null: leave the kept version's settings as they are (no codec,
// a version not decoded here, or a settings object this build can't read).
({Object? value})? _settledSettings(BoxRecord kept, BoxRecord? other, BoxCodec<Object?>? codec) {
  if (codec == null || other == null) return null;
  // A type without settings is never decoded for them.
  if (!codec.hasBoxSettings) return null;
  final k = _decoded(kept, codec), o = _decoded(other, codec);
  if (k == null || o == null) return null;
  final mine = codec.boxSettings(k);
  final merged = mergeBoxSettingsTwoWay(mine, codec.boxSettings(o));
  if (!merged.ok || RawJson.encode(merged.value).text == RawJson.encode(mine).text) return null;
  return (value: merged.value);
}

// [kept] with the settled settings of it and [other], committed through
// [codec] as an edit; [kept] itself when nothing changes. A sealed [kept] is
// returned unchanged: no settings write reaches a sealed box.
BoxRecord _withSettled(BoxRecord kept, BoxRecord? other, BoxCodec<Object?>? codec, {String? device, int? at}) {
  if (kept.isSealed) return kept;
  final s = _settledSettings(kept, other, codec);
  if (s == null) return kept;
  final cc = codec!;
  final next = cc.withBoxSettings(_decoded(kept, cc), s.value);
  if (next == null) return kept;
  return commitBox(kept, cc, next, device: device, at: at);
}

BoxRecord? _otherOf(BoxConflict c, String boxId) {
  final raw = c.node;
  if (raw == null) return null;
  final n = readNode(raw, fallbackId: boxId);
  return n is BoxRecord ? n : null;
}

// The recorded other version of [c] as box [boxId] would hold it, or null
// when it isn't a Noted box.
BoxRecord? _otherAs(BoxConflict c, String boxId) {
  final other = _otherOf(c, boxId);
  if (other == null) return null;
  return other.id == boxId ? other : other.withId(boxId);
}

/// What Keep the other version answers on a sealed box.
const String keepOtherSealedText = 'Place both to keep the other version.';

/// Why Keep the other version may not settle [conflict] (the box's first
/// recorded one if null) on [box], or null: refused whenever [box] is sealed,
/// unless the other version is the certified sealed record (sealed, as box
/// [box]'s id, and its `rev` is the one sealed).
String? keepOtherRefusal(BoxRecord box, BoxConflict? conflict) {
  if (!box.isSealed) return null;
  final c = _pick(box, conflict);
  final other = c == null ? null : _otherAs(c, box.id);
  return other != null && other.isCertifiedSeal ? null : keepOtherSealedText;
}

/// Keep this version: the recorded other version is dropped, and the versions
/// recorded inside it wait on the box, to be settled next. With [codec]
/// (the box's, given only when this device decodes the box: its module is on
/// and its type allowed, 0166) the kept version's settings become the merge of
/// both versions' settings, so a revocation on the dropped side still holds.
/// This and every other settling choice return [page] unless
/// [conflictsAllReadable].
NotedPage keepMine(
  NotedPage page,
  String boxId, {
  BoxConflict? conflict,
  BoxCodec<Object?>? codec,
  String? device,
  int? at,
}) {
  final box = _box(page, boxId);
  if (box == null) return page;
  final c = _pick(box, conflict);
  if (c == null) return page;
  final kept = _withSettled(box, _otherOf(c, boxId), codec, device: device, at: at);
  return page.replaceNode(kept.withConflicts(_recordsOnceSettled(page, box, c, live: [box])));
}

/// Keep the other version: the recorded other node's content replaces this
/// box's, in the same place in the z-order, keeping this box's bounds and
/// fixed height (the rest of the node is the other's as recorded). Conflicts recorded on the
/// replaced box (apart from the resolved one) stay, and those recorded inside
/// the other version join them; a `landed` marker on this
/// box stays. Returns [page] if the record is a deletion or the other node is
/// not a Noted box. With [codec] the kept version's settings become the
/// merge of both versions' settings (see [keepMine]). Also returns [page]
/// when [keepOtherRefusal] refuses (a sealed box).
NotedPage keepOther(
  NotedPage page,
  String boxId, {
  BoxConflict? conflict,
  BoxCodec<Object?>? codec,
  String? device,
  int? at,
}) {
  final box = _box(page, boxId);
  if (box == null) return page;
  final c = _pick(box, conflict);
  final raw = c?.node;
  if (c == null || raw == null) return page;
  final r0 = _otherAs(c, boxId);
  if (r0 == null || keepOtherRefusal(box, c) != null) return page;
  var r = _withSettled(r0, box, codec, device: device, at: at);
  // Only the content comes from the other node; where the box is and its
  // fixed height stay as this device has them.
  r = r.withBounds(box.bounds).withFixedHeight(box.fixedHeight);
  r = r.withConflicts(_recordsOnceSettled(page, box, c, live: [r0]));
  // The landed state is this box's too: a marker the recorded other version
  // carried doesn't come back once this box's was cleared.
  final landed = box.landed;
  r = landed == null ? r.withoutLanded() : r.withLanded(landed);
  return page.replaceNode(r);
}

/// Place both: keep this version and add the other as a new box with a fresh
/// id, just above this one in the z-order. It goes to the right of this box
/// with a [placeBothGap] gap, or below it if that would pass
/// [placeBothMaxRight]. Its `landed` marker is cleared, and the versions
/// recorded inside it wait on the kept box, to be settled next.
/// With [codec] the kept box's settings become the merge of both versions'
/// settings (see [keepMine]), and the copy's lose their codes, owner and
/// auto-commit and keep their tombstones ([boxSettingsForCopy]); without it (a
/// disallowed type) a note, AI or flow box at data version 1 has its owner and
/// levels dropped from the data as it stands ([rawBoxForCopy]), so enabling
/// the type grants nothing; any other copy is as it was, and its codes
/// are inert all the same, since a code grants only in its own box's record.
/// Returns [page] if the record is a deletion or the other node is not a
/// Noted box.
NotedPage placeBoth(
  NotedPage page,
  String boxId, {
  BoxConflict? conflict,
  double maxRight = placeBothMaxRight,
  BoxCodec<Object?>? codec,
  String? device,
  int? at,
}) {
  final box = _box(page, boxId);
  if (box == null) return page;
  final c = _pick(box, conflict);
  final raw = c?.node;
  if (c == null || raw == null) return page;
  final other = readNode(raw, fallbackId: boxId);
  if (other is! BoxRecord) return page;
  final size = other.bounds;
  final mine = box.bounds;
  var place = Bounds(mine.right + placeBothGap, mine.y, size.width, size.height);
  if (place.right > maxRight) {
    place = Bounds(mine.x, mine.bottom + placeBothGap, size.width, size.height);
  }
  // Every copy is unsealed, decoded or not, before the codec branch; its
  // label is kept.
  var added = BoxRecord.unsealedCopy(other, newId: newId())
      .withoutConflicts()
      .withoutLanded()
      .withRawLayout(null) // the copy starts held: nothing is moved for it
      .withBounds(place);
  final d = codec != null && codec.hasBoxSettings ? _decoded(added, codec) : null;
  if (codec != null && d != null) {
    final settings = codec.boxSettings(d);
    if (settings != null) {
      final stripped = codec.withBoxSettings(d, boxSettingsForCopy(settings));
      if (stripped != null) added = commitBox(added, codec, stripped);
    }
  } else {
    // No codec decodes the copy (its type is disallowed, or its data doesn't
    // read): its owner and levels would grant once the type is enabled, so
    // its settings are made inert as they stand (note, AI and flow boxes at
    // data version 1 only; every other box stays byte for byte).
    added = rawBoxForCopy(added);
  }
  // The kept box's settings become the merge of both versions' settings, as
  // in [keepMine], so a revocation on the copied side still holds.
  final kept = _withSettled(box, other, codec, device: device, at: at);
  final i = page.indexOf(boxId);
  return page
      .replaceNode(kept.withConflicts(_recordsOnceSettled(page, box, c, live: [box, other])))
      .insertNode(added, i + 1);
}

/// Delete conflict, keep the box: the record of the other side's deletion is
/// dropped.
NotedPage keepBox(NotedPage page, String boxId, {BoxConflict? conflict}) =>
    keepMine(page, boxId, conflict: conflict);

/// Whether Delete it may settle [box]'s deletion record [conflict] (default
/// [nextBoxConflict]): it is a plain deletion on the box, the only distinct
/// record left, and every recorded entry is readable here. Otherwise deleting
/// would drop a version the user hasn't settled (0120, storage R-2).
bool deleteBoxAllowed(BoxRecord box, {BoxConflict? conflict}) {
  final c = _pick(box, conflict);
  if (c == null || !c.deleted || c.node != null) return false;
  // [_pick] has checked every entry reads ([conflictsAllReadable]).
  return box.conflicts.toSet().length == 1;
}

/// Delete conflict, delete the box. Returns [page] unless
/// [deleteBoxAllowed]: another version still waits, or an entry can't be read.
NotedPage deleteBox(NotedPage page, String boxId, {BoxConflict? conflict}) {
  final box = _box(page, boxId);
  if (box == null || !deleteBoxAllowed(box, conflict: conflict)) return page;
  return page.removeNode(boxId);
}

/// Accept merged content: commits [data] to the box through [codec] (a new
/// revision, as an edit) and drops the resolved conflict record; the versions
/// recorded inside it wait on the box, to be settled next. Returns
/// [page] if the box or record isn't there, the box is sealed, the codec is
/// for another type or the box's data version is newer than the codec's.
NotedPage acceptMerged(
  NotedPage page,
  String boxId,
  BoxCodec<Object?> codec,
  Object? data, {
  BoxConflict? conflict,
  String? device,
  int? at,
}) {
  final box = _box(page, boxId);
  if (box == null || box.isSealed || box.typeId != codec.typeId) return page;
  // Newer data than the codec reads: committing would rewrite it through the
  // older codec and downgrade it.
  if (box.dataVersion > codec.dataVersion) return page;
  final c = _pick(box, conflict);
  if (c == null) return page;
  // The settings are those of both versions merged, whatever the merged data
  // carried (0239).
  var kept = data;
  final otherBox = _otherOf(c, boxId);
  final hasSettings = codec.hasBoxSettings;
  final mine = hasSettings ? _decoded(box, codec) : null;
  final theirs = hasSettings ? _decoded(otherBox, codec) : null;
  if (mine != null && theirs != null) {
    final m = mergeBoxSettingsTwoWay(codec.boxSettings(mine), codec.boxSettings(theirs));
    if (m.ok) kept = codec.withBoxSettings(data, m.value) ?? data;
  }
  final next = commitBox(
    box,
    codec,
    kept,
    device: device,
    at: at,
  ).withConflicts(_recordsOnceSettled(page, box, c, live: [box, ?otherBox]));
  return page.replaceNode(next);
}

/// Clears the `landed` marker of a box ("Leave it here", or after it moved).
NotedPage clearLanded(NotedPage page, String boxId) {
  final box = _box(page, boxId);
  if (box == null) return page;
  return page.replaceNode(box.withoutLanded());
}
