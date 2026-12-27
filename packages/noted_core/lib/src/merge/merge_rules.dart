// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The field and order rules of the page merge, shared by [mergePage] and by the
// replay of a landed page (recordLostEdits). Not exported.

import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;

import '../json/raw_json.dart';
import '../model/box_seal.dart' show SealedBoxError;
import '../model/ids.dart';
import '../model/page.dart';

/// 128 bits of [text]'s hash, in hex.
String hash128(String text) {
  hashedLength += text.length;
  return sha256.convert(utf8.encode(text)).toString().substring(0, 32);
}

/// How much text [hash128] was given, for the tests of what a save costs.
int hashedLength = 0;

/// The hash of [b]'s content (0199): what `sameBoxContent` compares.
String contentHash(BoxRecord b) =>
    _contentHashes[b] ??= hash128(jsonEncode([b.typeId, b.dataVersion, b.data?.text, b.snapshotText]));

// A box is the same object from save to save until it changes.
final Expando<String> _contentHashes = Expando('content hash');

/// The hash of all of [n] as stored. A box's content goes in as its [contentHash],
/// so that no text is hashed twice.
String nodeHash(CanvasNode n) => _nodeHashes[n] ??= hash128(
  n is BoxRecord
      ? jsonEncode([
          contentHash(n),
          for (final (k, v) in n.fields.entries)
            if (k != 'text' && k != 'noted') [k, v.text],
          for (final (k, v) in n.noted.entries)
            if (k != 'data') [k, v.text],
        ])
      : n.toRaw().text,
);

final Expando<String> _nodeHashes = Expando('node hash');

/// Gives [to] the hashes known of [from], a node with the same text.
void shareHashes(CanvasNode from, CanvasNode to) {
  _nodeHashes[to] ??= _nodeHashes[from];
  if (from is BoxRecord && to is BoxRecord) _contentHashes[to] ??= _contentHashes[from];
}

/// The later written of two versions of a box, the same one on every device. What a
/// merge makes of the two names it as its base: who knows the base knows what came
/// before it.
BoxRecord laterOf(BoxRecord a, BoxRecord b) {
  var order = (a.editedAt ?? 0).compareTo(b.editedAt ?? 0);
  if (order == 0) order = (a.device ?? '').compareTo(b.device ?? '');
  if (order == 0) order = (a.rev ?? '').compareTo(b.rev ?? '');
  return order < 0 ? b : a;
}

/// The later of two times; null when neither is known.
int? laterTime(int? a, int? b) => a == null || (b != null && b > a) ? b : a;

/// [b], which isn't sealed, with these stamps in place of its own (null: none).
BoxRecord withStamps(
  BoxRecord b, {
  required String? rev,
  required String? baseRev,
  required String? device,
  required int? at,
}) {
  if (b.isSealed) throw SealedBoxError(b.id);
  var noted = b.noted;
  for (final (key, Object? value) in <(String, Object?)>[('rev', rev), ('baseRev', baseRev), ('device', device), ('at', at)]) {
    noted = value == null ? noted.remove(key) : noted.set(key, RawJson.encode(value));
  }
  final fields = b.fields.set('noted', noted.toRaw());
  return BoxRecord.tryRead(fields, fields.toRaw())!;
}

/// The revision of a box merged from the revisions [a] and [b], whose content has
/// the hash [content]. A box names one revision it was made from; that it was made
/// from the other too can be told by asking this again with a revision one knows.
/// Two devices that merge the same two versions into the same text get one version.
String mergedRev(String? a, String? b, String content) =>
    a == null || b == null ? newId() : hash128(jsonEncode(['merge', ...[a, b]..sort(), content])).substring(0, 16);

/// The revision of content with the hash [content] that another program wrote into
/// a box without changing its revision [rev]: the same on every device, so that all
/// tell it from the version Noted wrote and none puts the other back.
String unstampedRev(String rev, String content) => hash128(jsonEncode(['unstamped', rev, content])).substring(0, 16);

/// Whether [b] is such an edit, as [unstampedRev] names it.
bool isUnstampedEdit(BoxRecord b) {
  final base = b.baseRev;
  return base != null && b.rev == unstampedRev(base, contentHash(b));
}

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

/// Whether [child] was edited directly from [parent], by their revisions, or made
/// from it and another by a merge or a choice in a conflict ([mergedRev]).
/// Never for a box based on its own revision ([BoxRecord.ancestorRev]), nor for
/// two that name each other ([reciprocalBases]).
bool directlyDescends(BoxRecord child, BoxRecord parent) {
  final base = child.ancestorRev, rev = parent.rev;
  if (rev == null || base == null || reciprocalBases(child, parent)) return false;
  return base == rev || child.rev == mergedRev(base, rev, contentHash(child));
}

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
/// with it (`rev`, `baseRev`, `device`, `at`). Whether that text is derived, so
/// that nobody edited the box, is the type's to say and the caller's to ask.
/// Compares raw JSON and decodes nothing. Never for a sealed box, a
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
