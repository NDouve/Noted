// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import '../ai/ai_access.dart';
import '../box_api/codec_registry.dart';
import '../format/conflict_names.dart';
import '../format/page_format.dart' show pageReadProblem, writePage;
import '../json/raw_json.dart';
import '../model/bounds.dart';
import '../model/box_types.dart';
import '../model/ids.dart';
import '../model/managed_layout.dart';
import '../model/page.dart';
import 'conflict_records.dart';
import 'derived_text.dart';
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
/// content revisions (0020). Per box:
///
/// - identical, or the same `rev`: the original is kept.
/// - the copy's `baseRev` is the original's `rev`: the copy edited it further,
///   so the copy's box is taken.
/// - the original's `baseRev` is the copy's `rev`: the original is newer and
///   kept.
/// - only the saved text differs, with what is written with it
///   ([differOnlyInSavedText]) of a type whose text is derived
///   ([BoxCodec.savedTextIsDerived], see [_onlyDerivedText]): one is kept, the
///   same on every device
///   ([laterSavedText]).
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
/// are. [codecs] says which types' saved text is derived; only boxes of those are
/// decoded, for a text that fits neither side ([settleDerivedTexts]). The checks
/// of a merged page take the same ones.
///
/// [forRecovery] is the replay of a kept version (0120: the recovery merge never
/// marks): no new landed marker is set, while one already on either side is
/// kept.
///
/// A version recorded in a box's `conflicts` has no `conflicts` of its own: those
/// are combined into the box's, each version once ([flatRecords]).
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
      bool derived(BoxRecord a, BoxRecord b) => _onlyDerivedText(a, b, codecs, original, copy);
      final (node, isConflict) = _mergeBox(o, c, copyTime, derived);
      out.add(node);
      if (isConflict) conflicted.add(o.id);
    } else if (o is BoxRecord) {
      // The copy's node isn't a Noted box: keep it as a conflicting version.
      // Not again when an earlier merge recorded this node.
      final other = BoxConflict.other(node: c.toRaw(), at: copyTime);
      out.add(recordsNode(o.conflicts, other.node) ? o : o.withConflict(other));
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
  return PageMerge(settleDerivedTexts(merged, [original, copy], codecs), conflicted);
}

// Whether [a] and [b], a box of the pages [x] and [y], differ only in a saved
// text nobody edited: [codecs] has their type switched on, says its text is
// derived and reads both data versions, both pages allow the type, neither box
// is encrypted, no version of the box in either page shows an edit from outside
// ([isEditedOutside]), and see [differOnlyInSavedText]. Never decodes. False
// without [codecs].
bool _onlyDerivedText(
  BoxRecord a,
  BoxRecord b,
  CodecRegistry? codecs,
  NotedPage x,
  NotedPage y, {
  bool asVersion = false,
}) {
  final codec = codecs?.codecFor(a.typeId);
  return codec != null &&
      codec.savedTextIsDerived &&
      a.dataVersion <= codec.dataVersion &&
      b.dataVersion <= codec.dataVersion &&
      x.meta.boxTypeChoice(a.typeId) != false &&
      y.meta.boxTypeChoice(a.typeId) != false &&
      !isEncryptedBox(a) &&
      !isEncryptedBox(b) &&
      differOnlyInSavedText(a, b, asVersion: asVersion) &&
      !isEditedOutside([a, b, x.node(b.id), y.node(b.id)]);
}

/// The form in which [c] is recorded in the `conflicts` of [within]: without its
/// own `conflicts`, which are combined separately, unless one of those doesn't
/// read here and [within] lacks it.
RawJson recordedForm(BoxRecord c, {required BoxRecord within}) =>
    c.hasRecordedConflicts && _holdsUnreadable(within, c) ? c.withoutConflicts().toRaw() : c.toRaw();

// Whether [d] records [x]: without its own `conflicts`, or whole (one that
// doesn't read, or a merge of an earlier build).
bool _records(BoxRecord d, CanvasNode x) {
  final whole = x.toRaw();
  final plain = x is BoxRecord ? x.withoutConflicts().toRaw() : whole;
  return recordsNode(d.conflicts, plain) || recordsNode(d.conflicts, whole);
}

