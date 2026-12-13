// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Source test: a test that waits a fixed, short real time and then asserts is a
// flake waiting for a slow runner (run 2026-12-08-02: five such tests failed on
// CI). Wait on the condition instead: `realIoUntil` (test/support/real_io.dart),
// `until` (test/support/trouble_world.dart) or a bounded poll of your own.
//
// What it flags: `Future.delayed`, `Future<T>.delayed`, `sleep` or `realIoPause` with a
// `Duration(milliseconds: N)` (or `realIoPause(N)`), N <= 500, whose next three lines (or the same
// statement) hold an `expect` or `expectLater`. Not flagged: a `testWidgets`
// body that has no `runAsync` (its clock is fake, a delay there costs no real
// time), and anything after a `fakeAsync(` in the same test.
//
// Existing uses are grandfathered per file in [_baseline], as a count: the
// count is a ceiling (a new wait in a file fails) and an exact match (a file
// that got cleaner must lower its count, so the list only shrinks). A new file
// is not in the list: fix the wait, or add the file with its own reason.
// A wait that is meant (a negative check: "still not done after X") carries
// a comment `// no-fixed-wait: <reason>` on the line before it (or the same line).
//
// Known gaps (it is a line scanner, not an analyzer): a Duration held in a
// variable or constant, a Duration written over more than the wait's line and
// the next, a value scaled by `realIoScale` (`realIoPause` is read by its N
// only), a wait with no `expect` in the next three lines, and the count
// ratchet itself (a wait added in a file while another is removed passes).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The lines (1-based) of [source] that wait a fixed short real time before an
/// assertion. Public to the file so the tests below can plant examples.
List<int> findFixedWaits(String source) {
  final lines = source.split(RegExp(r'\r?\n'));
  final wait = RegExp(
    r'(Future(<[A-Za-z?]+>)?\.delayed|realIoPause|(^|[^A-Za-z0-9_.])sleep)\(',
  );
  final ms = RegExp(r'(?:milliseconds:\s*|realIoPause\(\s*)(\d+)\s*\)');
  final decl = RegExp(r'^\s*(test|testWidgets)\(');
  final found = <int>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.trimLeft().startsWith('//') || !wait.hasMatch(line)) continue;
    // A meant wait carries its reason in a comment on the line before or on the line.
    if (line.contains('no-fixed-wait:') ||
        (i > 0 && lines[i - 1].contains('no-fixed-wait:'))) {
      continue;
    }
    final span = '$line ${i + 1 < lines.length ? lines[i + 1] : ''}';
    final m = ms.firstMatch(span);
    if (m == null || int.parse(m.group(1)!) > 500) continue;
    final after = [
      for (var j = i + 1; j <= i + 3 && j < lines.length; j++) lines[j],
    ].join('\n');
    final assertion = RegExp(r'expect(Later)?\(');
    if (!assertion.hasMatch(after) && !assertion.hasMatch(line)) continue;
    // The test this line is in.
    var start = i;
    while (start > 0 && !decl.hasMatch(lines[start])) {
      start--;
    }
    final body = lines.sublist(start, i + 1).join('\n');
    final fakeClock =
        decl.firstMatch(lines[start])?.group(1) == 'testWidgets' &&
        !body.contains('runAsync');
    if (fakeClock || body.contains('fakeAsync(')) continue;
    found.add(i + 1);
  }
  return found;
}

/// Files that have fixed waits from before this test: their count today. Each
/// is "grandfathered: not yet converted to a poll on the condition"; convert
/// them file by file and lower the number.
// Reason for every entry: grandfathered, not yet converted to a poll on the condition.
const Map<String, int> _baseline = {
  'ai_access_note_test.dart': 1,
  'ai_link_server_test.dart': 9,
  'ai_mcp_log_service_test.dart': 3,
  'ai_merge_test.dart': 18,
  'ai_prune_revoked_test.dart': 3,
  'ai_running_lock_test.dart': 3,
  'ai_write_test.dart': 14,
  'attachments_test.dart': 2,
  'b10_hold_test.dart': 6,
  'binder_discovery_test.dart': 7,
  'binder_folder_gone_test.dart': 2,
  'binder_settings_hold_test.dart': 2,
  'binder_test.dart': 1,
  'binder_watch_test.dart': 1,
  'binder_writes_test.dart': 3,
  'binder_zip_share_test.dart': 2,
  'binder_zip_ui_test.dart': 1,
  'box_settings_in_document_test.dart': 1,
  'conflict_copy_test.dart': 4,
  'copy_page_then_original_test.dart': 7,
  'delete_set_aside_test.dart': 3,
  'disallowed_merge_test.dart': 1,
  'encrypted_conflict_gate_test.dart': 1,
  'encrypted_plaintext_test.dart': 1,
  'expiry_later_duplicate_test.dart': 3,
  'export_flow_test.dart': 1,
  'held_edits_test.dart': 1,
  'hold_publish_test.dart': 2,
  'icloud_probe_test.dart': 1,
  'icloud_versions_review_test.dart': 2,
  'icloud_versions_test.dart': 1,
  'icloud_watch_test.dart': 3,
  'import_flow_box_test.dart': 1,
  'import_flow_test.dart': 1,
  'import_images_test.dart': 1,
  'load_error_test.dart': 5,
  'move_rename_test.dart': 1,
  'move_review_leftovers_test.dart': 2,
  'notebook_merge_remote_test.dart': 2,
  'noted_link_host_notebook_test.dart': 1,
  'onedrive_end_to_end_test.dart': 2,
  'onedrive_sync_test.dart': 4,
  'onedrive_ui_test.dart': 1,
  'open_files_test.dart': 1,
  'open_mid_replace_kept_test.dart': 1,
  'open_mid_replace_test.dart': 4,
  'page_background_test.dart': 1,
  'paste_target_app_test.dart': 1,
  'put_back_notice_test.dart': 1,
  'r1_v5_test.dart': 5,
  'recovery_notice_test.dart': 1,
  'recovery_store_test.dart': 2,
  'recovery_test.dart': 1,
  'reload_equivalence_test.dart': 1,
  'rollover_app_test.dart': 1,
  'save_trouble_test.dart': 7,
  'search_index_test.dart': 1,
  'settings_panel_test.dart': 1,
  'shell_layout_test.dart': 3,
  'standalone_folders_test.dart': 1,
  'steward_binder_review_test.dart': 2,
  'steward_binder_settings_test.dart': 2,
  'steward_issue_publish_test.dart': 7,
  'steward_ownership_recover_test.dart': 5,
  'steward_reads_during_save_test.dart': 3,
  'steward_writer_codes_test.dart': 1,
  'support/shell_world.dart': 1,
  'sync_race_test.dart': 22,
  'templates_test.dart': 4,
  'webdav_app_test.dart': 2,
  'webdav_end_to_end_test.dart': 3,
  'webdav_section_test.dart': 1,
  'webdav_sync_test.dart': 1,
  'webdav_wiring_test.dart': 1,
};

