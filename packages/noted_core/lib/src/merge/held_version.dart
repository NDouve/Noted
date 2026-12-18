// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The one place that decides whether a page still holds a version of a box
// (run 2026-12-18-01, design t3-held-version, revision 3, over run 2026-12-17-01's
// pairwise rules). Host-only, not part of the Box API. "Held" has four parts:
// the version (revision, content, seal, ancestry), the holder's alternatives
// (every element of its `conflicts` field, by raw bytes), which candidate is
// claimed, and what the user settled. [heldVersion] decides all four; every
// other file asks it, and a source test (`app/test/held_version_source_test.dart`)
// fails on a hand-written comparison or a read of the filtering getter
// elsewhere.

import '../json/raw_json.dart';
import '../model/ids.dart';
import '../model/page.dart';

/// How a candidate relates to a version a page must hold.
enum Held {
  /// The candidate is the version.
  same,

  /// The candidate was edited from the version (its `baseRev`).
  successor,

  /// The candidate records the version in its `conflicts`.
  recorded,

  /// The candidate carries the version forward (Place both and what edits it);
  /// only for the `carry` use.
  carried,

  /// None of these.
  none,
}

/// What a caller asks [heldVersion] for; it decides the accepted relations.
enum HeldUse {
  /// {same, successor} against one candidate: no claims, no completeness. Only
  /// where the caller unions or records the alternatives itself.
  compare,

  /// {same}: which node a version is.
  select,

  /// {same, recorded}.
  hold,

  /// {same, successor, recorded}: whether a kept version may be let go.
  retire,

  /// retire's relations plus [Held.carried], with no completeness check: only
  /// to keep a record required.
  carry,
}

/// One version that must stay held.
final class Want {
  const Want(this.node, {this.resolved = false, this.resolvedEntries = const {}, this.collided = false});

  /// A [BoxRecord], or a [ForeignNode] (held only by its raw bytes).
  final CanvasNode node;

  /// The user settled this version away (0120): it needs no holder.
  final bool resolved;

  /// The elements of its `conflicts`, at any depth, the user settled: exempt as
  /// versions, their own alternatives stay required.
  final Set<RawJson> resolvedEntries;

  /// Its id holds a node Noted doesn't own in the original: the seal's sealed
  /// state is not asked.
  final bool collided;
}

/// The answer for one [Want].
final class Holding {
  const Holding(this.held, {this.at, this.unheld = const []});

  /// The accepted relation of the claimed candidate, or [Held.none].
  final Held held;

  /// The index in the candidates, claimed by this want alone (null: none, or a
  /// resolved want that needs no holder).
  final int? at;

  /// The want's `conflicts` elements (the deepest unheld ones) that nothing holds.
  final List<RawJson> unheld;
}

/// Whether [x] and [y] hold the same content: type, data version, the raw text
/// of `data` and the snapshot text (0199). A merge helper shared with
/// [mergePage], not part of the Box API.
bool sameBoxContent(BoxRecord x, BoxRecord y) =>
    x.typeId == y.typeId &&
    x.dataVersion == y.dataVersion &&
    x.data == y.data &&
    x.snapshotText == y.snapshotText;

/// The deepest nesting of recorded versions looked at (0290).
const int _maxDepth = 64;

/// The most nested-alternative checks one [heldVersion] call makes; past it an
/// alternative counts as unheld (keeps a duplicate record, never loses one).
const int _maxVisits = 20000;

// ---------------------------------------------------------------------------
// The raw `conflicts` field.

/// Every element of [b]'s `conflicts` as stored, readable or not. A field that
/// isn't an array, or doesn't parse, is opaque: for holding it counts as one
/// element, compared by its raw text, and writers never rewrite it
/// ([conflictsOpaque], [addConflictEntries]).
List<RawJson> conflictEntries(BoxRecord b) {
  final raw = b.noted['conflicts'];
  if (raw == null) return const [];
  if (!raw.isArray) return [raw];
  try {
    return JsonSpanReader.readArray(raw.text);
  } on FormatException {
    return [raw];
  }
}

