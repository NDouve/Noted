// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../json/raw_json.dart';
import '../model/bounds.dart';
import '../model/box_seal.dart';
import '../model/page.dart';
import 'page_format.dart';

/// Replaces the content of the box [boxId] in the page file [pageText] and
/// returns the new file text, or null if there is no such box or the file
/// can't be read (damaged, or written by a newer format: such a file must
/// not be changed).
///
/// This is a splice, not a rewrite: only the text of that one box record is
/// replaced, and every other byte of [pageText], including the whitespace and
/// layout of the other boxes, is kept exactly as it was (invariant 2). The
/// record is changed the way `commitBox` changes it: `data`, `v` (the data
/// version), the snapshot text, a new revision [newRev] with the old one as
/// `baseRev`, and the edited-by [device] and edited-at [at] stamps (a stamp
/// left null is removed). Geometry and every field the core doesn't know are
/// kept.
///
/// A sealed box record is refused with a [SealedBoxError] (its [message] is
/// the refusal), never with null: the caller's handler catches it explicitly
/// and answers the seal refusal, not an unreadable page.
String? spliceBoxContent(
  String pageText,
  String boxId, {
  required RawJson data,
  required int dataVersion,
  required String snapshotText,
  required String newRev,
  String? device,
  int? at,
}) {
  try {
    final bom = pageText.isNotEmpty && pageText.codeUnitAt(0) == 0xFEFF ? 1 : 0;
    final source = bom == 0 ? pageText : pageText.substring(bom);
    // Reading the page first applies the same checks as opening it.
    readPage(source);
    final top = JsonSpanReader.objectEntrySpans(source);
    (String, int, int)? nodes;
    for (final e in top) {
      if (e.$1 == 'nodes') {
        nodes = e;
        break;
      }
    }
    if (nodes == null) return null;
    final array = source.substring(nodes.$2, nodes.$3);
    for (final (start, end) in JsonSpanReader.arrayItemSpans(array)) {
      final raw = RawJson.trusted(array.substring(start, end));
      if (!raw.isObject) continue;
      final fields = RawObject.parse(raw.text);
      // The first node with this id is the box, as the page model sees it; if
      // that one isn't a readable box record there is nothing to change.
      if (fields.string('id') != boxId) continue;
      final box = BoxRecord.tryRead(fields, raw);
      if (box == null) return null;
      if (box.isSealed) throw SealedBoxError(box.id);
      final next = box.withContent(
        data: data,
        dataVersion: dataVersion,
        snapshotText: snapshotText,
        newRev: newRev,
        device: device,
        at: at,
      );
      final from = bom + nodes.$2 + start;
      final to = bom + nodes.$2 + end;
      return pageText.replaceRange(from, to, next.toRaw().text);
    }
  } on FormatException {
    return null;
  } on PageFormatException {
    return null;
  }
  return null;
}

// The page text without a byte order mark, the BOM's length, the parsed page
// and the span of the `nodes` array; null when the file can't be read.
({String source, int bom, NotedPage page, (String, int, int)? nodes, List<(String, int, int)> top})? _open(String pageText) {
  try {
    final bom = pageText.isNotEmpty && pageText.codeUnitAt(0) == 0xFEFF ? 1 : 0;
    final source = bom == 0 ? pageText : pageText.substring(bom);
    final page = readPage(source);
    final top = JsonSpanReader.objectEntrySpans(source);
    (String, int, int)? nodes;
    for (final e in top) {
      if (e.$1 == 'nodes') {
        nodes = e;
        break;
      }
    }
    return (source: source, bom: bom, page: page, nodes: nodes, top: top);
  } on FormatException {
    return null;
  } on PageFormatException {
    return null;
  }
}

/// Adds [node] as the last node of the page file [pageText] and returns the
/// new file text, or null if the file can't be read, has no `nodes` array, or
/// already holds a node with [node]'s id. Every other byte is kept (a steward's
/// new box, 0239).
String? spliceAppendNode(String pageText, CanvasNode node) {
  final o = _open(pageText);
  final nodes = o?.nodes;
  if (o == null || nodes == null) return null;
  if (o.page.node(node.id) != null) return null;
  try {
    final array = o.source.substring(nodes.$2, nodes.$3);
    final items = JsonSpanReader.arrayItemSpans(array);
    final text = node.toRaw().text;
    if (items.isEmpty) {
      final open = array.indexOf('[');
      if (open < 0) return null;
      final at = o.bom + nodes.$2 + open + 1;
      return pageText.replaceRange(at, at, text);
    }
    final at = o.bom + nodes.$2 + items.last.$2;
    return pageText.replaceRange(at, at, ',$text');
  } on FormatException {
    return null;
  }
}

