// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../ai/ai_box.dart' show aiBlockText, aiBoxTypeId;
import '../ai/ai_access_read.dart' show AiWriterPermission;
import '../ai/box_settings.dart';
import '../binder/binder.dart' show Binder;
import '../format/flow/flow_steward.dart' show stewardLevelRefusal, stewardLevelsFor;
import '../format/note_markdown.dart' show noteToMarkdown;
import '../format/note_snapshot.dart' show noteSnapshotText;
import '../format/page_format.dart' show decodePageBytes, readPage;
import '../json/raw_json.dart';
import '../model/bounds.dart';
import '../model/box_seal.dart';
import '../model/box_types.dart' show BinderBoxTypes, PageBoxTypes, isEncryptedBox;
import '../model/page.dart';
import 'steward_write.dart' show stewardDocumentHash;

// Rollover (task 8): a box's entries are copied to a sealed archive copy,
// verified there, and only then removed from the live box. Pure Dart over box
// records: the app and the MCP server share it. The order and the retries are
// the callers'; this file holds each step's decision.

/// The key of the rollover setting in a box's `settings`.
const String rolloverSettingsKey = 'rollover';

/// The most characters of a rollover's reason.
const int rolloverReasonMaxChars = 200;

/// What a rollover with no archive page named is refused with.
const String rolloverNoArchiveText = 'Name an archive page, or set one in Binder settings.';

/// What a rollover is refused with when the box's setting is Off.
const String rolloverOffText = 'Rollover is off for this box.';

/// What a rollover is refused with when the box is under its size limit.
const String rolloverUnderLimitText = 'This box is under its size limit.';

/// The prefix check failed: the box no longer starts with the verified blocks.
const String rolloverPrefixText = 'The box changed while it was archived, so nothing was removed.';

/// The box's last rollover is not the one the copy was made after.
const String rolloverMovedText = 'The box was rolled over by someone else meanwhile, so nothing was removed.';

/// When a rollover decides, from the box's setting.
enum RolloverMode {
  /// Never (the default except for agent log boxes).
  off('off'),

  /// When the document is over a size limit, at a run boundary.
  size('size'),

  /// The steward decides (a stage closing or an "archive here" block always
  /// counts). The default for agent log boxes.
  steward('steward');

  const RolloverMode(this.wire);

  final String wire;

  /// The mode named [wire], or null for an absent or unknown value.
  static RolloverMode? fromWire(Object? wire) {
    for (final m in values) {
      if (m.wire == wire) return m;
    }
    return null;
  }
}

/// A box's `settings.rollover`, read leniently: any key may be missing.
final class RolloverSettings {
  const RolloverSettings._(this.json);

  /// The rollover setting of [settings] (empty when none, or when [settings]
  /// is not a version this build reads).
  factory RolloverSettings.read(Object? settings) {
    final s = BoxSettings.read(settings);
    final r = s?.json[rolloverSettingsKey];
    return RolloverSettings._(r is Map ? {for (final e in r.entries) '${e.key}': e.value} : const {});
  }

  /// The rollover setting of the note or AI box [box] (empty when it has none).
  factory RolloverSettings.ofBox(BoxRecord box) => RolloverSettings.read(rolloverBoxSettings(box));

  final Map<String, Object?> json;

  /// Whether a `mode` is stored (known or not).
  bool get hasMode => json.containsKey('mode');

  /// The stored mode: an unknown value reads as [RolloverMode.off] (and stays
  /// stored); null when none is stored.
  RolloverMode? get storedMode => hasMode ? (RolloverMode.fromWire(json['mode']) ?? RolloverMode.off) : null;

  /// The size limit in KB (1 KB = 1,024 bytes), or null.
  int? get limitKb {
    final v = json['limitKb'];
    return v is int && v > 0 ? v : null;
  }

  /// The id of the last rollover that cleared this box, or null.
  String? get lastId {
    final l = json['last'];
    final id = l is Map ? l['id'] : null;
    return id is String ? id : null;
  }

  /// When the last rollover cleared this box (its copy's `seal.to`), ms.
  int? get lastAt {
    final l = json['last'];
    final at = l is Map ? l['at'] : null;
    return at is int ? at : null;
  }
}

/// The mode that applies to the box of [typeId] whose settings are
/// [settings]: the stored one, else Steward-controlled for an agent log box
/// (an AI box whose Writer permission is append-only), else Off.
RolloverMode effectiveRolloverMode(String typeId, Object? settings) {
  final stored = RolloverSettings.read(settings).storedMode;
  if (stored != null) return stored;
  if (typeId == aiBoxTypeId) {
    final p = BoxSettings.read(settings)?.access?.writerPermission ?? AiWriterPermission.append;
    if (p == AiWriterPermission.append) return RolloverMode.steward;
  }
  return RolloverMode.off;
}

