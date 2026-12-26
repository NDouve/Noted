// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run with: dart .github/scripts/test/shard_tests_test.dart
// The split of the app's test files: each file in one shard, and the slow files
// spread out, also when new files come in between.

import 'dart:io';

import '../shard_tests.dart';

int failures = 0;

void check(bool ok, String what) {
  if (!ok) {
    stderr.writeln('FAILED: $what');
    failures++;
  }
}

void main() {
  final files = testFiles('app');
  for (final f in slowFiles.keys) {
    check(files.contains(f), '$f of slowFiles is a test file of the app');
  }
  final total = slowFiles.values.reduce((a, b) => a + b);
  for (var added = 0; added <= 30; added++) {
    // New files at the front move every file after them in a sorted list.
    final all = [
      for (var i = 0; i < added; i++) 'test/a_new_${i}_test.dart',
      ...files,
    ];
    for (final shards in [6, 8]) {
      final split = [for (var s = 1; s <= shards; s++) shardOf(all, s, shards)];
      final what = '$added new files, $shards shards';
      final joined = [for (final s in split) ...s]..sort();
      check(
        joined.join('\n') == ([...all]..sort()).join('\n'),
        '$what: every file is in exactly one shard',
      );
      for (final s in split) {
        final slow = s.fold(0, (n, f) => n + (slowFiles[f] ?? 0));
        // One file can be more than an even share on its own.
        final most = total / shards * 1.25;
        final alone = s.where(slowFiles.containsKey).length == 1;
        check(
          alone || slow <= most,
          '$what: the slow files of a shard take $slow s, more than $most',
        );
      }
    }
  }
  if (failures > 0) exit(1);
  stdout.writeln('shard_tests_test: ok');
}