(BoxRecord, bool) _mergeBox(
  BoxRecord o,
  BoxRecord c,
  int copyTime,
  bool Function(BoxRecord a, BoxRecord b) onlyDerivedText,
) {
  var r = o;
  var isConflict = false;
  final bothRev = o.rev != null && c.rev != null;
  if (o.isSealed || c.isSealed) {
    // Sealed on either side: the certified version is kept whole and sealed,
    // the other recorded when it differs; never taken as newer by revision.
    r = sealedKeep(o, c);
    isConflict = !(bothRev ? sameBoxVersion(o, c) : sameBoxContent(o, c));
  } else if (bothRev && sameBoxVersion(o, c)) {
    // The same version: the same revision and the same content.
  } else if (bothRev && o.rev == c.rev) {
    // The same revision with other content (0199): never ancestry, recorded.
    isConflict = true;
  } else if (directlyDescends(c, o)) {
    r = c; // the copy is newer
  } else if (directlyDescends(o, c)) {
    // the original is newer
  } else if (!bothRev && sameBoxContent(o, c)) {
    // No revisions to go by, but the content is the same.
  } else if (onlyDerivedText(o, c)) {
    r = laterSavedText(o, c); // nobody edited it: no conflict
  } else {
    // Also two versions that name each other as base: neither is newer.
    isConflict = true;
  }

  // The side that did not win, taken before r is rebuilt below (a rebuilt r is
  // a new object, so identity can't be asked later).
  final loser = identical(r, o) ? c : o;
  r = withStickySeal(r, loser);

  // Conflicts already recorded on either side are all kept.
  final want = <BoxConflict>[...r.conflicts];
  for (final x in loser.conflicts) {
    if (!holdsRecord(want, x)) want.add(x);
  }
  if (want.length != r.conflicts.length) r = r.withConflicts(flatRecords(r, want));
  if (isConflict) {
    final other = BoxConflict.other(node: recordedForm(loser, within: r), at: copyTime);
    if (!recordsNode(r.conflicts, other.node)) {
      r = r.withConflicts(flatRecords(r, [...r.conflicts, other]));
    }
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

// The entries of a `conflicts` field as written, or null when it can't be split
// (not an array).
Set<String>? _recordTexts(RawJson raw) {
  if (!raw.isArray) return null;
  try {
    return {for (final item in JsonSpanReader.readArray(raw.text)) item.text};
  } on FormatException {
    return null;
  }
}

/// Whether [disk] holds every entry of [source]'s `conflicts`, as written, so
/// also one this build can't read. The same entry twice is one record, and so are
/// two of the same version; one with records inside it may be there with them
/// lifted out ([flatRecords]). A field that can't be split into entries must be
/// there unchanged.
bool holdsConflictRecords(BoxRecord disk, BoxRecord source) {
  final want = source.noted['conflicts'];
  final have = disk.noted['conflicts'];
  if (want == null || want.text == have?.text) return true;
  final texts = _recordTexts(want);
  if (texts == null) return false;
  if (texts.isEmpty) return true;
  final there = have == null ? null : _recordTexts(have);
  if (there == null) return false;
  final records = disk.conflicts;
  return texts.every((t) {
    if (there.contains(t)) return true;
    final e = BoxConflict.tryRead(RawJson.trusted(t));
    return e != null && (holdsRecord(records, e) || holdsLifted(disk, e));
  });
}

// As [holdsConflictRecords], for the entries this build can't read only.
bool _holdsUnreadable(BoxRecord x, BoxRecord source) {
  final want = source.noted['conflicts'];
  final have = x.noted['conflicts'];
  if (want == null || want.text == have?.text) return true;
  final texts = _recordTexts(want);
  if (texts == null) return false;
  texts.removeWhere((t) => conflictEntryReadable(RawJson.trusted(t)));
  return texts.isEmpty || (have != null && (_recordTexts(have)?.containsAll(texts) ?? false));
}

/// What the merge [merged] of [mine] and [theirs] lost of the versions recorded
/// in their boxes, or null when it holds them all and can be read back
/// ([pageReadProblem]: a page that can't would lose every box). Asked, with the
/// pages as they were given to the merge, before the result is published, shown
/// or scheduled for saving; when it isn't null the file and the edits stay as
/// they are.
///
/// Every entry of a box's `conflicts` on either side must be there as written, in
/// that box: in the one with its id, also inside a recorded version of it that is
/// the whole box, or, when no box has its id, in one of the same version that the
/// merge gave a new id ([_mayBeMoved]; one of its own for each such box). Another
/// box that holds the same entry doesn't count. A readable entry
/// ([conflictEntryReadable]) with only the known fields may be there as an equal
/// one (the same node, or another deletion), or be the box's own version.
///
/// Not lost, with a [base] (null: none): a readable entry the base's box held and
/// the other side's box no longer does (it was settled there), and the entries of
/// a box one side left as in the base and the other removed. A side that is the
/// base itself merges nothing: the other is taken as it is.
String? mergeLosesRecord({
  required NotedPage? base,
  required NotedPage mine,
  required NotedPage theirs,
  required NotedPage merged,
}) {
  bool same(NotedPage a, NotedPage b) => identical(a, b) || writePage(a) == writePage(b);
  String? loss(BoxRecord x) {
    // The merge has nothing of its own when a side is the base.
    if (base != null && (same(merged, theirs) && same(mine, base) || same(merged, mine) && same(theirs, base))) {
      return null;
    }
    return 'a recorded version of box ${x.id} would be lost';
  }

  // The boxes without a box at their id in [merged], and what may hold each.
  final moved = <(BoxRecord, bool Function(BoxRecord d))>[];
  for (final (side, other) in [(mine, theirs), (theirs, mine)]) {
    for (final x in side.nodes) {
      if (x is! BoxRecord) continue;
      final field = x.noted['conflicts'];
      if (field == null) continue;
      final at = merged.node(x.id);
      if (at is BoxRecord && at.noted['conflicts']?.text == field.text) continue;
      final b = base?.node(x.id);
      final o = other.node(x.id);
      if (b is BoxRecord && o is! BoxRecord && (b.toRaw() == x.toRaw() || onlyReflowMoved(b, x))) continue;
      final texts = _recordTexts(field);
      final bool Function(BoxRecord d) holds;
      if (texts == null) {
        // Not a list: only the whole field can be compared.
        holds = (d) => d.noted['conflicts']?.text == field.text;
      } else {
        final before = b is BoxRecord ? _entriesOf(b) : const <String>{};
        final there = o is BoxRecord ? _entriesOf(o) : null;
        bool settled(String e) =>
            there != null && before.contains(e) && !there.contains(e) && conflictEntryReadable(RawJson.trusted(e));
        final want = [
          for (final e in texts)
            if (!settled(e)) e,
        ];
        if (want.isEmpty) continue;
        holds = (d) => want.every((e) => _holdsEntry(d, e));
      }
      if (at is BoxRecord) {
        if (!holds(at) && !recordsNode(at.conflicts, x.toRaw())) return loss(x);
      } else {
        moved.add((x, (d) => _mayBeMoved(x, d, side, other) && sameBoxVersion(d, x) && holds(d)));
      }
    }
  }
  if (moved.isNotEmpty) {
    final all = merged.nodes.whereType<BoxRecord>().toList();
    final matched = _matchNodes(moved.length, all.length, (i, j) => moved[i].$2(all[j]));
    for (var i = 0; i < moved.length; i++) {
      if (!matched.containsKey(i)) return loss(moved[i].$1);
    }
  }
  return pageReadProblem(merged);
}

/// Whether [d], a box of the merge of [side] and [other], may be [side]'s box [x]
/// under the new id the merge gave it: its id is no node's of either side, or an
/// earlier merge gave it, so [other] holds it beside a node Noted doesn't own
/// that has [x]'s id. A box with an identity of its own is never [x].
bool _mayBeMoved(BoxRecord x, BoxRecord d, NotedPage side, NotedPage other) =>
    side.node(d.id) == null && (other.node(d.id) == null || other.node(x.id) is ForeignNode);

Set<String> _entriesOf(BoxRecord b) {
  final raw = b.noted['conflicts'];
  return raw == null ? const {} : _recordTexts(raw) ?? const {};
}

// Whether [entry], recorded by a version that a box now shows, goes with that: a
// deletion this build can read (0320). One recorded on the box itself stays.
bool _goesWhenShown(RawJson entry) => conflictEntryReadable(entry) && BoxConflict.tryRead(entry)!.node == null;

// Whether [d] holds [entry] as written or, for a readable one that has only the
// known fields, as an equal record or as its own version.
bool _holdsEntry(BoxRecord d, String entry) {
  if (_entriesOf(d).contains(entry)) return true;
  final raw = RawJson.trusted(entry);
  if (!conflictEntryReadable(raw)) return false;
  const known = {'node', 'at', 'device', 'deleted'};
  if (RawObject.parse(entry).entries.any((e) => !known.contains(e.$1))) return false;
  final c = BoxConflict.tryRead(raw)!;
  if (c.deleted) return recordsDeletion(d.conflicts);
  // Recorded, or lifted out with all it recorded itself ([flatRecords]).
  if (recordsNode(d.conflicts, c.node) || holdsLifted(d, c)) return true;
  if (!_nodeIsVersion(c.node!, d)) return false;
  // [d] is the version itself: it must hold what that version recorded too,
  // without what goes when it is shown.
  final inside = _versionIn(c)!.noted['conflicts'];
  if (inside == null || inside.text == d.noted['conflicts']?.text) return true;
  return _recordTexts(inside)?.every((e) => _goesWhenShown(RawJson.trusted(e)) || _holdsEntry(d, e)) ?? false;
}

/// Returns [b] without the entries of its `conflicts` written as one of
/// [settled]; every other entry stays as written. [b] itself when the field
/// can't be split.
BoxRecord withoutConflictRecords(BoxRecord b, Set<String> settled) {
  final raw = b.noted['conflicts'];
  if (raw == null || !(_recordTexts(raw)?.any(settled.contains) ?? false)) return b;
  final rest = [
    for (final item in JsonSpanReader.readArray(raw.text))
      if (!settled.contains(item.text)) item.text,
  ];
  if (rest.isEmpty) return b.withoutConflicts();
  final noted = b.noted.set('conflicts', RawJson.trusted('[${rest.join(',')}]'));
  final fields = b.fields.set('noted', noted.toRaw());
  return BoxRecord.tryRead(fields, fields.toRaw()) ?? b;
}

/// Returns [b] with [more] after the entries of its `conflicts`, which stay as
/// written, also one this build can't read. [b] itself when the field can't be
/// split.
BoxRecord withConflictRecords(BoxRecord b, List<BoxConflict> more) {
  final raw = b.noted['conflicts'];
  if (raw != null && _recordTexts(raw) == null) return b;
  final all = [
    if (raw != null)
      for (final item in JsonSpanReader.readArray(raw.text)) item.text,
    for (final k in more) k.raw.text,
  ];
  final noted = b.noted.set('conflicts', RawJson.trusted('[${all.join(',')}]'));
  final fields = b.fields.set('noted', noted.toRaw());
  return BoxRecord.tryRead(fields, fields.toRaw()) ?? b;
}

// [boxes] with those that hold the most records first, so a box without any
// can't claim the node one with records needs.
List<BoxRecord> _mostRecordsFirst(Iterable<BoxRecord> boxes) {
  int count(BoxRecord b) {
    final raw = b.noted['conflicts'];
    return raw == null ? 0 : (_recordTexts(raw)?.length ?? 1);
  }

  final list = [for (final (i, b) in boxes.indexed) (i, count(b), b)]
    ..sort((x, y) => x.$2 != y.$2 ? y.$2 - x.$2 : x.$1 - y.$1);
  return [for (final e in list) e.$3];
}

/// Matches each of [count] nodes to an own one of [places], by index: as many as
/// can be ([fits]: which place may take which node). The nodes are matched in
/// order, and one matched before moves to another place when a later one needs
/// its own, so the number matched never depends on the order.
Map<int, int> _matchNodes(int count, int places, bool Function(int node, int place) fits) {
  final options = [
    for (var i = 0; i < count; i++)
      [
        for (var j = 0; j < places; j++)
          if (fits(i, j)) j,
      ],
  ];
  final taker = <int, int>{};
  bool place(int i, Set<int> tried) {
    for (final j in options[i]) {
      if (!taker.containsKey(j) && tried.add(j)) {
        taker[j] = i;
        return true;
      }
    }
    for (final j in options[i]) {
      if (!tried.add(j)) continue;
      if (place(taker[j]!, tried)) {
        taker[j] = i;
        return true;
      }
    }
    return false;
  }

  for (var i = 0; i < count; i++) {
    place(i, {});
  }
  return {for (final e in taker.entries) e.value: e.key};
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
/// rest. As many as can be are matched ([_matchNodes]): a plain version never
/// takes the node one with recorded versions needs. The set holds the nodes
/// themselves (by identity).
Set<CanvasNode> _heldCopyNodes(NotedPage original, NotedPage copy) {
  final nodes = original.nodes;
  final copyById = {for (final n in copy.nodes) n.id: n};
  final originalIds = {for (final n in nodes) n.id};
  final claimed = <int>{
    for (var i = 0; i < nodes.length; i++)
      if (_pairedAt(nodes[i], copyById)) i,
  };
  final free = [
    for (var i = 0; i < nodes.length; i++)
      if (!claimed.contains(i)) nodes[i],
  ];
  final wanted = <CanvasNode>[];
  for (final o in nodes) {
    final c = copyById[o.id];
    if (c == null || o is BoxRecord || o.toRaw() == c.toRaw()) continue;
    wanted.add(c);
  }
  for (final c in copy.nodes) {
    if (originalIds.contains(c.id) || c is! ForeignNode || !_synthetic(c)) continue;
    wanted.add(c);
  }
  // Those with recorded versions first, so they are the ones kept matched.
  final ordered = [
    ..._mostRecordsFirst(wanted.whereType<BoxRecord>()),
    ...wanted.whereType<ForeignNode>(),
  ];
  final matched = _matchNodes(ordered.length, free.length, (i, j) {
    final n = free[j];
    return switch (ordered[i]) {
      final BoxRecord c => n is BoxRecord && sameBoxVersion(n, c) && holdsConflictRecords(n, c),
      final ForeignNode c => _sameModuloId(n, c),
    };
  });
  return Set<CanvasNode>.identity()..addAll(matched.keys.map((i) => ordered[i]));
}

bool _sameModuloId(CanvasNode n, ForeignNode c) =>
    n.toRaw() == c.toRaw() ||
    (c.raw.isObject && n.toRaw().isObject && c.copyWithId(n.id)?.toRaw() == n.toRaw());

/// Whether [x] and [y] hold the same content: type, data version, the raw text
/// of `data`, the snapshot text and the encryption mark. A merge helper shared
/// with [mergePage], not part of the Box API.
bool sameBoxContent(BoxRecord x, BoxRecord y) =>
    x.typeId == y.typeId &&
    x.dataVersion == y.dataVersion &&
    x.data == y.data &&
    x.snapshotText == y.snapshotText &&
    sameEncryptionMark(x, y);

/// Checks, on the page read back from disk, that the merge of [copy] into
/// [original] lost nothing: every node of both sides is there, each matched to
/// its own node on disk, and for each box both sides have, the saved content is
/// one side's version (or differs from it only in a derived saved text: with
/// [codecs], see [_onlyDerivedText]) and the other is either its ancestor (by
/// revision), different only in such a text or recorded in the box's
/// `conflicts`. A box that is the same on both sides, or that only the original has, is there in that version,
/// recorded, edited from it, or different only in a derived saved text. The box
/// that holds a version also holds its recorded `conflicts`, as written
/// ([holdsConflictRecords]).
///
/// A node Noted doesn't own is matched by its raw text, since its id may be
/// synthetic (from its position): the original's must be there byte for byte,
/// the copy's may also have a new id written into its `id` field, or be
/// recorded in the `conflicts` of the box that has its id. A box only the copy
/// has (or one the original has as a foreign node) is the one with its id, or
/// one with an id neither side has, matched by revision or content, as it may
/// have taken a new id; one with its id may differ in a derived saved text. A box
/// of either side never stands for another one.
///
/// [forRecovery] is the flag the merge had. Both forms record a version alike, so
/// the check is the same.
/// The AI access on disk must be at least as strict as either side's
/// ([aiAccessRank] at [topOfChain]).
///
/// Returns null if all is well, otherwise what is missing, or that the page can't
/// be read back ([pageReadProblem]), for a merge checked before it is written.
String? verifyConflictCopyMerge(
  NotedPage onDisk,
  NotedPage original,
  NotedPage copy, {
  required bool topOfChain,
  bool forRecovery = false,
  CodecRegistry? codecs,
}) {
  final rank = aiAccessRank(onDisk.meta, topOfChain: topOfChain);
  if (rank < aiAccessRank(original.meta, topOfChain: topOfChain) ||
      rank < aiAccessRank(copy.meta, topOfChain: topOfChain)) {
    return 'the AI access is looser than one of the merged versions';
  }
  final copyById = {for (final n in copy.nodes) n.id: n};
  final originalById = {for (final n in original.nodes) n.id: n};
  final held = _heldCopyNodes(original, copy); // need no node of their own
  bool isDerivedOf(BoxRecord d, BoxRecord x) => _onlyDerivedText(d, x, codecs, original, copy, asVersion: true);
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
    final d = onDisk.node(o.id);
    if (o is BoxRecord && d is BoxRecord && !holdsConflictRecords(d, o)) {
      return 'a recorded version of box ${o.id} was lost';
    }
  }
  for (final o in original.nodes) {
    if (o is ForeignNode && !take((d) => d.toRaw() == o.toRaw())) {
      return 'foreign node ${o.id} is missing or changed';
    }
  }
  final boxes = <BoxRecord>[];
  for (final c in copy.nodes) {
    final o = originalById[c.id];
    if (o != null && o.toRaw() == c.toRaw()) continue; // the original's node
    if (c is ForeignNode) {
      if (o is BoxRecord) {
        // Recorded as a conflicting version of the box with its id.
        final d = onDisk.node(o.id);
        if (d is! BoxRecord || !recordsNode(d.conflicts, c.toRaw())) {
          return 'foreign node ${c.id} is missing or changed';
        }
      } else if (!held.contains(c) && !take((d) => _sameModuloId(d, c))) {
        return 'foreign node ${c.id} is missing or changed';
      }
    } else if (c is BoxRecord && o is! BoxRecord) {
      // Only the copy has this box, or the original has a foreign node by its
      // id and the box took a new id. One an earlier merge kept needs no node.
      if (!held.contains(c)) boxes.add(c);
    }
  }
  // A copy-only box needs a disk box of its own: the same version (revision and
  // content; content alone without a revision), or one that records it, with its
  // recorded versions.
  final free = [
    for (var i = 0; i < disk.length; i++)
      if (!used.contains(i)) disk[i],
  ];
  // Asked for every pair, so not searched for each time; the first node of an id
  // counts, as in [NotedPage.node].
  final diskById = {for (final d in disk.reversed) d.id: d};
  final matched = _matchNodes(boxes.length, free.length, (i, j) {
    final c = boxes[i];
    final d = free[j];
    if (diskById[c.id] is BoxRecord ? d.id != c.id : originalById.containsKey(d.id) || copyById.containsKey(d.id)) {
      return false; // another box
    }
    return d is BoxRecord &&
        (sameBoxVersion(d, c) || _records(d, c) || isDerivedOf(d, c)) &&
        holdsConflictRecords(d, c);
  });
  for (var i = 0; i < boxes.length; i++) {
    if (!matched.containsKey(i)) return 'box ${boxes[i].id} is missing';
  }
  for (final o in original.nodes) {
    final c = copyById[o.id];
    if (c == null || o.toRaw() == c.toRaw()) {
      // One version to keep. The file can hold another one: another writer may
      // have replaced it before this read (the page on screen can equal the
      // copy then). The same content is enough: a layout change mints a rev too.
      final d = onDisk.node(o.id);
      if (o is BoxRecord &&
          d is BoxRecord &&
          !sameBoxContent(d, o) &&
          !_holdsVersion(d, o) &&
          !isDerivedOf(d, o)) {
        return 'the version of box ${o.id} was lost';
      }
      continue;
    }
    if (o is! BoxRecord || c is! BoxRecord) continue; // checked by id only
    final d = onDisk.node(o.id);
    if (d is! BoxRecord) return 'box ${o.id} is no longer a box';
    // A box on disk without a rev can only be matched by its content.
    bool isVersion(BoxRecord x) => sameBoxVersion(d, x) || isDerivedOf(d, x);
    bool covered(BoxRecord x) => _holdsVersion(d, x) || isDerivedOf(d, x);
    // A hold the copy has (held or pinned) must still be a hold in the result
    // (N5): otherwise the copy is kept.
    if ((c.layout == null || c.layout!.pinned) && d.layout != null && !d.layout!.pinned) {
      return 'the hold of box ${o.id} was lost';
    }
    if (!isVersion(o) && !isVersion(c)) return 'box ${o.id} holds neither version';
    if (!covered(o) || !covered(c)) return 'a version of box ${o.id} was lost';
    if (!holdsConflictRecords(d, c)) return 'a recorded version of box ${o.id} was lost';
  }
  return pageReadProblem(onDisk);
}

/// Whether the box [d] on disk holds [x]'s version: it is that version, records
/// it, or was edited from it.
bool _holdsVersion(BoxRecord d, BoxRecord x) =>
    sameBoxVersion(d, x) || _records(d, x) || directlyDescends(d, x);

/// Checks, on the page file read again some time after a conflict [copy] was
/// merged into it, that the file still holds what the copy held: the copy half
/// of [verifyConflictCopyMerge], for retiring the copy's kept version only once
/// a later read shows it.
///
/// Disk nodes are claimed one to one. Each copy box needs a disk box, found by
/// its id or, for a box that took a new id, by revision, then by content, that
/// is the same version, was edited from it (`baseRev`), or records it in its
/// `conflicts`; in each case the disk box also holds every one of the copy
/// box's own `conflicts`, and a landed marker when the copy box has one. A
/// version that isn't in the box at its id is held too when a box with an id the
/// copy doesn't have is that version: Place both, on another computer, keeps the
/// revision (not for a sealed box, whose placed copy has no seal). Each
/// node Noted doesn't own needs a disk node equal to it but for the id, or a
/// record in the `conflicts` of the box at its id. The disk's own AI access
/// must be at least as strict as the copy's ([aiAccessRank] at [topOfChain]).
///
/// The nodes whose ids are in [touched], and with [headerTouched] the AI
/// access, are this app's own changes since the merge and are not checked.
///
/// [ownEnds] holds, by box id, the version this app's own edits since the merge
/// ended at ([nextOwnEnd]): a disk box with its id, revision and content holds
/// the copy's box too, however many edits lie between.
///
/// Returns null if all is held, otherwise what is missing.
String? consumedCopyHeld(
  NotedPage onDisk,
  NotedPage copy, {
  Set<String> touched = const {},
  bool headerTouched = false,
  Map<String, BoxRecord> ownEnds = const {},
  required bool topOfChain,
  CodecRegistry? codecs,
}) {
  if (!headerTouched &&
      aiAccessRank(onDisk.meta, topOfChain: topOfChain) < aiAccessRank(copy.meta, topOfChain: topOfChain)) {
    return 'the AI access is looser than the copy\'s';
  }
  final disk = onDisk.nodes;
  final used = <int>{};
  int? claim(bool Function(CanvasNode d) test) {
    for (var i = 0; i < disk.length; i++) {
      if (used.contains(i) || !test(disk[i])) continue;
      used.add(i);
      return i;
    }
    return null;
  }

  String? holds(BoxRecord c, BoxRecord d) {
    final same = sameBoxVersion(d, c);
    final end = d.id == c.id ? ownEnds[c.id] : null;
    final derived = directlyDescends(d, c) || (end != null && d.rev == end.rev && sameBoxContent(d, end));
    final recorded = _records(d, c);
    final textOnly = !same && !derived && !recorded && _onlyDerivedText(d, c, codecs, onDisk, copy, asVersion: true);
    if (!same && !derived && !recorded && !textOnly) return 'box ${c.id} holds an older version';
    if (!holdsConflictRecords(d, c)) return 'a recorded version of box ${c.id} is missing';
    if (c.landed != null && d.landed == null) return 'the landed marker of box ${c.id} is missing';
    return null;
  }

  final boxes = [
    for (final c in copy.nodes)
      if (c is BoxRecord && !touched.contains(c.id)) c,
  ];
  final unmatched = <BoxRecord>[];
  final beside = <(BoxRecord, String)>[];
  for (final c in boxes) {
    final i = claim((d) => d is BoxRecord && d.id == c.id);
    if (i == null) {
      unmatched.add(c);
      continue;
    }
    final d = disk[i] as BoxRecord;
    final why = holds(c, d);
    if (why == null) continue;
    // Only the version is missing: it may be placed beside the box.
    if (c.isSealed || !holdsConflictRecords(d, c) || (c.landed != null && d.landed == null)) return why;
    beside.add((c, why));
  }
  // A box that took a new id: a node of its own with the same version (revision
  // and content; content alone without a revision) or the same revision (an
  // edited or recording box), that holds what it held. Never one the copy has by
  // its id: a [touched] one stands for itself only.
  final free = [
    for (var i = 0; i < disk.length; i++)
      if (!used.contains(i) && copy.node(disk[i].id) == null) i,
  ];
  bool alike(BoxRecord c, CanvasNode d) =>
      d is BoxRecord && (sameBoxVersion(d, c) || (c.rev != null && d.rev == c.rev));
  final matched = _matchNodes(unmatched.length, free.length, (i, j) {
    final d = disk[free[j]];
    return alike(unmatched[i], d) && holds(unmatched[i], d as BoxRecord) == null;
  });
  for (var i = 0; i < unmatched.length; i++) {
    if (matched.containsKey(i)) continue;
    final c = unmatched[i];
    for (final j in free) {
      final d = disk[j];
      final why = alike(c, d) ? holds(c, d as BoxRecord) : null;
      if (why != null) return why;
    }
    return 'box ${c.id} is missing';
  }
  used.addAll(matched.values.map((j) => free[j]));
  for (final (c, why) in beside) {
    if (claim((d) => d is BoxRecord && copy.node(d.id) == null && sameBoxVersion(d, c)) == null) return why;
  }
  for (final c in copy.nodes) {
    if (c is! ForeignNode || touched.contains(c.id)) continue;
    final at = onDisk.node(c.id);
    if (at is BoxRecord && recordsNode(at.conflicts, c.toRaw())) continue;
    if (claim((d) => _sameModuloId(d, c)) == null) return 'foreign node ${c.id} is missing or changed';
  }
  return null;
}

/// The version this app's own edits of a merged copy's box end at, after one
/// change this app made itself, [from] to [to]: [to] when it was edited directly
/// from [from] and [from] is the copy's version ([copied]), one step from it
/// (which [consumedCopyHeld] accepts from any writer) or the [end] so far; null
/// when the chain is broken. A change that left the version alone, or that is
/// already the end, keeps [end].
///
/// Never call it for a change that came from a file: a revision can claim any
/// base there. For the same reason a version taken from [from]'s recorded
/// conflicts is no edit of this app's.
BoxRecord? nextOwnEnd({
  required BoxRecord copied,
  required BoxRecord? end,
  required BoxRecord from,
  required BoxRecord to,
}) {
  if (sameBoxVersion(from, to) || (end != null && sameBoxVersion(to, end))) return end;
  final known =
      sameBoxVersion(from, copied) || _derivedFrom(from, copied) || (end != null && sameBoxVersion(from, end));
  final taken = from.conflicts.any((k) => k.node != null && _nodeIsVersion(k.node!, to));
  return known && !taken && directlyDescends(to, from) ? to : null;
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

/// Whether [a] and [b] are the same version of a box: both revs present and
/// equal and the content equal too (another editor may change a box and keep
/// its `rev`), or a rev missing on either side and the same content. A merge
/// helper, not part of the Box API.
bool sameBoxVersion(BoxRecord a, BoxRecord b) =>
    a.rev != null && b.rev != null ? a.rev == b.rev && sameBoxContent(a, b) : sameBoxContent(a, b);

/// Whether [x] was edited from [m]'s version. Never for a sealed [m]: a later
/// rev on a sealed box is "changed after sealing", not a newer version that
/// replaces it.
bool _derivedFrom(BoxRecord x, BoxRecord m) =>
    x.rev != null && directlyDescends(x, m) && !m.isSealed;

/// The box [c] records; null when it records none that reads here.
BoxRecord? _versionIn(BoxConflict c) {
  final node = c.node;
  if (node == null || !node.isObject) return null;
  try {
    return BoxRecord.tryRead(RawObject.parse(node.text), node);
  } on FormatException {
    return null;
  }
}

/// Whether the recorded [node] is [m]'s version (by the revision guards, not
/// by raw text).
bool _nodeIsVersion(RawJson node, BoxRecord m) {
  final b = _versionIn(BoxConflict.other(node: node, at: 0));
  return b != null && sameBoxVersion(b, m);
}

/// [m]'s own recorded `conflicts` that [x] lacks, to be combined into [x]
/// without nesting: a version recorded by `node` that [x] doesn't hold and
/// isn't [x]'s own, and a `deleted` flag when [x] has none. In place of a
/// version that is [x]'s own are those it records itself (0320), or the whole
/// entry while one of them can't be read here.
List<BoxConflict> _missingRecords(BoxRecord x, BoxRecord m) {
  final have = x.conflicts;
  final out = <BoxConflict>[];
  void add(BoxConflict c) {
    if (recordsNode(have, c.node) || recordsNode(out, c.node)) return;
    if (!_nodeIsVersion(c.node!, x)) {
      out.add(c);
      return;
    }
    final shown = _versionIn(c)!;
    if (holdsConflictRecords(x, shown)) return;
    if (!conflictsAllReadable(shown)) {
      out.add(c);
      return;
    }
    for (final k in shown.conflicts) {
      if (!_goesWhenShown(k.raw)) add(k);
    }
  }

  for (final c in m.conflicts) {
    if (conflictEntryReadable(c.raw) && !c.deleted) {
      add(c);
    } else if (!recordsSame(have, c) && !recordsSame(out, c)) {
      out.add(c);
    }
  }
  return out;
}

/// The records [b] holds that [mn] doesn't: those the user settled by hand,
/// never one that can't be read here.
List<BoxConflict> _settledRecords(BoxRecord b, BoxRecord mn) {
  final mine = mn.conflicts;
  return [
    for (final c in b.conflicts)
      if (conflictEntryReadable(c.raw) && !recordsSame(mine, c)) c,
  ];
}

/// [mine]'s nodes the merge kept under another id in [landed] (matched back by
/// version and the recorded versions it holds, so a like box of the file isn't
/// taken for it, or by content for a node Noted doesn't own), keyed by that id.
Map<String, CanvasNode> _reidentified(NotedPage mine, NotedPage landed) {
  final mineIds = {for (final n in mine.nodes) n.id};
  final out = <String, CanvasNode>{};
  final claimed = <String>{};
  for (final m in landed.nodes) {
    if (mineIds.contains(m.id)) continue;
    for (final k in mine.nodes) {
      if (claimed.contains(k.id)) continue;
      final at = landed.node(k.id);
      final same = switch (m) {
        BoxRecord() =>
          k is BoxRecord &&
              sameBoxVersion(k, m) &&
              holdsConflictRecords(m, k) &&
              !(at is BoxRecord && sameBoxVersion(at, k)),
        ForeignNode() => k is ForeignNode && _sameModuloId(k, m) && at?.toRaw() != k.toRaw(),
      };
      if (!same) continue;
      claimed.add(k.id);
      out[m.id] = k;
      break;
    }
  }
  return out;
}

/// [x] with [add] recorded after what it holds; version records go before any
/// `deleted` record, as the page issues list shows the first one.
BoxRecord _withRecords(BoxRecord x, List<BoxConflict> add) {
  if (add.isEmpty) return x;
  final all = [...x.conflicts, ...add];
  return x.withConflicts([
    for (final c in all)
      if (!c.deleted) c,
    for (final c in all)
      if (c.deleted) c,
  ]);
}

/// The `conflicts` [b] holds (empty when it isn't a box).
List<BoxConflict> _heldRecords(CanvasNode? b) => b is BoxRecord ? b.conflicts : const [];

/// What replay's merge [landed] (of [base], [mine] and a file) lost when
/// another writer replaced the file right after it landed: [now] is the page
/// read back. Returns [now] with everything put right, or [now] itself when
/// nothing is lost, whether a foreign node [mine] deleted is back (a
/// deletion holds no data, so it stays, and the caller says so), and whether a
/// recorded version this build can't read, one [mine] added or one of [now], is
/// not in the returned page, or that page can't be read back ([pageReadProblem])
/// ([recordsLost]: it can't be combined, so the caller writes nothing and keeps
/// [mine]).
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
({NotedPage page, bool foreignBack, bool recordsLost}) recordLostEdits(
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
  final reid = structure ? const <String, CanvasNode>{} : _reidentified(mine, landed);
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
          restore.add((i, recordsDeletion(m.conflicts) ? m : _withRecords(m, [BoxConflict.deleted(at: at)])));
        } else if (x is BoxRecord) {
          // Records [mine] removed (the user settled the conflict) that are back:
          // a box exactly as in the base is replaced by [mine]'s; otherwise only
          // a flag removed again, a recorded version stays.
          final settled = b is BoxRecord && mn is BoxRecord ? _settledRecords(b, mn) : const <BoxConflict>[];
          var xx = x;
          // A flag counts as back only if it is the settled one itself: a newer
          // deletion by another writer stands.
          bool isSettled(BoxConflict c) => settled.any((s) => s.deleted ? c == s : !c.deleted && c.node == s.node);
          if (settled.isNotEmpty && x.conflicts.any(isSettled)) {
            if (x.toRaw() == b!.toRaw()) {
              repl[m.id] = m;
              continue;
            }
            if (settled.any((s) => s.deleted)) {
              xx = x.withConflicts([for (final c in x.conflicts) if (!(c.deleted && isSettled(c))) c]);
            }
          }
          // The sealed keep rule: [mine]'s certified sealed record stays, and
          // the other writer's content is recorded, never written onto it.
          if (m.isCertifiedSeal && !xx.isCertifiedSeal && !sameBoxVersion(xx, m)) {
            final node = xx.withoutConflicts().toRaw();
            var r = withStickySeal(m, xx);
            r = _withRecords(r, [
              if (!recordsNode(r.conflicts, node)) BoxConflict.other(node: node, at: at, device: xx.device),
              ..._missingRecords(r, xx),
            ]);
            if (!identical(r, x)) repl[m.id] = r;
            continue;
          }
          final add = <BoxConflict>[];
          final contentChanged = b is! BoxRecord || mn is! BoxRecord || !sameBoxVersion(b, mn);
          if (contentChanged && !sameBoxVersion(xx, m) && !_derivedFrom(xx, m)) {
            final node = m.withoutConflicts().toRaw();
            if (!recordsNode(xx.conflicts, node)) {
              add.add(BoxConflict.other(node: node, at: at, device: m.device));
            }
          }
          add.addAll(_missingRecords(xx, m));
          var r = _withRecords(xx, add);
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
          if (!recordsNode(x.conflicts, node)) {
            repl[m.id] = _withRecords(x, [BoxConflict.other(node: node, at: at)]);
          }
        }
    }
  }

  for (final b in base.nodes) {
    if (mine.node(b.id) != null) continue; // [mine] didn't delete it
    final x = repl[b.id] ?? now.node(b.id);
    if (b is BoxRecord && x is BoxRecord) {
      if (b.conflicts.isNotEmpty && x.toRaw() == b.toRaw()) {
        removed.add(b.id); // "Delete it" of a conflicted box, undone as it was: deleted again
      } else if (!recordsDeletion(x.conflicts)) {
        repl[b.id] = _withRecords(x, [BoxConflict.deleted(at: at)]);
      }
    } else if (b is ForeignNode && x is ForeignNode && x.toRaw() == b.toRaw()) {
      foreignBack = true;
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

  // The unreadable records of [now]'s boxes the result dropped, and those of
  // [mine]'s that neither the base nor the result holds.
  var recordsLost = false;
  final outById = {for (final n in out) n.id: n};
  for (final n in now.nodes) {
    final x = outById[n.id];
    if (n is BoxRecord && x is BoxRecord && !_holdsUnreadable(x, n)) recordsLost = true;
  }
  for (final m in landed.nodes) {
    final mn = mine.node(m.id) ?? reid[m.id];
    if (m is! BoxRecord || mn is! BoxRecord || !mn.hasRecordedConflicts || conflictsAllReadable(mn)) continue;
    final b = base.node(mn.id);
    if (b is BoxRecord && holdsConflictRecords(b, mn)) continue;
    final x = outById[m.id];
    if (x is! BoxRecord || !_holdsUnreadable(x, mn)) recordsLost = true;
  }

  if (!changed) return (page: now, foreignBack: foreignBack, recordsLost: recordsLost);
  final page = NotedPage.fromParts(top, meta, out);
  return (page: page, foreignBack: foreignBack, recordsLost: recordsLost || pageReadProblem(page) != null);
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
  for (final m in mine.nodes) {
    final t = theirs.node(m.id);
    if (t == null) continue;
    if (held.contains(m)) {
      repl[m.id] = t;
      continue;
    }
    if (m is! BoxRecord || t is! BoxRecord) continue;
    final b = base.node(m.id);
    final had = _heldRecords(b);
    final learned = [
      for (final c in t.conflicts)
        if (!recordsSame(had, c)) c,
    ];
    if (learned.isEmpty) continue;
    final match = sameBoxVersion(t, m) || learned.any((c) => !c.deleted && _nodeIsVersion(c.node!, m));
    if (!match) continue;
    // The sealed keep rule: [mine]'s certified sealed record stays; the file's
    // other content is merged as a conflict by the replay, never written here.
    if (m.isCertifiedSeal && !t.isCertifiedSeal && !sameBoxVersion(t, m)) continue;
    var r = _withRecords(t, _missingRecords(t, m));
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

  final out = [for (final n in mine.nodes) repl[n.id] ?? n];
  var added = false;
  for (final b in base.nodes) {
    if (mine.node(b.id) != null) continue;
    final t = theirs.node(b.id);
    if (t is! BoxRecord || b is! BoxRecord) continue;
    if (!t.conflicts.any((c) => c.deleted) || b.conflicts.any((c) => c.deleted)) continue;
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