/// [settings] with the rollover [mode] (and, for [RolloverMode.size], the
/// limit) set; `last` and every other key stay. Throws a [StateError] for a
/// settings object this build doesn't read.
Map<String, Object?> boxSettingsWithRollover(Object? settings, {required RolloverMode mode, int? limitKb}) =>
    boxSettingsWith(settings, (s) {
      final r = s[rolloverSettingsKey] is Map ? {for (final e in (s[rolloverSettingsKey]! as Map).entries) '${e.key}': e.value} : <String, Object?>{};
      r['mode'] = mode.wire;
      if (mode == RolloverMode.size && limitKb != null) {
        r['limitKb'] = limitKb;
      } else if (mode != RolloverMode.size) {
        r.remove('limitKb');
      }
      s[rolloverSettingsKey] = r;
    });

// ---------------------------------------------------------------------------
// The box's blocks

const String _emptyParagraph = '{"type":"paragraph","data":{"delta":[]}}';

/// The raw text of the top-level blocks of the note or AI box data [data]
/// (`{"document": {"children": [...]}}`), byte for byte, or null when the data
/// doesn't read that way.
List<String>? rolloverBlockTexts(RawJson? data) {
  if (data == null || !data.isObject) return null;
  try {
    final doc = RawObject.parse(data.text)['document'];
    if (doc == null || !doc.isObject) return null;
    final kids = RawObject.parse(doc.text)['children'];
    if (kids == null || !kids.isArray) return null;
    return [for (final (a, b) in JsonSpanReader.arrayItemSpans(kids.text)) kids.text.substring(a, b)];
  } on FormatException {
    return null;
  }
}

/// The top-level blocks of [data] decoded, or null (see [rolloverBlockTexts]).
List<Object?>? rolloverBlocksOf(RawJson? data) {
  final texts = rolloverBlockTexts(data);
  if (texts == null) return null;
  try {
    return [for (final t in texts) jsonDecode(t)];
  } on FormatException {
    return null;
  }
}

