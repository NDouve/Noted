// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import '../ai/ai_access.dart';
import '../box_api/codec_registry.dart';
import '../format/conflict_names.dart';
import '../json/raw_json.dart';
import '../model/bounds.dart';
import '../model/ids.dart';
import '../model/managed_layout.dart';
import '../model/page.dart';
import 'held_version.dart';
import 'merge_rules.dart';
import 'page_issues.dart';
import 'page_merge.dart';

export '../format/conflict_names.dart';

/// The file names a sync client may have renamed [fileName] from, when it
/// keeps both copies of a file changed on two machines (unverified naming; the
/// table is in `format/conflict_names.dart`): OneDrive appends a hyphen and the
/// computer name, Drive for desktop ` (1)`, Nextcloud ` (conflicted copy ...)`,
/// older ownCloud `_conflict-...`, Finder-style ` 2`, and combinations of these.
///
/// Returns the candidate original file names, the shortest stem first; the
/// caller checks which candidate exists and holds the same page. Empty if
/// [fileName] doesn't have the shape.
List<String> conflictCopyOriginalNames(String fileName, {String extension = '.canvas'}) {
  if (!fileName.endsWith(extension)) return const [];
  final stem = fileName.substring(0, fileName.length - extension.length);
  return [for (final s in conflictCopyOriginalStems(stem)) '$s$extension'];
}

/// A file name for a conflict copy of [fileName], in the shape
/// [conflictCopyOriginalNames] recognises: `<stem>-<label>-<unique><extension>`
/// (e.g. `3f2a-conflict-9c1d07ab.canvas`). [fileName] has no folder part.
/// [extension] is the ending kept after the added part ('' for none); it is
/// split off [fileName] first when it ends with it. [label] holds letters and
/// digits only. The result is not checked against existing files: publish it
/// exclusively and ask again (a new random part) when it is taken.
String conflictCopyName(
  String fileName, {
  String label = 'conflict',
  String extension = '.canvas',
  Random? random,
}) {
  assert(RegExp(r'^[A-Za-z0-9]+$').hasMatch(label));
  final hasExt = extension.isNotEmpty && fileName.endsWith(extension);
  final stem = hasExt ? fileName.substring(0, fileName.length - extension.length) : fileName;
  final unique = (random ?? _nameRandom).nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
  return '$stem-$label-$unique${hasExt ? extension : ''}';
}

final Random _nameRandom = Random.secure();

/// Merges a sync client's conflict copy of a page into the [original] page
/// file (same page id), box by box.
///
/// There is no common base, so what each side did to a box is derived from
/// content revisions (0020), by [heldVersion]. Per box:
///
/// - the same version (revision, content and seal), or the original already
///   holds the copy's (it is the same version or was edited from it): the
///   original is kept.
/// - the copy holds the original's version, or was edited from it
///   (`baseRev`, both with a `rev`, no cycle), and the original doesn't hold
///   the copy's: the copy's box is taken.
/// - otherwise both changed: without a base the box codec can't merge, so the
///   original is kept and the copy's version is recorded in the box's
///   `conflicts` (at [copyTime], ms since the epoch).
///
/// A box only one side has is kept (without a base there is no telling it
/// was deleted). Recorded conflicts of both sides are combined. Geometry
/// follows the content choice. A box only the copy has that overlaps a box
/// the copy doesn't have in that place is marked landed; a landed marker on
/// either side's version is kept. The page header and other top-level fields are
/// the original's, except the AI access (`ai`): the stricter of the two
/// ([stricterAiAccess]; [topOfChain]: the page is in no binder and has no
/// parent). A node that isn't a JSON object can't take an id, so when
/// it differs from the other side's at the same place both are kept as they
/// are. [codecs] is unused for now and kept so the signature can
/// grow a codec-level merge.
///
/// [forRecovery] is the replay of a kept version (0120: the recovery merge never
/// marks): no new landed marker is set, while one already on either side is
/// kept, and a version recorded in a box's `conflicts` has no `conflicts` of its
/// own (those are combined separately), so a repeat merge doesn't nest.
PageMerge mergeConflictCopy(
  NotedPage original,
  NotedPage copy,
  CodecRegistry codecs, {
  required int copyTime,
  required bool topOfChain,
  bool forRecovery = false,
}) {
  final copyById = {for (final n in copy.nodes) n.id: n};
  final originalIds = {for (final n in original.nodes) n.id};
  final conflicted = <String>{};
  final held = _heldCopyNodes(original, copy);
  final out = <CanvasNode>[];

  for (final o in original.nodes) {
    final c = copyById[o.id];
    if (c == null || o.toRaw() == c.toRaw()) {
      out.add(o);
      continue;
    }
    if (o is BoxRecord && c is BoxRecord) {
      final beside = <CanvasNode>[];
      final (node, isConflict) = _mergeBox(o, c, copyTime, forRecovery, beside);
      out.add(node);
      out.addAll(beside);
      if (isConflict) conflicted.add(o.id);
    } else if (o is BoxRecord) {
      // The copy's node isn't a Noted box: keep it as a conflicting version.
      // Not again when an earlier merge recorded this node (a field that isn't
      // an array is never rewritten: the version goes beside the box).
      final added = addConflictEntries(o, [BoxConflict.other(node: c.toRaw(), at: copyTime)]);
      out.add(added.box);
      out.addAll(added.beside);
      conflicted.add(o.id);
    } else {
      // A node Noted doesn't own differs: keep both, nothing is dropped.
      out.add(o);
      // Not again if an earlier merge of this copy already kept this version.
      if (!held.contains(c)) {
        out.add(switch (c) {
          // A node that isn't a JSON object can't take an id: kept as it is.
          ForeignNode() => c.copyWithId(newId()) ?? c,
          BoxRecord() =>
            forRecovery
                ? c.withId(newId())
                : markLandedIfOverlapping(c.withId(newId()), [o], mergeTime: copyTime),
        });
      }
    }
  }

  // Nodes only the copy has, placed after the node that precedes them there.
  // A box that overlaps a box already on the page is marked landed.
  // (the original's boxes the copy doesn't have, or has elsewhere: ones the
  // copy could see in the same place don't count).
  final existing = nodesUnseenBy(out, copy);
  for (var i = 0; i < copy.nodes.length; i++) {
    var c = copy.nodes[i];
    if (originalIds.contains(c.id)) continue;
    if (c is BoxRecord && !forRecovery) c = markLandedIfOverlapping(c, existing, mergeTime: copyTime);
    if (c is ForeignNode && _synthetic(c)) {
      // Its id came from its position or a repeat: on read-back it could take
      // over a node with the same real id, so a JSON object gets a new id.
      // Not again if an earlier merge of this copy already kept it.
      if (held.contains(c)) continue;
      c = c.copyWithId(newId()) ?? c;
    }
    var at = 0;
    for (var j = i - 1; j >= 0; j--) {
      final k = out.indexWhere((n) => n.id == copy.nodes[j].id);
      if (k >= 0) {
        at = k + 1;
        break;
      }
    }
    out.insert(at, c);
  }

  final meta = stricterAiAccess(original.meta, copy.meta, topOfChain: topOfChain);
  final merged = NotedPage.fromParts(original.top, meta, out);
  return PageMerge(merged, conflicted);
}

