// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../ai/ai_box.dart' show aiBoxTypeId;
import '../ai/ai_code_format.dart' show aiKeyHash;
import '../ai/box_settings.dart';
import '../format/flow/flow_data.dart';
import '../format/flow/flow_ops.dart';
import '../format/flow/flow_steward.dart';
import '../format/note_markdown_import.dart';
import '../model/box_seal.dart' show BoxLabel;

/// How a steward writes a note box.
enum StewardWriteMode {
  /// Add blocks at the end.
  append('append'),

  /// Replace the whole document (only in a box its code owns, while its text
  /// is still the code's own).
  replace('replace');

  const StewardWriteMode(this.wire);

  final String wire;

  static StewardWriteMode? fromWire(Object? wire) {
    for (final m in values) {
      if (m.wire == wire) return m;
    }
    return null;
  }
}

/// A steward's write to a box (Box API 0.19): [content] is markdown for a
/// note box, written by the steward of the Organize code [code]. A write to a
/// flow box carries [ops] instead (Box API 0.20).
final class StewardWrite {
  const StewardWrite({required this.content, required this.mode, required this.code, this.ops});

  final String content;
  final StewardWriteMode mode;

  /// The id of the Organize code the write is made under (never a key).
  final String code;

  /// The flow wire op list as decoded JSON (`[{"op": ...}, ...]`), or null
  /// for a note write. A note codec takes no write with ops; a flow codec
  /// takes only writes with ops ([mode] is then ignored).
  final List<Object?>? ops;
}

/// The box types (with the data versions) a steward may write, the version
/// gate the app and the MCP server both use.
const Map<String, Set<int>> stewardWritableTypes = {
  'noted.note': {1},
  flowTypeId: {flowDataVersion},
};

/// Whether a steward may write a box of [typeId] at [dataVersion].
bool isStewardWritable(String typeId, int dataVersion) => stewardWritableTypes[typeId]?.contains(dataVersion) ?? false;

/// The steward a write by [code] is made for: [steward] when given (task 4b:
/// rights belong to the steward a code belongs to), else the code alone.
StewardRef _stewardOf(String code, StewardRef? steward) => steward ?? StewardRef.forCode(code);

/// The level the steward of [code] has in the box of [typeId] whose settings
/// are [settings] ([BoxSettings.levelFor]; read for none or an unknown
/// version). On an AI box (part C) Write means nothing, so a stored `write`
/// counts as Read, and a steward that doesn't own the box is capped at Read
/// whatever is stored (a crafted file, a future build). [steward] is the
/// steward [code] belongs to (see [StewardRef]); without it only [code] counts.
StewardLevel stewardLevelFor(String typeId, Object? settings, String code, {StewardRef? steward}) {
  final s = BoxSettings.read(settings);
  if (s == null) return StewardLevel.read;
  final ref = _stewardOf(code, steward);
  final level = s.levelFor(ref);
  if (typeId != aiBoxTypeId) return level;
  if (!s.ownedBy(ref)) return StewardLevel.read;
  return level == StewardLevel.write ? StewardLevel.read : level;
}

/// The code a write under [steward] is made with ([StewardWrite.code]): the
/// code that owns the box when the steward does (so the note's text mark stays
/// the steward's own across a rotation), else [code].
String stewardWriteCode(Object? settings, StewardRef steward, String code) {
  final s = BoxSettings.read(settings);
  if (s != null && s.ownedBy(steward)) return s.ownerCode ?? code;
  return code;
}