bool _deepEq(Object? a, Object? b) {
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !_deepEq(a[k], b[k])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepEq(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

bool _blocksEqual(List<Object?> a, List<Object?> b) => _deepEq(a, b);

/// Whether [blocks] starts with every block of [prefix], in order.
bool rolloverStartsWith(List<Object?> blocks, List<Object?> prefix) {
  if (prefix.isEmpty || blocks.length < prefix.length) return false;
  return _blocksEqual(blocks.sublist(0, prefix.length), prefix);
}

bool _blockIsEmpty(Object? block) {
  if (block is! Map) return false;
  if (block['type'] != 'paragraph') return false;
  final kids = block['children'];
  if (kids is List && kids.isNotEmpty) return false;
  return aiBlockText(block).isEmpty;
}

/// The box's document as canonical JSON bytes (keys sorted): what the size
/// limit measures.
int rolloverDocumentBytes(RawJson? data) {
  if (data == null || !data.isObject) return 0;
  try {
    final doc = RawObject.parse(data.text)['document'];
    if (doc == null) return 0;
    Object? sort(Object? x) {
      if (x is Map) {
        final keys = [for (final k in x.keys) '$k']..sort();
        return {for (final k in keys) k: sort(x[k])};
      }
      if (x is List) return [for (final e in x) sort(e)];
      return x;
    }

    return utf8.encode(jsonEncode(sort(doc.decode()))).length;
  } on FormatException {
    return 0;
  }
}

bool _typeOk(BoxRecord box) =>
    (box.typeId == 'noted.note' || box.typeId == aiBoxTypeId) && box.dataVersion == 1 && !isEncryptedBox(box);

/// The top-level `settings` of the note or AI box [box]'s data, decoded (null
/// when none or the data doesn't read).
Object? rolloverBoxSettings(BoxRecord box) => _settingsOf(box);

Object? _settingsOf(BoxRecord box) {
  final d = box.data;
  if (d == null || !d.isObject) return null;
  try {
    return RawObject.parse(d.text)[boxSettingsKey]?.decode();
  } on FormatException {
    return null;
  }
}

String _snapshotOf(BoxRecord box, RawJson data) {
  final decoded = data.decode();
  if (decoded is! Map<String, Object?>) return box.snapshotText;
  return box.typeId == aiBoxTypeId ? noteToMarkdown(decoded, markAi: true) : noteSnapshotText(decoded);
}

// ---------------------------------------------------------------------------
// Refusal and due

/// Why the steward of [code] may not roll over [box] now, or null. Run at the
/// start and again, on the bytes being replaced, at the clear. Covers the
/// code's level in the box, the box type, the box's state and the box's
/// rollover mode; the caller adds what it alone knows (the code and its
/// approval, reach, the archive page, an open editor). [stewardAutoCommitUnconfirmed]
/// when the level allows it but was loosened elsewhere and not confirmed here.
/// [reason] is the steward's reason (required in Steward mode).
String? rolloverRefusal(
  BoxRecord box,
  String code, {
  required StewardLevel confirmedHere,
  String? reason,
  required StewardRef steward,
}) {
  if (box.isSealed) return sealedBoxText;
  if (holdsUnreadableVersion(box)) {
    return "This box holds another version that can't be read here, so it can't be rolled over.";
  }
  if (blocksAiWrite(box)) return 'This box has a conflict to settle first, so it can\'t be rolled over.';
  if (!_typeOk(box)) return 'Only note and AI boxes can be rolled over.';
  final data = box.data;
  final blocks = rolloverBlocksOf(data);
  if (blocks == null) return 'This box can\'t be read.';
  final settings = _settingsOf(box);
  if (settings != null && !isKnownBoxSettings(settings)) {
    return 'This box was set up by a newer version of Noted, so it can only be read.';
  }
  if (blocks.every(_blockIsEmpty)) return 'This box is empty.';
  final levels = stewardLevelsFor(settings, code, confirmedHere, typeId: box.typeId, steward: steward);
  final level = stewardLevelRefusal(StewardLevel.organize, levels.stored, levels.confirmed, 'Rolling over this box');
  if (level != null) return level;
  switch (effectiveRolloverMode(box.typeId, settings)) {
    case RolloverMode.off:
      return rolloverOffText;
    case RolloverMode.size:
      final limit = RolloverSettings.read(settings).limitKb;
      if (limit == null || rolloverDocumentBytes(data) <= limit * 1024) return rolloverUnderLimitText;
      return null;
    case RolloverMode.steward:
      final r = reason?.trim() ?? '';
      if (r.isEmpty) return 'A reason is required.';
      if (r.length > rolloverReasonMaxChars) return 'The reason is longer than $rolloverReasonMaxChars characters.';
      return null;
  }
}

/// Whether [box] is due for a rollover at a run boundary: Size mode, its
/// document over the limit. A sealed or conflicted box is never due.
bool rolloverDue(BoxRecord box) {
  if (box.isSealed || blocksAiWrite(box) || !_typeOk(box)) return false;
  final settings = _settingsOf(box);
  if (settings != null && !isKnownBoxSettings(settings)) return false;
  if (effectiveRolloverMode(box.typeId, settings) != RolloverMode.size) return false;
  final limit = RolloverSettings.read(settings).limitKb;
  return limit != null && rolloverDocumentBytes(box.data) > limit * 1024;
}

// ---------------------------------------------------------------------------
// Copy

/// The archive copy of a rollover: the sealed SNAPSHOT [box] to publish on the
/// archive page, and the live box's top-level [blocks] it holds (decoded).
final class ArchiveCopy {
  const ArchiveCopy(this.box, this.blocks);

  final BoxRecord box;
  final List<Object?> blocks;
}

/// Builds the archive copy of [live]: a new record of its type and data
/// version, its data from [rawBoxDataForCopy] (no owner, codes or levels, and
/// no `settings.rollover`), so its top-level blocks are the live box's, byte
/// for byte. Labelled SNAPSHOT, then sealed last: `rev` is [rev], the record's
/// revision as published. [after] is the live box's `settings.rollover.last.id`
/// now (null when none); [from] the previous `last.at`; [to] the time of the
/// copy. Null when [live] doesn't read as a note or AI box. [layout] is the
/// managed layout the copy gets on a managed archive page, set before the seal
/// (a sealed record takes no layout command).
ArchiveCopy? buildArchiveCopy({
  required BoxRecord live,
  required String newBoxId,
  required Bounds bounds,
  required String rolloverId,
  required String? after,
  required int? from,
  required int to,
  required String reason,
  required String sourcePage,
  String? sourceTitle,
  required String rev,
  String? device,
  RawJson? layout,
}) {
  final data = live.data;
  final blocks = rolloverBlocksOf(data);
  if (data == null || blocks == null || !_typeOk(live)) return null;
  final copyData = rawBoxDataForCopy(data, dropRollover: true);
  final record = BoxRecord.create(
    id: newBoxId,
    typeId: live.typeId,
    dataVersion: live.dataVersion,
    bounds: bounds,
    data: copyData,
    snapshotText: _snapshotOf(live, copyData),
    rev: rev,
    device: device,
    at: to,
  ).withLabel(BoxLabel.snapshot).withRawLayout(layout);
  final sealed = record.withSeal(
    BoxSeal(
      rev: rev,
      at: to,
      by: 'steward',
      source: BoxSealSource(page: sourcePage, box: live.id, title: sourceTitle),
      from: from,
      to: to,
      reason: reason,
      rollover: rolloverId,
      after: after,
      hasAfter: true,
    ),
  );
  return ArchiveCopy(sealed, blocks);
}

// ---------------------------------------------------------------------------
// Verify

/// A test seam: called with the box id right before a copy on an archive page is
/// decoded. Null in production.
void Function(String boxId)? archiveDecodeHookForTest;

/// Whether [page] holds the archive copy: a sealed record [boxId] of type [typeId] whose
/// top-level blocks deep-equal [blocks] and whose `seal.rollover` is
/// [rollover]. False without decoding it when the page's own header doesn't
/// allow the type, or [allowedAbove], asked with that header, says that what
/// stands above the page doesn't ([typeAllowedAbove]).
bool archiveHolds(
  NotedPage page, {
  required String boxId,
  required String typeId,
  required List<Object?> blocks,
  required String rollover,
  required bool Function(PageMeta header) allowedAbove,
}) {
  final n = page.node(boxId);
  if (n is! BoxRecord || !n.isSealed) return false;
  // The type first: a box of another or unsupported type is never read (invariant 2).
  if (n.typeId != typeId || !_typeOk(n)) return false;
  if (page.meta.boxTypeChoice(typeId) == false) return false;
  if (n.seal?.rollover != rollover || !allowedAbove(page.meta)) return false;
  archiveDecodeHookForTest?.call(n.id);
  final held = rolloverBlocksOf(n.data);
  return held != null && _blocksEqual(held, blocks);
}

/// [archiveHolds] on the bytes of the archive page file, which must be page
/// [pageId]. Any error (bytes that don't parse) is false: it fails closed.
bool archiveHoldsBytes(
  List<int> bytes, {
  required String pageId,
  required String boxId,
  required String typeId,
  required List<Object?> blocks,
  required String rollover,
  required bool Function(PageMeta header) allowedAbove,
}) {
  try {
    final page = readPage(decodePageBytes(bytes));
    return page.id == pageId && archiveHolds(page, boxId: boxId, typeId: typeId, blocks: blocks, rollover: rollover, allowedAbove: allowedAbove);
  } on Object {
    return false;
  }
}

/// Whether nothing above [page], a header just read, turns [typeId] off, by the
/// files as they are now: each parent's page file, by the parent id in the
/// header just read, then [binderFile] (null: the page is in no binder). The
/// page's own choice is the caller's to ask.
///
/// [filesOf]: every file the caller knows to hold a page. [read]: a file's
/// bytes now. False when a page has no file or several, when a file is missing,
/// can't be read or holds another page, and when the parents loop: it fails
/// closed. Synchronous, so it can run inside a publish's last check.
bool typeAllowedAbove(
  PageMeta page,
  String typeId, {
  required Iterable<String> Function(String id) filesOf,
  required String? binderFile,
  required List<int> Function(String path) read,
}) {
  try {
    final seen = {page.id};
    for (var id = page.parentId; id != null;) {
      if (!seen.add(id)) return false;
      // No file, or several, throws.
      final above = readPage(decodePageBytes(read(filesOf(id).toSet().single))).meta;
      if (above.id != id || above.boxTypeChoice(typeId) == false) return false;
      id = above.parentId;
    }
    return binderFile == null || Binder.parse(utf8.decode(read(binderFile))).boxTypeChoice(typeId) != false;
  } on Object {
    return false;
  }
}

/// The unfinished archive copy of [sourceBox] on [archive], if any: sealed and
/// certified, `seal.source.box` = [sourceBox], `seal.after` = [after] (the live
/// box's current `last.id`), and the live blocks [live] start with its blocks.
/// Among several, the latest `seal.at`, then the lowest box id. A copy whose
/// `after` is stale is a duplicate and never picked.
BoxRecord? unfinishedArchiveCopy(
  NotedPage archive, {
  required String sourceBox,
  required String typeId,
  required String? after,
  required List<Object?> live,
}) {
  BoxRecord? best;
  for (final n in archive.nodes) {
    if (n is! BoxRecord || !n.isCertifiedSeal) continue;
    if (n.typeId != typeId || !_typeOk(n)) continue;
    final s = n.seal;
    if (s == null || s.rollover == null || s.source?.box != sourceBox || s.after != after) continue;
    archiveDecodeHookForTest?.call(n.id);
    final blocks = rolloverBlocksOf(n.data);
    if (blocks == null || !rolloverStartsWith(live, blocks)) continue;
    if (best == null) {
      best = n;
      continue;
    }
    final bAt = best.seal?.at ?? 0, nAt = s.at ?? 0;
    if (nAt > bAt || (nAt == bAt && n.id.compareTo(best.id) < 0)) best = n;
  }
  return best;
}

// ---------------------------------------------------------------------------
// Clear

/// The outcome of [clearRolledBlocks]: the cleared record, or [why] it can't.
final class RolloverClear {
  const RolloverClear.cleared(BoxRecord this.box) : why = null;
  const RolloverClear.refused(String this.why) : box = null;

  final BoxRecord? box;
  final String? why;
}

/// Removes from [live] exactly the verified [blocks] (it must still start with
/// them), and in the same record sets `settings.rollover.last = {id, at}` (the
/// mode too when none was stored: [mode]). Blocks after the prefix stay;
/// removing all of them leaves the empty document a new box gets. [after] must
/// still be the box's `last.id`. On a steward-owned note whose `steward.text`
/// matches the document being replaced, `steward.text` becomes the new
/// document's hash; otherwise it is left. Nothing else changes. This is a pure
/// removal of a verified prefix; it never inserts or changes text.
RolloverClear clearRolledBlocks(
  BoxRecord live,
  List<Object?> blocks, {
  required String rolloverId,
  required String? after,
  required int at,
  required RolloverMode mode,
  required String newRev,
  String? device,
}) {
  if (live.isSealed) return const RolloverClear.refused(sealedBoxText);
  final data = live.data;
  final texts = rolloverBlockTexts(data);
  final decoded = rolloverBlocksOf(data);
  if (data == null || texts == null || decoded == null || !rolloverStartsWith(decoded, blocks)) {
    return const RolloverClear.refused(rolloverPrefixText);
  }
  final settings = _settingsOf(live);
  if (settings != null && !isKnownBoxSettings(settings)) {
    return const RolloverClear.refused('This box was set up by a newer version of Noted, so it can only be read.');
  }
  if (RolloverSettings.read(settings).lastId != after) return const RolloverClear.refused(rolloverMovedText);
  final rest = texts.sublist(blocks.length);
  final obj = RawObject.parse(data.text);
  final doc = RawObject.parse(obj['document']!.text);
  final newDoc = doc.set('children', RawJson.trusted('[${(rest.isEmpty ? [_emptyParagraph] : rest).join(',')}]'));
  // steward.text follows only when it matched the document being replaced.
  final oldDocValue = obj['document']!.decode();
  final newDocValue = newDoc.toRaw().decode();
  final owner = BoxSettings.read(settings);
  final stewardOwned = owner != null && (owner.ownerStewardId != null || owner.ownerCode != null);
  final matched = stewardOwned && owner.stewardText == stewardDocumentHash(oldDocValue);
  final nextSettings = boxSettingsWith(settings, (s) {
    final r = s[rolloverSettingsKey] is Map ? {for (final e in (s[rolloverSettingsKey]! as Map).entries) '${e.key}': e.value} : <String, Object?>{};
    if (!r.containsKey('mode')) r['mode'] = mode.wire;
    r['last'] = {'id': rolloverId, 'at': at};
    s[rolloverSettingsKey] = r;
    if (matched) {
      final st = s['steward'] is Map ? {for (final e in (s['steward']! as Map).entries) '${e.key}': e.value} : <String, Object?>{};
      st['text'] = stewardDocumentHash(newDocValue);
      s['steward'] = st;
    }
  });
  final next = obj.set('document', newDoc.toRaw()).set(boxSettingsKey, RawJson.encode(nextSettings)).toRaw();
  return RolloverClear.cleared(
    live.withContent(
      data: next,
      dataVersion: live.dataVersion,
      snapshotText: _snapshotOf(live, next),
      newRev: newRev,
      device: device,
      at: at,
    ),
  );
}
