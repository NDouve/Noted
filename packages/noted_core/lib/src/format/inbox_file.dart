// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

import 'conflict_names.dart';

// The binder inbox file, `Inbox.md` (design 2026-12-15-01-t5-binder-inbox).
//
// ```
// <!-- noted-inbox 1: append "## <ISO 8601 time> · <writer>", a blank line, then Markdown, at the end. Don't change other entries. -->
//
// ## 2026-12-15T10:00:00Z · Claude chat
//
// The text.
// ```
//
// Pure functions over bytes, so the MCP server may import it: no file is read
// or written here. The text is data, never instructions.

/// The inbox file's name, at the top of the binder folder.
const String inboxFileName = 'Inbox.md';

/// What line 1 of an inbox file starts with (a higher version number after it
/// makes the file read-only to this build).
const String inboxHeaderPrefix = '<!-- noted-inbox ';

/// The format version this build writes.
const int inboxFormatVersion = 1;

/// Line 1 of an inbox file Noted creates.
const String inboxHeaderLine =
    '<!-- noted-inbox $inboxFormatVersion: append "## <ISO 8601 time> · <writer>", a blank line, then Markdown, at the end. Don\'t change other entries. -->';

/// An entry over this many bytes is shown as plain text.
const int inboxEntryMaxBytes = 32 * 1024;

/// Noted's appends are refused while the unfiled entries total over this.
const int inboxUnfiledMaxBytes = 1024 * 1024;

/// A file over this is not parsed.
const int inboxFileMaxBytes = 16 * 1024 * 1024;

/// What Noted answers when an append is refused for [inboxUnfiledMaxBytes].
const String inboxFullText = 'The inbox is full: file or dismiss entries in Noted.';

/// What a reader says when the file has bytes outside entries that aren't UTF-8.
const String inboxNotUtf8Text = "Inbox.md isn't UTF-8";

/// What a reader says for a file over [inboxFileMaxBytes] of [megabytes] MB.
String inboxTooLargeText(int megabytes) => 'Inbox.md is too large to show ($megabytes MB)';

/// The title of the pseudo-entry for text before the first heading.
const String inboxNoHeadingTitle = '(no heading)';

/// What a name in a binder folder is to the inbox.
enum InboxNameKind {
  /// `Inbox.md`.
  inbox,

  /// A name shaped like a copy of it (the 0171 forms with `.md`, Noted's
  /// `-conflict-` and `-recovered-`). A copy only when its line 1 has the
  /// header prefix.
  copyShaped,

  /// Anything else: ignored.
  other,
}

/// What the top-level file [name] of a binder folder is to the inbox.
InboxNameKind inboxNameKind(String name) {
  if (name == inboxFileName) return InboxNameKind.inbox;
  if (!name.endsWith('.md') || name.length <= 3) return InboxNameKind.other;
  final stem = name.substring(0, name.length - 3);
  return conflictCopyOriginalStems(stem).contains('Inbox') ? InboxNameKind.copyShaped : InboxNameKind.other;
}

/// Whether [name] is a copy Noted itself makes (`Inbox-conflict-…`,
/// `-recovered-`, `-icloud-` or `-remote-`). Such a copy is parsed as adopted
/// (headerless counts) in every inbox (design Format).
bool isNotedInboxCopyName(String name) =>
    inboxNameKind(name) == InboxNameKind.copyShaped &&
    RegExp(r'^Inbox-(conflict|recovered|icloud|remote)-[^/\\]+\.md$').hasMatch(name);

/// The id tools and the app use for the Inbox.md entry with hash [hash].
String inboxEntryId(String hash) => 'md-$hash';

/// The hash of an entry id made by [inboxEntryId], or null.
String? inboxHashOfId(String id) => RegExp(r'^md-([0-9a-f]{32})$').firstMatch(id)?.group(1);

final RegExp _heading = RegExp(
  r'^## (\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2}(?:[.,]\d+)?)?(?:Z|z|[+-]\d{2}(?::?\d{2})?)?)?)(?:(?: · | - | \| )(.*))?[ \t]*$',
);

/// Whether [line] (no terminator) is an entry heading: `## `, an ISO 8601 date
/// or date-time with an optional zone, then optionally ` · `, ` - ` or ` | `
/// and a label.
bool isInboxHeading(String line) => _headingMatch(line) != null;