(BoxRecord, bool) _mergeBox(BoxRecord o, BoxRecord c, int copyTime, bool forRecovery, List<CanvasNode> beside) {
  final sealed = o.isSealed || c.isSealed;
  BoxRecord r;
  if (sealed) {
    // Sealed on either side: the certified version is kept whole and sealed,
    // the other recorded when it differs; never taken as newer by revision.
    r = sealedKeep(o, c);
  } else {
    // The copy when it holds the original's version (or was edited from it) and
    // the original doesn't hold the copy's; else the original.
    r = versionOf(c, o) != Held.none && versionOf(o, c) == Held.none ? c : o;
  }

  // The side that did not win, taken before r is rebuilt below (a rebuilt r is
  // a new object, so identity can't be asked later).
  final loser = identical(r, o) ? c : o;
  r = withStickySeal(r, loser);
  // A version the kept record doesn't hold is recorded; in a sealed merge
  // anything but the same version is.
  final held = versionOf(r, loser);
  final isConflict = sealed ? held != Held.same : held == Held.none;

  final carried = carryOpaqueConflicts(r, loser);
  if (conflictsOpaque(r) || conflictsOpaque(loser)) {
    // Unreadable conflict content is only ever copied whole (invariant 2): r's
    // field stays as it is, and a loser whose field differs is kept beside as a
    // whole box, raw.
    beside.addAll(carried.beside);
    if (isConflict && carried.beside.isEmpty) {
      final added = addConflictEntries(r, [BoxConflict.other(node: recordedForm(loser, forRecovery), at: copyTime)]);
      r = added.box;
      beside.addAll(added.beside);
    }
  } else {
    // Conflicts already recorded on either side are all kept, every element by
    // its raw bytes, readable or not.
    final have = conflictEntries(r);
    final add = <RawJson>[
      for (final x in conflictEntries(loser))
        if (!have.contains(x)) x,
    ];
    if (isConflict) {
      final other = BoxConflict.other(node: recordedForm(loser, forRecovery), at: copyTime);
      if (!have.followedBy(add).any((x) => BoxConflict.tryRead(x)?.node == other.node)) add.add(other.raw);
    }
    if (add.isNotEmpty) r = withConflictEntries(r, [...have, ...add]);
  }

  // The landed marker has no base either: kept when either side has it.
  if (r.landed == null) {
    final l = loser.landed;
    if (l != null) r = r.withLanded(l);
  }
  return (_mergeLayout(r, o, c), isConflict);
}

// The layout of a box both sides have, with no base, whatever the content rule
// chose (also at the same revision and content): a hold beats the layout (absent
// beats present), a pin beats an unpinned layout, else the original. The side
// that wins brings `layout`, `x`, `y` and `width` together.
BoxRecord _mergeLayout(BoxRecord r, BoxRecord o, BoxRecord c) {
  if (o.rawLayout == c.rawLayout) return r;
  bool pinned(BoxRecord x) => x.layout?.pinned ?? false;
  final BoxRecord w;
  // A malformed layout reads as held, as in [verifyConflictCopyMerge].
  if (o.layout == null) {
    w = o;
  } else if (c.layout == null) {
    w = c;
  } else if (pinned(o)) {
    w = o;
  } else if (pinned(c)) {
    w = c;
  } else {
    w = o;
  }
  final b = w.bounds;
  return r.withRawLayout(w.rawLayout).withBounds(Bounds(b.x, b.y, b.width, r.bounds.height));
}

/// Whether [n] has an id the page reader made up (from its position, or
/// because the id repeats) rather than one in its own `id` field.
bool _synthetic(ForeignNode n) {
  if (!n.raw.isObject) return true;
  try {
    return RawObject.parse(n.raw.text).string('id') != n.id;
  } on FormatException {
    return true;
  }
}

