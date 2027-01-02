// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Source test: a hook that waits for one file and compares the path it is given as
// text never fires on Windows, where the app joins it with '\' and the test with
// '/' (the data-safety lane's CI, twice). Such a hook uses `isAt` or `samePath`
// (test/support/same_path.dart).
//
// What it flags: a parameter `to`, `p`, `path`, `at` or `t` compared with `==` or
// `!=` to something that is a path by its name. Known gaps: a path in an `expect`
// (use `isPath`), `x.path == y.path` (often two paths from the app, which are
// spelled alike), a map key, `contains('/name/')`, and any other name.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final RegExp _raw = RegExp(
  r"(?:^|[^.\w'$])(?:to|p|path|at|t) (?:==|!=) "
  r"(?:\w+(?:\.\w+)*(?:\([^()]*\))?\.path\b|\w*[pP]ath\b|target\b|'\$)",
);

/// The lines (1-based) of [source] that compare a hook's path as text.
List<int> findRawPathCompares(String source) => [
  for (final (i, line) in source.split(RegExp(r'\r?\n')).indexed)
    if (!line.trimLeft().startsWith('//') && _raw.hasMatch(line)) i + 1,
];

void main() {
  test('the scanner finds a raw compare, and leaves the helpers alone', () {
    expect(
      findRawPathCompares([
        'final sent = lose((to) => to == path);',
        "hook = (point, path) => point == 'x' && path == w.pageFile(id).path;",
        r"lose((to) => to == '${dir.path}/a');",
        'if (path != target) return;',
        'lose(isAt(path));',
        'if (samePath(p, target)) return;',
        'final here = b.path == section.path;',
        'if (path == null) return;',
        '// (to) => to == path',
      ].join('\r\n')),
      [1, 2, 3, 4],
    );
  });

  test('no test hook compares a path as text', () {
    final found = [
      for (final f in Directory('test').listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart') && !f.path.endsWith('same_path_source_test.dart'))
          for (final n in findRawPathCompares(f.readAsStringSync())) '${f.path}:$n',
    ];
    expect(found, isEmpty, reason: 'use isAt or samePath of test/support/same_path.dart');
  });
}
