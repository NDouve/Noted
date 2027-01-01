// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What the source tests share: the packages of the repository, and a reader of
// Dart source that tells code from strings and comments.

import 'dart:io';

/// A string literal: where it starts and ends, and the text between its quotes.
typedef Literal = ({int start, int end, bool raw, String body});

/// [source] with comments and the text of strings blanked (quotes and the code
/// inside `${}` stay), and its string literals.
(String, List<Literal>) lexDart(String source) {
  final out = source.split('');
  final literals = <Literal>[];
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
        // Dart's block comments nest.
        var open = 1, end = i + 2;
        while (open > 0 && end < source.length) {
          if (source.startsWith('*/', end)) {
            open--;
            end += 2;
          } else if (source.startsWith('/*', end)) {
            open++;
            end += 2;
          } else {
            end++;
          }
        }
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

String literalValue(Literal l) => l.raw
    ? l.body
    : l.body.replaceAllMapped(
        RegExp(r'\\(.)'),
        (m) => const {'n': '\n', 'r': '\r', 't': '\t'}[m[1]] ?? m[1]!,
      );

/// The app and every package under [root].
Iterable<Directory> repositoryPackages(Directory root) sync* {
  yield Directory('${root.path}/app');
  for (final parent in ['packages', 'packages/boxes']) {
    for (final d in Directory(
      '${root.path}/$parent',
    ).listSync().whereType<Directory>()) {
      if (File('${d.path}/pubspec.yaml').existsSync()) yield d;
    }
  }
}
