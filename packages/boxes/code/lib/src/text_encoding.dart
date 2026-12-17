// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Pure Dart: no Flutter imports (0034).

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_core/noted_core.dart' show normalizedExtension;

/// The most a text file holds and still opens for editing: 1 MiB.
const int textFileEditMaxBytes = 1024 * 1024;

/// The most a text file box takes at all: 5 MiB. Between this and
/// [textFileEditMaxBytes] it opens read-only.
const int textFileMaxBytes = 5 * 1024 * 1024;

/// Shown when an edit or paste would take the draft over the edit limit.
const String textFileCapNotice = 'A text file can be edited here up to 1 MB.';

/// Shown over a file between 1 and 5 MiB.
const String textFileTooLargeNotice = 'Too large to edit here (over 1 MB).';

/// The extensions Insert → Text file accepts (lowercase, no dot).
const Set<String> textFileExtensions = {
  'txt',
  'md',
  'markdown',
  'json',
  'csv',
  'tsv',
  'log',
  'yaml',
  'yml',
  'xml',
  'ini',
  'toml',
  'dart',
  'py',
  'js',
  'ts',
  'html',
  'css',
  'sql',
  'sh',
  'ps1',
  'c',
  'h',
  'cpp',
  'cs',
  'java',
  'kt',
  'swift',
  'go',
  'rs',
};

/// Whether [name] has an extension a text file takes.
bool isTextFileName(String name) =>
    textFileExtensions.contains(normalizedExtension(name));

/// How a file of a given size is opened.
enum TextFileBand {
  /// Up to 1 MiB: edited in place.
  editable,

  /// Over 1 MiB and up to 5 MiB: shown read-only.
  readOnly,

  /// Over 5 MiB: not taken as a text file.
  refused,
}

TextFileBand textFileBand(int size) => size <= textFileEditMaxBytes
    ? TextFileBand.editable
    : size <= textFileMaxBytes
    ? TextFileBand.readOnly
    : TextFileBand.refused;

/// What a save must write around the text: the byte order mark, the break for
/// a new line and the final line break, as the file had them when it was read.
final class TextFileFormat {
  const TextFileFormat({
    this.bom = false,
    this.defaultBreak = '\n',
    this.finalBreak = false,
  });

  final bool bom;

  /// The break a new line gets: the sequence of the file's first line break
  /// (`\n`, `\r\n` or `\r`), LF for a file with none.
  final String defaultBreak;

  /// CRLF if the default break is CRLF.
  bool get crlf => defaultBreak == '\r\n';

  /// The file ended with a line break (which the editor's text leaves out).
  final bool finalBreak;

  @override
  bool operator ==(Object other) =>
      other is TextFileFormat &&
      other.bom == bom &&
      other.defaultBreak == defaultBreak &&
      other.finalBreak == finalBreak;

  @override
  int get hashCode => Object.hash(bom, defaultBreak, finalBreak);
}

/// A file read as text: the [text] the editor holds (LF line breaks, no final
/// line break), the [format] to write new lines in, and each line's own break.
final class DecodedTextFile {
  /// Without [breaks], every line has the default break (the last one only if
  /// the format has a final break).
  const DecodedTextFile(
    this.text,
    this.format, {
    this.breaks,
    this.anyCrlf,
  });

  final String text;
  final TextFileFormat format;

  /// The break after each line, or null for the default after each.
  final List<String>? breaks;

  /// Whether any break is CRLF, or null to go by the default break.
  final bool? anyCrlf;

  /// Whether any line break of the file is CRLF (the edit cap then counts two
  /// bytes for every break).
  bool get hasCrlf => anyCrlf ?? format.crlf;

  /// The break after each line of [text] (`''` after a last line that has
  /// none), as many as the text has lines.
  List<String> get lineBreaks {
    final b = breaks;
    if (b != null) return b;
    var n = 1;
    for (var i = text.indexOf('\n'); i >= 0; i = text.indexOf('\n', i + 1)) {
      n++;
    }
    return List<String>.generate(
      n,
      (i) => i < n - 1 || format.finalBreak ? format.defaultBreak : '',
    );
  }
}