/// Whether [b] has a `conflicts` field that isn't a readable array.
bool conflictsOpaque(BoxRecord b) {
  final raw = b.noted['conflicts'];
  if (raw == null) return false;
  if (!raw.isArray) return true;
  try {
    JsonSpanReader.readArray(raw.text);
    return false;
  } on FormatException {
    return true;
  }
}

/// [b] with its `conflicts` set to [entries] as raw elements (empty removes the
/// field). Every other field is kept as written. An opaque field is never
/// rewritten: [b] is returned as it is unless [entries] is that field itself.
BoxRecord withConflictEntries(BoxRecord b, List<RawJson> entries) {
  if (conflictsOpaque(b)) return b;
  final text = entries.isEmpty ? null : '[${entries.map((e) => e.text).join(',')}]';
  if (b.noted['conflicts']?.text == text) return b;
  if (text == null && !b.noted.containsKey('conflicts')) return b;
  final noted = text == null ? b.noted.remove('conflicts') : b.noted.set('conflicts', RawJson.trusted(text));
  final fields = b.fields.set('noted', noted.toRaw());
  return BoxRecord.tryRead(fields, fields.toRaw()) ?? b;
}

/// Records [add] on [b] after what it holds, each once (by its node's bytes), version
/// records before a `deleted` one (the page issues list shows the first). When
/// [b]'s field is opaque the box is left as it is and each added version is put
/// beside it as a node with a fresh id ([beside]); a `deleted` record holds no
/// content and is not.
({BoxRecord box, List<CanvasNode> beside}) addConflictEntries(BoxRecord b, Iterable<BoxConflict> add) {
  if (conflictsOpaque(b)) {
    final beside = <CanvasNode>[];
    for (final c in add) {
      final node = c.node;
      if (node == null) continue;
      final n = readNode(node, fallbackId: newId());
      beside.add(switch (n) {
        BoxRecord() => n.withId(newId()),
        ForeignNode() => n.copyWithId(newId()) ?? n,
      });
    }
    return (box: b, beside: beside);
  }
  final all = [...conflictEntries(b)];
  bool deleted(RawJson e) => BoxConflict.tryRead(e)?.deleted ?? false;
  // Once per recorded version (its node's bytes), whatever time it was saved.
  bool has(BoxConflict c) => all.any(
    (e) => e == c.raw || (c.deleted ? deleted(e) : c.node != null && BoxConflict.tryRead(e)?.node == c.node),
  );
  for (final c in add) {
    if (!has(c)) all.add(c.raw);
  }
  final ordered = [
    for (final e in all)
      if (!deleted(e)) e,
    for (final e in all)
      if (deleted(e)) e,
  ];
  return (box: withConflictEntries(b, ordered), beside: const []);
}

/// [b]'s `conflicts` field as stored (null when it has none), readable or not.
RawJson? rawConflictsField(BoxRecord b) => b.noted['conflicts'];

/// [b] with its `conflicts` field set to [field] exactly as given (null removes
/// it), whether or not [b]'s own field reads: the way an opaque field is carried
/// from one box to another, byte for byte.
BoxRecord withRawConflictsField(BoxRecord b, RawJson? field) {
  if (b.noted['conflicts']?.text == field?.text) return b;
  final noted = field == null ? b.noted.remove('conflicts') : b.noted.set('conflicts', field);
  final fields = b.fields.set('noted', noted.toRaw());
  return BoxRecord.tryRead(fields, fields.toRaw()) ?? b;
}

/// Whether [b]'s `conflicts` hold content this build can't read: a field that
/// isn't an array, or an array element that isn't a readable record. Such
/// content is only ever copied whole (invariant 2): never filtered, stripped or
/// settled.
bool hasUnreadableConflicts(BoxRecord b) =>
    conflictsOpaque(b) || conflictEntries(b).any((e) => BoxConflict.tryRead(e) == null);