Directory _testDir() {
  var d = Directory.current;
  for (var i = 0; i < 4; i++) {
    final t = Directory('${d.path}${Platform.pathSeparator}test');
    if (File(
      '${t.path}${Platform.pathSeparator}no_fixed_waits_source_test.dart',
    ).existsSync()) {
      return t;
    }
    final inApp = Directory(
      '${d.path}${Platform.pathSeparator}app${Platform.pathSeparator}test',
    );
    if (inApp.existsSync()) return inApp;
    d = d.parent;
  }
  throw StateError(
    'the app/test folder was not found from ${Directory.current.path}',
  );
}

void main() {
  test('no new fixed short real-time waits before an assertion (baseline per file)', () {
    final root = _testDir();
    final counts = <String, int>{};
    final where = <String, List<int>>{};
    for (final f in root.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final rel = f.path.substring(root.path.length + 1).replaceAll(r'\', '/');
      if (rel == 'no_fixed_waits_source_test.dart') continue;
      final hits = findFixedWaits(f.readAsStringSync());
      final live = hits;
      if (live.isNotEmpty) {
        counts[rel] = live.length;
        where[rel] = live;
      }
    }
    final problems = <String>[];
    for (final e in counts.entries) {
      final allowed = _baseline[e.key] ?? 0;
      if (e.value > allowed) {
        problems.add(
          '${e.key}: ${e.value} fixed wait(s) before an assertion, ${allowed == 0 ? 'none allowed' : '$allowed allowed'} '
          '(lines ${where[e.key]!.join(', ')}). Wait on the condition (realIoUntil / until) instead.',
        );
      } else if (e.value < allowed) {
        problems.add(
          '${e.key}: ${e.value} left, the baseline says $allowed: lower it in _baseline.',
        );
      }
    }
    for (final k in _baseline.keys) {
      if (!counts.containsKey(k)) {
        problems.add('$k: none left, remove it from _baseline.');
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  group('the scanner', () {
    test('flags a short fixed wait followed by an expect', () {
      const planted = '''
test('x', () async {
  await Future<void>.delayed(const Duration(milliseconds: 200));
  expect(1, 1);
});
''';
      expect(findFixedWaits(planted), [2]);
    });

    test('flags sleep and a duration on the next line', () {
      const planted = '''
test('x', () {
  sleep(const Duration(milliseconds: 50));
  expect(1, 1);
  await Future.delayed(
    const Duration(milliseconds: 100));
  expect(2, 2);
});
''';
      expect(findFixedWaits(planted), [2, 4]);
    });

    test('lets a long wait, a wait with no assertion, a fake clock and a fakeAsync through', () {
      const fine = '''
test('long', () async {
  await Future<void>.delayed(const Duration(seconds: 2));
  await Future<void>.delayed(const Duration(milliseconds: 900));
  expect(1, 1);
});
test('no assert', () async {
  await Future<void>.delayed(const Duration(milliseconds: 50));
  await other();
  await other();
  await other();
  await other();
});
testWidgets('fake', (tester) async {
  await Future<void>.delayed(const Duration(milliseconds: 50));
  expect(1, 1);
});
test('fa', () {
  fakeAsync((a) {
    sleep(const Duration(milliseconds: 50));
    expect(1, 1);
  });
});
''';
      expect(findFixedWaits(fine), isEmpty);
    });

    test('flags realIoPause, and lets a no-fixed-wait comment through', () {
      const planted = '''
test('x', () async {
  await realIoPause(100);
  expect(1, 1);
  // no-fixed-wait: a negative check
  await realIoPause(100);
  expect(2, 2);
});
''';
      expect(findFixedWaits(planted), [2]);
    });

    test('flags a wait in a testWidgets that runs real time', () {
      const planted = '''
testWidgets('real', (tester) async {
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(1, 1);
  });
});
''';
      expect(findFixedWaits(planted), [3]);
    });
  });
}