/// Reads [bytes] as UTF-8 text, or returns null if they aren't valid UTF-8.
/// The text has LF breaks; each line's own break is kept beside it.
DecodedTextFile? decodeTextFile(Uint8List bytes) {
  final bom =
      bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF;
  final String raw;
  try {
    final body = bom ? Uint8List.sublistView(bytes, 3) : bytes;
    // utf8.decode drops a leading mark: a second one, after the file's own, is
    // the text's U+FEFF. (Without a mark of the file's own there is none.)
    final second =
        bom &&
        body.length >= 3 &&
        body[0] == 0xEF &&
        body[1] == 0xBB &&
        body[2] == 0xBF;
    raw = '${second ? '\uFEFF' : ''}${utf8.decode(body)}';
  } on FormatException {
    return null;
  }
  final lines = <String>[];
  final breaks = <String>[];
  var hasCrlf = false;
  var start = 0;
  for (var i = 0; i < raw.length; i++) {
    final c = raw.codeUnitAt(i);
    if (c != 0x0A && c != 0x0D) continue;
    lines.add(raw.substring(start, i));
    if (c == 0x0A) {
      breaks.add('\n');
    } else if (i + 1 < raw.length && raw.codeUnitAt(i + 1) == 0x0A) {
      breaks.add('\r\n');
      hasCrlf = true;
      i++;
    } else {
      breaks.add('\r');
    }
    start = i + 1;
  }
  final finalBreak = breaks.isNotEmpty && start == raw.length;
  if (!finalBreak) {
    lines.add(raw.substring(start));
    breaks.add('');
  }
  return DecodedTextFile(
    lines.join('\n'),
    TextFileFormat(
      bom: bom,
      defaultBreak: breaks.first.isEmpty ? '\n' : breaks.first,
      finalBreak: finalBreak,
    ),
    breaks: breaks,
    anyCrlf: hasCrlf,
  );
}

/// The bytes of [text] (LF line breaks) in [format]: every line has the
/// default break. A file that is being edited uses [encodeEditedTextFile].
Uint8List encodeTextFile(String text, TextFileFormat format) {
  var s = text;
  if (format.defaultBreak != '\n') {
    s = s.replaceAll('\n', format.defaultBreak);
  }
  if (format.finalBreak) s += format.defaultBreak;
  return _withBom(utf8.encode(s), format.bom);
}

Uint8List _withBom(List<int> body, bool bom) => bom
    ? (Uint8List(body.length + 3)
        ..[0] = 0xEF
        ..[1] = 0xBB
        ..[2] = 0xBF
        ..setRange(3, body.length + 3, body))
    : Uint8List.fromList(body);

/// The work a diff may do: diagonals visited plus lines compared along them. A
/// time bound; no input found reaches it before the distance cap. Only a test
/// lowers it (a test hook: the package's barrel hides it).
int debugDiffWorkCap = 20000000;

/// The edit distance past which the diff gives up (its trace is about half
/// this squared, in ints, so about 8 MB).
const int _diffDistanceCap = 2000;

/// The bytes of [text] (LF line breaks) as an edit of [original]: lines the
/// edit didn't touch keep their own break, and so do a changed line's
/// replacement and the lines of an unchanged text. Lines are matched by a
/// common prefix and suffix, then a Myers diff of the middle (one changed hunk
/// if the diff is too large). Within a changed hunk, deleted and inserted lines
/// pair by position; a new line takes the format's default break where there
/// is no break to take. The last line ends with a break only if the original
/// did.
Uint8List encodeEditedTextFile(DecodedTextFile original, String text) {
  final oldLines = original.text.split('\n');
  final oldBreaks = original.lineBreaks;
  final format = original.format;
  final dflt = format.defaultBreak;
  if (oldBreaks.length != oldLines.length) {
    return encodeTextFile(text, format);
  }
  final newLines = text.split('\n');
  final n = oldLines.length, m = newLines.length;

  // Intern the lines, so the diff compares ints.
  final ids = <String, int>{};
  final a = Int32List(n), b = Int32List(m);
  for (var i = 0; i < n; i++) {
    a[i] = ids.putIfAbsent(oldLines[i], () => ids.length);
  }
  for (var j = 0; j < m; j++) {
    b[j] = ids.putIfAbsent(newLines[j], () => ids.length);
  }

  var prefix = 0;
  while (prefix < n && prefix < m && a[prefix] == b[prefix]) {
    prefix++;
  }
  var suffix = 0;
  while (suffix < n - prefix &&
      suffix < m - prefix &&
      a[n - 1 - suffix] == b[m - 1 - suffix]) {
    suffix++;
  }

  // The break after each new line; null: not decided yet.
  final out = List<String?>.filled(m, null);
  void matched(int i, int j) {
    final br = oldBreaks[i];
    // A line that had no break (the last) and now isn't last takes the default.
    out[j] = br.isEmpty && j < m - 1 ? dflt : br;
  }

  for (var k = 0; k < prefix; k++) {
    matched(k, k);
  }
  for (var k = 0; k < suffix; k++) {
    matched(n - 1 - k, m - 1 - k);
  }

  final (:oldAt, :newAt) = _myersMatches(
    Int32List.sublistView(a, prefix, n - suffix),
    Int32List.sublistView(b, prefix, m - suffix),
    debugDiffWorkCap,
  );
  for (var k = 0; k < oldAt.length; k++) {
    matched(prefix + oldAt[k], prefix + newAt[k]);
  }

  // Changed hunks: the lines between matches, paired by position.
  var oi = prefix, nj = prefix;
  void hunk(int oEnd, int nEnd) {
    for (var k = 0; nj + k < nEnd; k++) {
      final br = oi + k < oEnd ? oldBreaks[oi + k] : '';
      out[nj + k] = br.isEmpty ? dflt : br;
    }
  }

  for (var k = 0; k < oldAt.length; k++) {
    hunk(prefix + oldAt[k], prefix + newAt[k]);
    oi = prefix + oldAt[k] + 1;
    nj = prefix + newAt[k] + 1;
  }
  hunk(n - suffix, m - suffix);

  // The break written after each line ('' after a last line without one).
  final written = List<String>.generate(m, (j) {
    if (j < m - 1) return out[j] ?? dflt;
    if (!format.finalBreak) return '';
    final br = out[j];
    return br == null || br.isEmpty ? dflt : br;
  });
  // A bare CR before an empty line whose break is a bare LF would read back as
  // one CRLF and lose the empty line: that line's break becomes CRLF.
  for (var j = 1; j < m; j++) {
    if (written[j - 1] == '\r' && newLines[j].isEmpty && written[j] == '\n') {
      written[j] = '\r\n';
    }
  }

  final buf = StringBuffer();
  for (var j = 0; j < m; j++) {
    buf
      ..write(newLines[j])
      ..write(written[j]);
  }
  return _withBom(utf8.encode(buf.toString()), format.bom);
}

