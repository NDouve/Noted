// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Pure Dart: the text the MCP server shows for a code block (`noted.code`) and
// a text file box (`noted.textfile`), version 1 (0282, 0098). Each reader
// accepts exactly the v1 layout and returns null for anything else, so the
// caller shows a placeholder instead of guessing at data (invariant 2). The
// box modules can't be imported where this runs; `packages/boxes/code` has
// drift guards against their codecs' snapshots.

import 'dart:convert';

import 'byte_size.dart';
import 'note_blocks_build.dart' show cutUtf8;

export 'byte_size.dart' show formatByteSize;

/// The most of a code block's text shown: 256 KiB of UTF-8 (0282).
const int codeBlockReadMaxBytes = 256 * 1024;

/// The most of a text file's text shown: 16 KiB of UTF-8 (the codec's preview).
const int textFileReadMaxBytes = 16 * 1024;

/// The longest name shown, in characters (code points).
const int _nameMaxRunes = 255;

final RegExp _languagePattern = RegExp(r'^[A-Za-z0-9_+#.-]{1,32}$');

// The class `cleanNameForDisplay` replaces (a drift guard in boxes/code checks
// the two stay equal).
final RegExp _nameControls = RegExp(
  r'[\x00-\x1f\x7f-\x9f\u061c\u200b-\u200f\u2028\u2029\u202a-\u202e\u2060-\u2069\ufeff]',
);

final RegExp _nameMarkdown = RegExp(r'[\\`\[\]()<>*&]');

int _utf8Length(String s) => utf8.encode(s).length;

// What a file of [size] bytes holds beyond its [preview]: nothing known, an
// unknown amount, or proven text. The preview is the text with line breaks
// normalised to LF and no BOM, so a complete file can be a few bytes larger: a
// BOM (3), one more byte for each CRLF, and a final break (up to 2). Only a
// larger gap proves text was left out. A preview of 16381 to 16384 bytes may
// be the codec's 16 KiB cut or a file that ends there, so it proves nothing.
enum _Omission { none, unknown, proven }

_Omission _previewOmission(int size, String preview) {
  final bytes = _utf8Length(preview);
  if (size < bytes) return _Omission.none;
  var breaks = 0;
  for (final u in preview.codeUnits) {
    if (u == 0x0a) breaks++;
  }
  if (size > bytes + 3 + breaks + 2) return _Omission.proven;
  return bytes > textFileReadMaxBytes - 4 ? _Omission.unknown : _Omission.none;
}

/// A fence of backticks that [text] can't close: one longer than its longest
/// run of backticks, at least three.
String codeFenceFor(String text) {
  var longest = 0, run = 0;
  for (final u in text.codeUnits) {
    run = u == 0x60 ? run + 1 : 0;
    if (run > longest) longest = run;
  }
  return '`' * (longest + 1 < 3 ? 3 : longest + 1);
}

// The map [json] is, with every key a string and no key outside [allowed];
// null otherwise (or when a key of [required] is missing).
Map<String, Object?>? _exactKeys(Object? json, Set<String> allowed, Set<String> required) {
  if (json is! Map) return null;
  final out = <String, Object?>{};
  for (final e in json.entries) {
    final k = e.key;
    if (k is! String || !allowed.contains(k)) return null;
    out[k] = e.value;
  }
  if (!out.keys.toSet().containsAll(required)) return null;
  return out;
}

