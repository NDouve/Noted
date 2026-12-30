// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../ai/box_settings.dart';
import '../box_api/box_codec.dart';
import '../box_api/codec_registry.dart';
import '../json/raw_json.dart';
import '../model/bounds.dart';
import '../model/box_types.dart' show isEncryptedBox;
import '../model/ids.dart';
import '../model/page.dart';
import '../steward/steward_rules.dart' show stewardBoxTypeId;
import '../steward/steward_settings.dart' show stewardBoxIsEncrypted;
import 'conflict_copy.dart' show withConflictRecords, withoutConflictRecords;
import 'merge_rules.dart';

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
// plain deletion, which holds nothing, and a version already there, whose own
// records are carried all the same: one recorded on the box, or one a box of
// the page holds ([_isThere]) once [settled] has what it revokes. That box may
// have another id, and its settings then say nothing about this one's.
//
// [c]'s version is settled wherever it is recorded, so it goes from the others
// too ([_withoutVersions]): a merge records it beside a version that records it
// itself. Not when [settled] can't take in what it revokes: that stays there.
List<BoxConflict> _recordsOnceSettled(
  NotedPage page,
  BoxRecord box,
  BoxConflict c, {
  required List<BoxRecord> live,
  required _Settled settled,
}) {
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
      if (_isThere(node, box.id, const [], [...recorded, ...carried]) ||
          _isThere(node, box.id, there, const []) && settled.restrict(_otherOf(k, box.id))) {
        carry(k);
      } else {
        carried.add(k);
      }
    }
  }

  carry(c);
  final at = all.indexOf(c);
  final records = [...recorded.take(at), ...carried, ...recorded.skip(at)];
  return c.node == null || !settled.restrict(_otherOf(c, box.id)) ? records : _withoutVersions(records, [c], box.id);
}

// [records] of box [boxId] without the versions [settled] recorded, at any
// depth. In their place are the versions they record themselves, unless those
// are there already. Every other byte is as written. The entries all read
// ([conflictsAllReadable]).
List<BoxConflict> _withoutVersions(List<BoxConflict> records, List<BoxConflict> settled, String boxId) {
  bool gone(BoxConflict k) => k.node != null && _isThere(k.node!, boxId, const [], settled);
  final rest = [
    for (final k in records)
      if (!gone(k)) k,
  ];
  final out = <BoxConflict>[];
  void add(BoxConflict k) {
    final inner = k.inner;
    final next = _withoutVersions(inner, settled, boxId);
    final same = next.length == inner.length && inner.indexed.every((e) => next[e.$1] == e.$2);
    out.add(same ? k : _withInner(k, next));
  }

  void promote(BoxConflict from) {
    for (final k in from.inner) {
      if (k.node == null) continue;
      if (gone(k) || _isThere(k.node!, boxId, const [], [...rest, ...out])) {
        promote(k);
      } else {
        add(k);
      }
    }
  }

  for (final k in records) {
    gone(k) ? promote(k) : add(k);
  }
  return out;
}

/// The records of [base] settled by the change to [mine], the same box later:
/// the versions recorded on [base], at any depth, that are recorded nowhere on
/// [mine] and are the version of none of [boxes] (the boxes of its page), and
/// the deletions [mine] no longer records. For the kept version of a merged
/// conflict copy (0120).
List<BoxConflict> recordsSettledBetween(BoxRecord base, BoxRecord mine, Iterable<BoxRecord> boxes) {
  if (base.noted['conflicts']?.text == mine.noted['conflicts']?.text) return const [];
  final own = base.conflicts;
  final had = [
    for (final k in _everyRecord(base))
      if (k.node != null || own.contains(k)) k,
  ];
  final open = recordsStillOpen(had, mine, boxes).toSet();
  return [
    for (final k in had)
      if (!open.contains(k)) k,
  ];
}

/// Those of [records] that [box] still records, at any depth, or that are the
/// version of one of [boxes]. A deletion is open while [box] itself records it.
/// For another box than [box] the same content is enough: Place both puts a
/// sealed version there without its seal, which settles nothing.
List<BoxConflict> recordsStillOpen(Iterable<BoxConflict> records, BoxRecord box, Iterable<BoxRecord> boxes) {
  final on = _everyRecord(box);
  bool placed(BoxConflict k) {
    final v = recordedBox(k);
    return v != null && boxes.any((n) => n.id != box.id && sameBoxVersion(v, n));
  }

  return [
    for (final k in records)
      if (k.node == null ? box.conflicts.contains(k) : _isThere(k.node!, box.id, boxes, on) || placed(k)) k,
  ];
}

