// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../box_api/box_codec.dart';
import '../box_api/codec_registry.dart';
import '../json/raw_json.dart';
import '../model/bounds.dart';
import '../model/ids.dart';
import '../model/managed_layout.dart';
import '../model/page.dart';
import 'conflict_copy.dart' show recordedForm, sameBoxContent, sameBoxVersion;
import 'conflict_records.dart';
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
///   neither), and the other, when its content differs, is recorded in its
///   `conflicts` ([sealedKeep]).
/// - Geometry, fixed height and the label: last write wins. Theirs is taken
///   when mine is unchanged; if both changed, mine is kept (the next save is
///   the later write). A sealed result keeps its own label. The box's codec
///   can then fit the chosen content and bounds to each other
///   ([BoxCodec.mergeFrame]).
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
/// A recorded version has no conflicts of its own: those are combined into the
/// box's, each version once ([flatRecords]).
///
/// Nodes this device can't run, and nodes Noted doesn't own, are never
/// decoded. Anything that ends up unchanged is the original node, so it is
/// written back verbatim.
///
/// A recorded version this build can't read is never combined: before the
/// result is published or shown, the caller asks [mergeLosesRecord] and refuses
/// a merge that drops one, or that nests deeper than the page reader goes.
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
  final meta = mergeMeta(base.meta, mine.meta, theirs.meta);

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
      final (node, isConflict) = _mergeBox(b as BoxRecord?, m, t, codecs, theirsTime, managed: meta.isManaged);
      // The same fields as in the file, in another order, are no change: two
      // devices that each keep their own order would save in turn for ever.
      out.add(_sameButOrder(node.fields, t.fields) ? t : node);
      if (isConflict) conflicted.add(m.id);
      continue;
    }
    // Nodes that can't be compared by revision: compare the text.
    if (_same(m, t) || (b != null && _same(b, t))) {
      out.add(m);
    } else if (b != null && _same(b, m)) {
      out.add(t);
    } else if (m is BoxRecord) {
      final other = BoxConflict.other(node: t.toRaw(), at: theirsTime, device: t is BoxRecord ? t.device : null);
      out.add(m.withConflicts(flatRecords(m, [...m.conflicts, other])));
      conflicted.add(m.id);
    } else {
      // Mine is a node Noted doesn't own and both changed it: keep mine and
      // keep theirs (a foreign node or a box) as a copy under a new id beside
      // it, as the conflict-copy merge does, so nothing is lost. A foreign
      // node that isn't a JSON object can't take an id and is kept as it is.
      out.add(m);
      out.add(switch (t) {
        ForeignNode() => t.copyWithId(newId()) ?? t,
        BoxRecord() => markLanded
            ? markLandedIfOverlapping(t.withId(newId()), [m], mergeTime: theirsTime)
            : t.withId(newId()),
      });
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
    _sameButOrder(meta.fields, theirs.meta.fields) ? theirs.meta : meta,
    out,
  );
  return PageMerge(merged, conflicted);
}