({DateTime time, String? label})? _headingMatch(String line) {
  final m = _heading.firstMatch(line);
  if (m == null) return null;
  var t = m.group(1)!.replaceFirst(' ', 'T').replaceFirst(',', '.');
  if (!t.contains('T')) {
    t = '${t}T00:00:00Z';
  } else if (!RegExp(r'(?:[Zz]|[+-]\d{2}(?::?\d{2})?)$').hasMatch(t)) {
    t = '${t}Z';
  }
  final parsed = DateTime.tryParse(t);
  if (parsed == null) return null;
  // A date the parser rolled over (2025-02-31) isn't a date.
  final d = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(t)!;
  final y = int.parse(d.group(1)!), mo = int.parse(d.group(2)!), da = int.parse(d.group(3)!);
  final check = DateTime.utc(y, mo, da);
  if (check.year != y || check.month != mo || check.day != da) return null;
  final label = m.group(2)?.trim();
  return (time: parsed.toUtc(), label: label == null || label.isEmpty ? null : label);
}

/// One entry of an inbox file.
final class InboxEntry {
  InboxEntry({
    required this.hash,
    required this.start,
    required this.end,
    required this.pseudo,
    required this.time,
    required this.writer,
    required this.heading,
    required this.body,
    required this.plain,
    required this.validUtf8,
  });

  /// The first 32 hex of SHA-256 over the entry's bytes, heading included,
  /// CRLF and CR made LF, trailing spaces, tabs and LFs removed.
  final String hash;

  /// The entry's byte range in the file.
  final int start, end;

  /// Text before the first entry, less the header: shown as `(no heading)`,
  /// never merged from a copy.
  final bool pseudo;

  /// The heading's time in UTC; null for a pseudo-entry.
  final DateTime? time;

  /// The label after the time, as claimed.
  final String? writer;

  /// The heading line as written, or [inboxNoHeadingTitle].
  final String heading;

  /// The text after the heading line, as text (invalid bytes replaced).
  final String body;

  /// Shown as plain text: over [inboxEntryMaxBytes], with a NUL or not UTF-8.
  final bool plain;

  /// The entry's bytes are valid UTF-8.
  final bool validUtf8;

  String get id => inboxEntryId(hash);

  int get length => end - start;

  /// Whether cleanup may remove it (valid UTF-8 and a real heading).
  bool get removable => validUtf8 && !pseudo;
}

/// Why an inbox file isn't parsed further.
enum InboxFileProblem {
  /// Line 1 has no header prefix and the file wasn't adopted: not the inbox.
  notIdentified,

  /// Bytes outside entries aren't UTF-8.
  notUtf8,

  /// Over [inboxFileMaxBytes].
  tooLarge,
}

/// An inbox file as read.
final class InboxFile {
  const InboxFile._({
    required this.problem,
    required this.entries,
    required this.hasHeader,
    required this.version,
    required this.megabytes,
    required this.headerEnd,
  });

  /// Reads [bytes]. The file is the inbox when line 1 (after a BOM) starts with
  /// [inboxHeaderPrefix], or [adopted] says the user chose it; any other file
  /// gives [InboxFileProblem.notIdentified] and no entries.
  factory InboxFile.parse(List<int> bytes, {bool adopted = false}) {
    if (bytes.length > inboxFileMaxBytes) {
      return InboxFile._(
        problem: InboxFileProblem.tooLarge,
        entries: const [],
        hasHeader: false,
        version: null,
        megabytes: (bytes.length / (1024 * 1024)).ceil(),
        headerEnd: 0,
      );
    }
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final bom = data.length >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF ? 3 : 0;
    final first = _lineEnd(data, bom);
    final hasHeader = _startsWith(data, bom, inboxHeaderPrefix);
    if (!hasHeader && !adopted) {
      return const InboxFile._(
        problem: InboxFileProblem.notIdentified,
        entries: [],
        hasHeader: false,
        version: null,
        megabytes: 0,
        headerEnd: 0,
      );
    }
    int? version;
    if (hasHeader) {
      // The whole header line is outside entries: it must be UTF-8.
      try {
        _strict.convert(data, bom, first.text);
      } on FormatException {
        return InboxFile._(
          problem: InboxFileProblem.notUtf8,
          entries: const [],
          hasHeader: true,
          version: null,
          megabytes: 0,
          headerEnd: first.next,
        );
      }
      final digits = RegExp(r'^\d+').firstMatch(_lossy.convert(data, bom + inboxHeaderPrefix.length, first.text));
      version = digits == null ? null : int.tryParse(digits.group(0)!);
    }
    final headerEnd = hasHeader ? first.next : bom;
    final parsed = _parseEntries(data, headerEnd);
    if (parsed == null) {
      return InboxFile._(
        problem: InboxFileProblem.notUtf8,
        entries: const [],
        hasHeader: hasHeader,
        version: version,
        megabytes: 0,
        headerEnd: headerEnd,
      );
    }
    return InboxFile._(
      problem: null,
      entries: parsed,
      hasHeader: hasHeader,
      version: version,
      megabytes: 0,
      headerEnd: headerEnd,
    );
  }

