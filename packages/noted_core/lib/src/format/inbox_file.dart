// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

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

/// A file over this is not parsed.
const int inboxFileMaxBytes = 16 * 1024 * 1024;

/// What a reader says when the file has bytes that aren't UTF-8.
const String inboxNotUtf8Text = "Inbox.md isn't UTF-8";

/// What a reader says for a file over [inboxFileMaxBytes] of [megabytes] MB.
String inboxTooLargeText(int megabytes) => 'Inbox.md is too large to show ($megabytes MB)';

/// The title of the pseudo-entry for text before the first heading.
const String inboxNoHeadingTitle = '(no heading)';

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
  // Dart carries an hour 24 or a minute 60 into the next day, so the clock and
  // offset components are range-checked first (a line that fails stays body).
  final clock = RegExp(r'T(\d{2}):(\d{2})(?::(\d{2}))?').firstMatch(t);
  if (clock != null) {
    if (int.parse(clock.group(1)!) > 23 || int.parse(clock.group(2)!) > 59) return null;
    final sec = clock.group(3);
    if (sec != null && int.parse(sec) > 59) return null;
  }
  final offset = RegExp(r'[+-](\d{2})(?::?(\d{2}))?$').firstMatch(t);
  if (offset != null) {
    if (int.parse(offset.group(1)!) > 23) return null;
    final om = offset.group(2);
    if (om != null && int.parse(om) > 59) return null;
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

  /// The text after the heading line (a NUL is shown as a replacement character).
  final String body;

  /// Shown as plain text: over [inboxEntryMaxBytes] or with a NUL.
  final bool plain;

  /// The entry's bytes are valid UTF-8.
  final bool validUtf8;

  String get id => inboxEntryId(hash);

  int get length => end - start;
}

/// Why an inbox file isn't parsed further.
enum InboxFileProblem {
  /// Line 1 has no header prefix and the file wasn't adopted: not the inbox.
  notIdentified,

  /// The file has bytes that aren't UTF-8 (0294).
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
    // The file-level rule (0294): one invalid byte anywhere, in the header, an
    // entry or after the last one, and Noted shows a notice and no entries.
    var utf8Ok = true;
    try {
      _strict.convert(data, bom);
    } on FormatException {
      utf8Ok = false;
    }
    // Before the identification: a headerless file with an invalid byte is not
    // offered for adoption only to be refused afterwards.
    if (!utf8Ok) {
      return InboxFile._(
        problem: InboxFileProblem.notUtf8,
        entries: const [],
        hasHeader: hasHeader,
        version: null,
        megabytes: 0,
        headerEnd: hasHeader ? first.next : bom,
      );
    }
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
      final digits = RegExp(r'^\d+').firstMatch(_strict.convert(data, bom + inboxHeaderPrefix.length, first.text));
      version = digits == null ? null : int.tryParse(digits.group(0)!);
    }
    final headerEnd = hasHeader ? first.next : bom;
    return InboxFile._(
      problem: null,
      entries: _parseEntries(data, headerEnd),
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

bool _blank(Uint8List d, int from, int to) {
  for (var i = from; i < to; i++) {
    final b = d[i];
    if (b != 0x20 && b != 0x09 && b != 0x0A && b != 0x0D) return false;
  }
  return true;
}

// [d] is valid UTF-8 (checked by the caller).
List<InboxEntry> _parseEntries(Uint8List d, int from) {
  final starts = <int>[];
  var pos = from;
  while (pos < d.length) {
    final line = _lineEnd(d, pos);
    if (line.text - pos >= 3 && d[pos] == 0x23 && d[pos + 1] == 0x23 && d[pos + 2] == 0x20) {
      if (_headingMatch(_strict.convert(d, pos, line.text)) != null) starts.add(pos);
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
    out.add(_make(d, s, firstStart, pseudo: true));
  }
  for (var i = 0; i < starts.length; i++) {
    out.add(_make(d, starts[i], i + 1 < starts.length ? starts[i + 1] : d.length, pseudo: false));
  }
  return out;
}

InboxEntry _make(Uint8List d, int start, int end, {required bool pseudo}) {
  final view = Uint8List.sublistView(d, start, end);
  // The whole file is valid UTF-8 (checked in parse), so every entry is.
  final text = _strict.convert(view);
  final hasNul = view.contains(0);
  final line = _lineEnd(view, 0);
  final headingText = pseudo ? inboxNoHeadingTitle : _strict.convert(view, 0, line.text);
  final parsed = pseudo ? null : _headingMatch(headingText);
  var body = pseudo ? text : _strict.convert(view, line.next);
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
    plain: view.length > inboxEntryMaxBytes || hasNul,
    validUtf8: true,
  );
}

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

/// The bytes of a new inbox file.
Uint8List inboxNewFileBytes() => Uint8List.fromList(utf8.encode('$inboxHeaderLine\n'));