/// Moves or resizes the box [boxId] in the page file [pageText] to [bounds]
/// and returns the new file text, or null if there is no such readable box or
/// the file can't be read. Only that record changes, and in it only its
/// geometry; `rev` is unchanged.
String? spliceNodeBounds(String pageText, String boxId, Bounds bounds) {
  final o = _open(pageText);
  final nodes = o?.nodes;
  if (o == null || nodes == null) return null;
  try {
    final array = o.source.substring(nodes.$2, nodes.$3);
    for (final (start, end) in JsonSpanReader.arrayItemSpans(array)) {
      final raw = RawJson.trusted(array.substring(start, end));
      if (!raw.isObject) continue;
      final fields = RawObject.parse(raw.text);
      if (fields.string('id') != boxId) continue;
      final box = BoxRecord.tryRead(fields, raw);
      if (box == null) return null;
      final from = o.bom + nodes.$2 + start;
      final to = o.bom + nodes.$2 + end;
      return pageText.replaceRange(from, to, box.withBounds(bounds).toRaw().text);
    }
  } on FormatException {
    return null;
  }
  return null;
}

/// Replaces the record of the box [boxId] in the page file [pageText] with
/// what [change] returns for it, and returns the new file text, or null if
/// there is no such readable box, [change] returns null, or the file can't be
/// read. Only that record's text changes; every other byte is kept. For a
/// change that is neither a content write nor plain geometry (a closed
/// `move_box` of a managed-layout box).
String? spliceBoxRecord(String pageText, String boxId, BoxRecord? Function(BoxRecord box) change) {
  final o = _open(pageText);
  final nodes = o?.nodes;
  if (o == null || nodes == null) return null;
  try {
    final array = o.source.substring(nodes.$2, nodes.$3);
    for (final (start, end) in JsonSpanReader.arrayItemSpans(array)) {
      final raw = RawJson.trusted(array.substring(start, end));
      if (!raw.isObject) continue;
      final fields = RawObject.parse(raw.text);
      if (fields.string('id') != boxId) continue;
      final box = BoxRecord.tryRead(fields, raw);
      if (box == null) return null;
      final next = change(box);
      if (next == null) return null;
      final from = o.bom + nodes.$2 + start;
      final to = o.bom + nodes.$2 + end;
      return pageText.replaceRange(from, to, next.toRaw().text);
    }
  } on FormatException {
    return null;
  }
  return null;
}

/// Changes the page header of the page file [pageText] with [change] and
/// returns the new file text, or null if the file can't be read or has no
/// header object. Only the header's text changes (a steward's rename or move,
/// 0239); the nodes and every other byte are kept.
String? spliceMetaFields(String pageText, PageMeta Function(PageMeta meta) change) {
  final o = _open(pageText);
  if (o == null) return null;
  for (final e in o.top) {
    if (e.$1 != 'noted') continue;
    final next = change(o.page.meta);
    return pageText.replaceRange(o.bom + e.$2, o.bom + e.$3, next.fields.toRaw().text);
  }
  return null;
}

/// Labels the box [boxId] in the page file [pageText] [label] (null: no
/// label) and returns the new file text, or null if there is no such readable
/// box or the file can't be read. Only that record's `noted.label` changes;
/// `rev`, `data` and `text` are unchanged, so a box of any type, unsupported
/// ones included, keeps its data byte for byte (file-format 4.3). A sealed
/// box is refused with a [SealedBoxError] when the label would change.
String? spliceBoxLabel(String pageText, String boxId, BoxLabel? label) {
  var same = false;
  final out = spliceBoxRecord(pageText, boxId, (box) {
    final next = box.withLabel(label);
    same = identical(next, box);
    return next;
  });
  return same ? (out == null ? null : pageText) : out;
}
