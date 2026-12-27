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
/// seconds from a file's first line in the log to its last (from the CI run of
/// 2026-12-27; the hung_* files were one file of 913 s there, and share the
/// 1280 s it would take with the tests it got since; the box lanes' files are
/// from run 52075036292, hung_two_entries_move_test's from 52177230531). A rough figure is enough.
/// Two files run at once, so a shard takes about two thirds of its files' sum
/// (1073 s for 1620 in that run).
/// Add a file that has become slow; a renamed or removed one fails
/// .github/scripts/test/shard_tests_test.dart.
const Map<String, int> slowFiles = {
  'test/reload_equivalence_test.dart': 780,
  'test/hung_two_entries_move_test.dart': 630,
  'test/icloud_reload_equivalence_test.dart': 480,
  'test/hung_two_entries_ended_test.dart': 430,
  'test/insert_waiting_keyboard_test.dart': 410,
  'test/typed_leaves_noted_test.dart': 370,
  'test/hung_save_model_test.dart': 310,
  'test/newer_entry_lost_test.dart': 260,
  'test/slow_save_test.dart': 240,
  'test/steward_issue_publish_test.dart': 240,
  'test/unreadable_page_open_test.dart': 230,
  'test/working_copy_import_test.dart': 200,
  'test/ai_write_test.dart': 180,
  'test/hung_two_entries_typed_test.dart': 180,
  'test/sidebar_tree_test.dart': 180,
  'test/title_notice_test.dart': 160,
  'test/binder_writes_test.dart': 150,
  'test/page_tree_view_test.dart': 150,
  'test/search_ui_test.dart': 150,
  'test/binder_two_devices_test.dart': 140,
  'test/export_flow_test.dart': 130,
  'test/steward_ownership_recover_test.dart': 120,
  'test/context_panel_test.dart': 110,
  'test/getting_started_test.dart': 110,
  'test/import_images_test.dart': 110,
  'test/hung_two_entries_discard_test.dart': 100,
  'test/menu_focus_hold_test.dart': 100,
  'test/model_import_test.dart': 100,
  'test/settings_save_failed_test.dart': 100,
  'test/templates_test.dart': 100,
  'test/keyboard_box_test.dart': 90,
  'test/noted_link_open_test.dart': 90,
  'test/recovery_test.dart': 90,
  'test/sync_race_test.dart': 80,
  'test/tracker_proposals_test.dart': 80,
  'test/alias_lifecycle_test.dart': 70,
  'test/autosave_while_typing_test.dart': 70,
  'test/import_flow_test.dart': 70,
  'test/late_save_delete_test.dart': 70,
  'test/map_registration_test.dart': 70,
  'test/new_page_binder_test.dart': 70,
  'test/photos_drop_test.dart': 70,
  'test/plan_registration_test.dart': 70,
  'test/attachment_source_test.dart': 60,
  'test/binder_ui_test.dart': 60,
  'test/copied_binder_test.dart': 60,
  'test/inbox_view_test.dart': 60,
  'test/plan_image_app_test.dart': 60,
  'test/plan_pins_app_test.dart': 60,
  'test/steward_binder_review_test.dart': 60,
  'test/focus_view_bands_test.dart': 50,
  'test/inbox_tidy_app_test.dart': 50,
  'test/insert_later_keyboard_test.dart': 50,
  'test/model_registration_test.dart': 50,
  'test/publish_answer_sites_test.dart': 50,
  'test/steward_binder_settings_test.dart': 50,
  'test/title_focus_keys_test.dart': 50,
  'test/attachment_download_test.dart': 40,
  'test/binder_folder_rename_ui_test.dart': 40,
  'test/encrypted_slow_save_test.dart': 40,
  'test/inbox_app_test.dart': 40,
  'test/recovery_hung_folder_test.dart': 40,
  'test/tracker_join_test.dart': 40,
};

/// What any other file counts for: their mean.
const int otherFile = 7;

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