/// Why the steward of [code] may not make [write] to the box of [typeId]
/// whose data is [json], or null if it may: the note rule
/// ([stewardEditRefusal]) or the flow rule ([stewardFlowRefusal]). A write
/// with ops to a note box, or without ops to a flow box, is refused, as is a
/// type outside [stewardWritableTypes]. [confirmedHere] is the box's level
/// this machine confirmed ([StewardApproval.confirmedLevel]);
/// [stewardAutoCommitUnconfirmed] when the box's level allows the write but
/// was loosened elsewhere and not confirmed here.
String? stewardRefusalFor(
  String typeId,
  Map<String, Object?> json,
  String code,
  StewardWrite write, {
  required StewardLevel confirmedHere,
  StewardRef? steward,
}) {
  switch (typeId) {
    case 'noted.note':
      if (write.ops != null) return stewardOpsOnNoteText;
      return stewardEditRefusal(json, code, write.mode, confirmedHere: confirmedHere, steward: steward);
    case flowTypeId:
      final ops = write.ops;
      if (ops == null) return stewardFlowNeedsOpsText;
      final FlowData data;
      try {
        data = FlowData.fromJson(json);
      } on FormatException {
        return 'This box can\'t be read.';
      }
      final List<FlowWireOp> parsed;
      try {
        parsed = parseFlowOps(ops);
      } on FlowOpError catch (e) {
        return e.message;
      }
      return stewardFlowRefusal(data, code, parsed, confirmedHere: confirmedHere, steward: steward);
  }
  return 'A steward can\'t write this kind of box.';
}

/// The refusal of a write with ops to a note box.
const String stewardOpsOnNoteText = 'Only flow boxes take ops.';

/// The refusal of a write without ops to a flow box.
const String stewardFlowNeedsOpsText = 'A flow box is written with ops.';

/// The SHA-256 (lowercase hex) of a note box's document as stored
/// (`settings.steward.text`, N3): the canonical JSON of the `document` value,
/// the same in the app and the MCP server.
String stewardDocumentHash(Object? document) {
  Object? sort(Object? x) {
    if (x is Map) {
      final keys = [for (final k in x.keys) '$k']..sort();
      return {for (final k in keys) k: sort(x[k])};
    }
    if (x is List) return [for (final e in x) sort(e)];
    return x;
  }

  return aiKeyHash(jsonEncode(sort(document)));
}

// Whether [block] and its whole subtree are empty paragraphs: each node a
// paragraph whose `data.delta` is a list of empty string inserts (or none),
// with no `children` or a list of such nodes. Anything else (text, whitespace,
// an embed, another block type, a malformed node) counts as content, so an
// append keeps it (0244, storage R-1).
bool _emptyParagraph(Object? block) {
  final todo = <Object?>[block];
  while (todo.isNotEmpty) {
    final node = todo.removeLast();
    if (node is! Map || node['type'] != 'paragraph') return false;
    final data = node['data'];
    final delta = data is Map ? data['delta'] : null;
    if (delta is! List || !delta.every((op) => op is Map && op['insert'] == '')) return false;
    if (!node.containsKey('children')) continue;
    final children = node['children'];
    if (children is! List) return false;
    todo.addAll(children);
  }
  return true;
}

/// Why [applyStewardNoteWrite] would lose data: an append to a document whose
/// `children` is there but isn't a list would replace it. Null otherwise (a
/// missing `children`, a list, or a replace, which replaces by request).
String? stewardNoteWriteRefusal(Map<String, Object?> data, StewardWrite write) {
  if (write.mode != StewardWriteMode.append) return null;
  final doc = data['document'];
  if (doc is! Map || !doc.containsKey('children') || doc['children'] is List) return null;
  return 'The box\'s content has a shape this write does not recognize; it was left unchanged.';
}