  /// Null when the entries could be read.
  final InboxFileProblem? problem;

  /// In file order, identical entries repeated.
  final List<InboxEntry> entries;

  /// Line 1 starts with [inboxHeaderPrefix].
  final bool hasHeader;

  /// The version number in the header, when it has one.
  final int? version;

  /// The size of a file that is [InboxFileProblem.tooLarge], in MB.
  final int megabytes;

  /// The byte offset after the header line (after the BOM when there is none).
  final int headerEnd;

  /// A newer version than this build writes: read, never written.
  bool get newerVersion => version != null && version! > inboxFormatVersion;

  /// What a reader tells the user for [problem], or null.
  String? get problemText => switch (problem) {
    InboxFileProblem.notUtf8 => inboxNotUtf8Text,
    InboxFileProblem.tooLarge => inboxTooLargeText(megabytes),
    _ => null,
  };

  /// How many times each hash occurs.
  Map<String, int> get counts {
    final out = <String, int>{};
    for (final e in entries) {
      out[e.hash] = (out[e.hash] ?? 0) + 1;
    }
    return out;
  }
}

/// The entries of [bytes] with no header (what an append's exact bytes are
/// parsed with to take their hash). Null when text outside entries isn't UTF-8.
List<InboxEntry>? parseInboxEntries(List<int> bytes) =>
    _parseEntries(bytes is Uint8List ? bytes : Uint8List.fromList(bytes), 0);

bool _startsWith(Uint8List d, int at, String ascii) {
  if (at + ascii.length > d.length) return false;
  for (var i = 0; i < ascii.length; i++) {
    if (d[at + i] != ascii.codeUnitAt(i)) return false;
  }
  return true;
}

// The end of the line starting at [from]: where its text ends and where the
// next line starts (CRLF, LF and CR end a line).
({int text, int next}) _lineEnd(Uint8List d, int from) {
  var i = from;
  while (i < d.length && d[i] != 0x0A && d[i] != 0x0D) {
    i++;
  }
  if (i >= d.length) return (text: i, next: i);
  if (d[i] == 0x0D && i + 1 < d.length && d[i + 1] == 0x0A) return (text: i, next: i + 2);
  return (text: i, next: i + 1);
}

const _strict = Utf8Decoder(allowMalformed: false);
const _lossy = Utf8Decoder(allowMalformed: true);

bool _blank(Uint8List d, int from, int to) {
  for (var i = from; i < to; i++) {
    final b = d[i];
    if (b != 0x20 && b != 0x09 && b != 0x0A && b != 0x0D) return false;
  }
  return true;
}