// The records of [box] and those inside them, at any depth, each entry once.
// Only its own while one of them does not read here.
Set<BoxConflict> _everyRecord(BoxRecord box) {
  final all = <BoxConflict>{};
  final deep = conflictsAllReadable(box);
  void add(BoxConflict k) {
    if (all.add(k) && deep) k.inner.forEach(add);
  }

  box.conflicts.forEach(add);
  return all;
}

/// What the page [disk] must still hold of [box], a box of a conflict copy
/// merged into it before, once the user settled the records [settled] since
/// (0120): the box to require of the page, and to merge into it again when it
/// is not held; null when nothing is left of it.
///
/// The settled versions are taken out of [box] at any depth, as settling does,
/// so what they recorded themselves is still required. When [box] is itself a
/// settled version, or [disk] records it as another version, the result is the
/// box [disk] has, with the records that are still open and that it lacks: a
/// merge then adds those, and never the settled version. A version another box
/// of [disk] holds is lacked while this one doesn't hold what it revokes, read
/// through [codec], the box type's when it may run here: that box's settings
/// say nothing about this one's (0249). Without one that isn't known for a type
/// that may hold settings. While an entry on [box] can't be read here, only the
/// entries settled as written go.
///
/// Settling a version changed nothing on a box that held what it revokes, and
/// [disk] may have another version of that box. So the result also records each
/// settled version, and [kept], the box they were settled on when it is known,
/// whose restrictions [disk]'s box lacks or can't be shown to hold (0249).
BoxRecord? withoutSettledRecords(
  BoxRecord box,
  Iterable<BoxConflict> settled,
  NotedPage disk, {
  BoxCodec<Object?>? codec,
  BoxRecord? kept,
}) {
  final gone = settled.toList();
  final open = _withoutSettled(box, gone, disk, codec);
  final on = disk.node(box.id);
  if (on is BoxRecord && kept != null && sameBoxVersion(on, kept)) return open;
  // The box that will hold them; without one, nothing grants what they revoke.
  final onto = on is BoxRecord ? on : open;
  if (onto == null) return null;
  final id = box.id;
  final there = [..._everyRecord(onto), if (open != null) ..._everyRecord(open)];
  final owed = <BoxConflict>[];
  for (final k in [...gone, if (kept != null) BoxConflict.other(node: kept.toRaw(), at: 0)]) {
    final other = _otherOf(k, id);
    if (other == null || _isThere(k.node!, id, const [], [...there, ...owed])) continue;
    final versions = [onto, for (final r in [...there, ...owed]) ?_otherOf(r, id)];
    if (versions.any((v) => _Settled(v, v, codec).holds(other))) continue;
    owed.add(k.inner.isEmpty ? k : _withInner(k, const []));
  }
  return owed.isEmpty ? open : withConflictRecords(open ?? onto.withoutConflicts(), owed);
}

// The id [box] of a merged conflict copy has on the page: its own, or the one a
// sealed version took beside a node that isn't a box, where it records itself.
// That box is known by what was settled there, or by its record on [disk].
String _idOnPage(BoxRecord box, Map<String, Set<BoxConflict>> settled, NotedPage disk) {
  if (!isSealedVersion(box) || disk.node(box.id) is BoxRecord) return box.id;
  final inside = _everyRecord(box);
  for (final MapEntry(key: id, value: records) in settled.entries) {
    if (id != box.id && records.any((k) => _recordsAs(k, box) || inside.contains(k))) return id;
  }
  for (final d in disk.nodes) {
    if (d is BoxRecord && d.id != box.id && d.conflicts.any((k) => _recordsAs(k, box))) return d.id;
  }
  return box.id;
}

// Whether [k] records the sealed version [box] under its own id.
bool _recordsAs(BoxConflict k, BoxRecord box) {
  final v = recordedBox(k);
  return v != null && v.id == box.id && holdsBoxVersion(v, box);
}

/// The records on [box] of a sealed version under another id than its own: what
/// it was before it took a new one. Kept with the deletion of [box], so the
/// version is known to be deleted too ([stillOpenOf]).
List<BoxConflict> recordsUnderOtherId(BoxRecord box) => [
  for (final k in box.conflicts)
    if (recordedBox(k) case final v? when v.id != box.id && isSealedVersion(v)) k,
];

