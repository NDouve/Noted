// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../ai/ai_access.dart';
import '../json/raw_json.dart';
import '../model/box_types.dart';
import '../model/page.dart';

/// The page file isn't a readable Noted page.
final class PageFormatException implements Exception {
  const PageFormatException(this.message);

  final String message;

  @override
  String toString() => 'PageFormatException: $message';
}

/// The page was written by a newer app with a format this build can't read.
/// The file must not be overwritten.
final class UnsupportedPageFormatException extends PageFormatException {
  const UnsupportedPageFormatException(this.format)
    : super('page format $format is newer than $pageFormatVersion');

  final int format;
}

/// A field Noted reads is there twice (compared decoded, so an escaped
/// spelling counts): one value would be taken and the other dropped at the
/// next save, so the file is not opened and never overwritten.
final class DuplicatePageFieldException extends PageFormatException {
  const DuplicatePageFieldException(this.headers) : super('duplicate page field');

  /// The page headers that read: each `noted` object of the file, and for a
  /// header with a field twice one reading per value. For what must stay at
  /// least as strict as the page was ([AiAccess], the box types allowed);
  /// never to open the page. Empty when none reads.
  final List<PageMeta> headers;
}

/// How many times [readPage] has parsed a page since [resetPageParseCount].
/// For tests only: they assert how often a page is parsed. Cheap (an int).
int get pageParseCount => _pageParseCount;
int _pageParseCount = 0;

/// Sets [pageParseCount] back to zero. For tests only.
void resetPageParseCount() => _pageParseCount = 0;

const _byteOrderMark = '\uFEFF';

/// The exact text of a page file's [bytes]: strict UTF-8 (a [FormatException]
/// otherwise), with a leading byte order mark kept as U+FEFF, which
/// `utf8.decode` drops. Encoding it gives [bytes] back, so it can be compared
/// with the file. [readPage] accepts one mark.
String decodePageBytes(List<int> bytes) {
  final text = utf8.decode(bytes);
  final marked = bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF;
  return marked ? '$_byteOrderMark$text' : text;
}

/// The text to write for [page] over a file that holds [expectedText] (null: a
/// new file): [writePage], after the byte order mark if that file starts with
/// one.
String pageFileText(NotedPage page, String? expectedText) =>
    expectedText != null && expectedText.startsWith(_byteOrderMark)
    ? '$_byteOrderMark${writePage(page)}'
    : writePage(page);

/// Reads a page file (JSON Canvas 1.0 with Noted extra fields, 0006).
NotedPage readPage(String source) {
  _pageParseCount++;
  if (source.startsWith(_byteOrderMark)) source = source.substring(1);
  final RawObject top;
  try {
    top = RawObject.parse(source);
  } on FormatException catch (e) {
    throw PageFormatException('not valid JSON: ${e.message} at ${e.offset}');
  }

  if (_hasDuplicate(top)) throw DuplicatePageFieldException(_headerReadings(top));
  final notedRaw = top['noted'];
  if (notedRaw == null || !notedRaw.isObject) {
    throw const PageFormatException('no Noted page header');
  }
  final header = RawObject.parse(notedRaw.text);
  if (_hasDuplicate(header)) throw DuplicatePageFieldException(_headerReadings(top));
  final meta = PageMeta.tryRead(header);
  if (meta == null) throw const PageFormatException('malformed page header');
  if (meta.format > pageFormatVersion) {
    throw UnsupportedPageFormatException(meta.format);
  }

  final nodesRaw = top['nodes'];
  final items = nodesRaw == null
      ? const <RawJson>[]
      : nodesRaw.isArray
      ? JsonSpanReader.readArray(nodesRaw.text)
      : throw const PageFormatException('"nodes" is not an array');

  final nodes = <CanvasNode>[];
  for (var i = 0; i < items.length; i++) {
    final raw = items[i];
    BoxRecord? box;
    if (raw.isObject) {
      final fields = RawObject.parse(raw.text);
      box = BoxRecord.tryRead(fields, raw);
      // Also for a node that isn't a box: kept as foreign, it would hide what
      // the second value says (an id, a seal, a cipher).
      if (repeatsStructuralField(fields, box?.noted)) throw DuplicatePageFieldException([meta]);
    }
    nodes.add(box ?? ForeignNode.read(raw, fallbackId: '#node$i'));
  }
  return NotedPage.fromParts(top, meta, nodes);
}