/// The base for merging [theirs] into a page whose save of [sent], made from
/// [base], gave no answer: it may have landed before [theirs] replaced it. What
/// a merge settles by the last write (header and top-level fields, bounds,
/// layout, fixed height, label, order) has [sent]'s value where [theirs]
/// changed it, so the sent change is not written over a newer one; a field
/// [theirs] left as it was in [base] keeps [base]'s, and the change is saved
/// again. A box only [sent] added and [theirs] holds proves that [sent] landed,
/// and is its base. Content that both changed stays [base]'s: a conflict keeps
/// both versions.
NotedPage mergeBaseInDoubt(NotedPage base, NotedPage sent, NotedPage theirs) {
  RawObject fields(RawObject b, RawObject s, RawObject t, Set<String> skip) {
    var out = b;
    for (final k in {for (final (k, _) in b.entries) k, for (final (k, _) in t.entries) k}) {
      if (skip.contains(k) || t[k] == b[k]) continue;
      final v = s[k];
      out = v == null ? out.remove(k) : out.set(k, v);
    }
    return out;
  }

  final nodes = <CanvasNode>[];
  for (final b in base.nodes) {
    final s = sent.node(b.id), t = theirs.node(b.id);
    if (b is! BoxRecord || s is! BoxRecord || t is! BoxRecord) {
      nodes.add(b);
      continue;
    }
    var r = b;
    if (t.bounds != b.bounds || t.rawLayout != b.rawLayout) r = r.withBounds(s.bounds).withRawLayout(s.rawLayout);
    if (t.fixedHeight != b.fixedHeight) r = r.withFixedHeight(s.fixedHeight);
    if (!r.isSealed && t.rawLabel?.text != b.rawLabel?.text) r = r.withRawLabel(s.rawLabel);
    nodes.add(r);
  }
  final common = {
    for (final n in base.nodes)
      if (sent.node(n.id) != null && theirs.node(n.id) != null) n.id,
  };
  List<String> order(NotedPage p) => [
    for (final n in p.nodes)
      if (common.contains(n.id)) n.id,
  ];
  if (!sameIds(order(theirs), order(base))) reorderLike(nodes, common, order(sent));
  for (final s in sent.nodes) {
    if (s is BoxRecord && base.node(s.id) == null && theirs.node(s.id) != null) nodes.add(s);
  }
  return NotedPage.fromParts(
    fields(base.top, sent.top, theirs.top, const {'nodes', 'noted'}),
    PageMeta.tryRead(fields(base.meta.fields, sent.meta.fields, theirs.meta.fields, const {'pageId', 'format'})) ?? base.meta,
    nodes,
  );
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

// Whether [a] and [b] have the same fields with the same text, in any order, also
// in a box's `noted` header. A name that is there twice counts as a difference.
bool _sameButOrder(RawObject a, RawObject b) {
  if (a.entries.length != b.entries.length) return false;
  final other = {for (final (k, v) in b.entries) k: v};
  if (other.length != b.entries.length || {for (final (k, _) in a.entries) k}.length != other.length) return false;
  for (final (k, v) in a.entries) {
    final o = other[k];
    if (o == null) return false;
    if (v.text == o.text) continue;
    if (k != 'noted' || !v.isObject || !o.isObject) return false;
    if (!_sameButOrder(RawObject.parse(v.text), RawObject.parse(o.text))) return false;
  }
  return true;
}

// Which of two boxes in one version has the later stamps; the rest only settles it.
int _stampOrder(BoxRecord a, BoxRecord b) {
  final at = (a.editedAt ?? 0).compareTo(b.editedAt ?? 0);
  if (at != 0) return at;
  final device = (a.device ?? '').compareTo(b.device ?? '');
  return device != 0 ? device : (a.baseRev ?? '').compareTo(b.baseRev ?? '');
}

// Unchanged for the delete rule: the same, or moved only by a reflow (N1).
bool _unchanged(CanvasNode a, CanvasNode b) => _same(a, b) || onlyReflowMoved(a, b);

(BoxRecord, bool) _mergeBox(
  BoxRecord? b,
  BoxRecord m,
  BoxRecord t,
  CodecRegistry codecs,
  int theirsTime, {
  required bool managed,
}) {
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
    final keep = sealedKeep(m, t);
    final other = identical(keep, m) ? t : m;
    r = withStickySeal(keep, other);
    if (contentDiffers(keep, other)) {
      isConflict = true;
      recordOther = other;
    }
  } else if (!theirsChanged) {
    r = m;
  } else if (!mineChanged) {
    r = t;
  } else if (sameBoxVersion(m, t)) {
    // The same edit on both sides (the file has this device's own save): one
    // version, never recorded as a conflict with itself.
    r = m;
  } else if (sameBoxContent(m, t)) {
    // The same under two revisions (a version chosen in a conflict has one of
    // its own, 0120; an older build keeps the chosen version's). Theirs, so that
    // nothing is left to save and two devices don't put back each other's.
    r = t;
  } else if (reciprocalBases(m, t)) {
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

  // One version made on two devices, each over another one or at another time (the
  // same choice in a conflict, the same merge): every device takes the same one's
  // stamps, or each would write its own back.
  if (!sealed &&
      sameBoxVersion(m, t) &&
      sameBoxVersion(r, m) &&
      (m.baseRev != t.baseRev || m.editedAt != t.editedAt || m.device != t.device)) {
    r = _stampOrder(m, t) < 0 ? t : m;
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
  if (!sealed && b != null) r = _mergeFrame(b, m, t, r, codecs, managed: managed);
  r = r.withFixedHeight(b != null && m.fixedHeight == b.fixedHeight ? t.fixedHeight : m.fixedHeight);

  // The label: three-way like fixed height; a sealed result keeps its own.
  if (!sealed) r = r.withRawLabel(mergedLabel(b, m, t));

  // The conflicts field is core-owned: a three-way choice like the rest.
  final mc = m.conflicts;
  final tc = t.conflicts;
  final bc = b?.conflicts ?? const <BoxConflict>[];
  final List<BoxConflict> want;
  if (_sameList(mc, bc)) {
    want = tc;
  } else if (_sameList(tc, bc)) {
    want = mc;
  } else {
    want = [
      ...mc,
      for (final c in tc)
        if (!holdsRecord(mc, c)) c,
    ];
  }
  if (!_sameList(want, r.conflicts)) r = r.withConflicts(flatRecords(r, want));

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

  if (isConflict) {
    final o = recordOther ?? t;
    // Its own records are in [want] already, but for those settled on this side.
    final other = BoxConflict.other(node: recordedForm(o, within: r), at: theirsTime, device: o.device);
    if (!r.conflicts.any((c) => c.node == other.node)) {
      r = r.withConflicts(flatRecords(r, [...r.conflicts, other]));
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

/// [r], the merged box with its content and bounds chosen, as its codec fits
/// the two to each other ([BoxCodec.mergeFrame]); [r] itself when the codec
/// has no answer or this device can't decode a version.
BoxRecord _mergeFrame(
  BoxRecord b,
  BoxRecord m,
  BoxRecord t,
  BoxRecord r,
  CodecRegistry codecs, {
  required bool managed,
}) {
  // One side is the base: the box is the other side's, nothing was combined.
  if (_same(m, b) || _same(t, b)) return r;
  if (sameBoxContent(m, b) && sameBoxContent(t, b)) return r;
  if (b.typeId != r.typeId || m.typeId != r.typeId || t.typeId != r.typeId) return r;
  final codec = codecs.codecFor(r.typeId);
  if (codec == null) return r;
  final rb = codecs.resolve(b);
  final rm = codecs.resolve(m);
  final rt = codecs.resolve(t);
  final rr = codecs.resolve(r);
  if (rb is! LiveBox || rm is! LiveBox || rt is! LiveBox || rr is! LiveBox) return r;
  try {
    final fit = codec.mergeFrame(
      base: rb.data,
      baseBounds: b.bounds,
      mine: rm.data,
      mineBounds: m.bounds,
      theirs: rt.data,
      theirsBounds: t.bounds,
      merged: rr.data,
      mergedBounds: r.bounds,
      positionFromLayout: m.rawLayout != t.rawLayout,
    );
    if (fit == null) return r;
    var out = r;
    if (RawJson.encode(codec.encode(fit.data)) != RawJson.encode(codec.encode(rr.data))) {
      out = commitBox(r, codec, fit.data, device: r.device, at: r.editedAt);
      // A revision this merge minted was never saved: the base stays the one
      // it was minted from.
      if (r.rev != m.rev && r.rev != t.rev) {
        out = out.withLayoutRestored(
          out.rawLayout,
          rev: r.baseRev == m.rev ? mergedRev(m.rev, t.rev, contentHash(out)) : out.rev,
          baseRev: r.baseRev,
        );
      }
    }
    // While the box still fits its columns, the layout places it.
    final layout = r.layout;
    if (managed && layout != null && !layout.pinned) {
      final placed = out.withBounds(Bounds(r.bounds.x, r.bounds.y, fit.bounds.width, fit.bounds.height));
      if (!layoutMismatch(placed, layout)) return placed;
    }
    return out.withBounds(fit.bounds);
  } on Object {
    return r;
  }
}

/// [m] with the merged [data]. When a side already stores exactly that, its
/// saved text, picture and stamps are kept: the device that wrote it may have
/// built the text with what isn't in the data (a chart's rows), which
/// [commitBox] here would lose.
BoxRecord _committed(BoxRecord m, BoxRecord t, BoxCodec<Object?> codec, Object? data) {
  final raw = RawJson.encode(codec.encode(data));
  final same = [
    for (final x in [m, t])
      if (x.dataVersion == codec.dataVersion && x.data == raw) x,
  ];
  if (same.isEmpty) return _merged(m, t, commitBox(m, codec, data));
  final side = same.reduce(laterSavedText);
  return _merged(m, t, m.withContent(
    data: raw,
    dataVersion: codec.dataVersion,
    snapshotText: side.snapshotText,
    picture: side.rawPicture,
    newRev: newId(),
    device: side.device,
    at: side.editedAt,
  ));
}

// [r], merged from [m] and [t], under the revision that says so ([mergedRev]).
BoxRecord _merged(BoxRecord m, BoxRecord t, BoxRecord r) =>
    r.withLayoutRestored(r.rawLayout, rev: mergedRev(m.rev, t.rev, contentHash(r)), baseRev: m.rev);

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
    if (result is Merged<Object?>) return _committed(m, t, codec, result.data);
  } on Object {
    return null;
  }
  return null;
}