/// The copy's nodes that an earlier merge of this copy already kept in
/// [original], so the next merge adds nothing for them: a node that differs
/// from the original's foreign node at its id, or has a made-up id (see
/// [_synthetic]), and that [original] holds as it is, with another id (a node
/// of a JSON object), or (a box) by revision or content.
///
/// Counted, not just looked for: a node of [original] that the copy has at the
/// same id is already accounted for, and each other node accounts for at most
/// one copy node, so a copy with more equal nodes than the original keeps the
/// rest. The set holds the nodes themselves (by identity).
Set<CanvasNode> _heldCopyNodes(NotedPage original, NotedPage copy) {
  final nodes = original.nodes;
  final copyById = {for (final n in copy.nodes) n.id: n};
  final originalIds = {for (final n in nodes) n.id};
  // The nodes a copy node is accounted for by: those the copy has no node of at
  // the same id (see [_pairedAt]).
  final free = <CanvasNode>[
    for (final n in nodes)
      if (!_pairedAt(n, copyById)) n,
  ];
  final wants = <CanvasNode>[];
  for (final o in nodes) {
    final c = copyById[o.id];
    if (c == null || o is BoxRecord || o.toRaw() == c.toRaw()) continue;
    wants.add(c);
  }
  for (final c in copy.nodes) {
    if (originalIds.contains(c.id) || c is! ForeignNode || !_synthetic(c)) continue;
    wants.add(c);
  }
  // One to one, each tested completely before it is claimed: a box that holds
  // the version and every alternative the copy's box recorded, otherwise
  // skipping the copy's box would drop them.
  final found = heldVersion(
    [for (final c in wants) Want(c, collided: c is BoxRecord && original.node(c.id) is ForeignNode)],
    free,
    use: HeldUse.select,
  );
  final held = Set<CanvasNode>.identity();
  for (var i = 0; i < wants.length; i++) {
    if (found[i].held != Held.none) held.add(wants[i]);
  }
  return held;
}

/// Checks, on the page read back from disk, that the merge of [copy] into
/// [original] lost nothing: every node of both sides is there, each matched to
/// its own node on disk, and for each box both sides have, the saved content is
/// one side's version and the other is either its ancestor (by revision) or
/// recorded in the box's `conflicts`.
///
/// A node Noted doesn't own is matched by its raw text, since its id may be
/// synthetic (from its position): the original's must be there byte for byte,
/// the copy's may also have a new id written into its `id` field, or be
/// recorded in the `conflicts` of the box that has its id. A box only the copy
/// has (or one the original has as a foreign node) is matched by revision or
/// content, as it may have taken a new id.
///
/// Either recorded form of a version (with its own `conflicts`, or bare) counts.
/// The AI access on disk must be at least as strict as either side's
/// ([aiAccessRank] at [topOfChain]).
///
/// Returns null if all is well, otherwise what is missing.
String? verifyConflictCopyMerge(
  NotedPage onDisk,
  NotedPage original,
  NotedPage copy, {
  required bool topOfChain,
}) {
  final rank = aiAccessRank(onDisk.meta, topOfChain: topOfChain);
  if (rank < aiAccessRank(original.meta, topOfChain: topOfChain) ||
      rank < aiAccessRank(copy.meta, topOfChain: topOfChain)) {
    return 'the AI access is looser than one of the merged versions';
  }
  final copyById = {for (final n in copy.nodes) n.id: n};
  final originalById = {for (final n in original.nodes) n.id: n};
  final held = _heldCopyNodes(original, copy); // need no node of their own
  final disk = onDisk.nodes;
  final used = <int>{};
  // Claims the first disk node not yet claimed that passes [test].
  bool take(bool Function(CanvasNode d) test) {
    for (var i = 0; i < disk.length; i++) {
      if (used.contains(i) || !test(disk[i])) continue;
      used.add(i);
      return true;
    }
    return false;
  }

  // Boxes first, by id; a node Noted doesn't own is matched by raw text against
  // a disk node of either kind (a repeated box id reads as a foreign node, but
  // once the merge gave it a new id it reads back as a box).
  for (final o in original.nodes) {
    if (o is! ForeignNode && !take((d) => d is BoxRecord && d.id == o.id)) {
      return 'node ${o.id} is missing';
    }
  }
  for (final o in original.nodes) {
    if (o is ForeignNode && !take((d) => d.toRaw() == o.toRaw())) {
      return 'foreign node ${o.id} is missing or changed';
    }
  }
  // The copy's nodes that need a node of their own on disk: a node Noted
  // doesn't own (matched by its raw text, or recorded on the box at its id), and
  // a box only the copy has, or one whose id holds a foreign node in the
  // original (it took a new id).
  final wants = <Want>[];
  for (final c in copy.nodes) {
    final o = originalById[c.id];
    if (o != null && o.toRaw() == c.toRaw()) continue; // the original's node
    if (c is ForeignNode) {
      if (o is BoxRecord) {
        // Recorded as a conflicting version of the box with its id.
        final d = onDisk.node(o.id);
        if (d is! BoxRecord || heldVersion([Want(c)], [d], use: HeldUse.hold).single.held != Held.recorded) {
          return 'foreign node ${c.id} is missing or changed';
        }
      } else if (!held.contains(c)) {
        wants.add(Want(c));
      }
    } else if (c is BoxRecord && o is! BoxRecord) {
      wants.add(Want(c, collided: o is ForeignNode));
    }
  }
  // One call: each is claimed by its own id, then by the same version (a
  // revision first), then by a disk box that records it. A box held by an
  // earlier merge needs none.
  final free = [
    for (var i = 0; i < disk.length; i++)
      if (!used.contains(i)) disk[i],
  ];
  final found = heldVersion(wants, free, use: HeldUse.hold);
  for (var i = 0; i < wants.length; i++) {
    if (found[i].held != Held.none) continue;
    final c = wants[i].node;
    if (c is BoxRecord) {
      if (!held.contains(c)) return 'box ${c.id} is missing';
    } else {
      return 'foreign node ${c.id} is missing or changed';
    }
  }
  // A sibling the merge kept whole beside a box (a version whose unreadable
  // conflict content could not go on the kept box) is a disk node left over
  // after the claims above that equals the source box but for its id; each is
  // claimed once.
  final claimedBy = {for (final h in found) ?h.at};
  final siblings = <int>{};
  bool sibling(BoxRecord x) {
    for (var i = 0; i < free.length; i++) {
      final s = free[i];
      if (claimedBy.contains(i) || siblings.contains(i) || s is! BoxRecord || s.id == x.id) continue;
      if (s.withId(x.id).toRaw() != x.toRaw()) continue;
      siblings.add(i);
      return true;
    }
    return false;
  }

  for (final o in original.nodes) {
    final c = copyById[o.id];
    if (c == null || o.toRaw() == c.toRaw()) continue;
    if (o is! BoxRecord || c is! BoxRecord) continue; // checked by id only
    final d = onDisk.node(o.id);
    if (d is! BoxRecord) return 'box ${o.id} is no longer a box';
    bool isVersion(BoxRecord x) => versionOf(d, x) == Held.same;
    bool covered(BoxRecord x) => heldVersion([Want(x)], [d], use: HeldUse.retire).single.held != Held.none || sibling(x);
    // A hold the copy has (held or pinned) must still be a hold in the result
    // (N5): otherwise the copy is kept.
    if ((c.layout == null || c.layout!.pinned) && d.layout != null && !d.layout!.pinned) {
      return 'the hold of box ${o.id} was lost';
    }
    if (!isVersion(o) && !isVersion(c)) return 'box ${o.id} holds neither version';
    if (!covered(o) || !covered(c)) return 'a version of box ${o.id} was lost';
  }
  return null;
}

