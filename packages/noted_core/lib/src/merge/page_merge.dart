// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../box_api/box_codec.dart';
import '../box_api/codec_registry.dart';
import '../model/ids.dart';
import '../model/managed_layout.dart';
import '../model/page.dart';
import 'merge_rules.dart';
import 'page_issues.dart';

/// The outcome of [mergePage].
final class PageMerge {
  const PageMerge(this.page, this.conflictedIds);

  /// The merged page.
  final NotedPage page;

  /// Boxes that this merge marked conflicted (0020): their other version is
  /// recorded in the box's `conflicts`.
  final Set<String> conflictedIds;
}

/// Three-way merge of a page that changed on disk while it was open (0020).
///
/// [base] is the page as last read from or written to disk by this app,
/// [mine] the page in memory and [theirs] the new file; [theirsTime] is when
/// [theirs] was saved (ms since the epoch). Per node:
///
/// - Content (data, version, snapshot, `rev`): the side that changed wins; if
///   both changed, the box's codec merges them when this device can run it,
///   otherwise the box is conflicted: mine is kept and the other version is
///   recorded in its `conflicts`.
/// - A box sealed on either side: the result is sealed and never
///   codec-merged; the side whose `rev` is its seal's is kept (mine if both or
///   neither), and the other, when its content differs or it is a sealed version
///   with another seal, is recorded in its `conflicts` ([sealedKeep]). Of two
///   sealed versions the one [theirs] shows is taken when mine shows the base's
///   and still records it, or [theirs] records mine, so two devices end up with
///   one page. The other is recorded, since a page where it was settled looks
///   like one of before the merge; only where [theirs] is still the base's does
///   mine's own choice let it go.
/// - Geometry, fixed height and the label: last write wins. Theirs is taken
///   when mine is unchanged; if both changed, mine is kept (the next save is
///   the later write). A sealed result keeps its own label.
/// - Added on one side: kept. Removed on one side: removed if the other side
///   is unchanged, otherwise the changed box is kept and flagged `deleted`.
/// - Order of the nodes (stacking): theirs if only theirs reordered the nodes
///   both sides have, else mine.
/// - Page header and other top-level fields: per field, theirs if mine is
///   unchanged, else mine.
///
/// A box added only on the [theirs] side that overlaps a box the other side
/// couldn't see there is marked landed (see [markLandedIfOverlapping]); pass
/// [markLanded] false to skip that (the recovery merge).
///
/// Nodes this device can't run, and nodes Noted doesn't own, are never
/// decoded. Anything that ends up unchanged is the original node, so it is
/// written back verbatim.
///
/// A recorded version this build can't read is never combined: before the
/// result is published or shown, the caller asks [mergeLosesRecord] and refuses
/// a merge that drops one.
PageMerge mergePage(
  NotedPage base,
  NotedPage mine,
  NotedPage theirs,
  CodecRegistry codecs, {
  required int theirsTime,
  bool markLanded = true,
}) {
  final baseById = {for (final n in base.nodes) n.id: n};
  final theirsById = {for (final n in theirs.nodes) n.id: n};
  final mineIds = {for (final n in mine.nodes) n.id};
  final conflicted = <String>{};
  final out = <CanvasNode>[];

  for (final m in mine.nodes) {
    final b = baseById[m.id];
    final t = theirsById[m.id];
    if (t == null) {
      if (b == null) {
        out.add(m); // added here
        continue;
      }
      if (_unchanged(b, m)) continue; // removed there, unchanged here
      if (m is BoxRecord) {
        out.add(m.withConflict(BoxConflict.deleted(at: theirsTime)));
        conflicted.add(m.id);
      } else {
        out.add(m);
      }
      continue;
    }
    if (m is BoxRecord && t is BoxRecord && (b == null || b is BoxRecord)) {
      final (node, isConflict) = _mergeBox(b as BoxRecord?, m, t, codecs, theirsTime);
      out.add(node);
      if (isConflict) conflicted.add(m.id);
      continue;
    }
    // Nodes that can't be compared by revision: compare the text.
    if (_same(m, t) || (b != null && _same(b, t))) {
      out.add(m);
    } else if (b != null && _same(b, m) && !(m is BoxRecord && isSealedVersion(m))) {
      out.add(t);
    } else if (m is BoxRecord) {
      // Also a sealed version unchanged here: a node in its place doesn't record it.
      final other = BoxConflict.other(node: t.toRaw(), at: theirsTime, device: t is BoxRecord ? t.device : null);
      out.add(m.conflicts.any((k) => k.node == other.node) ? m : m.withConflict(other));
      conflicted.add(m.id);
    } else {
      // Mine is a node Noted doesn't own and both changed it: keep mine and
      // keep theirs (a foreign node or a box) as a copy under a new id beside
      // it, as the conflict-copy merge does, so nothing is lost. A foreign
      // node that isn't a JSON object can't take an id and is kept as it is.
      out.add(m);
      switch (t) {
        case ForeignNode():
          out.add(t.copyWithId(newId()) ?? t);
        case BoxRecord():
          final moved = underNewId(t, at: theirsTime);
          out.add(markLanded ? markLandedIfOverlapping(moved, [m], mergeTime: theirsTime) : moved);
          if (isSealedVersion(t) && !holdsBoxVersion(moved, t)) conflicted.add(moved.id);
      }
    }
  }

  _takeTheirOrder(base, mine, theirs, out);

  // Nodes only theirs has: new there, or removed here. A box new there that
  // overlaps a box the other side couldn't see in that place (one theirs
  // doesn't have, or has elsewhere) is marked landed.
  final existing = markLanded ? nodesUnseenBy(out, theirs) : const <CanvasNode>[];
  for (var i = 0; i < theirs.nodes.length; i++) {
    final t = theirs.nodes[i];
    if (mineIds.contains(t.id)) continue;
    final b = baseById[t.id];
    CanvasNode add = t;
    if (b == null && t is BoxRecord) {
      add = markLandedIfOverlapping(t, existing, mergeTime: theirsTime);
    }
    if (b != null) {
      if (_unchanged(b, t)) continue; // removed here, unchanged there
      if (t is BoxRecord) {
        add = t.withConflict(BoxConflict.deleted(at: theirsTime));
        conflicted.add(t.id);
      }
    }
    var at = 0;
    for (var j = i - 1; j >= 0; j--) {
      final k = out.indexWhere((n) => n.id == theirs.nodes[j].id);
      if (k >= 0) {
        at = k + 1;
        break;
      }
    }
    out.insert(at, add);
  }

  final merged = NotedPage.fromParts(
    mergeTop(base.top, mine.top, theirs.top),
    mergeMeta(base.meta, mine.meta, theirs.meta),
    out,
  );
  return PageMerge(merged, conflicted);
}