/// The note data [data] (`{"document": {...}, "settings"?: ...}`) after the
/// steward of `write.code` wrote [write]: the markdown imported as note blocks
/// ([markdownToNoteBlocks], shared with the MCP server), appended or replacing
/// the document. When the box is owned by that code, `settings.steward.text`
/// becomes the hash of the new document in the same record ([N3]). Every
/// other key is kept. The caller checks the rights first
/// ([stewardEditRefusal]).
Map<String, Object?> applyStewardNoteWrite(Map<String, Object?> data, StewardWrite write) {
  final refusal = stewardNoteWriteRefusal(data, write);
  if (refusal != null) throw FormatException(refusal);
  final code = write.code;
  final written = markdownToNoteBlocks(write.content);
  final doc = data['document'];
  final root = doc is Map ? <String, Object?>{for (final e in doc.entries) '${e.key}': e.value} : <String, Object?>{'type': 'page'};
  final kids = root['children'];
  final children = <Object?>[];
  if (write.mode == StewardWriteMode.append && kids is List) {
    children.addAll(kids);
    if (children.isNotEmpty && _emptyParagraph(children.last)) children.removeLast();
  }
  children.addAll(written);
  if (children.isEmpty) {
    children.add({
      'type': 'paragraph',
      'data': {'delta': <Object?>[]},
    });
  }
  final document = {...root, 'children': children};
  final next = <String, Object?>{...data, 'document': document};
  final settings = settingsOfData(data);
  if (BoxSettings.read(settings)?.ownerCode == code) {
    // The text stays the steward's own only if nobody edited it since its last
    // write: refresh the mark only when the document before this write was the
    // one the code last wrote. A missing mark is untrusted (a settlement
    // removes it; a new box has it set at creation), as is a different one:
    // otherwise an append would make a user's edit look like the steward's, and
    // a later replace would erase it.
    final raw = settings is Map ? settings['steward'] : null;
    final last = raw is Map ? raw['text'] : null;
    final before = doc is Map ? stewardDocumentHash(root) : null;
    if (last == null || last != before) return next;
    return dataWithSettings(
      next,
      boxSettingsWith(settings, (s) {
        final st = s['steward'] is Map ? Map<String, Object?>.from(s['steward']! as Map) : <String, Object?>{};
        st['text'] = stewardDocumentHash(document);
        s['steward'] = st;
      }),
    );
  }
  return next;
}

/// The `owner` of a box the steward [stewardId] creates with [code] (task 4b):
/// `{"kind":"steward","steward":"<id>","code":"<code>"}`; the `code` key keeps
/// older builds working. Without [stewardId] the old form, the code alone.
Map<String, Object?> stewardOwnerOf(String code, String? stewardId) => {
  'kind': 'steward',
  if (stewardId != null && stewardId.isNotEmpty) 'steward': stewardId,
  'code': code,
};

/// The data of a note box the steward of [code] creates with [content]: its
/// document, owned by [code] (so Organize for it, with no stored level: a
/// stored level means the user set one), with `steward.text` set to the hash
/// of the empty document the write starts from.
Map<String, Object?> stewardNewNoteData(String content, {required String code, String? stewardId}) {
  final empty = <String, Object?>{
    'type': 'page',
    'children': <Object?>[],
  };
  final base = <String, Object?>{
    'document': empty,
    boxSettingsKey: {
      'v': boxSettingsVersion,
      'owner': stewardOwnerOf(code, stewardId),
      'steward': {'text': stewardDocumentHash(empty)},
    },
  };
  return applyStewardNoteWrite(base, StewardWrite(content: content, mode: StewardWriteMode.replace, code: code));
}

/// The data of an AI box the steward of [code] creates: one empty paragraph
/// (the same document as `AiCodec().create()`, which the AI box package's
/// tests assert; the core can't import the module) and settings that name the
/// code as owner, so the steward has Organize in it (0244, 0246) and nothing
/// more: no legacy `owner` key (0108) and no `steward.text`, because a steward
/// never writes an AI box's content.
Map<String, Object?> stewardNewAiData(String code, {String? stewardId}) => {
  'document': {
    'type': 'page',
    'children': [
      {
        'type': 'paragraph',
        'data': {'delta': <Object?>[]},
      },
    ],
  },
  boxSettingsKey: {
    'v': boxSettingsVersion,
    'owner': stewardOwnerOf(code, stewardId),
  },
};

/// What a create_box of type "ai" with content, ops or a view is refused with.
const String stewardAiStartsEmptyText = 'An AI box starts empty.';

/// The most boxes one request_writer_code may ask codes for.
const int stewardWriterCodesMax = 12;