/// Why [readPage] would refuse [page] as [writePage] writes it, or null when it
/// can be read back. A page put together from pages that read may not: recording
/// a box's other version puts that version's node four levels deeper, and the
/// reader stops at a fixed depth ([JsonSpanReader.tooDeep]). Ask before a merged
/// page is published, shown or scheduled for saving, and leave the file and the
/// edits as they are when it isn't null; [mergeLosesRecord] and
/// [verifyConflictCopyMerge] ask it.
///
/// Costs one write and one pass over the text, about a quarter of [readPage]:
/// a box's fields are looked at as they were read, not parsed again.
String? pageReadProblem(NotedPage page) {
  try {
    RawJson.parse(writePage(page));
    // [writePage] writes `nodes` and `noted` once, whatever `top` holds.
    final top = [for (final e in page.top.entries) if (e.$1 != 'nodes' && e.$1 != 'noted') e];
    final repeats =
        _hasDuplicate(RawObject(top)) ||
        _hasDuplicate(page.meta.fields) ||
        page.nodes.any(
          (n) => switch (n) {
            BoxRecord() => repeatsStructuralField(n.fields, n.noted),
            ForeignNode() => n.raw.isObject && repeatsStructuralField(RawObject.parse(n.raw.text), null),
          },
        );
    return repeats ? 'the page could not be read back: duplicate page field' : null;
  } on FormatException catch (e) {
    return 'the page could not be read back: ${e.message}';
  }
}

bool _hasDuplicate(RawObject o) {
  final seen = <String>{};
  return o.entries.any((e) => !seen.add(e.$1));
}

// What a reading of a refused page's header is asked for.
const _headerReadingNames = {'format', 'pageId', 'parentId', aiAccessKey, boxTypesKey};

// [DuplicatePageFieldException.headers] of the page object [top]. The n-th
// reading of a header takes the n-th value of each field (the last one when it
// has fewer), so every value is in one, in linear time.
List<PageMeta> _headerReadings(RawObject top) {
  final out = <PageMeta>[];
  for (final (k, raw) in top.entries) {
    if (k != 'noted' || !raw.isObject) continue;
    final header = RawObject.parse(raw.text);
    final values = <String, List<RawJson>>{};
    var most = 0;
    for (final (name, v) in header.entries) {
      if (!_headerReadingNames.contains(name)) continue;
      final all = values[name] ??= [];
      all.add(v);
      if (all.length > most) most = all.length;
    }
    for (var i = 0; i < most; i++) {
      final m = PageMeta.tryRead(
        RawObject([for (final e in values.entries) (e.key, e.value[i < e.value.length ? i : e.value.length - 1])]),
      );
      if (m != null) out.add(m);
    }
  }
  return out;
}

/// Writes a page file. Top-level fields keep their order, each node is
/// written on its own line, and every value the core didn't change is
/// emitted verbatim.
String writePage(NotedPage page) {
  final out = <(String, String)>[];
  var wroteNodes = false;
  var wroteMeta = false;
  for (final (k, v) in page.top.entries) {
    if (k == 'nodes') {
      if (wroteNodes) continue;
      out.add((k, _nodes(page)));
      wroteNodes = true;
    } else if (k == 'noted') {
      if (wroteMeta) continue;
      out.add((k, page.meta.fields.toRaw().text));
      wroteMeta = true;
    } else {
      out.add((k, v.text));
    }
  }
  if (!wroteNodes) out.insert(0, ('nodes', _nodes(page)));
  if (!wroteMeta) out.add(('noted', page.meta.fields.toRaw().text));

  final b = StringBuffer('{\n');
  for (var i = 0; i < out.length; i++) {
    final (k, v) = out[i];
    b.write('  ${RawJson.encode(k).text}: $v');
    b.write(i == out.length - 1 ? '\n' : ',\n');
  }
  b.write('}\n');
  return b.toString();
}

String _nodes(NotedPage page) {
  if (page.nodes.isEmpty) return '[]';
  final b = StringBuffer('[\n');
  for (var i = 0; i < page.nodes.length; i++) {
    b.write('    ${page.nodes[i].toRaw().text}');
    b.write(i == page.nodes.length - 1 ? '\n' : ',\n');
  }
  b.write('  ]');
  return b.toString();
}
