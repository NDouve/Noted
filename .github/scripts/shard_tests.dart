// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Splits the tests into shards for the CI matrix.
//
//   dart shard_tests.dart <package dir> <shard> <shards>
//
// prints the test files of shard <shard> (1-based) of <shards>, one per line,
// as paths relative to the package dir with forward slashes: every
// *_test.dart under <package dir>/test.
//
//   dart shard_tests.dart --packages <shard> <shards>
//
// prints the package dirs of the shard: every packages/* and packages/boxes/*
// that has a test/ dir.
//
//   dart shard_tests.dart --missing
//
// prints a warning line for each entry of the table that is not here (branches
// differ, so it is never a failure).
//
// The slowest go first, each to the shard with the least to do so far, by the
// times in shard_times.dart. The split depends on the names alone: it is the
// same on every OS, and everything is in exactly one shard. CI compares the
// union of all shards with a plain listing (see the "Check the shards" step of
// ci.yml).
import 'dart:io';

import 'shard_times.dart';

/// What package shard 1 does besides testing, once per OS: analyze, the script
/// tests and the Windows PowerShell tests (seconds on Windows).
const int onceSeconds = 170;

List<String> testFiles(String dir) {
  final root = Directory('$dir/test');
  final files = <String>[];
  for (final e in root.listSync(recursive: true, followLinks: false)) {
    if (e is! File) continue;
    final rel = e.path.replaceAll('\\', '/');
    if (!rel.endsWith('_test.dart')) continue;
    final start = rel.indexOf('$dir/test/');
    files.add(start >= 0 ? rel.substring(start + dir.length + 1) : rel);
  }
  files.sort();
  return files;
}

List<String> packageDirs([String root = 'packages']) {
  final dirs = <String>[];
  for (final parent in [root, '$root/boxes']) {
    if (!Directory(parent).existsSync()) continue;
    for (final e in Directory(parent).listSync()) {
      if (e is! Directory) continue;
      final dir = e.path.replaceAll('\\', '/');
      if (Directory('$dir/test').existsSync()) dirs.add(dir);
    }
  }
  dirs.sort();
  return dirs;
}

int fileSeconds(String file) => testSeconds[file] ?? otherFileSeconds;

int packageSeconds(String dir) => testSeconds[dir] ?? otherPackageSeconds;

/// The table entries that are not under [root], the repository.
List<String> missingKeys([String root = '.']) => [
  for (final k in testSeconds.keys)
    if (k.startsWith('test/')
        ? !File('$root/app/$k').existsSync()
        : !Directory('$root/$k/test').existsSync())
      k,
];

/// The [items] of each of [shards] shards, each sorted. [busy] is what a shard
/// has to do already.
List<List<String>> deal(
  List<String> items,
  int shards,
  int Function(String) seconds, {
  Map<int, int> busy = const {},
}) {
  final slowestFirst = [...items]
    ..sort((a, b) {
      final by = seconds(b).compareTo(seconds(a));
      return by != 0 ? by : a.compareTo(b);
    });
  final load = [for (var i = 0; i < shards; i++) busy[i] ?? 0];
  final out = [for (var i = 0; i < shards; i++) <String>[]];
  for (final item in slowestFirst) {
    var least = 0;
    for (var i = 1; i < shards; i++) {
      if (load[i] < load[least]) least = i;
    }
    load[least] += seconds(item);
    out[least].add(item);
  }
  for (final shard in out) {
    shard.sort();
  }
  return out;
}

/// The files of [shard] (1-based) of [shards].
List<String> shardOf(List<String> files, int shard, int shards) =>
    deal(files, shards, fileSeconds)[shard - 1];

/// The package dirs of [shard] (1-based) of [shards].
List<String> packageShardOf(List<String> dirs, int shard, int shards) =>
    deal(dirs, shards, packageSeconds, busy: {0: onceSeconds})[shard - 1];

void main(List<String> args) {
  if (args.length == 1 && args[0] == '--missing') {
    for (final k in missingKeys()) {
      stdout.writeln('::warning::shard_times.dart lists $k, which is not here.');
    }
    return;
  }
  if (args.length != 3) {
    stderr.writeln('usage: shard_tests.dart <package dir>|--packages <shard> <shards>, or --missing');
    exitCode = 2;
    return;
  }
  final shard = int.tryParse(args[1]);
  final shards = int.tryParse(args[2]);
  if (shard == null || shards == null || shards < 1 || shard < 1 || shard > shards) {
    stderr.writeln('shard must be 1..shards');
    exitCode = 2;
    return;
  }
  final packages = args[0] == '--packages';
  final dir = args[0].replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');
  final all = packages ? packageDirs() : testFiles(dir);
  if (all.length < shards) {
    stderr.writeln('${all.length} test files or packages cannot fill $shards shards');
    exitCode = 1;
    return;
  }
  final mine = packages ? packageShardOf(all, shard, shards) : shardOf(all, shard, shards);
  for (final f in mine) {
    stdout.writeln(f);
  }
}