/// What a request_writer_code is refused with for a box the code may not
/// organize.
const String stewardCodesNotOrganizeText = 'A steward can ask for codes only for AI boxes it may organize.';

/// What a request_writer_code is answered with when the user denies it or
/// doesn't answer in time (`not_approved`).
const String stewardCodesRefusedText = 'The user refused.';

/// What a request_writer_code for a box that changed while the user was asked
/// (or between the question and the save) is refused with.
const String stewardCodesChangedText = 'The box changed while you were asked; ask again.';

/// The data version a steward-made AI box is written at: the AI codec's.
const int stewardNewAiDataVersion = 1;

/// What a refusal gives for a write the box's level allows but that was
/// loosened on another computer and not confirmed here (B8): the running app
/// asks; a closed write answers `pending_approval`.
const String stewardAutoCommitUnconfirmed = 'pending_approval';

/// Why the steward of [code] may not write the note box whose data is [data]
/// in [mode], or null if it may: a settings object of an unknown version
/// leaves the box readable only; both modes need the box's level Write
/// ([BoxSettings.stewardLevel]; a box the code made is Organize), confirmed
/// on this machine unless the code made it ([confirmedHere]); `replace` also
/// needs the document to be the one the code last wrote (`steward.text`).
String? stewardEditRefusal(
  Map<String, Object?> data,
  String code,
  StewardWriteMode mode, {
  required StewardLevel confirmedHere,
  StewardRef? steward,
}) {
  final raw = settingsOfData(data);
  if (raw != null && !isKnownBoxSettings(raw)) {
    return 'This box was set up by a newer version of Noted, so it can only be read.';
  }
  final levels = stewardLevelsFor(raw, code, confirmedHere, steward: steward);
  final what = mode == StewardWriteMode.replace ? 'Replacing this box' : 'Adding to this box';
  final why = stewardLevelRefusal(StewardLevel.write, levels.stored, levels.confirmed, what);
  if (why != null) return why;
  if (mode == StewardWriteMode.replace && BoxSettings.read(raw)?.stewardText != stewardDocumentHash(data['document'])) {
    return 'The box was changed in Noted since this steward wrote it, so it can only be appended to.';
  }
  return null;
}

/// Whether the data [json] of a box of [typeId] reads the way the box's module
/// reads it (its codec's `decode` does not throw), for the types the closed
/// writers support. The one structural check the closed server's `move_box`
/// and `set_page_layout` use for "decodable", where the app asks its codecs;
/// `steward_layout_app_test.dart` keeps the two in step. A type not listed
/// here reads as false.
bool boxDataReads(String typeId, Object? json) {
  switch (typeId) {
    case 'noted.note':
    case aiBoxTypeId:
      return json is Map<String, Object?> && json['document'] is Map<String, Object?>;
    // An image or a file box with no readable reference is an empty box, not an unreadable one.
    case 'noted.image':
    case 'noted.file':
      return true;
    case 'noted.flow':
      try {
        FlowData.fromJson(json);
        return true;
      } on Object {
        return false;
      }
    case 'noted.drawing':
      return _drawingReads(json);
    default:
      return false;
  }
}

bool _drawingReads(Object? json) {
  try {
    if (json is! Map) return false;
    final origin = json['origin'];
    final strokes = json['strokes'];
    final erased = json['erased'];
    if (origin is! List || origin.length != 2 || strokes is! List) return false;
    (origin[0] as num).toDouble();
    (origin[1] as num).toDouble();
    for (final s in strokes) {
      if (s is! Map) return false;
      final pts = s['pts'];
      if (pts is! List || pts.isEmpty || pts.length % 4 != 0) return false;
      s['id'] as String;
      s['tool'] as String?;
      int.parse((s['color'] as String).substring(1), radix: 16);
      (s['size'] as num).toDouble();
      (s['t0'] as num?)?.toInt();
      for (final v in pts) {
        (v as num).toDouble();
      }
    }
    if (erased is List) erased.cast<String>().toList();
    return true;
  } on Object {
    return false;
  }
}

