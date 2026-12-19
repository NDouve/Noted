// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Splits a package's test files into shards for the CI matrix.
//
//   dart shard_tests.dart <package dir> <shard> <shards>
//
// prints the files of shard <shard> (1-based) of <shards>, one per line, as
// paths relative to the package dir with forward slashes. The files are every
// *_test.dart under <package dir>/test, sorted by path (ordinal) and dealt out
// round-robin, so the split is the same on every OS and every file is in
// exactly one shard. CI compares the union of all shards with a plain file
// listing (see the "Check the shards" step of ci.yml).
import 'dart:io';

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

List<String> shardOf(List<String> files, int shard, int shards) => [
  for (var i = shard - 1; i < files.length; i += shards) files[i],
];

int main(List<String> args) {
  if (args.length != 3) {
    stderr.writeln('usage: shard_tests.dart <package dir> <shard> <shards>');
    return 2;
  }
  final dir = args[0].replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');
  final shard = int.tryParse(args[1]);
  final shards = int.tryParse(args[2]);
  if (shard == null || shards == null || shards < 1 || shard < 1 || shard > shards) {
    stderr.writeln('shard must be 1..shards');
    return 2;
  }
  final all = testFiles(dir);
  if (all.length < shards) {
    stderr.writeln('${all.length} test files cannot fill $shards shards');
    return 1;
  }
  for (final f in shardOf(all, shard, shards)) {
    stdout.writeln(f);
  }
  return 0;
}