/// The lines [a] and [b] have in common as a longest common subsequence
/// (indices into each, ascending), by Myers' diff; none when the diff passes
/// its work or distance cap. The work is counted as it is done, so a sparse
/// edit of a long file matches even where the distance times the length is
/// large.
({List<int> oldAt, List<int> newAt}) _myersMatches(
  Int32List a,
  Int32List b,
  int workCap,
) {
  const none = (oldAt: <int>[], newAt: <int>[]);
  final n = a.length, m = b.length;
  if (n == 0 || m == 0) return none;
  final maxD = n + m < _diffDistanceCap ? n + m : _diffDistanceCap;
  final off = maxD + 1;
  final v = Int32List(2 * maxD + 3);
  // trace[d]: v after round d, for k = -d, -d + 2 .. d.
  final trace = <Int32List>[];
  var found = -1;
  var work = 0;
  for (var d = 0; d <= maxD && found < 0; d++) {
    for (var k = -d; k <= d; k += 2) {
      if (++work > workCap) return none;
      var x = k == -d || (k != d && v[off + k - 1] < v[off + k + 1])
          ? v[off + k + 1]
          : v[off + k - 1] + 1;
      var y = x - k;
      final snakeFrom = x;
      while (x < n && y < m && a[x] == b[y]) {
        x++;
        y++;
      }
      work += x - snakeFrom;
      v[off + k] = x;
      if (x >= n && y >= m) found = d;
    }
    final row = Int32List(d + 1);
    for (var k = -d; k <= d; k += 2) {
      row[(k + d) >> 1] = v[off + k];
    }
    trace.add(row);
  }
  if (found < 0) return none;
  final oldRev = <int>[], newRev = <int>[];
  var x = n, y = m;
  for (var d = found; d >= 0; d--) {
    // The round began at (prevX, prevY), took one insertion or deletion to
    // (midX, midY), then followed the diagonal to (x, y).
    var prevX = 0, prevY = 0, midX = 0, midY = 0;
    if (d > 0) {
      final k = x - y;
      final prev = trace[d - 1];
      int at(int kk) => prev[(kk + d - 1) >> 1];
      final down = k == -d || (k != d && at(k - 1) < at(k + 1));
      final prevK = down ? k + 1 : k - 1;
      prevX = at(prevK);
      prevY = prevX - prevK;
      midX = down ? prevX : prevX + 1;
      midY = down ? prevY + 1 : prevY;
    }
    while (x > midX && y > midY) {
      x--;
      y--;
      oldRev.add(x);
      newRev.add(y);
    }
    x = prevX;
    y = prevY;
  }
  return (oldAt: oldRev.reversed.toList(), newAt: newRev.reversed.toList());
}

/// The UTF-8 length of [s], without building a string of bytes for a short one.
int utf8Length(String s) {
  if (s.length > 4096) return utf8.encode(s).length;
  var n = 0;
  final units = s.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final u = units[i];
    if (u < 0x80) {
      n += 1;
    } else if (u < 0x800) {
      n += 2;
    } else if (u >= 0xD800 && u <= 0xDBFF && i + 1 < units.length) {
      n += 4;
      i++;
    } else {
      n += 3;
    }
  }
  return n;
}

/// The first [maxBytes] bytes of [s] as text, cut at a character boundary.
/// Reads only as far as the cut, so a long text costs no more than a short one.
String cutUtf8Text(String s, int maxBytes) {
  var n = 0;
  var end = 0;
  for (final r in s.runes) {
    final len = r < 0x80
        ? 1
        : r < 0x800
        ? 2
        : r < 0x10000
        ? 3
        : 4;
    if (n + len > maxBytes) return s.substring(0, end);
    n += len;
    end += r >= 0x10000 ? 2 : 1;
  }
  return s;
}
