// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run with: dart .github/scripts/test/shard_tests_test.dart
// The split of the app's test files and of the other packages: each in one
// shard, the slow ones spread out, also with files and packages the table of
// times doesn't know; and the Test step's time limit fits under the job's.

import 'dart:io';

import '../shard_tests.dart';
import '../shard_times.dart';

int failures = 0;

void check(bool ok, String what) {
  if (!ok) {
    stderr.writeln('FAILED: $what');
    failures++;
  }
}

/// Each of [all] is in one shard of [split], and no shard has more than its
/// share of the time, give or take.
void checkSplit(
  List<List<String>> split,
  List<String> all,
  int Function(String) seconds,
  String what, {
  int once = 0,
}) {
  final joined = [for (final s in split) ...s]..sort();
  check(joined.join('\n') == ([...all]..sort()).join('\n'),
      '$what: each is in exactly one shard');
  final share = (all.fold(once, (n, f) => n + seconds(f))) / split.length;
  for (var i = 0; i < split.length; i++) {
    final load = split[i].fold(i == 0 ? once : 0, (n, f) => n + seconds(f));
    // One item can be more than a share on its own.
    check(split[i].length == 1 || load <= share * 1.2,
        '$what: shard ${i + 1} takes $load s, a share is ${share.round()} s');
  }
}

void main() {
  final ci = File('.github/workflows/ci.yml').readAsStringSync();
  int count(String name) =>
      int.parse(RegExp('^  $name: (\\d+)', multiLine: true).firstMatch(ci)![1]!);
  final appShards = count('APP_SHARDS');
  final packageShards = count('PACKAGE_SHARDS');
  final files = testFiles('app');
  final packages = packageDirs();
  check(packages.contains('packages/noted_core'), 'a package is found');
  check(packages.contains('packages/boxes/note'), 'a box package is found');

  // New files and packages count as the default, and change nothing else.
  check(fileSeconds('test/new_test.dart') == otherFileSeconds,
      'an unknown file has the default time');
  check(packageSeconds('packages/boxes/new') == otherPackageSeconds,
      'an unknown package has the default time');
  for (var added = 0; added <= 60; added += 20) {
    final moreFiles = [
      for (var i = 0; i < added; i++) 'test/a_new_${i}_test.dart',
      ...files,
    ];
    checkSplit(
      [for (var s = 1; s <= appShards; s++) shardOf(moreFiles, s, appShards)],
      moreFiles,
      fileSeconds,
      'app, $added new files',
    );
    final morePackages = [
      for (var i = 0; i < added ~/ 10; i++) 'packages/boxes/new$i',
      ...packages,
    ];
    checkSplit(
      [
        for (var s = 1; s <= packageShards; s++)
          packageShardOf(morePackages, s, packageShards),
      ],
      morePackages,
      packageSeconds,
      'packages, ${added ~/ 10} new',
      once: onceSeconds,
    );
  }

  // The listing order changes nothing.
  for (var s = 1; s <= appShards; s++) {
    check(
        shardOf(files.reversed.toList(), s, appShards).join() ==
            shardOf(files, s, appShards).join(),
        'app shard $s does not depend on the listing order');
  }

  // A packages/ tree of its own: only dirs with a test/ dir are listed.
  final temp = Directory.systemTemp.createTempSync('shard_tests');
  try {
    final root = '${temp.path.replaceAll('\\', '/')}/packages';
    for (final d in ['a/test', 'b/lib', 'boxes/c/test']) {
      Directory('$root/$d').createSync(recursive: true);
    }
    check(packageDirs(root).map((d) => d.substring(root.length)).join(' ') == '/a /boxes/c',
        'the dirs with a test/ are listed: ${packageDirs(root)}');
  } finally {
    temp.deleteSync(recursive: true);
  }

  // An entry of the table that isn't here is a warning, not a failure.
  final empty = Directory.systemTemp.createTempSync('shard_tests');
  try {
    final here = testSeconds.keys.first;
    Directory('${empty.path}/$here/test').createSync(recursive: true);
    final gone = missingKeys(empty.path);
    check(gone.length == testSeconds.length - 1 && !gone.contains(here),
        'the entries that are not there: ${gone.length}');
    final run = Process.runSync(
      Platform.resolvedExecutable,
      [File('.github/scripts/shard_tests.dart').absolute.path, '--missing'],
      workingDirectory: empty.path,
    );
    check(run.exitCode == 0, 'a missing entry does not fail: ${run.exitCode}');
    check(
        '${run.stdout}'.contains(
            '::warning::shard_times.dart lists ${gone.last}, which is not here.'),
        'a warning names the entry: ${run.stdout}');
  } finally {
    empty.deleteSync(recursive: true);
  }
  check(ci.contains('dart .github/scripts/shard_tests.dart --missing'),
      'the check step warns about missing entries');

  // The Test step's deadline leaves the job time to report a hang.
  final job = int.parse(RegExp(
          r'^  checks:[\s\S]*?^    timeout-minutes: (\d+)',
          multiLine: true)
      .firstMatch(ci)![1]!);
  final deadline = RegExp(r'deadline=\$\(\(JOB_START \+ (\d+) \* 60\)\)')
      .firstMatch(ci)?[1];
  check(deadline != null && job - int.parse(deadline) >= 7,
      'the Test step ends 7 minutes or more before the job ($deadline, $job)');
  check(ci.contains(r'[ "$left" -lt "$budget" ] && budget=$left'),
      'a package gets no more than is left');

  if (failures > 0) exit(1);
  stdout.writeln('shard_tests_test: ok');
}