/// The order of the nodes (their stacking) is a change too: when only theirs
/// reordered the nodes both sides still have from [base], [out] takes theirs'
/// order for them. When mine reordered them (also when both did), mine's
/// order stays: its next save is the later write. Positional ids (a node with
/// no id of its own, or a repeated one) are matched by position like everywhere
/// else in the merge.
void _takeTheirOrder(NotedPage base, NotedPage mine, NotedPage theirs, List<CanvasNode> out) {
  final inMine = {for (final n in mine.nodes) n.id};
  final inTheirs = {for (final n in theirs.nodes) n.id};
  final inOut = {for (final n in out) n.id};
  final common = {
    for (final n in base.nodes)
      if (inMine.contains(n.id) && inTheirs.contains(n.id) && inOut.contains(n.id)) n.id,
  };
  List<String> only(Iterable<CanvasNode> nodes) => [
    for (final n in nodes)
      if (common.contains(n.id)) n.id,
  ];
  final b = only(base.nodes);
  final m = only(mine.nodes);
  final t = only(theirs.nodes);
  final o = only(out);
  if (o.length != common.length) return;
  if (sameIds(m, b) && !sameIds(t, b)) reorderLike(out, common, t);
}

bool _same(CanvasNode a, CanvasNode b) => a.toRaw() == b.toRaw();

// Unchanged for the delete rule: the same, or moved only by a reflow (N1).
bool _unchanged(CanvasNode a, CanvasNode b) => _same(a, b) || onlyReflowMoved(a, b);