/// The box [box] of a merged conflict copy as the page [disk] must still hold it,
/// without what the user settled since the merge (0120), all by box id: the
/// records [settled] (each on the box [settledOn] has, when that is known), the
/// landed markers [dismissed] and the boxes [deleted]. Null when nothing of it is
/// still open. See [withoutSettledRecords].
///
/// A sealed version that took a new id is looked up under that id. Its own record
/// there says which version it was: settled, the box is still asked for, without
/// that record; still open, it is asked for with it ([at]: the copy's time).
BoxRecord? stillOpenOf(
  BoxRecord box,
  NotedPage disk, {
  required Map<String, Set<BoxConflict>> settled,
  required Map<String, BoxRecord> settledOn,
  required Set<String> dismissed,
  required Set<String> deleted,
  required BoxCodec<Object?>? Function(String typeId) codecFor,
  required int at,
}) {
  final id = _idOnPage(box, settled, disk);
  final on = disk.node(id);
  // Under its own id a node that isn't a box is there: that one was deleted.
  final foreign = isSealedVersion(box) && id == box.id && on is ForeignNode;
  if (deleted.contains(id) && !foreign) return null;
  final b = box.landed != null && dismissed.contains(id) ? box.withoutLanded() : box;
  final records = settled[id];
  if (records == null) return b;
  var gone = records, asked = b;
  if (id != box.id) {
    final own = {for (final k in records) if (_recordsAs(k, box)) k};
    final kept = settledOn[id] ?? (on is BoxRecord ? on : null);
    // The user kept another version of that box instead of this one.
    final replaced = kept != null &&
        !holdsBoxVersion(kept, box) &&
        _everyRecord(box).map(recordedBox).any((v) => v != null && holdsBoxVersion(kept, v));
    if (!replaced) gone = records.difference(own);
    final open = own.isEmpty && !(on is BoxRecord && on.conflicts.any((k) => _recordsAs(k, box)));
    asked = open ? underNewId(b, at: at, id: id) : b.withId(id);
  }
  return withoutSettledRecords(
    asked,
    gone,
    disk,
    codec: codecFor(on is BoxRecord ? on.typeId : box.typeId),
    kept: settledOn[id],
  );
}

// [withoutSettledRecords] by content alone: what is still open of [box].
BoxRecord? _withoutSettled(BoxRecord box, List<BoxConflict> gone, NotedPage disk, BoxCodec<Object?>? codec) {
  if (!conflictsAllReadable(box)) return withoutConflictRecords(box, {for (final k in gone) k.raw.text});
  final id = box.id;
  final own = box.conflicts;
  final records = _withoutVersions([
    for (final k in own)
      if (k.node != null || !gone.contains(k)) k,
  ], gone, id);
  final same = records.length == own.length && own.indexed.every((e) => records[e.$1] == e.$2);
  // Spliced, as settling does, so the version reads as the page records it.
  final rest = same
      ? box
      : readNode(_withInner(BoxConflict.other(node: box.toRaw(), at: 0), records).node!, fallbackId: id) as BoxRecord;
  final isSettled = _isThere(box.toRaw(), id, const [], gone);
  final on = disk.node(id);
  if (on is! BoxRecord) {
    if (!isSettled || records.isEmpty) return isSettled ? null : rest;
    // No box to record them on: the first version is the box, the others on it.
    final first = records.indexWhere((k) => _otherOf(k, id) != null);
    if (first < 0) return rest;
    return _otherAs(records[first], id)!.withConflicts([
      ...{...records[first].inner, ...records.take(first), ...records.skip(first + 1)},
    ]);
  }
  if (!isSettled && (sameBoxVersion(box, on) || !_isThere(box.toRaw(), id, const [], on.conflicts))) return rest;
  final has = _everyRecord(on), lacks = <BoxConflict>[];
  void require(BoxConflict k) {
    if (_isThere(k.node!, id, [on], [...has, ...lacks]) ||
        _isThere(k.node!, id, disk.nodes, const []) && _Settled(on, on, codec).holds(_otherOf(k, id))) {
      for (final i in k.inner) {
        if (i.node != null) require(i);
      }
    } else {
      lacks.add(k);
    }
  }

  for (final k in records) {
    if (k.node != null) {
      require(k);
    } else if (!on.conflicts.any((x) => x.deleted && x.node == null)) {
      lacks.add(k);
    }
  }
  // A landed marker of the version still required is required with it.
  final landed = isSettled || on.landed != null ? null : box.landed;
  if (lacks.isEmpty && landed == null) return null;
  final asked = on.withConflicts(lacks);
  return landed == null ? asked : asked.withLanded(landed);
}

