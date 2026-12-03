// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A1 (design 2026-12-01-02-t3-a1-reconcile, test 8): what a conflict copy that
// is not merged waits for is read from its typed state (`PendingReconcile`),
// never from the words of a row's reason. A new comparison of a `.reason` text
// in app/lib fails here until it is looked at and added to the allowlist.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  // Each entry: a file, a piece of the line, and how many lines have it. All are
  // the display or dedupe of a row, a different kind of row (a duplicate page id,
  // a binder's section), or the reason of an exception (an enum), not a copy's wait.
  const allowed = <(String, String, int)>[
    (
      'notebook.dart',
      "u.reason.startsWith('duplicate page id')",
      2,
    ), // a duplicate row, not a copy's
    ('notebook.dart', "u.reason == 'duplicate page id \$id'", 1),
    ('notebook.dart', "u.reason != 'duplicate page id \$id'", 1),
    // A plain duplicate row of the page whose original was just registered: only
    // such a row, or one already typed duplicate, is retyped as waiting for it.
    ('notebook.dart', 'u.reason != plain', 1),
    ('notebook.dart', 'section.reason != unreadable', 2), // a binder section
    (
      'notebook.dart',
      'u.reason == reason',
      4,
    ), // a row already listed for the same text; `_duplicateListed`'s three checks for a `duplicate page id` row (B10)
    // The store's own report of a copy of a page that is not downloaded, and of a
    // file still downloading: typed once, where the scan's rows are taken in.
    ('notebook.dart', 'u.reason == PageStore.copyOfDatalessReason', 1),
    ('notebook.dart', 'u.reason == stillDownloading', 1),
    (
      'notebook.dart',
      "(b.reason ?? '').contains('still downloading')",
      1,
    ), // a binder's own reason, not a copy's
    ('save_trouble.dart', 'other.reason == reason', 1),
    ('search_scope.dart', 'other.reason == reason', 1),
    ('zip_check.dart', "e.reason.contains('parts')", 1),
  ];

  test('no new comparison of a row\'s or an error\'s reason text in app/lib', () {
    final found = <String, int>{};
    final pattern = RegExp(
      r"[.]reason[ ]*(==|!=)|[.]reason[.](startsWith|contains)[(]|[.]reason [?][?] ''[)][.]contains[(]",
    );
    for (final e in Directory('lib').listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final name = e.uri.pathSegments.last;
      for (final line in e.readAsLinesSync()) {
        if (!pattern.hasMatch(line) || line.contains('StorageBusyReason')) {
          continue;
        }
        final t = line.trim();
        if (t.startsWith('//') || t.startsWith('///')) continue;
        found['$name: $t'] = (found['$name: $t'] ?? 0) + 1;
      }
    }
    final unexplained = <String>[];
    final counted = <(String, String, int), int>{};
    for (final entry in found.entries) {
      final colon = entry.key.indexOf(': ');
      final file = entry.key.substring(0, colon);
      final text = entry.key.substring(colon + 2);
      final match = allowed.where((a) => a.$1 == file && text.contains(a.$2));
      if (match.isEmpty) {
        unexplained.add('${entry.key} (x${entry.value})');
      } else {
        counted[match.first] = (counted[match.first] ?? 0) + entry.value;
      }
    }
    expect(
      unexplained,
      isEmpty,
      reason: 'a row\'s reason text is compared: use the typed PendingReconcile, or add the line to the allowlist with why',
    );
    for (final a in allowed) {
      expect(
        counted[a] ?? 0,
        a.$3,
        reason:
            'the allowlist entry $a is declared for ${a.$3} line(s) and matches ${counted[a] ?? 0}: a new comparison of the same shape needs a look, or the count is stale',
      );
    }
  });
}