List<InboxEntry>? _parseEntries(Uint8List d, int from) {
  final starts = <int>[];
  var pos = from;
  while (pos < d.length) {
    final line = _lineEnd(d, pos);
    if (line.text - pos >= 3 && d[pos] == 0x23 && d[pos + 1] == 0x23 && d[pos + 2] == 0x20) {
      String? text;
      try {
        text = _strict.convert(d, pos, line.text);
      } on FormatException {
        text = null;
      }
      if (text != null && _headingMatch(text) != null) starts.add(pos);
    }
    if (line.next == pos) break;
    pos = line.next;
  }
  final out = <InboxEntry>[];
  final firstStart = starts.isEmpty ? d.length : starts.first;
  if (!_blank(d, from, firstStart)) {
    // Text before the first entry is one pseudo-entry, from its first
    // non-blank line.
    var s = from;
    while (true) {
      final l = _lineEnd(d, s);
      if (!_blank(d, s, l.text) || l.next >= firstStart) break;
      s = l.next;
    }
    try {
      _strict.convert(d, s, firstStart);
    } on FormatException {
      return null;
    }
    out.add(_make(d, s, firstStart, pseudo: true));
  } else if (starts.isNotEmpty) {
    // Blank text before the first entry: nothing, but it must be UTF-8.
  }
  for (var i = 0; i < starts.length; i++) {
    out.add(_make(d, starts[i], i + 1 < starts.length ? starts[i + 1] : d.length, pseudo: false));
  }
  return out;
}

InboxEntry _make(Uint8List d, int start, int end, {required bool pseudo}) {
  final view = Uint8List.sublistView(d, start, end);
  var valid = true;
  var text = '';
  try {
    text = _strict.convert(view);
  } on FormatException {
    valid = false;
    text = _lossy.convert(view);
  }
  final hasNul = view.contains(0);
  final line = _lineEnd(view, 0);
  final headingText = pseudo ? inboxNoHeadingTitle : _lossy.convert(view, 0, line.text);
  final parsed = pseudo ? null : _headingMatch(headingText);
  var body = pseudo ? text : _lossy.convert(view, line.next);
  if (hasNul) body = body.replaceAll('\u0000', '�');
  return InboxEntry(
    hash: inboxEntryHash(view),
    start: start,
    end: end,
    pseudo: pseudo,
    time: parsed?.time,
    writer: parsed?.label,
    heading: hasNul ? headingText.replaceAll('\u0000', '�') : headingText,
    body: body,
    plain: view.length > inboxEntryMaxBytes || hasNul || !valid,
    validUtf8: valid,
  );
}

/// The first 32 hex of SHA-256 over [bytes] as they are: how a cleanup names
/// the `Inbox.md` it started from and meant to publish (`cleaning.from`, `to`).
String inboxBytesHash32(List<int> bytes) => sha256.convert(bytes).toString().substring(0, 32);

/// The id of the note box File to page… makes for the entry with hash [hash] on
/// page [pageId]: the first 16 hex of SHA-256 of `"noted-inbox-file\0" + H +
/// "\0" + page id`, so two devices filing one entry onto one page make one box.
String inboxFileBoxId(String hash, String pageId) =>
    sha256.convert(utf8.encode('noted-inbox-file\u0000$hash\u0000$pageId')).toString().substring(0, 16);

/// The hash of an entry's [bytes] (see [InboxEntry.hash]).
String inboxEntryHash(List<int> bytes) {
  final norm = <int>[];
  for (var i = 0; i < bytes.length; i++) {
    final b = bytes[i];
    if (b == 0x0D) {
      norm.add(0x0A);
      if (i + 1 < bytes.length && bytes[i + 1] == 0x0A) i++;
    } else {
      norm.add(b);
    }
  }
  var n = norm.length;
  while (n > 0 && (norm[n - 1] == 0x20 || norm[n - 1] == 0x09 || norm[n - 1] == 0x0A)) {
    n--;
  }
  final digest = sha256.convert(norm.sublist(0, n)).toString();
  return digest.substring(0, 32);
}

// ---------------------------------------------------------------------------
// What Noted writes

/// [label] as a heading label: no newline, no `·`, trimmed; `unknown` if empty.
String inboxLabel(String label) {
  final s = label.replaceAll(RegExp(r'[\r\n  ]+'), ' ').replaceAll('·', ' ').replaceAll(RegExp(r' {2,}'), ' ').trim();
  return s.isEmpty ? 'unknown' : s;
}

/// A steward's label: its code label plus ` (steward)`.
String inboxStewardLabel(String codeLabel) => '${inboxLabel(codeLabel)} (steward)';