/// Why the steward of [code] may not move or resize the box whose settings
/// are [settings] (it needs Organize), or null.
String? stewardMoveRefusal(
  Object? settings,
  String code, {
  required StewardLevel confirmedHere,
  String? typeId,
  StewardRef? steward,
}) {
  if (settings != null && !isKnownBoxSettings(settings)) {
    return 'This box was set up by a newer version of Noted, so it can only be read.';
  }
  final levels = stewardLevelsFor(settings, code, confirmedHere, typeId: typeId, steward: steward);
  return stewardLevelRefusal(StewardLevel.organize, levels.stored, levels.confirmed, 'Moving this box');
}

/// Why the steward of [code] may not label the box whose settings are
/// [settings] (it needs Organize, as a move does), or null. Pass the settings
/// through [grantingSettings]: a sealed box's levels grant nothing (and a
/// sealed box refuses a label anyway, [sealRefusal]).
String? stewardLabelRefusal(Object? settings, String code, {required StewardLevel confirmedHere, String? typeId, required StewardRef steward}) {
  if (settings != null && !isKnownBoxSettings(settings)) {
    return 'This box was set up by a newer version of Noted, so it can only be read.';
  }
  final levels = stewardLevelsFor(settings, code, confirmedHere, typeId: typeId, steward: steward);
  return stewardLevelRefusal(StewardLevel.organize, levels.stored, levels.confirmed, 'Labelling this box');
}

/// What a steward's `label` argument is refused with.
const String stewardLabelArgText = 'label must be "digest", "source", "snapshot" or "none".';

/// What the server answers when the running app is older than the `set_box_label`
/// steward op: the label is never dropped silently.
const String stewardLabelsOlderText = 'Update Noted to set labels.';

/// What `set_page_layout` is refused with for any `layout` but "managed": a
/// steward never turns the layout off.
const String stewardLayoutFreeText = 'Only the user can switch a page back to free layout, in Page settings.';

/// What the server answers when the running app is older than the
/// `set_page_layout` steward op.
const String stewardLayoutOlderText = "Noted is older than its AI server and can't change a page's layout. Update Noted.";

/// What the server answers when the running app didn't place the box a
/// `move_box` with `area` named in the layout (it ignored `area`, or asked for
/// `x` and `y`).
const String stewardPlaceOlderText = "Noted is older than its AI server and didn't place the box in the layout. Update Noted.";

/// What `move_box` is refused with for a box on a page without managed layout
/// when it has no `x` and `y` (an `area` alone places only on a managed page).
/// An app before `set_page_layout` answered [stewardMoveNeedsXyOlderText]
/// there, which is how the server knows it didn't place the box.
const String stewardMoveNeedsXyText = 'move_box needs x and y on a page without managed layout.';

/// What an app before `set_page_layout` answered to `move_box` with no `x` and
/// `y` for a box it didn't place in the layout.
const String stewardMoveNeedsXyOlderText = 'move_box needs x and y.';

/// The label a steward's `label` argument names (`"none"` is no label), or
/// `ok: false` for anything else.
({bool ok, BoxLabel? label}) stewardLabelArg(Object? value) {
  if (value == 'none') return (ok: true, label: null);
  final l = value is String ? BoxLabel.parse(value) : null;
  return l == null ? (ok: false, label: null) : (ok: true, label: l);
}

/// What a bad box position or size is refused with.
const String stewardBoundsText = 'x and y must be finite numbers, and width and height finite numbers above zero.';

/// Why a steward's box bounds are refused, or null: a given [x] or [y] that
/// isn't finite, or a given [width] or [height] that isn't finite and above
/// zero. An absent value (null) is not checked.
String? stewardBoundsError({double? x, double? y, double? width, double? height}) {
  if ((x != null && !x.isFinite) || (y != null && !y.isFinite)) return stewardBoundsText;
  if ((width != null && !(width.isFinite && width > 0)) || (height != null && !(height.isFinite && height > 0))) return stewardBoundsText;
  return null;
}