/// The merge of two boxes' `conflicts` when either field isn't an array
/// ([conflictsOpaque]; an array's unreadable elements are carried raw by the
/// ordinary union), for [r] (the box a merge keeps, whose own field
/// is left exactly as it is) and [other] (the displaced side's box). No array is
/// filtered or replaced: when the two fields differ, the displaced side's whole
/// box is kept beside, raw, under a fresh id.
({BoxRecord box, List<CanvasNode> beside}) carryOpaqueConflicts(BoxRecord r, BoxRecord other) {
  if (!conflictsOpaque(r) && !conflictsOpaque(other)) return (box: r, beside: const []);
  if (rawConflictsField(r)?.text == rawConflictsField(other)?.text) return (box: r, beside: const []);
  return (box: r, beside: [other.withId(newId())]);
}

/// The form in which [c] is recorded in a box's `conflicts`: for a recovery
/// merge without its own `conflicts`, which are combined separately.
RawJson recordedForm(CanvasNode c, bool forRecovery) =>
    forRecovery && c is BoxRecord && conflictEntries(c).isNotEmpty ? c.withoutConflicts().toRaw() : c.toRaw();

/// [b] as raw text without its `conflicts` field: the second recorded form of a
/// version (the first is [b] as it is).
RawJson bareForm(BoxRecord b) => b.withoutConflicts().toRaw();

/// Whether [n] is [c] but for its id, or the same raw node.
bool sameModuloId(CanvasNode n, ForeignNode c) =>
    n.toRaw() == c.toRaw() || (c.raw.isObject && n.toRaw().isObject && c.copyWithId(n.id)?.toRaw() == n.toRaw());

/// The box a recorded conflict version [k] holds, or null when it records a
/// deletion, or a node that isn't a readable box.
BoxRecord? readRecorded(BoxConflict k) {
  final node = k.node;
  if (node == null || !node.isObject) return null;
  try {
    return BoxRecord.tryRead(RawObject.parse(node.text), node);
  } on FormatException {
    return null;
  }
}

/// The box a raw `conflicts` element records, or null (unreadable, a deletion).
BoxRecord? readRecordedEntry(RawJson e) {
  final k = BoxConflict.tryRead(e);
  return k == null ? null : readRecorded(k);
}

// ---------------------------------------------------------------------------
// The pairwise version tests.

/// Whether the holder [d] is the source [c]'s version, or was edited from it.
///
/// [Held.same]: the content is equal; when [c] has a `rev`, [d] has the same one
/// (when [c] has none, any `rev` of [d] is accepted); and when [c] carries a
/// `seal`, [d] has the same raw seal text, the same sealed state, and is
/// certified whenever [c] is. With [collided] (a copy box that took a new id
/// because a node Noted doesn't own held its id) the sealed state and the
/// certification are not asked, as the box's seal names the old id.
///
/// [Held.successor]: both have a `rev`, they differ, [d] was edited from [c]
/// (`d.baseRev == c.rev`), [c] doesn't name [d]'s `rev` as its own base (two
/// records that name each other are a cycle, not an ancestry), [c] isn't
/// sealed, and the seal rule holds.
Held versionOf(BoxRecord d, BoxRecord c, {bool collided = false}) {
  final seal = _sealHolds(d, c, collided);
  if (sameBoxContent(d, c) && _revHolds(d, c) && seal) return Held.same;
  final dRev = d.rev;
  final cRev = c.rev;
  if (cRev != null && dRev != null && cRev != dRev && d.baseRev == cRev && c.baseRev != dRev && !c.isSealed && seal) {
    return Held.successor;
  }
  return Held.none;
}

/// Whether [a] and [b] are the same version of a box, each held by the other.
bool sameVersion(BoxRecord a, BoxRecord b) => versionOf(a, b) == Held.same && versionOf(b, a) == Held.same;

/// The loosest test: [d]'s content is [c]'s and the `rev`s are equal when both
/// are present. Seals are ignored. For a decision that acts on "not held",
/// where a stricter answer would widen what is dropped.
bool mayHold(BoxRecord d, BoxRecord c) => sameBoxContent(d, c) && (d.rev == null || c.rev == null || d.rev == c.rev);

