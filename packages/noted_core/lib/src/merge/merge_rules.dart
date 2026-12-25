// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The field and order rules of the page merge, shared by [mergePage] and by the
// replay of a landed page (recordLostEdits). Not exported.

import '../json/raw_json.dart';
import '../model/box_types.dart';
import '../model/page.dart';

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
/// two that name each other ([reciprocalBases]), nor for an unmarked [child] of
/// a [parent] marked encrypted: a mark leaves the revision as it is, so the
/// child may come from before it, and may not replace the marked version.
bool directlyDescends(BoxRecord child, BoxRecord parent) =>
    parent.rev != null &&
    child.ancestorRev == parent.rev &&
    !reciprocalBases(child, parent) &&
    !(hasEncryptionMark(parent) && !hasEncryptionMark(child));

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

/// Whether [a] and [b] differ at most in the saved text and what is written
/// with it (`rev`, `baseRev`, `device`, `at`). The text is derived from `data`
/// and from what the page shows, so two devices write it though nobody edited
/// the box. Compares raw JSON and decodes nothing. Never for a sealed box, a
/// box without a `rev`, or an equal `rev` with other content (0199).
///
/// [asVersion] also leaves out what isn't part of a version: the place, the
/// recorded `conflicts` and the landed marker.
bool differOnlyInSavedText(BoxRecord a, BoxRecord b, {bool asVersion = false}) {
  if (a.isSealed || b.isSealed || a.rev == null || b.rev == null || a.rev == b.rev) return false;
  String rest(BoxRecord x) {
    var fields = x.fields.remove('text').remove('noted');
    var noted = x.noted.remove('rev').remove('baseRev').remove('device').remove('at');
    if (asVersion) {
      for (final key in const ['x', 'y', 'width', 'height']) {
        fields = fields.remove(key);
      }
      noted = noted.remove('layout').remove('fixedHeight').remove('conflicts').remove('landed');
    }
    return '${fields.toRaw().text}${noted.toRaw().text}';
  }

  return rest(a) == rest(b);
}

/// Of two boxes with the same `data` and other saved text, the one whose text
/// every device keeps, whichever side it has it on: the later written, then the
/// greater text, then the greater `rev` (last, so that a merge's new one
/// doesn't change the choice when it is merged again).
BoxRecord laterSavedText(BoxRecord a, BoxRecord b) {
  var order = (a.editedAt ?? 0).compareTo(b.editedAt ?? 0);
  if (order == 0) order = a.snapshotText.compareTo(b.snapshotText);
  if (order == 0) order = (a.rev ?? '').compareTo(b.rev ?? '');
  return order < 0 ? b : a;
}