// The entry [k] with [inner] as the records of the version it holds.
BoxConflict _withInner(BoxConflict k, List<BoxConflict> inner) {
  // [object] with [change] made to the text of its member [name].
  String within(String object, String name, String Function(String) change) {
    final (_, start, end) = JsonSpanReader.objectEntrySpans(object).firstWhere((m) => m.$1 == name);
    return object.replaceRange(start, end, change(object.substring(start, end)));
  }

  String records(String noted) {
    if (inner.isNotEmpty) return within(noted, 'conflicts', (_) => '[${inner.map((e) => e.raw.text).join(',')}]');
    // The member goes, with the comma beside it.
    final members = JsonSpanReader.objectMemberSpans(noted);
    final i = members.indexWhere((m) => m.$1 == 'conflicts');
    final (_, start, end) = members[i];
    if (i > 0) return noted.replaceRange(members[i - 1].$3, end, '');
    return noted.replaceRange(start, members.length > 1 ? members[1].$2 : end, '');
  }

  final text = within(k.raw.text, 'node', (node) => within(node, 'noted', records));
  return BoxConflict.tryRead(RawJson.trusted(text))!;
}

// [node] without the versions it records; itself when it records none that
// read here.
RawJson _withoutRecords(RawJson node) {
  final k = BoxConflict.tryRead(BoxConflict.other(node: node, at: 0).raw);
  return k == null || k.inner.isEmpty ? node : _withInner(k, const []).node!;
}

// Whether the version [node], recorded for box [boxId], is one of [nodes]
// (live or placed) or [records] already: the same version for a Noted box
// ([holdsBoxVersion]: `rev` and content, 0199, and the seal of a sealed
// version), the same bytes for any other.
// Neither counts the versions recorded inside it: settling one of those takes
// it out of there and changes the bytes.
bool _isThere(RawJson node, String boxId, Iterable<CanvasNode> nodes, Iterable<BoxConflict> records) {
  final version = readNode(node, fallbackId: boxId);
  final bytes = version is BoxRecord ? node : _withoutRecords(node);
  bool same(CanvasNode n) =>
      n.toRaw() == node ||
      (version is BoxRecord
          ? n is BoxRecord && holdsBoxVersion(n, version)
          : n is! BoxRecord && _withoutRecords(n.toRaw()) == bytes);
  return nodes.any(same) ||
      records.any((k) => k.node != null && same(readNode(k.node!, fallbackId: boxId)));
}

// Whether none of [box]'s data may be decoded: it is marked encrypted, or it is
// a steward box with a recorded version that is (0313).
bool _isProtected(BoxRecord box) =>
    isEncryptedBox(box) || box.typeId == stewardBoxTypeId && stewardBoxIsEncrypted(box);

// The decoded data of [box] through [codec], or null when it isn't decoded
// here: another type, a newer data version, marked encrypted, or data the
// codec can't read.
Object? _decoded(BoxRecord? box, BoxCodec<Object?> codec) {
  if (box == null || box.typeId != codec.typeId || box.dataVersion > codec.dataVersion) return null;
  if (_isProtected(box)) return null;
  try {
    return codec.decode(box.data?.decode(), box.dataVersion);
  } on Object {
    return null;
  }
}

// The version [_kept] a settling choice keeps on box [on], and the settings it
// gets (0239): what [merge] and [restrict] take in is written in one edit
// ([box], or [data] for merged content). Nothing is taken in without a codec
// (the box isn't decoded here), or by a sealed box: no settings write reaches
// one. [into]: the merged content that replaces the kept version's.
final class _Settled {
  _Settled(BoxRecord on, this._kept, this._codec, {this._into}) {
    final codec = _codec;
    // A type without settings is never decoded for them.
    if (codec == null || !codec.hasBoxSettings || _isProtected(on)) return;
    _data = _decoded(_kept, codec);
    if (_data != null) _settings = _before = codec.boxSettings(_data);
  }

  final BoxRecord _kept;
  final BoxCodec<Object?>? _codec;
  final Object? _into;
  Object? _data, _before, _settings;
  var _merged = false;