/// Whether [d] is what Place both made of [c]: another id, the content and
/// the `rev` ([BoxRecord.unsealedCopy] drops the seal and nothing else).
bool placedAs(BoxRecord d, BoxRecord c) => d.id != c.id && sameBoxContent(d, c) && _revHolds(d, c);

/// Whether [d] carries [c] forward after Place both: [placedAs] (the exact
/// copy), or another box edited from [c]'s `rev` (`d.baseRev == c.rev`), seals
/// ignored. Place both rewrites the copy's settings in two more ways, each
/// minting a new `rev` whose `baseRev` is the recorded `rev`: `commitBox` when
/// the copy has settings (codes or not), and `rawBoxForCopy` when no codec
/// decodes it (a disallowed type or unreadable data; note, AI and flow boxes
/// at data version 1).
///
/// For `carry` only, where a true answer only keeps a record required. Never
/// where a true answer drops or retires something: it is wider than a version.
bool carriedBy(BoxRecord d, BoxRecord c) => placedAs(d, c) || (d.id != c.id && c.rev != null && d.baseRev == c.rev);

bool _revHolds(BoxRecord d, BoxRecord c) => c.rev == null || d.rev == c.rev;

bool _sealHolds(BoxRecord d, BoxRecord c, bool collided) {
  final text = c.noted['seal']?.text;
  if (text == null) return true;
  if (d.noted['seal']?.text != text) return false;
  if (collided) return true;
  return d.isSealed == c.isSealed && (!c.isCertifiedSeal || d.isCertifiedSeal);
}

// ---------------------------------------------------------------------------
// The page-level decision.

/// For each of [wants], whether [candidates] hold it, under [use]'s accepted
/// relations: the claimed candidate, and the alternatives nothing holds.
///
/// Rules (the design note's §3): a version is [Held.same], [Held.successor] or
/// [Held.recorded]; every alternative of a want (each element of its
/// `conflicts` by raw bytes, nested to depth 64) is held by the candidate's own
/// elements or, for an element that reads as a box, itself by some candidate;
/// a landed marker on the want needs one on the candidate. Claims are one to
/// one and a candidate is tested completely before it is claimed: the one at
/// the want's id, then complete same (wants with a `rev` first), successor,
/// recorded, and for `carry` the carried ones. A resolved want needs no holder;
/// it is satisfied when its alternatives are held or exempt as settled versions.
///
/// [carriers] (box id → raw records it carries), [madeHere] and [fileIds] are
/// read only for [HeldUse.carry]: a box carries a record when it is the exact
/// copy, edited from the recorded revision, holds its content, has it in
/// [carriers], or (a box of unknown origin: not in [madeHere] and not in
/// [fileIds]) is of its type.
List<Holding> heldVersion(
  List<Want> wants,
  List<CanvasNode> candidates, {
  required HeldUse use,
  Map<String, Set<RawJson>> carriers = const {},
  Set<String> madeHere = const {},
  Set<String> fileIds = const {},
}) {
  final ctx = _Match(candidates, use, carriers, madeHere, fileIds);
  if (use == HeldUse.compare) {
    return [
      for (final w in wants)
        if (candidates.isEmpty) const Holding(Held.none) else ctx.compare(w, candidates.first),
    ];
  }
  final out = List<Holding?>.filled(wants.length, null);
  final claimed = <int>{};
  for (var i = 0; i < wants.length; i++) {
    if (wants[i].resolved) out[i] = ctx.resolvedHolding(wants[i]);
  }

  void pass(bool Function(int i) wantOk, bool Function(Held) relOk, {bool ownId = false}) {
    for (var i = 0; i < wants.length; i++) {
      if (out[i] != null || !wantOk(i)) continue;
      for (var j = 0; j < candidates.length; j++) {
        if (claimed.contains(j)) continue;
        if (ownId && candidates[j].id != wants[i].node.id) continue;
        final rel = ctx.relation(wants[i], candidates[j]);
        if (!relOk(rel) || !ctx.accepts(rel)) continue;
        if (!ctx.complete(wants[i], candidates[j], 0)) continue;
        claimed.add(j);
        out[i] = Holding(rel, at: j);
        break;
      }
    }
  }

  bool any(Held h) => h != Held.none && h != Held.carried;
  bool hasRev(int i) {
    final n = wants[i].node;
    return n is BoxRecord && n.rev != null;
  }

  pass((i) => true, any, ownId: true);
  pass(hasRev, (h) => h == Held.same);
  pass((i) => !hasRev(i), (h) => h == Held.same);
  pass((i) => true, (h) => h == Held.successor);
  pass((i) => true, (h) => h == Held.recorded);
  if (use == HeldUse.carry) {
    for (var i = 0; i < wants.length; i++) {
      if (out[i] != null) continue;
      for (var j = 0; j < candidates.length; j++) {
        if (claimed.contains(j) || ctx.carried(wants[i], candidates[j]) == false) continue;
        claimed.add(j);
        out[i] = Holding(Held.carried, at: j);
        break;
      }
    }
  }
  return [for (var i = 0; i < wants.length; i++) out[i] ?? Holding(Held.none, unheld: ctx.unheldOf(wants[i]))];
}

