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

/// What a save must write back around the text: the byte order mark, the line
/// break style and the final line break, as the file had them when it was
/// read.
final class TextFileFormat {
  const TextFileFormat({
    this.bom = false,
    this.crlf = false,
    this.finalBreak = false,
  });

  final bool bom;

  /// CRLF if the first line break of the file was CRLF, else LF.
  final bool crlf;

  /// The file ended with a line break (which the editor's text leaves out).
  final bool finalBreak;

  @override
  bool operator ==(Object other) =>
      other is TextFileFormat &&
      other.bom == bom &&
      other.crlf == crlf &&
      other.finalBreak == finalBreak;

  @override
  int get hashCode => Object.hash(bom, crlf, finalBreak);
}

/// A file read as text: the [text] the editor holds (LF line breaks, no final
/// line break) and the [format] to write it back in.
final class DecodedTextFile {
  const DecodedTextFile(this.text, this.format);

  final String text;
  final TextFileFormat format;
}

/// Reads [bytes] as UTF-8 text, or returns null if they aren't valid UTF-8.
/// Mixed or lone-CR line breaks are normalised to LF, and come out in the
/// first break's style when written back.
DecodedTextFile? decodeTextFile(Uint8List bytes) {
  final bom =
      bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF;
  final String raw;
  try {
    raw = utf8.decode(bom ? Uint8List.sublistView(bytes, 3) : bytes);
  } on FormatException {
    return null;
  }
  final first = raw.indexOf(RegExp(r'[\r\n]'));
  final crlf =
      first >= 0 &&
      raw[first] == '\r' &&
      first + 1 < raw.length &&
      raw[first + 1] == '\n';
  var text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final finalBreak = text.endsWith('\n');
  if (finalBreak) text = text.substring(0, text.length - 1);
  return DecodedTextFile(
    text,
    TextFileFormat(bom: bom, crlf: crlf, finalBreak: finalBreak),
  );
}

/// The bytes of [text] (LF line breaks) in [format].
Uint8List encodeTextFile(String text, TextFileFormat format) {
  var s = text;
  if (format.crlf) s = s.replaceAll('\n', '\r\n');
  if (format.finalBreak) s += format.crlf ? '\r\n' : '\n';
  final body = utf8.encode(s);
  if (!format.bom) return Uint8List.fromList(body);
  return Uint8List.fromList([0xEF, 0xBB, 0xBF, ...body]);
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