  // Takes in the settings of the version [other] the choice shows: a union of
  // codes and tombstones, the restrictive value where they differ. When that
  // can't be made here they stay as they are.
  void merge(BoxRecord? other) {
    final codec = _codec;
    if (codec == null || _data == null) return;
    final o = _decoded(other, codec);
    if (o != null) {
      final m = mergeBoxSettingsTwoWay(_settings, codec.boxSettings(o));
      if (m.ok) {
        _merged = true;
        if (!_kept.isSealed) _settings = m.value;
        return;
      }
    }
    if (_into != null) _settings = _before = codec.boxSettings(_into);
  }

  // Takes in what the version [other], which the choice doesn't show, revokes
  // ([withRestrictionsOf]); it never grants. False when the kept version can't
  // hold it, or it isn't known here: [other] must then stay recorded.
  bool restrict(BoxRecord? other) => _restrict(other, rights: true);

  // [rights]: with the rights to replace others' text that [other] has off.
  bool _restrict(BoxRecord? other, {required bool rights}) {
    final codec = _codec;
    if (other == null) return true; // not a Noted box: no settings
    if (_into == null && sameBoxVersion(other, _kept)) return true;
    final may = codec != null && codec.typeId == other.typeId ? codec.hasBoxSettings : mayHoldBoxSettings(other.typeId);
    if (!may) return true;
    if (codec == null || _data == null) return false;
    final o = _decoded(other, codec);
    if (o == null) return false;
    final r = withRestrictionsOf(
      _settings,
      codec.boxSettings(o),
      closedWrites: other.typeId == stewardBoxTypeId,
      replaceOthers: rights,
    );
    if (!r.ok) return false;
    if (identical(r.value, _settings)) return true;
    if (_kept.isSealed || codec.withBoxSettings(_data, r.value) == null) return false;
    _settings = r.value;
    return true;
  }

  // Whether the kept version already has what [other] revokes. False when that
  // isn't known here. Not a right to replace others' text: the user may have
  // switched it on since.
  bool holds(BoxRecord? other) => _restrict(other, rights: false) && !_changed;

  bool get _changed => RawJson.encode(_settings).text != RawJson.encode(_before).text;

  // The kept version, its settings committed as an edit; itself when nothing
  // changes.
  BoxRecord box({String? device, int? at}) {
    if (_data == null || !_changed) return _kept;
    final next = _codec!.withBoxSettings(_data, _settings);
    return next == null ? _kept : commitBox(_kept, _codec, next, device: device, at: at);
  }

  // [data], the merged content, with the settings.
  Object? data(Object? data) =>
      _data == null || !_merged && !_changed ? data : _codec!.withBoxSettings(data, _settings) ?? data;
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
  final settled = _Settled(box, box, codec)..merge(_otherOf(c, boxId));
  final records = _recordsOnceSettled(page, box, c, live: [box], settled: settled);
  return page.replaceNode(settled.box(device: device, at: at).withConflicts(records));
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
  final settled = _Settled(box, r0, codec)..merge(box);
  final records = _recordsOnceSettled(page, box, c, live: [r0], settled: settled);
  var r = settled.box(device: device, at: at);
  // Only the content comes from the other node; where the box is and its
  // fixed height stay as this device has them.
  r = r.withBounds(box.bounds).withFixedHeight(box.fixedHeight);
  r = r.withConflicts(records);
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
  final d = codec != null && codec.hasBoxSettings && !_isProtected(box) ? _decoded(added, codec) : null;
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
  final settled = _Settled(box, box, codec)..merge(other);
  final records = _recordsOnceSettled(page, box, c, live: [box, other], settled: settled);
  final i = page.indexOf(boxId);
  return page
      .replaceNode(settled.box(device: device, at: at).withConflicts(records))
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
/// for another type, the box's data version is newer than the codec's, or
/// either version is marked encrypted (0313).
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
  final other = _otherOf(c, boxId);
  if (_isProtected(box) || other != null && _isProtected(other)) return page;
  // The settings are those of both versions merged, whatever the merged data
  // carried (0239).
  final settled = _Settled(box, box, codec, into: data)..merge(other);
  final records = _recordsOnceSettled(page, box, c, live: [box, ?other], settled: settled);
  final next = commitBox(box, codec, settled.data(data), device: device, at: at);
  return page.replaceNode(next.withConflicts(records));
}

/// Clears the `landed` marker of a box ("Leave it here", or after it moved).
NotedPage clearLanded(NotedPage page, String boxId) {
  final box = _box(page, boxId);
  if (box == null) return page;
  return page.replaceNode(box.withoutLanded());
}
