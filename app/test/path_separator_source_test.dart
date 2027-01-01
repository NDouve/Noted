// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Path separators that only work on one system.
//
// (a) In every package's lib/, test/, integration_test/ and bin/, and in
// .github/scripts: a RegExp written as if it matched both separators that
// matches only '/'. Adjacent literals are read as one. In a file that names
// RegExp, any raw string with such a class is refused too (this file excepted:
// its samples are raw strings). Measured:
//
//   source           pattern   matches \   matches /
//   r'[\/]'          [\/]      no          yes   refused
//   '[\/]'           [/]       no          yes   refused
//   '[\\/]'          [\/]      no          yes   refused
//   r'\/', '\/'      \/, /     no          yes   refused
//   r'[\\/]'         [\\/]     yes         yes
//   '[\\\\/]'        [\\/]     yes         yes
//   r'[/\\]'         [/\\]     yes         yes
//   r'\\|/'          \\|/      yes         yes
//
// A class such as r'[\/?#]' is refused: where '/' alone is meant, write it
// without the escape or add it to [_known].
//
// (b) In tests: a `.path` split on one separator, and a path comparison with a
// hard-coded joined string ('${dir.path}/x', '$root\\x', dir.path + '/x') whose
// statement doesn't normalise separators. A '/'-joined path given to File() or
// Directory() works on Windows and is not looked at.
//
// Can't see: a pattern built by interpolation or in a non-raw constant; a
// constant used by a RegExp in another file that names none itself; a split on
// a path held in a String; a comparison through a variable
// (`final want = '${dir.path}/a'; expect(got, want)`) or after a folder whose
// name doesn't say it is one ('$tmp/a'); which side of a comparison the app
// built with '/'.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _self = 'app/test/path_separator_source_test.dart';

/// Hits that stay: the file, and text of the line. The lib/ ones are still to
/// be fixed; a fix removes its entry.
const _known = <({String file, String text, String why})>[
  (
    file: 'app/lib/src/notebook.dart',
    text: r"u.path.split(RegExp(r'[\/]')).last}: ${u.reason}",
    why: 'a test-only diagnostic prints the whole path',
  ),
  (
    file: 'app/lib/src/notebook.dart',
    text: r"!stands.contains(RegExp(r'[\/]'))",
    why: 'no effect: the name it comes from is already split on both',
  ),
  (
    file: 'app/lib/src/notebook.dart',
    text: r"final name = path.split(RegExp(r'[\/]')).last;",
    why: 'a waiting copy is not retried when its original changes',
  ),
  (
    file: 'app/lib/src/notebook.dart',
    text: r"conflictCopyOriginalNames(e.value.ownedCopy.split(RegExp(r'[\/]')).last)",
    why: 'the same match, the copy side',
  ),
  (
    file: 'app/lib/src/icloud_folders.dart',
    text: r"final name = path.split(RegExp(r'[\/]')).last;",
    why: r'the name is the whole path for a \ path; iCloud runs only on Apple',
  ),
  (
    file: 'app/test/support/io_trace.dart',
    text: r"e.path.startsWith('$r/') || r.startsWith('${e.path}/')",
    why: 'not a fault: both sides are normalised when recorded',
  ),
];

typedef _Literal = ({int start, int end, bool raw, String body});
typedef _Hit = ({int line, String text, String rule});

/// What stands before [at]: enough of it for the patterns below, and cheap in a
/// large file.
String _before(String code, int at) =>
    code.substring(at < 400 ? 0 : at - 400, at).trimRight();

