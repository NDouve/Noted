// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Pure Dart: no Flutter imports (0034).

import 'dart:math' as math;

import 'package:noted_core/noted_core.dart';

import 'json_equal.dart';

/// The most a code block holds: 256 KiB of UTF-8 (the import's note limit).
const int codeBlockMaxBytes = 256 * 1024;

/// Keys of [json] other than [known], kept so a newer version's fields
/// survive.
Map<String, Object?> _extraKeys(Map<Object?, Object?> json, Set<String> known) => {
  for (final e in json.entries)
    if (e.key is String && !known.contains(e.key)) e.key as String: e.value,
};

/// A language a code block can be marked with.
final class CodeLanguage {
  const CodeLanguage(this.id, this.name, this.extension);

  final String id;

  /// What the language menu shows.
  final String name;

  /// The file name extension (without its dot) an export gets.
  final String extension;
}

/// The languages of a code block, `plain` first.
const List<CodeLanguage> codeLanguages = [
  CodeLanguage('plain', 'Plain text', 'txt'),
  CodeLanguage('dart', 'Dart', 'dart'),
  CodeLanguage('python', 'Python', 'py'),
  CodeLanguage('javascript', 'JavaScript', 'js'),
  CodeLanguage('typescript', 'TypeScript', 'ts'),
  CodeLanguage('json', 'JSON', 'json'),
  CodeLanguage('yaml', 'YAML', 'yaml'),
  CodeLanguage('markdown', 'Markdown', 'md'),
  CodeLanguage('html', 'HTML', 'html'),
  CodeLanguage('css', 'CSS', 'css'),
  CodeLanguage('sql', 'SQL', 'sql'),
  CodeLanguage('shell', 'Shell', 'sh'),
  CodeLanguage('powershell', 'PowerShell', 'ps1'),
  CodeLanguage('c', 'C', 'c'),
  CodeLanguage('cpp', 'C++', 'cpp'),
  CodeLanguage('csharp', 'C#', 'cs'),
  CodeLanguage('java', 'Java', 'java'),
  CodeLanguage('kotlin', 'Kotlin', 'kt'),
  CodeLanguage('swift', 'Swift', 'swift'),
  CodeLanguage('go', 'Go', 'go'),
  CodeLanguage('rust', 'Rust', 'rs'),
  CodeLanguage('xml', 'XML', 'xml'),
  CodeLanguage('csv', 'CSV', 'csv'),
];

/// The language for [id]; an id this version doesn't know is shown as plain.
CodeLanguage codeLanguageFor(String id) {
  for (final l in codeLanguages) {
    if (l.id == id) return l;
  }
  return codeLanguages.first;
}

/// A code block's content.
final class CodeData {
  const CodeData({this.language = 'plain', this.text = '', this.extra = const {}});

  /// A language id, kept as written even when it isn't in [codeLanguages].
  final String language;
  final String text;

  /// Keys this version doesn't know, written back unchanged.
  final Map<String, Object?> extra;

  CodeData copyWith({String? language, String? text}) =>
      CodeData(language: language ?? this.language, text: text ?? this.text, extra: extra);
}

/// The data side of the code block (`noted.code`).
final class CodeCodec extends BoxCodec<CodeData> {
  const CodeCodec();

  static const String id = 'noted.code';

  @override
  String get typeId => id;

  @override
  int get dataVersion => 1;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  /// The box keeps the size the user gives it and scrolls inside (0005).
  @override
  BoxSizing get sizing => BoxSizing.fixed;

  @override
  CodeData create() => const CodeData();

  @override
  CodeData decode(Object? json, int storedVersion) {
    if (json is! Map) throw const FormatException('A code block holds an object.');
    final text = json['text'];
    if (text is! String) throw const FormatException('A code block needs text.');
    final language = json['language'];
    return CodeData(
      language: language is String ? language : 'plain',
      text: text,
      extra: _extraKeys(json, const {'language', 'text'}),
    );
  }

  @override
  Object? encode(CodeData data) => {'language': data.language, 'text': data.text, ...data.extra};

  /// A fenced block: the fence is one backtick longer than the longest run of
  /// backticks in the text, at least three; the language follows the opening
  /// fence unless it is plain.
  @override
  String snapshotText(CodeData data) {
    var longest = 0, run = 0;
    for (final u in data.text.codeUnits) {
      run = u == 0x60 ? run + 1 : 0;
      longest = math.max(longest, run);
    }
    final fence = '`' * math.max(3, longest + 1);
    final language = data.language == 'plain' || data.language.contains(RegExp(r'[\s`]')) ? '' : data.language;
    return '$fence$language\n${data.text}\n$fence';
  }

  /// Never: an empty code block is removed only by Delete (with undo).
  @override
  bool isEmpty(CodeData data) => false;

  @override
  AiExposure aiExposure(CodeData data) => AiText(snapshotText(data));

  @override
  MergeResult<CodeData> merge(CodeData base, CodeData mine, CodeData theirs) {
    final b = encode(base), m = encode(mine), t = encode(theirs);
    if (jsonDeepEquals(m, b)) return Merged(theirs);
    if (jsonDeepEquals(t, b) || jsonDeepEquals(m, t)) return Merged(mine);
    return Conflicted<CodeData>();
  }
}

/// A code block's undoable change: the data to swap in. [apply] returns the
/// data it replaces as the inverse.
final class CodeEdit implements BoxEdit {
  const CodeEdit(this.data);

  final CodeData data;

  @override
  (Object?, BoxEdit) apply(Object? current) => (data, CodeEdit(current! as CodeData));
}
