// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Splits a package's test files into shards for the CI matrix.
//
//   dart shard_tests.dart <package dir> <shard> <shards>
//
// prints the files of shard <shard> (1-based) of <shards>, one per line, as
// paths relative to the package dir with forward slashes. The files are every
// *_test.dart under <package dir>/test. The slowest go first, each to the shard
// with the least to do so far, so a new file can't put the slow ones together.
// The split depends on the file names alone: it is the same on every OS, and
// every file is in exactly one shard. CI compares the union of all shards with
// a plain file listing (see the "Check the shards" step of ci.yml).
import 'dart:io';

/// The test files that take 40 s or more of a shard's time on Windows, in
/// seconds (from the CI runs of 2026-12-26). A rough figure is enough.
/// Add a file that has become slow; a renamed or removed one fails
/// .github/scripts/test/shard_tests_test.dart.
const Map<String, int> slowFiles = {
  'test/reload_equivalence_test.dart': 490,
  'test/typed_leaves_noted_test.dart': 360,
  'test/icloud_reload_equivalence_test.dart': 230,
  'test/hung_save_model_test.dart': 210,
  'test/unreadable_page_open_test.dart': 200,
  'test/steward_issue_publish_test.dart': 190,
  'test/slow_save_test.dart': 140,
  'test/search_ui_test.dart': 120,
  'test/working_copy_import_test.dart': 120,
  'test/ai_write_test.dart': 100,
  'test/page_tree_view_test.dart': 100,
  'test/sidebar_tree_test.dart': 100,
  'test/binder_writes_test.dart': 90,
  'test/title_notice_test.dart': 90,
  'test/menu_focus_hold_test.dart': 80,
  'test/steward_ownership_recover_test.dart': 80,
  'test/noted_link_open_test.dart': 70,
  'test/templates_test.dart': 70,
  'test/context_panel_test.dart': 60,
  'test/export_flow_test.dart': 60,
  'test/import_flow_test.dart': 60,
  'test/import_images_test.dart': 60,
  'test/plan_registration_test.dart': 60,
  'test/alias_lifecycle_test.dart': 50,
  'test/binder_ui_test.dart': 50,
  'test/focus_view_bands_test.dart': 50,
  'test/plan_image_app_test.dart': 50,
  'test/settings_save_failed_test.dart': 50,
  'test/sync_race_test.dart': 50,
  'test/encrypted_slow_save_test.dart': 40,
  'test/files_elsewhere_test.dart': 40,
  'test/plan_pins_app_test.dart': 40,
};

/// What any other file counts for: their mean.
const int otherFile = 4;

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

int _seconds(String file) => slowFiles[file] ?? otherFile;

/// The files of [shard] (1-based) of [shards], sorted by path.
List<String> shardOf(List<String> files, int shard, int shards) {
  final slowestFirst = [...files]
    ..sort((a, b) {
      final by = _seconds(b).compareTo(_seconds(a));
      return by != 0 ? by : a.compareTo(b);
    });
  final load = List.filled(shards, 0);
  final mine = <String>[];
  for (final f in slowestFirst) {
    var least = 0;
    for (var i = 1; i < shards; i++) {
      if (load[i] < load[least]) least = i;
    }
    load[least] += _seconds(f);
    if (least == shard - 1) mine.add(f);
  }
  return mine..sort();
}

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