/// Checks, on the page file read again some time after a conflict [copy] was
/// merged into it, that the file still holds what the copy held: the copy half
/// of [verifyConflictCopyMerge], for retiring the copy's kept version only once
/// a later read shows it.
///
/// One call to [heldVersion] with [HeldUse.retire] decides it: each copy node
/// needs a disk node that is its version, was edited from it, or records it,
/// and that holds every one of its `conflicts` elements (by raw bytes, readable
/// or not, nested) and a landed marker when the copy box has one; a node Noted
/// doesn't own needs a disk node equal to it but for the id, or a record in the
/// `conflicts` of the box at its id. Disk nodes are claimed one to one, each
/// tested completely before it is claimed. The disk's own AI access must be at
/// least as strict as the copy's ([aiAccessRank] at [topOfChain]).
///
/// The nodes whose ids are in [touched], and with [headerTouched] the AI
/// access, are this app's own changes since the merge and are not checked.
/// [resolved] holds, per box id, the recorded versions (raw `conflicts`
/// elements) the user settled since (0120): a copy box that is one of them needs
/// no holder (its own alternatives still do), and a settled element is not
/// required as a version. [dismissed] are the boxes whose landed marker the user
/// cleared.
///
/// Returns null if all is held, otherwise what is missing.
String? consumedCopyHeld(
  NotedPage onDisk,
  NotedPage copy, {
  Set<String> touched = const {},
  bool headerTouched = false,
  required bool topOfChain,
  Map<String, Set<RawJson>> resolved = const {},
  Set<String> dismissed = const {},
}) => _consumedCheck(onDisk, copy, touched, headerTouched, topOfChain, resolved, dismissed).missing;

/// What a redo of the merge of [copy] into [onDisk] merges: the copy without the
/// nodes in [touched], without the recorded versions the user settled
/// ([resolved]) and, for [dismissed] boxes, without the landed marker. A box
/// the user resolved away comes back only for the alternatives of it that
/// nothing on disk holds, recorded on the disk's box at its id (or as boxes of
/// their own), never as the settled version again.
NotedPage consumedCopyRedo(
  NotedPage onDisk,
  NotedPage copy, {
  Set<String> touched = const {},
  Map<String, Set<RawJson>> resolved = const {},
  Set<String> dismissed = const {},
}) => _consumedCheck(onDisk, copy, touched, true, true, resolved, dismissed).redo;

Want _consumedWant(NotedPage onDisk, CanvasNode n, Set<RawJson>? settled, Set<String> dismissed) {
  if (n is! BoxRecord) return Want(n);
  final entries = settled ?? const <RawJson>{};
  final box = dismissed.contains(n.id) && n.landed != null ? n.withoutLanded() : n;
  final own = {n.toRaw(), bareForm(n)};
  final self = entries.any((e) => own.contains(BoxConflict.tryRead(e)?.node));
  return Want(box, resolved: self, resolvedEntries: entries, collided: onDisk.node(n.id) is ForeignNode);
}

({String? missing, NotedPage redo}) _consumedCheck(
  NotedPage onDisk,
  NotedPage copy,
  Set<String> touched,
  bool headerTouched,
  bool topOfChain,
  Map<String, Set<RawJson>> resolved,
  Set<String> dismissed,
) {
  final wants = [
    for (final n in copy.nodes)
      if (!touched.contains(n.id)) _consumedWant(onDisk, n, resolved[n.id], dismissed),
  ];
  final found = heldVersion(wants, onDisk.nodes, use: HeldUse.retire);

  // The redo: each node as the user left it.
  final nodes = <CanvasNode>[];
  for (var i = 0; i < wants.length; i++) {
    final w = wants[i];
    final n = w.node;
    if (n is! BoxRecord) {
      nodes.add(n);
    } else if (w.resolved) {
      final unheld = found[i].unheld;
      if (unheld.isEmpty) continue;
      final d = onDisk.node(n.id);
      if (d is BoxRecord) {
        nodes.add(withConflictEntries(d, [...conflictEntries(d), ...unheld.where((e) => !conflictEntries(d).contains(e))]));
        continue;
      }
      var kept = false;
      for (final e in unheld) {
        final rec = readRecordedEntry(e);
        if (rec != null) {
          nodes.add(rec.withId(newId()));
          kept = true;
        }
      }
      if (!kept) nodes.add(withConflictEntries(n, unheld));
    } else {
      // The records the user didn't settle, and the descendants nothing holds
      // beneath the ones they did (a settled version is not required again, what
      // it records is).
      final left = [
        for (final e in conflictEntries(n))
          if (!w.resolvedEntries.contains(e)) e,
        for (final e in found[i].unheld)
          if (!conflictEntries(n).contains(e)) e,
      ];
      final all = conflictEntries(n);
      nodes.add(left.length == all.length && left.every(all.contains) ? n : withConflictEntries(n, left));
    }
  }
  final redo = NotedPage.fromParts(copy.top, copy.meta, nodes);

  String? missing;
  if (!headerTouched &&
      aiAccessRank(onDisk.meta, topOfChain: topOfChain) < aiAccessRank(copy.meta, topOfChain: topOfChain)) {
    missing = 'the AI access is looser than the copy\'s';
  } else {
    for (var i = 0; i < wants.length && missing == null; i++) {
      if (found[i].held != Held.none) continue;
      missing = _whyNotHeld(onDisk, wants[i], found[i]);
    }
  }
  return (missing: missing, redo: redo);
}

