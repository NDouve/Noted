// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The one place that decides whether a box record holds another's version
// (run 2026-12-17-01, design t2b-held-version). Host-only, not part of the Box
// API. Every other file asks these functions; a source test
// (`app/test/held_version_source_test.dart`) fails on a hand-written revision,
// content or seal comparison anywhere else that is not on its allow list.

import '../json/raw_json.dart';
import '../model/page.dart';

/// How a holder [heldVersion] relates to a source version.
enum Held {
  /// The holder is the source's version.
  same,

  /// The holder was edited from the source's version (its `baseRev`).
  successor,

  /// The holder has neither.
  none,
}

/// Whether [x] and [y] hold the same content: type, data version, the raw text
/// of `data` and the snapshot text (0199). A merge helper shared with
/// [mergePage], not part of the Box API.
bool sameBoxContent(BoxRecord x, BoxRecord y) =>
    x.typeId == y.typeId &&
    x.dataVersion == y.dataVersion &&
    x.data == y.data &&
    x.snapshotText == y.snapshotText;

/// Whether the holder [d] is the source [c]'s version, or was edited from it.
///
/// [same]: the content is equal; when [c] has a `rev`, [d] has the same one
/// (when [c] has none, any `rev` of [d] is accepted); and when [c] carries a
/// `seal`, [d] has the same raw seal text, the same sealed state, and is
/// certified whenever [c] is. With [collided] (a copy box that took a new id
/// because a node Noted doesn't own held its id) the sealed state and the
/// certification are not asked, as the box's seal names the old id.
///
/// [successor]: both have a `rev`, they differ, [d] was edited from [c]
/// (`d.baseRev == c.rev`), [c] doesn't name [d]'s `rev` as its own base (two
/// records that name each other are a cycle, not an ancestry), [c] isn't
/// sealed, and the seal rule holds.
Held heldVersion(BoxRecord d, BoxRecord c, {bool collided = false}) {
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
bool sameVersion(BoxRecord a, BoxRecord b) => heldVersion(a, b) == Held.same && heldVersion(b, a) == Held.same;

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
/// For N sites only, where a true answer only keeps a record required. Never
/// where a true answer drops or retires something: it is wider than a version.
bool carriedBy(BoxRecord d, BoxRecord c) => placedAs(d, c) || (d.id != c.id && c.rev != null && d.baseRev == c.rev);

/// Whether [d] has [c]'s `rev` (a claim key; an H test decides afterwards).
bool claimByRev(BoxRecord d, BoxRecord c) => c.rev != null && d.rev == c.rev;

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

bool _revHolds(BoxRecord d, BoxRecord c) => c.rev == null || d.rev == c.rev;

bool _sealHolds(BoxRecord d, BoxRecord c, bool collided) {
  final text = c.noted['seal']?.text;
  if (text == null) return true;
  if (d.noted['seal']?.text != text) return false;
  if (collided) return true;
  return d.isSealed == c.isSealed && (!c.isCertifiedSeal || d.isCertifiedSeal);
}