(CanvasNode, bool) _mergeBox(
  BoxRecord? b,
  BoxRecord m,
  BoxRecord t,
  CodecRegistry codecs,
  int theirsTime,
) {
  if (m.toRaw() == t.toRaw()) return (m, false);
  // Only the recorded versions changed there: theirs is taken as it is, with
  // the entries this build can't read.
  if (b != null && m.toRaw() == b.toRaw() && _sameButRecords(t, b)) return (t, false);

  // A rev is only a field in the file: equal revs with other content come
  // from another editor, so the content is compared too (0199).
  bool contentDiffers(BoxRecord x, BoxRecord y) => x.rev != y.rev || !sameBoxContent(x, y);

  // Against the base, a side whose content is the base's is unchanged whatever
  // its rev: a layout change mints a rev and nothing else, so it must not look
  // like a content edit that conflicts with a real one.
  bool changedFromBase(BoxRecord x, BoxRecord base) => !sameBoxContent(x, base);

  // A side that changed content but kept base's rev was edited outside Noted
  // (an edit in Noted always mints a rev). The codec sees only `data`, so it
  // must not merge such an edit away (S1).
  bool keptRevChanged(BoxRecord x, BoxRecord base) => x.rev == base.rev && !sameBoxContent(x, base);

  final mineChanged = b == null ? contentDiffers(m, t) : changedFromBase(m, b);
  final theirsChanged = b == null ? mineChanged : changedFromBase(t, b);

  BoxRecord r;
  var isConflict = false;
  // Either side sealed: the result is sealed (the seal is sticky) and is
  // never codec-merged. The certified side is kept whole, label included; a
  // differing other side is recorded as a conflict, never dropped.
  final sealed = m.isSealed || t.isSealed;
  BoxRecord? recordOther;
  if (sealed) {
    // Two sealed versions of one box (sealed on two devices). A page where the
    // other device chose one looks like a page of before the merge, so neither
    // is let go on the base's word alone. Theirs is shown when it records the
    // one shown here, or this side still records theirs (nothing was chosen
    // here); the one that isn't shown is recorded. Not one chosen against here
    // while the arriving page is still the base's.
    final two = b != null && isSealedVersion(m) && isSealedVersion(t) && !holdsBoxVersion(m, t);
    final shownThere = two && holdsBoxVersion(b, m) && (recordsVersion(t, m) || recordsVersion(b, t) && recordsVersion(m, t));
    final settledHere = two && !shownThere && holdsBoxVersion(b, t) && recordsVersion(b, m) && recordsVersion(t, m);
    final keep = shownThere ? t : sealedKeep(m, t);
    final other = identical(keep, m) ? t : m;
    r = withStickySeal(keep, other);
    // The same content under another seal, or none, isn't the sealed version.
    final sealLost = isSealedVersion(other) && !holdsBoxVersion(r, other);
    if (!settledHere && (contentDiffers(keep, other) || sealLost)) {
      isConflict = !shownThere; // there, only when it has to be recorded below
      recordOther = other;
    }
  } else if (!theirsChanged) {
    r = m;
  } else if (!mineChanged) {
    r = t;
  } else if (reciprocalBases(m, t) && !sameBoxContent(m, t)) {
    // Both changed and each names the other as its base: neither is newer, so
    // the codec, which sees only `data`, doesn't merge them.
    r = m;
    isConflict = true;
  } else {
    final merged = b != null && (keptRevChanged(m, b) || keptRevChanged(t, b)) ? null : _mergeContent(b, m, t, codecs);
    if (merged != null) {
      r = merged;
    } else {
      r = m;
      isConflict = true;
    }
  }

  // Geometry and the layout it comes with, and fixed height: last write wins
  // (the layout rules are in [mergeBoxGeometry]).
  r = mergeBoxGeometry(b, m, t, r);
  if (!sealed && b != null && !changedFromBase(m, b) && !changedFromBase(t, b)) {
    // No content changed: the revision goes with the layout that won, since a
    // layout change is what minted it.
    var taken = false;
    for (final x in [m, t]) {
      if (x.rev != b.rev && x.rawLayout == r.rawLayout) {
        r = r.withLayoutRestored(r.rawLayout, rev: x.rev, baseRev: x.baseRev);
        taken = true;
        break;
      }
    }
    // A layout neither side had (a marker stripped in the merge): a fresh rev,
    // so an older build sees the change (B1).
    if (!taken && r.rawLayout != m.rawLayout && r.rawLayout != t.rawLayout) {
      r = r.withLayoutChange(r.rawLayout, newRev: newId());
    }
  }
  if (!sealed && b != null && changedFromBase(m, b) != changedFromBase(t, b)) {
    // One side edited the content, the other only changed the layout: the
    // result has the editor's rev with the other side's layout, which an older
    // build (taking a record only when rev or content changed) would not see.
    // A fresh rev, based on the content's, makes it a change (B1).
    final editor = changedFromBase(m, b) ? m : t;
    if (r.rawLayout != editor.rawLayout) {
      r = r.withLayoutChange(r.rawLayout, newRev: newId());
    }
  }
  r = r.withFixedHeight(b != null && m.fixedHeight == b.fixedHeight ? t.fixedHeight : m.fixedHeight);

  // The label: three-way like fixed height; a sealed result keeps its own.
  if (!sealed) r = r.withRawLabel(mergedLabel(b, m, t));

  // The conflicts field is core-owned: a three-way choice like the rest.
  final mc = m.conflicts;
  final tc = t.conflicts;
  final bc = b?.conflicts ?? const <BoxConflict>[];
  List<BoxConflict> want;
  if (_sameList(mc, bc)) {
    // Theirs, with the sealed versions recorded here that a page showing another
    // version has nowhere: it may be older than their record.
    want = isSealedVersion(m) && !holdsBoxVersion(t, m) ? [...tc, ...sealedRecordsMissing(m, t)] : tc;
  } else if (_sameList(tc, bc)) {
    want = mc;
  } else {
    want = [
      ...mc,
      for (final c in tc)
        if (!mc.contains(c)) c,
    ];
  }
  // One that records the sealed version the result is itself says nothing.
  if (sealed) want = [for (final c in want) if (!recordsOwnVersion(r, c)) c];
  if (!_sameList(want, r.conflicts)) r = r.withConflicts(want);

  // The landed marker is core-owned too, a three-way choice: theirs if mine
  // is unchanged from base, else mine (a clear or a new marker made here).
  final ml = m.noted['landed'];
  final tl = t.noted['landed'];
  final bl = b?.noted['landed'];
  final wantL = ml?.text == bl?.text ? tl : ml;
  if (wantL?.text != r.noted['landed']?.text) {
    final l = wantL == null ? null : BoxLanded.tryRead(wantL);
    r = l == null ? r.withoutLanded() : r.withLanded(l);
  }

  if (isConflict || recordOther != null) {
    final o = recordOther ?? t;
    final node = isSealedVersion(o) ? sealedNode(o) : o.toRaw();
    if (lacksRecord(r, o, node)) {
      r = r.withConflict(BoxConflict.other(node: node, at: theirsTime, device: o.device));
      isConflict = true;
    }
  }
  return (r, isConflict);
}

bool _sameButRecords(BoxRecord a, BoxRecord b) =>
    a.withoutConflicts().fields.toRaw() == b.withoutConflicts().fields.toRaw();

bool _sameList(List<BoxConflict> a, List<BoxConflict> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Merges the content of a box both sides changed, through its codec; null
/// if this device can't or the codec reports a conflict.
BoxRecord? _mergeContent(BoxRecord? b, BoxRecord m, BoxRecord t, CodecRegistry codecs) {
  if (b == null || b.typeId != m.typeId || t.typeId != m.typeId) return null;
  final codec = codecs.codecFor(m.typeId);
  if (codec == null) return null;
  final rb = codecs.resolve(b);
  final rm = codecs.resolve(m);
  final rt = codecs.resolve(t);
  if (rb is! LiveBox || rm is! LiveBox || rt is! LiveBox) return null;
  try {
    final result = codec.merge(rb.data, rm.data, rt.data);
    if (result is Merged<Object?>) return commitBox(m, codec, result.data);
  } on Object {
    return null;
  }
  return null;
}