/// [source] with comments and the text of strings blanked (quotes and the code
/// inside `${}` stay), and its string literals.
(String, List<_Literal>) _lex(String source) {
  final out = source.split('');
  final literals = <_Literal>[];
  void blank(int from, int to) {
    for (var i = from; i < to && i < out.length; i++) {
      if (out[i] != '\n' && out[i] != '\r') out[i] = ' ';
    }
  }

  late int Function(int, bool) code;
  int string(int i, bool raw) {
    final q = source.startsWith(source[i] * 3, i) ? source[i] * 3 : source[i];
    final start = raw ? i - 1 : i;
    var j = i + q.length;
    final open = j;
    var from = j;
    while (j < source.length && !source.startsWith(q, j)) {
      if (!raw && source[j] == r'\') {
        j += 2;
      } else if (!raw && source.startsWith(r'${', j)) {
        blank(from, j);
        j = code(j + 2, true);
        from = j;
      } else {
        j++;
      }
    }
    blank(from, j);
    literals.add((
      start: start,
      end: j + q.length,
      raw: raw,
      body: source.substring(open, j.clamp(open, source.length)),
    ));
    return j + q.length;
  }

  code = (int i, bool interpolation) {
    var depth = 0;
    while (i < source.length) {
      final c = source[i];
      if (source.startsWith('//', i)) {
        var end = source.indexOf('\n', i);
        if (end < 0) end = source.length;
        blank(i, end);
        i = end;
      } else if (source.startsWith('/*', i)) {
        var end = source.indexOf('*/', i + 2);
        end = end < 0 ? source.length : end + 2;
        blank(i, end);
        i = end;
      } else if (c == "'" || c == '"') {
        final raw =
            i > 0 &&
            source[i - 1] == 'r' &&
            (i == 1 || !RegExp(r'[A-Za-z0-9_$]').hasMatch(source[i - 2]));
        i = string(i, raw);
      } else if (c == '{') {
        depth++;
        i++;
      } else if (c == '}') {
        if (interpolation && depth == 0) return i + 1;
        depth--;
        i++;
      } else {
        i++;
      }
    }
    return i;
  };
  code(0, false);
  literals.sort((a, b) => a.start - b.start);
  return (out.join(), literals);
}

String _value(_Literal l) => l.raw
    ? l.body
    : l.body.replaceAllMapped(
        RegExp(r'\\(.)'),
        (m) => const {'n': '\n', 'r': '\r', 't': '\t'}[m[1]] ?? m[1]!,
      );

/// Whether a pattern written as [parts] (adjacent literals) holds escapes '/'
/// where a backslash was meant too.
bool _slashOnly(List<_Literal> parts) {
  // In a string that isn't raw, `\/` is just '/'.
  if (parts.any(
    (l) => !l.raw && RegExp(r'(?<!\\)(\\\\)*\\/').hasMatch(l.body),
  )) {
    return true;
  }
  final p = parts.map(_value).join();
  return RegExp(r'^\\/[+*?]?$').hasMatch(p) || _slashClass(p);
}