/// The text for AI of a code block's saved data [json] (a fenced block), or
/// null when it isn't exactly the v1 layout: a map with the keys `language`
/// and `text`, both strings.
///
/// The text is cut at [codeBlockReadMaxBytes]; a cut adds a line with the size
/// of the whole. For text within the limit and a language the pattern accepts,
/// the output is the code module's snapshot. [filter] is the caller's link
/// filter, applied to the text before it is cut, so no part of a hidden address
/// is left at the cut; sizes are those of the saved text.
String? codeBlockAiText(Object? json, {String Function(String text)? filter}) {
  final m = _exactKeys(json, const {'language', 'text'}, const {'language', 'text'});
  if (m == null) return null;
  final language = m['language'], text = m['text'];
  if (language is! String || text is! String) return null;
  final whole = filter == null ? text : filter(text);
  final shown = cutUtf8(whole, codeBlockReadMaxBytes);
  final fence = codeFenceFor(shown);
  final tag = language == 'plain' || !_languagePattern.hasMatch(language) ? '' : language;
  final body = '$fence$tag\n$shown\n$fence';
  if (shown.length == whole.length) return body;
  return '$body\n… (${formatByteSize(_utf8Length(text))} in all)';
}

/// The text for AI of a text file box's saved data [json], or null when it
/// isn't exactly the v1 layout (see 0098 for the file reference). Never holds
/// the file's hash, its folder file name, its embedded data or the draft's
/// owner. [filter] is as in [codeBlockAiText], and the name goes through it too.
/// A preview that is, or may be, only the start of the file goes through
/// [cutFilter] instead, which can also take out what the cut left at its end.
String? textFileAiText(
  Object? json, {
  bool escapeName = true,
  String Function(String text)? filter,
  String Function(String text)? cutFilter,
}) {
  final m = _exactKeys(json, const {'file', 'preview', 'draft', 'draftBy'}, const {'file', 'preview'});
  if (m == null) return null;
  final preview = m['preview'], draft = m['draft'], draftBy = m['draftBy'];
  if (preview is! String) return null;
  if (m.containsKey('draft') && draft is! String) return null;
  if (m.containsKey('draftBy') && (!m.containsKey('draft') || draftBy is! String)) return null;
  final ref = _exactKeys(m['file'], const {'name', 'size', 'hash', 'file', 'data'}, const {'name', 'size', 'hash'});
  if (ref == null) return null;
  final name = ref['name'], size = ref['size'], hash = ref['hash'];
  if (name is! String || hash is! String || size is! int || size < 0) return null;
  if (ref.containsKey('file') && ref['file'] is! String) return null;
  if (ref.containsKey('data') && ref['data'] is! String) return null;
  if (!ref.containsKey('file') && !ref.containsKey('data')) return null;

  final String body = draft is String ? draft : preview;
  final omission = draft is String ? _Omission.none : _previewOmission(size, body);
  final bodyFilter = omission == _Omission.none ? filter : cutFilter ?? filter;
  final whole = bodyFilter == null ? body : bodyFilter(body);
  final shown = cutUtf8(whole, textFileReadMaxBytes);
  final readerCut = shown.length < whole.length;
  final total = draft is String ? _utf8Length(draft) : size;
  final fence = codeFenceFor(shown);
  return [
    '[text file: ${aiNameText(filter == null ? name : filter(name), escape: escapeName)}]',
    if (draft is String) 'Unsaved changes, not yet saved to the file:',
    fence,
    shown,
    fence,
    if (readerCut || omission == _Omission.proven)
      '… (${formatByteSize(total)} in all)'
    else if (omission == _Omission.unknown)
      '(${formatByteSize(total)})',
  ].join('\n');
}

/// A file name or a picture's description as plain text inside markdown, on
/// one line: control and bidirectional characters replaced, cut to [maxRunes]
/// characters (null: whole), and only the characters that could open a link,
/// tag or code span escaped. With [escape] false (for search) the characters
/// are left as they are.
String aiNameText(String name, {bool escape = true, int? maxRunes = _nameMaxRunes}) {
  var s = name.replaceAll(_nameControls, '\u00b7');
  final runes = s.runes.toList();
  if (maxRunes != null && runes.length > maxRunes) {
    s = '${String.fromCharCodes(runes.take(maxRunes - 1))}…';
  }
  return escape ? s.replaceAllMapped(_nameMarkdown, (m) => '\\${m[0]}') : s;
}
