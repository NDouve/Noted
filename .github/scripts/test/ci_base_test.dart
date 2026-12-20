// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

// Run with: dart .github/scripts/test/ci_base_test.dart
// Checks the workflow text: a run/* push is tested merged with one revision
// of main, resolved once per workflow run by the `base` job. If every shard
// fetched the moving main itself, a commit landing on main between shards
// would move the sorted test files and some would run twice, some never.

import 'dart:io';

int failures = 0;

void check(bool ok, String what) {
  if (!ok) {
    stderr.writeln('FAILED: $what');
    failures++;
  }
}

void main() {
  final text = File('.github/workflows/ci.yml').readAsStringSync();
  final lines = text.split(RegExp(r'\r?\n'));

  // No job fetches or merges the moving main on its own.
  final moving = RegExp(r'git fetch\b.*\bmain\b|git merge\b.*\borigin/main\b');
  for (var i = 0; i < lines.length; i++) {
    final l = lines[i];
    if (l.trimLeft().startsWith('#')) continue;
    check(!moving.hasMatch(l),
        'line ${i + 1} fetches or merges the moving main: ${l.trim()}');
  }

  // The base job resolves main's revision once and exports it.
  final base = RegExp(r'^  base:\s*$', multiLine: true).hasMatch(text);
  check(base, 'there is a base job');
  check(RegExp(r'^\s+sha: \$\{\{ steps\.\w+\.outputs\.sha \}\}', multiLine: true)
          .hasMatch(text),
      'the base job has a sha output');

  // Every shard job needs it and merges exactly that revision.
  check(RegExp(r'^\s+needs: \[?base\]?\s*$', multiLine: true).hasMatch(text),
      'the checks job needs base');
  check(text.contains(r'needs.base.outputs.sha'),
      'the merge step reads needs.base.outputs.sha');
  check(RegExp(r'git merge\b.*"\$BASE_SHA"').hasMatch(text),
      'the merge step merges "\$BASE_SHA"');

  if (failures > 0) exit(1);
  stdout.writeln('ci_base_test: ok');
}