// What a copy node lacks on disk, in words.
String _whyNotHeld(NotedPage onDisk, Want w, Holding h) {
  final n = w.node;
  if (n is! BoxRecord) return 'foreign node ${n.id} is missing or changed';
  if (w.resolved) return 'a recorded version of box ${n.id} is missing';
  final d = onDisk.node(n.id);
  if (d is! BoxRecord) return 'box ${n.id} is missing';
  final bare = Want(withConflictEntries(n, const []).withoutLanded(), collided: w.collided);
  if (heldVersion([bare], [d], use: HeldUse.retire).single.held == Held.none) return 'box ${n.id} holds an older version';
  if (h.unheld.isNotEmpty) return 'a recorded version of box ${n.id} is missing';
  return 'the landed marker of box ${n.id} is missing';
}

/// Whether [o] is accounted for by the copy's node at its id. Not for a node
/// whose id is made up from its position and whose copy differs: the match is
/// by chance, and another copy node may be its equal.
bool _pairedAt(CanvasNode o, Map<String, CanvasNode> copyById) {
  final c = copyById[o.id];
  if (c == null) return false;
  return o.toRaw() == c.toRaw() || !(o is ForeignNode && _synthetic(o));
}

// ---------------------------------------------------------------------------
// A landed page that was overwritten right after landing (0130, 0124).

/// The entries of [b]'s `conflicts` that read (the others are kept by bytes and
/// never rebuilt from this list); empty when [b] isn't a box.
List<BoxConflict> _readable(CanvasNode? b) => b is BoxRecord
    ? [
        for (final e in conflictEntries(b)) ?BoxConflict.tryRead(e),
      ]
    : const [];

/// Whether [b] records a `deleted` flag.
bool _hasDeleted(CanvasNode? b) => _readable(b).any((k) => k.deleted);

/// Whether [b] records the node [node].
bool _recordsNode(CanvasNode? b, RawJson node) => _readable(b).any((k) => k.node == node);

/// [m]'s own recorded `conflicts` elements that [x] lacks, to be combined into
/// [x] without nesting: an element [x] doesn't have by bytes and whose version
/// [x] doesn't record or hold (a record is held when [x] is that version and
/// holds its alternatives, [HeldUse.select]); an element that doesn't read is
/// never omitted; and a `deleted` flag when [x] has none.
List<RawJson> _missingRecords(BoxRecord x, BoxRecord m) {
  final have = conflictEntries(x);
  final haveNodes = _readable(x);
  final out = <RawJson>[];
  var deleted = haveNodes.any((k) => k.deleted);
  for (final e in conflictEntries(m)) {
    if (have.contains(e) || out.contains(e)) continue;
    final c = BoxConflict.tryRead(e);
    if (c == null) {
      out.add(e);
    } else if (c.deleted) {
      if (!deleted) {
        out.add(e);
        deleted = true;
      }
    } else if (!haveNodes.any((k) => k.node == c.node) && !out.any((o) => BoxConflict.tryRead(o)?.node == c.node)) {
      final rec = readRecorded(c);
      final held = rec != null && heldVersion([Want(rec)], [x], use: HeldUse.select).single.held != Held.none;
      if (!held) out.add(e);
    }
  }
  return out;
}

/// The records [b] holds that [mn] doesn't: those the user settled by hand.
List<BoxConflict> _settledRecords(BoxRecord b, BoxRecord mn) {
  final mine = _readable(mn);
  return [
    for (final c in _readable(b))
      if (c.deleted ? !mine.any((k) => k.deleted) : !mine.any((k) => k.node == c.node)) c,
  ];
}

/// [mine]'s boxes the merge kept under another id in [landed] (matched back by
/// version, one to one, each tested completely before it is claimed), keyed by
/// that id; and the ones nothing claimed, which are not at their own id in
/// [landed] either: those are [mine]'s edits the merge didn't keep.
({Map<String, CanvasNode> reid, List<CanvasNode> unclaimed}) _reidentified(NotedPage mine, NotedPage landed) {
  final mineIds = {for (final n in mine.nodes) n.id};
  // [mine]'s nodes absent at their own id: no node with that id in [landed], or
  // one that isn't the same version (a node Noted doesn't own holding the id
  // makes the version collided).
  final wants = <Want>[];
  for (final k in mine.nodes) {
    final at = landed.node(k.id);
    final absent = switch (k) {
      BoxRecord() => at is! BoxRecord || versionOf(at, k) != Held.same,
      ForeignNode() => at?.toRaw() != k.toRaw(),
    };
    if (absent) wants.add(Want(k, collided: k is BoxRecord && at != null && at is! BoxRecord));
  }
  final candidates = [
    for (final m in landed.nodes)
      if (!mineIds.contains(m.id)) m,
  ];
  final found = heldVersion(wants, candidates, use: HeldUse.select);
  final reid = <String, CanvasNode>{};
  final unclaimed = <CanvasNode>[];
  for (var i = 0; i < wants.length; i++) {
    final at = found[i].at;
    if (at != null && found[i].held != Held.none) {
      reid[candidates[at].id] = wants[i].node;
    } else if (landed.node(wants[i].node.id) is! BoxRecord) {
      unclaimed.add(wants[i].node);
    }
  }
  return (reid: reid, unclaimed: unclaimed);
}