class _Match {
  _Match(this.cands, this.use, this.carriers, this.madeHere, this.fileIds);

  final List<CanvasNode> cands;
  final HeldUse use;
  final Map<String, Set<RawJson>> carriers;
  final Set<String> madeHere;
  final Set<String> fileIds;
  final Map<BoxRecord, Set<RawJson>> _entries = Map.identity();
  final Map<String, bool> _nested = {};
  int _visits = 0;

  bool accepts(Held h) => switch (use) {
    HeldUse.compare => h == Held.same || h == Held.successor,
    HeldUse.select => h == Held.same,
    HeldUse.hold => h == Held.same || h == Held.recorded,
    HeldUse.retire || HeldUse.carry => h == Held.same || h == Held.successor || h == Held.recorded,
  };

  Set<RawJson> entriesOf(BoxRecord d) => _entries[d] ??= conflictEntries(d).toSet();

  Holding compare(Want w, CanvasNode d) {
    final rel = relation(w, d);
    return rel == Held.same || rel == Held.successor ? Holding(rel, at: 0) : const Holding(Held.none);
  }

  Held relation(Want w, CanvasNode d) {
    final n = w.node;
    if (n is BoxRecord) {
      if (d is! BoxRecord) return Held.none;
      final v = versionOf(d, n, collided: w.collided);
      if (v != Held.none) return v;
      return use == HeldUse.compare ? Held.none : (_records(d, n.toRaw(), n.withoutConflicts().toRaw()) ? Held.recorded : Held.none);
    }
    if (use == HeldUse.compare) return Held.none;
    if (n is ForeignNode) {
      if (sameModuloId(d, n)) return Held.same;
      if (d is BoxRecord && _records(d, n.toRaw(), n.toRaw())) return Held.recorded;
    }
    return Held.none;
  }

  bool _records(BoxRecord d, RawJson a, RawJson b) {
    for (final e in entriesOf(d)) {
      final node = BoxConflict.tryRead(e)?.node;
      if (node != null && (node == a || node == b)) return true;
    }
    return false;
  }

  /// Whether [d] carries [w] forward (rule 3).
  bool carried(Want w, CanvasNode d) {
    final x = w.node;
    if (x is! BoxRecord || d is! BoxRecord || d.id == x.id) return false;
    if (carriedBy(d, x) || mayHold(d, x)) return true;
    final c = carriers[d.id];
    if (c != null && (c.contains(x.toRaw()) || c.contains(x.withoutConflicts().toRaw()))) return true;
    // A box of unknown origin: neither made here nor a Place-both copy (whose
    // origin is known and says which record it carries).
    return c == null && !fileIds.contains(d.id) && d.typeId == x.typeId && !madeHere.contains(d.id);
  }