/// Whether [p] has a character class with `\/` and no escaped backslash.
bool _slashClass(String p) {
  var inClass = false, slash = false, backslash = false;
  for (var i = 0; i < p.length; i++) {
    if (p[i] == r'\' && i + 1 < p.length) {
      if (inClass && p[i + 1] == '/') slash = true;
      if (inClass && p[i + 1] == r'\') backslash = true;
      i++;
    } else if (!inClass && p[i] == '[') {
      inClass = true;
      slash = backslash = false;
    } else if (inClass && p[i] == ']') {
      inClass = false;
      if (slash && !backslash) return true;
    }
  }
  return false;
}

const _dirName = r'(?:root|dir|folder|path|[A-Za-z_]*(?:Dir|Root|Folder|Path))';
// An interpolated folder, then a separator, as written in the source.
final _joined = RegExp(
  '\\\$(?:\\{[A-Za-z_][\\w.!?]*\\.path\\}|\\{$_dirName\\}|$_dirName(?![\\w.]))(?:/|\\\\\\\\)',
);
final _joinedRaw = RegExp(
  '\\\$(?:\\{[A-Za-z_][\\w.!?]*\\.path\\}|\\{$_dirName\\}|$_dirName(?![\\w.]))(?:/|\\\\)',
);
final _leadingSeparator = RegExp(r'^(/|\\)');
final _normalises = RegExp(r'''\b_?n(orm\w*)?\(|replaceAll\((r'\\'|'\\\\')''');
const _comparers = {
  'startsWith',
  'endsWith',
  'contains',
  'indexOf',
  'equals',
  'unorderedEquals',
  'orderedEquals',
  'containsAll',
  'containsAllInOrder',
};

/// Whether the expression starting at [at] is compared with something.
bool _compared(String code, int at, int end) {
  final before = _before(code, at);
  if (before.endsWith('==') || before.endsWith('!=')) return true;
  if (RegExp(r'^\s*[=!]=').hasMatch(code.substring(end))) return true;
  var depth = 0, commas = false;
  for (var i = at - 1; i >= 0; i--) {
    final c = code[i];
    if (c == ')' || c == ']' || c == '}') {
      depth++;
    } else if (c == '(' || c == '[' || c == '{') {
      if (depth > 0) {
        depth--;
        continue;
      }
      // Out through list and set literals to the call.
      if (c != '(') continue;
      final name = RegExp(r'(\w+)$').firstMatch(_before(code, i))?[1];
      return _comparers.contains(name) || (name == 'expect' && commas);
    } else if (c == ',' && depth == 0) {
      commas = true;
    } else if (c == ';' && depth == 0) {
      return false;
    }
  }
  return false;
}

/// The statement around [at], near enough.
String _statement(String source, String code, int at) {
  final from = code.lastIndexOf(';', at) + 1;
  final to = code.indexOf(';', at);
  return source.substring(from, to < 0 ? source.length : to);
}

List<_Hit> _scan(String source, {required bool test, bool constants = true}) {
  final (code, literals) = _lex(source);
  final hits = <_Hit>[];
  void add(int at, String rule) {
    final line = '\n'.allMatches(source.substring(0, at)).length;
    hits.add((
      line: line + 1,
      text: source.split('\n')[line].trim(),
      rule: rule,
    ));
  }

  const slashOnly = r"matches only '/': write r'[\\/]'";
  final usesRegExp = RegExp(r'\bRegExp\b').hasMatch(code);
  // Literals already read as part of a pattern.
  var read = 0;
  for (var i = 0; i < literals.length; i++) {
    final l = literals[i];
    if (i < read) continue;
    final before = _before(code, l.start);
    if (RegExp(r'\bRegExp\s*\($').hasMatch(before)) {
      read = i + 1;
      while (read < literals.length &&
          literals[read].start >= literals[read - 1].end &&
          code
              .substring(literals[read - 1].end, literals[read].start)
              .trim()
              .isEmpty) {
        read++;
      }
      if (_slashOnly(literals.sublist(i, read))) add(l.start, slashOnly);
      continue;
    }
    if (constants && usesRegExp && l.raw && _slashClass(l.body)) {
      add(l.start, slashOnly);
      continue;
    }
    if (!test) continue;
    final value = _value(l);
    final split = RegExp(
      r'(\w+)[!?]?\.path\)?[!?]?\.(split|lastIndexOf|indexOf)\($',
    ).firstMatch(before);
    if (split != null &&
        (value == '/' || value == r'\') &&
        !const {'uri', 'url', 'Uri'}.contains(split[1])) {
      add(l.start, 'a file path split on one separator');
      continue;
    }
    var at = l.start;
    var joined =
        (l.raw ? _joinedRaw : _joined).hasMatch(l.body) &&
        !l.body.contains('pathSeparator');
    final plus = RegExp(r'[A-Za-z_][\w.!?]*\.path\s*\+$').firstMatch(before);
    if (plus != null && _leadingSeparator.hasMatch(value)) {
      joined = true;
      // The expression's own place in [code]: [before] is trimmed and cut.
      at = code.lastIndexOf(plus[0]!, l.start);
    }
    if (joined &&
        _compared(code, at, l.end) &&
        !_normalises.hasMatch(_statement(source, code, at))) {
      add(
        l.start,
        'a path compared with hard-coded separators: normalise both sides',
      );
    }
  }
  return hits;
}

Iterable<Directory> _packages(Directory root) sync* {
  yield Directory('${root.path}/app');
  for (final parent in ['packages', 'packages/boxes']) {
    for (final d in Directory(
      '${root.path}/$parent',
    ).listSync().whereType<Directory>()) {
      if (File('${d.path}/pubspec.yaml').existsSync()) yield d;
    }
  }
}

void main() {
  test('the scanner refuses the slash-only patterns and passes the others', () {
    const refused = [
      r"""RegExp(r'[\/]')""",
      r'RegExp(r"[\/]")',
      r"""RegExp('[\/]')""",
      r"""RegExp('[\\/]')""",
      r"""RegExp(r'\/')""",
      r"""RegExp('\/')""",
      r"""RegExp(r'[^\/]+$')""",
      r"""RegExp(r'[:\/]')""",
      r"""print('${p.split(RegExp(r'[\/]')).last}');""",
      r"""const s = r'[\/]'; final r = RegExp(s);""",
      r"""const s = r'[^\/]+'; bool f(RegExp r) => true;""",
      r"""RegExp(r'[\' r'/]')""",
      r"""RegExp(r'^a' '[\\/]')""",
    ];
    const passed = [
      r"""RegExp(r'[\\/]')""",
      r"""RegExp('[\\\\/]')""",
      r"""RegExp(r'[/\\]')""",
      r"""RegExp('[/]')""",
      r"""RegExp(r'\\|/')""",
      r"""RegExp(r'https:\/\/')""",
      r"""RegExp(r'[\/\\]')""",
      r"""// RegExp(r'[\/]')""",
      r"""final s = "RegExp(r'[\/]')";""",
      r"""const s = r'[\/]';""",
      r"""const s = r'[\\/]'; final r = RegExp(s);""",
      r"""RegExp(r'[\\' r'/]')""",
    ];
    for (final s in refused) {
      expect(_scan(s, test: false), hasLength(1), reason: s);
    }
    for (final s in passed) {
      expect(_scan(s, test: false), isEmpty, reason: s);
    }
  });

  test(
    'the scanner refuses one-system paths in tests and passes the others',
    () {
      const refused = [
        r"""final n = e.path.split('/').last;""",
        r"""final n = e.path.lastIndexOf(r'\');""",
        r"""expect(got, '${dir.path}/a');""",
        r"""expect(got.path, equals('$root\\a'));""",
        r"""expect(list, ['${from.path}/a', '${from.path}/b']);""",
        r"""final under = p.startsWith('$root/');""",
        r"""final under = p.startsWith('${work.path}/');""",
        r"""if (x == dir.path + '/a') {}""",
        r"""expect(got, isNot(contains('$folder/x')));""",
      ];
      // The same far into a file, where only a part of what stands before is read.
      final far = '${'final n = 1;\n' * 60}${r"""if (x == dir.path + '/a') {}"""}';
      expect(_scan(far, test: true), hasLength(1), reason: 'after 60 lines');
      const passed = [
        r"""File('${dir.path}/a').writeAsStringSync('x');""",
        r"""expect(File('${dir.path}/a').existsSync(), isTrue);""",
        r"""expect(read('${dir.path}/a'), 'x');""",
        r"""expect(norm(got), norm('${dir.path}/a'));""",
        r"""expect(got.replaceAll(r'\', '/'), '${dir.path}/a');""",
        r"""expect(got, '${dir.path}${Platform.pathSeparator}a');""",
        r"""expect(url, endsWith('/$rootKey/a'));""",
        r"""final s = uri.path.split('/');""",
        r"""final p = '${dir.path}/a';""",
      ];
      for (final s in refused) {
        expect(_scan(s, test: true), isNotEmpty, reason: s);
        expect(_scan(s, test: false), isEmpty, reason: 'tests only: $s');
      }
      for (final s in passed) {
        expect(_scan(s, test: true), isEmpty, reason: s);
      }
    },
  );

  test('no package has a path that works with one separator only', () {
    final root = Directory.current.parent;
    final found = <String>[];
    final used = <int>{};
    var files = 0;
    final walked = <String>[];
    final dirs = [
      for (final package in _packages(root))
        for (final top in ['lib', 'test', 'integration_test', 'bin'])
          Directory('${package.path}/$top'),
      Directory('${root.path}/.github/scripts'),
    ];
    for (final dir in dirs) {
      if (!dir.existsSync()) continue;
      for (final f in dir.listSync(recursive: true).whereType<File>()) {
        final name = f.path
            .replaceAll(r'\', '/')
            .substring(root.path.replaceAll(r'\', '/').length + 1);
        if (!name.endsWith('.dart') ||
            name.endsWith('.g.dart') ||
            name.endsWith('.freezed.dart')) {
          continue;
        }
        files++;
        walked.add(name);
        for (final h in _scan(
          f.readAsStringSync(),
          test: RegExp('(^|/)(integration_)?test/').hasMatch(name),
          constants: name != _self,
        )) {
          final k = _known.indexWhere(
            (k) => k.file == name && h.text.contains(k.text),
          );
          if (k >= 0 && !used.contains(k)) {
            used.add(k);
          } else {
            found.add('$name:${h.line}: ${h.rule}\n    ${h.text}');
          }
        }
      }
    }
    for (final top in [
      'app/integration_test/',
      'packages/noted_mcp/bin/',
      '.github/scripts/',
    ]) {
      expect(walked.any((n) => n.startsWith(top)), isTrue, reason: top);
    }
    expect(files, greaterThan(300), reason: 'the walk found the packages');
    expect(found, isEmpty);
    expect(
      [
        for (var i = 0; i < _known.length; i++)
          if (!used.contains(i)) '${_known[i].file}: ${_known[i].text}',
      ],
      isEmpty,
      reason: 'matches nothing: remove the entry',
    );
  });
}