/// [x] with [add] recorded after what it holds; version records go before any
/// `deleted` record, as the page issues list shows the first one. A `conflicts`
/// field that isn't an array is never rewritten: each added version goes into
/// [beside] as a node of its own.
BoxRecord _withRecords(BoxRecord x, List<RawJson> add, List<CanvasNode> beside, {BoxRecord? whole}) {
  if (add.isEmpty) return x;
  if (conflictsOpaque(x)) {
    // An element that doesn't read can't go in a version record: [whole], the box
    // the elements are of, is kept beside as it is, raw (never filtered).
    if (whole != null && add.any((e) => BoxConflict.tryRead(e) == null)) {
      beside.add(whole.withId(newId()));
    } else {
      beside.addAll(addConflictEntries(x, [for (final e in add) ?BoxConflict.tryRead(e)]).beside);
    }
    return x;
  }
  // Every element, also one that doesn't read, is kept by its bytes.
  final all = [...conflictEntries(x), ...add];
  bool del(RawJson e) => BoxConflict.tryRead(e)?.deleted ?? false;
  return withConflictEntries(x, [
    for (final e in all)
      if (!del(e)) e,
    for (final e in all)
      if (del(e)) e,
  ]);
}

/// What replay's merge [landed] (of [base], [mine] and a file) lost when
/// another writer replaced the file right after it landed: [now] is the page
/// read back. Returns [now] with everything put right, or [now] itself when
/// nothing is lost, and whether a foreign node [mine] deleted is back (a
/// deletion holds no data, so it stays, and the caller says so).
///
/// A box [mine] changed or added: another writer's deletion of it puts it back,
/// flagged `deleted`; a version of its content that isn't derived from it
/// leaves the other writer's displayed and records it in `conflicts`; one that
/// is the same version or derived from it records nothing. A box [mine]
/// deleted that is back is flagged `deleted`. When [structure], [mine]'s bounds
/// and fixed height, the order of the nodes [mine] reordered, and the header
/// fields [mine] changed are put back the way [mergePage] resolves them. An
/// entry with no base passes `structure: false` (every box would look moved).
/// [at] is when the recorded versions were saved (ms since the epoch). Boxes
/// are compared and copied by their raw text and revisions only; no box data
/// is decoded.
({NotedPage page, bool foreignBack}) recordLostEdits(
  NotedPage base,
  NotedPage mine,
  NotedPage landed,
  NotedPage now, {
  required int at,
  bool structure = true,
}) {
  final held = _heldCopyNodes(now, landed);
  // A node the merge kept under a new id (an entry with no base, over a file
  // holding another node at its id) is still [mine]'s edit.
  final reidentified = structure ? null : _reidentified(mine, landed);
  final reid = reidentified?.reid ?? const <String, CanvasNode>{};
  final repl = <String, CanvasNode>{};
  final removed = <String>{};
  final beside = <String, List<CanvasNode>>{};
  final restore = <(int, CanvasNode)>[];
  var foreignBack = false;

  for (var i = 0; i < landed.nodes.length; i++) {
    final m = landed.nodes[i];
    final mn = mine.node(m.id) ?? reid[m.id];
    if (mn == null) continue;
    final b = base.node(mn.id);
    if (b != null && (b.toRaw() == mn.toRaw() || onlyReflowMoved(b, mn))) continue; // not [mine]'s edit (a reflow is none)
    final x = now.node(m.id);
    switch (m) {
      case BoxRecord():
        if (x == null) {
          restore.add((i, _hasDeleted(m) ? m : _withRecords(m, [BoxConflict.deleted(at: at).raw], <CanvasNode>[])));
        } else if (x is BoxRecord) {
          // Records [mine] removed (the user settled the conflict) that are back:
          // a box exactly as in the base is replaced by [mine]'s; otherwise only
          // a flag removed again, a recorded version stays.
          final settled = b is BoxRecord && mn is BoxRecord ? _settledRecords(b, mn) : const <BoxConflict>[];
          var xx = x;
          // A flag counts as back only if it is the settled one itself: a newer
          // deletion by another writer stands.
          bool isSettled(BoxConflict c) => settled.any((s) => s.deleted ? c == s : c.node == s.node);
          if (settled.isNotEmpty && _readable(x).any(isSettled)) {
            if (x.toRaw() == b!.toRaw()) {
              repl[m.id] = m;
              continue;
            }
            if (settled.any((s) => s.deleted)) {
              xx = withConflictEntries(x, [
                for (final e in conflictEntries(x))
                  if (!(BoxConflict.tryRead(e)?.deleted == true && isSettled(BoxConflict.tryRead(e)!))) e,
              ]);
            }
          }
          // The sealed keep rule: [mine]'s certified sealed record stays, and
          // the other writer's content is recorded, never written onto it.
          if (m.isCertifiedSeal && !xx.isCertifiedSeal && versionOf(xx, m) != Held.same) {
            final node = bareForm(xx);
            var r = withStickySeal(m, xx);
            final lost = <CanvasNode>[];
            r = _withRecords(r, [
              if (!_recordsNode(r, node)) BoxConflict.other(node: node, at: at, device: xx.device).raw,
              ..._missingRecords(r, xx),
            ], lost, whole: xx);
            if (lost.isNotEmpty) beside[m.id] = [...?beside[m.id], ...lost];
            if (!identical(r, x)) repl[m.id] = r;
            continue;
          }
          final add = <RawJson>[];
          final contentChanged = b is! BoxRecord || mn is! BoxRecord || !sameVersion(b, mn);
          if (contentChanged && versionOf(xx, m) == Held.none) {
            final node = bareForm(m);
            if (!_recordsNode(xx, node)) {
              add.add(BoxConflict.other(node: node, at: at, device: m.device).raw);
            }
          }
          add.addAll(_missingRecords(xx, m));
          final lost = <CanvasNode>[];
          var r = _withRecords(xx, add, lost, whole: m);
          if (lost.isNotEmpty) beside[m.id] = [...?beside[m.id], ...lost];
          if (structure && mn is BoxRecord) {
            final bb = b is BoxRecord ? b : null;
            if (bb == null || mn.bounds != bb.bounds || mn.rawLayout != bb.rawLayout) {
              r = r.withBounds(m.bounds).withRawLayout(m.rawLayout); // a layout goes with its bounds
            }
            if (bb == null || mn.fixedHeight != bb.fixedHeight) r = r.withFixedHeight(m.fixedHeight);
          }
          // [mine]'s label change, lost to the other writer's file, by the
          // label merge rule (task 6); a sealed result keeps its own.
          if (mn is BoxRecord && b is BoxRecord && mn.rawLabel?.text != b.rawLabel?.text && !r.isSealed) {
            r = r.withRawLabel(mergedLabel(b, mn, xx));
          }
          if (!identical(r, x)) repl[m.id] = r;
        } else if (!held.contains(m)) {
          beside[m.id] = [m.withId(newId())]; // kept beside the foreign node
        }
      case ForeignNode():
        if (x == null) {
          restore.add((i, m));
        } else if (x is ForeignNode) {
          if (x.toRaw() != m.toRaw() && !held.contains(m)) beside[m.id] = [m.copyWithId(newId()) ?? m];
        } else if (x is BoxRecord) {
          final node = m.toRaw();
          if (!_recordsNode(x, node)) {
            final lost = <CanvasNode>[];
            repl[m.id] = _withRecords(x, [BoxConflict.other(node: node, at: at).raw], lost);
            if (lost.isNotEmpty) beside[m.id] = [...?beside[m.id], ...lost];
          }
        }
    }
  }

  // [mine]'s versions the merge kept nowhere (no node at their own id, none
  // under another): recorded on the box at their id, or beside what holds it,
  // never skipped (a duplicate, never a loss).
  for (final k in reidentified?.unclaimed ?? const <CanvasNode>[]) {
    final x = repl[k.id] ?? now.node(k.id);
    if (x is BoxRecord) {
      if (heldVersion([Want(k)], [x], use: HeldUse.hold).single.held != Held.none) continue;
      final node = k is BoxRecord ? bareForm(k) : k.toRaw();
      final lost = <CanvasNode>[];
      repl[k.id] = _withRecords(x, [BoxConflict.other(node: node, at: at, device: k is BoxRecord ? k.device : null).raw], lost);
      if (lost.isNotEmpty) beside[k.id] = [...?beside[k.id], ...lost];
    } else if (x == null) {
      restore.add((min(mine.indexOf(k.id), landed.nodes.length), k));
    } else if (k is BoxRecord) {
      beside[k.id] = [...?beside[k.id], k.withId(newId())];
    } else if (k is ForeignNode && x.toRaw() != k.toRaw()) {
      beside[k.id] = [...?beside[k.id], k.copyWithId(newId()) ?? k];
    }
  }

  for (final b in base.nodes) {
    if (mine.node(b.id) != null) continue; // [mine] didn't delete it
    final x = repl[b.id] ?? now.node(b.id);
    if (b is BoxRecord && x is BoxRecord) {
      if (conflictEntries(b).isNotEmpty && x.toRaw() == b.toRaw()) {
        removed.add(b.id); // "Delete it" of a conflicted box, undone as it was: deleted again
      } else if (!_hasDeleted(x)) {
        repl[b.id] = _withRecords(x, [BoxConflict.deleted(at: at).raw], <CanvasNode>[]);
      }
    } else if (b is ForeignNode && x is ForeignNode && x.toRaw() == b.toRaw()) {
      foreignBack = true;
    }
  }

  // A version kept beside a box in an earlier round (another box of the file is
  // that very version) is not kept a second time: a repair that finds its own
  // earlier work adds nothing.
  // The nodes the repair leaves (after its replacements and removals) are the
  // ones asked, not the file as it was read.
  final leftNodes = [
    for (final n in now.nodes)
      if (!removed.contains(n.id)) repl[n.id] ?? n,
  ];
  bool publishedBeside(CanvasNode s) => leftNodes.any(
    (e) => e.id != s.id && switch (s) {
      BoxRecord() => e is BoxRecord && heldVersion([Want(s)], [e], use: HeldUse.select).single.held == Held.same,
      ForeignNode() => sameModuloId(e, s),
    },
  );
  for (final k in beside.keys.toList()) {
    final fresh = [for (final s in beside[k]!) if (!publishedBeside(s)) s];
    if (fresh.isEmpty) {
      beside.remove(k);
    } else {
      beside[k] = fresh;
    }
  }

  final out = <CanvasNode>[];
  for (final n in now.nodes) {
    if (removed.contains(n.id)) continue;
    out.add(repl[n.id] ?? n);
    out.addAll(beside[n.id] ?? const []);
  }
  for (final (i, r) in restore) {
    var pos = 0;
    for (var j = i - 1; j >= 0; j--) {
      final k = out.indexWhere((n) => n.id == landed.nodes[j].id);
      if (k >= 0) {
        pos = k + 1;
        break;
      }
    }
    out.insert(pos, r);
  }
  var changed = repl.isNotEmpty || removed.isNotEmpty || beside.isNotEmpty || restore.isNotEmpty;

  var top = now.top;
  var meta = now.meta;
  if (structure) {
    // Order: [landed]'s order of the nodes all four pages share, when [mine]
    // reordered them (mergePage: theirs if only theirs reordered, else mine).
    final inOut = {for (final n in out) n.id};
    final inLanded = {for (final n in landed.nodes) n.id};
    final inMine = {for (final n in mine.nodes) n.id};
    final common = {
      for (final n in base.nodes)
        if (inMine.contains(n.id) && inLanded.contains(n.id) && inOut.contains(n.id)) n.id,
    };
    List<String> only(Iterable<CanvasNode> nodes) => [
      for (final n in nodes)
        if (common.contains(n.id)) n.id,
    ];
    final wanted = only(landed.nodes);
    if (!sameIds(only(mine.nodes), only(base.nodes)) &&
        only(out).length == common.length &&
        !sameIds(only(out), wanted)) {
      reorderLike(out, common, wanted);
      changed = true;
    }

    // Header and other top-level fields: [mine]'s where it changed them.
    RawObject lost(RawObject b, RawObject m, RawObject n, Set<String> skip) {
      final merged = mergeFields(b, m, n, skip: skip);
      var next = n;
      for (final k in {
        for (final (k, _) in merged.entries) k,
        for (final (k, _) in n.entries) k,
      }) {
        if (skip.contains(k) || merged[k] == n[k]) continue;
        final v = merged[k];
        next = v == null ? next.remove(k) : next.set(k, v);
      }
      return next;
    }

    final nextTop = lost(base.top, mine.top, now.top, const {'nodes', 'noted'});
    if (!identical(nextTop, now.top)) {
      top = nextTop;
      changed = true;
    }
    final nextFields = lost(base.meta.fields, mine.meta.fields, now.meta.fields, const {'pageId', 'format'});
    if (!identical(nextFields, now.meta.fields)) {
      final m = PageMeta.tryRead(nextFields);
      if (m != null) {
        meta = m;
        changed = true;
      }
    }
  }

  if (!changed) return (page: now, foreignBack: foreignBack);
  return (page: NotedPage.fromParts(top, meta, out), foreignBack: foreignBack);
}