  /// Whether [d], related to [w] by an accepted relation, is complete: every
  /// alternative held and the landed marker kept.
  bool complete(Want w, CanvasNode d, int depth) {
    if (use == HeldUse.carry) return true;
    final x = w.node;
    if (x is! BoxRecord) return true;
    if (d is! BoxRecord) return false;
    if (x.landed != null && d.landed == null) return false;
    return _unheld(x, d, w.resolvedEntries, depth).isEmpty;
  }

  /// The elements of [x]'s `conflicts` nothing holds: against [holder]'s own
  /// elements, or (no holder) any candidate's. An element the user settled
  /// is exempt as a version, its own alternatives are not.
  List<RawJson> _unheld(BoxRecord x, BoxRecord? holder, Set<RawJson> settled, int depth) {
    final out = <RawJson>[];
    for (final e in conflictEntries(x)) {
      if (_altHeld(e, x, holder, depth)) continue;
      if (settled.contains(e)) {
        final inner = readRecordedEntry(e);
        if (inner != null) {
          if (depth >= _maxDepth) {
            out.add(e);
          } else {
            out.addAll(_unheld(inner, holder, settled, depth + 1));
          }
        }
        continue;
      }
      out.add(e);
    }
    return out;
  }

  bool _altHeld(RawJson e, BoxRecord parent, BoxRecord? holder, int depth) {
    if (holder != null) {
      if (entriesOf(holder).contains(e)) return true;
    } else {
      for (final d in cands) {
        if (d is BoxRecord && entriesOf(d).contains(e)) return true;
      }
    }
    if (depth >= _maxDepth) return false;
    // A holder's alternative that only some other candidate holds is not counted
    // for `select`: the settlement re-check sees the holder alone (the identity
    // of the candidate that supplied it is not kept).
    if (holder != null && use == HeldUse.select) return false;
    return _nestedHeld(e, parent, depth);
  }

  // Whether the version [e] records is itself held, as a nested want, by some
  // candidate. Memoised per element: the answer doesn't depend on who asks, so
  // the work is bounded by the elements and candidates, and past [_maxVisits]
  // the answer is "unheld" (a duplicate record, never a loss).
  bool _nestedHeld(RawJson e, BoxRecord parent, int depth) {
    final rec = readRecordedEntry(e);
    // The box recording a version that shares its revision (or was edited from
    // it) with other content makes a later edit's `baseRev` no evidence.
    final shared = rec != null && (parent.rev == rec.rev || parent.baseRev == rec.rev) && !sameBoxContent(parent, rec);
    final key = '${shared ? 1 : 0}${e.text}';
    final known = _nested[key];
    if (known != null) return known;
    if (++_visits > _maxVisits) return false;
    _nested[key] = false; // a cycle of records holds nothing
    var held = false;
    if (rec != null) {
      final nested = Want(rec);
      for (final d in cands) {
        final rel = relation(nested, d);
        if (!accepts(rel)) continue;
        // A later edit holds a recorded version when the revision it was edited
        // from names that version; not when the box recording it shares that
        // revision with other content (another editor kept it), unless the
        // controller knows the edit as the version's own Place-both copy.
        if (rel == Held.successor && shared && !(d is BoxRecord && _carries(d, rec))) continue;
        if (complete(nested, d, depth + 1)) {
          held = true;
          break;
        }
      }
    }
    return _nested[key] = held;
  }

  // Whether the controller knows [d] as a Place-both copy of [rec].
  bool _carries(BoxRecord d, BoxRecord rec) {
    final c = carriers[d.id];
    return c != null && (c.contains(rec.toRaw()) || c.contains(rec.withoutConflicts().toRaw()));
  }

  List<RawJson> unheldOf(Want w) {
    final x = w.node;
    return x is BoxRecord ? _unheld(x, null, w.resolvedEntries, 0) : const [];
  }

  /// A resolved want: satisfied (no holder needed) when no alternative of it is
  /// unheld; else none with those.
  Holding resolvedHolding(Want w) {
    final unheld = unheldOf(w);
    return unheld.isEmpty ? const Holding(Held.same) : Holding(Held.none, unheld: unheld);
  }
}