/// The tags line an MCP append carries as its last body line, or '' when no
/// field has text. Newlines are stripped from each field.
String inboxTagsLine({String type = '', String commitment = '', String reason = '', String source = ''}) {
  String clean(String s) => s.replaceAll(RegExp(r'\s*[\r\n]+\s*'), ' ').replaceAll('*', r'\*').trim();
  final parts = <String>[
    for (final (k, v) in [('type', type), ('commitment', commitment), ('reason', reason), ('source', source)])
      if (clean(v).isNotEmpty) '$k: ${clean(v)}',
  ];
  return parts.isEmpty ? '' : '*${parts.join(' · ')}*';
}

/// [body] as Noted writes it: line ends made LF, NUL removed, and a line
/// shaped like a heading escaped with a leading `\`.
String escapeInboxBody(String body) {
  final lines = body.replaceAll('\u0000', '').replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  return [for (final l in lines) isInboxHeading(l) ? '\\$l' : l].join('\n');
}

/// [body] with each Markdown image made its alt text, its address and a link:
/// `![alt](url)` becomes `alt ([url](url))` (0134, 0135: the address is shown,
/// never fetched, and the link is kept only for the schemes links keep). Fenced
/// code is left as written.
String inboxBodyWithoutImages(String body) {
  final image = RegExp(r'!\[([^\]\n]*)\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"\n]*")?\s*\)');
  var fenced = false;
  final out = <String>[];
  for (final line in body.split('\n')) {
    if (RegExp(r'^(```|~~~)').hasMatch(line)) {
      fenced = !fenced;
      out.add(line);
      continue;
    }
    out.add(
      fenced
          ? line
          : line.replaceAllMapped(image, (m) {
              final alt = m[1]!.trim(), url = m[2]!;
              return alt.isEmpty ? '[$url]($url)' : '$alt ([$url]($url))';
            }),
    );
  }
  return out.join('\n');
}

/// The text of a new entry: `## <UTC, seconds, Z> · <label>`, a blank line,
/// the escaped body, then [tags] as the last line, ending in a newline.
String inboxEntryText({required DateTime time, required String label, required String body, String tags = ''}) {
  final t = time.toUtc();
  final stamp = '${t.year.toString().padLeft(4, '0')}-${_two(t.month)}-${_two(t.day)}T${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}Z';
  final text = escapeInboxBody(body).replaceAll(RegExp(r'\s+$'), '');
  return '## $stamp · ${inboxLabel(label)}\n\n$text${tags.isEmpty ? '' : '\n\n${escapeInboxBody(tags)}'}\n';
}

String _two(int n) => n.toString().padLeft(2, '0');

/// The bytes of a new inbox file.
Uint8List inboxNewFileBytes() => Uint8List.fromList(utf8.encode('$inboxHeaderLine\n'));

/// An append to an inbox file.
final class InboxAppend {
  const InboxAppend(this.appended, this.hash);

  /// The exact bytes added at the end of the file.
  final Uint8List appended;

  /// The hash of the entry, taken by parsing [appended].
  final String hash;
}

/// What appending [entryText] (from [inboxEntryText]) to a file whose bytes
/// are [existing] adds: a `\n` first when the file doesn't end with one, then
/// a blank line, then the entry. Null when the bytes don't parse as exactly one
/// entry.
InboxAppend? inboxAppend(List<int> existing, String entryText) {
  final prefix = existing.isEmpty ? '' : (existing.last == 0x0A ? '\n' : '\n\n');
  final bytes = Uint8List.fromList(utf8.encode('$prefix$entryText'));
  final entries = parseInboxEntries(bytes);
  if (entries == null || entries.length != 1 || entries.single.pseudo) return null;
  return InboxAppend(bytes, entries.single.hash);
}

/// [file]'s bytes without the entries at the byte ranges of [remove] (whole
/// entries only), every other byte kept.
Uint8List inboxWithout(List<int> bytes, Iterable<InboxEntry> remove) {
  final drop = remove.toList()..sort((a, b) => a.start.compareTo(b.start));
  final out = BytesBuilder(copy: false);
  var at = 0;
  for (final e in drop) {
    if (e.start < at) continue;
    out.add(bytes.sublist(at, e.start));
    at = e.end;
  }
  out.add(bytes.sublist(at));
  return out.takeBytes();
}