/// The [mine] that replay merges into [theirs], with what the file learned
/// since [base] taken as it is, so that a repeat replay over a conflicted file
/// leaves it as it is (the other writer displayed with [mine] recorded, or
/// [mine] displayed with theirs recorded). "Learned" is a record of
/// `theirs`'s box that `base`'s box doesn't hold, by `node` (a `deleted` flag
/// by kind). A record [base] already held and [mine] lacks is one the user
/// settled offline, so it matches nothing.
///
/// A box of [mine] is replaced by `theirs`'s when a learned record's node is
/// its version, or `theirs`'s box is its version and learned any record (a
/// `deleted` flag included). A learned `deleted` flag on an unrelated version
/// matches nothing. The replacement keeps [mine]'s recorded `conflicts` it
/// lacks (without nesting) and [mine]'s bounds and fixed height where [mine]
/// changed them. A box [mine] removed that `theirs` holds flagged `deleted`
/// (learned) is put in, and a foreign node of [mine] that `theirs` already
/// holds beside its place isn't kept a second time. Returns [mine] itself when
/// nothing matches. Not for an entry without a base: every record would count
/// as learned.
NotedPage settledInFile(NotedPage base, NotedPage mine, NotedPage theirs) {
  final held = _heldCopyNodes(theirs, mine);
  final repl = <String, CanvasNode>{};
  final besides = <String, List<CanvasNode>>{};
  for (final m in mine.nodes) {
    final t = theirs.node(m.id);
    if (t == null) continue;
    if (held.contains(m)) {
      repl[m.id] = t;
      continue;
    }
    if (m is! BoxRecord || t is! BoxRecord) continue;
    final b = base.node(m.id);
    final had = _readable(b);
    final learned = [
      for (final c in _readable(t))
        if (!had.any((k) => c.deleted ? k.deleted : k.node == c.node)) c,
    ];
    if (learned.isEmpty) continue;
    // The file's box is [mine]'s version, or one it learned records that is.
    final match =
        versionOf(t, m) == Held.same ||
        learned.any((c) {
          final rec = c.deleted ? null : readRecorded(c);
          return rec != null && versionOf(rec, m) == Held.same;
        });
    if (!match) continue;
    // The sealed keep rule: [mine]'s certified sealed record stays; the file's
    // other content is merged as a conflict by the replay, never written here.
    if (m.isCertifiedSeal && !t.isCertifiedSeal && versionOf(t, m) != Held.same) continue;
    final lost = <CanvasNode>[];
    var r = _withRecords(t, _missingRecords(t, m), lost, whole: m);
    if (lost.isNotEmpty) besides[m.id] = lost;
    final bb = b is BoxRecord ? b : null;
    if (bb == null || m.bounds != bb.bounds || m.rawLayout != bb.rawLayout) {
      r = r.withBounds(m.bounds).withRawLayout(m.rawLayout); // a layout goes with its bounds
    }
    if (bb == null || m.fixedHeight != bb.fixedHeight) r = r.withFixedHeight(m.fixedHeight);
    // [mine]'s label change too, by the label merge rule (task 6); a sealed
    // result keeps its own.
    if (!r.isSealed) r = r.withRawLabel(mergedLabel(bb, m, t));
    repl[m.id] = r;
  }

  final out = [
    for (final n in mine.nodes) ...[repl[n.id] ?? n, ...?besides[n.id]],
  ];
  var added = false;
  for (final b in base.nodes) {
    if (mine.node(b.id) != null) continue;
    final t = theirs.node(b.id);
    if (t is! BoxRecord || b is! BoxRecord) continue;
    if (!_hasDeleted(t) || _hasDeleted(b)) continue;
    final i = theirs.indexOf(t.id);
    var pos = 0;
    for (var j = i - 1; j >= 0; j--) {
      final k = out.indexWhere((n) => n.id == theirs.nodes[j].id);
      if (k >= 0) {
        pos = k + 1;
        break;
      }
    }
    out.insert(pos, t);
    added = true;
  }
  if (repl.isEmpty && !added) return mine;
  return NotedPage.fromParts(mine.top, mine.meta, out);
}
