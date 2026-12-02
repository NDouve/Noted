// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The reload equivalence harness's rule for a live page that lacks a box a
// reload has (A1, design 2026-12-01-02-t3-a1-reconcile, section 8), tested as
// the function the harness calls (`pendingExcuseFailure`): it is not "every
// superset".
//
// The two mutation rows of the design, run by hand against the app (the harness
// is the reload suite; a mutation of lib/ is not a test). Results at the commit
// that added them, with the full iCloud reload suite (156 tests, all green
// without a mutation):
//  1. `_recheckTransientCopies` never selects a copy by the folder check (a
//     transient copy is not retried): the suite fails seed 40 ("not excused: ...
//     its cause is not in force (transient, _PassingFailure, attempt 3, retries
//     1; no armed fault ..., no outside write after the attempt began ...)"), and
//     a1_reconcile_test fails 13 of its tests, the R-1 test among them.
//  2. Every retry of a pending copy throws `_PassingFailure` with no outside
//     writer: the suite fails 6 seeds (1, 16, 20, 23 and two more) with the same
//     message: a live-only failing retry is not excused.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';

import 'support/pending_excuse.dart';

void main() {
  const copy = '/w/Drive/p1-icloud-ab.canvas';
  const original = '/w/Drive/p1.canvas';
  const sep = '/';

  PendingReconcile item({
    PendingKind kind = PendingKind.transient,
    String lastError = '_PassingFailure',
    int failedSeq = 5,
    bool own = false,
    String path = copy,
  }) => PendingReconcile(
    kind: kind,
    cause: kind == PendingKind.permanent
        ? PendingCause.dropsData
        : PendingCause.none,
    reason: 'Could not be merged into its page',
    ownedCopy: path,
    triggers: const {RetryOn.originalChanged, RetryOn.folderCheck},
    originalPath: original,
    lastError: lastError,
    failedSeq: failedSeq,
    own: own,
  );

  const x = 'b1@1';
  String? run({
    List<PendingReconcile>? pending,
    Set<String>? rows,
    List<OutsideWrite> writes = const [],
    List<ArmedFault> faults = const [],
    Set<String> evicted = const {},
    Map<String, String> onlyInReload = const {x: 'text of x'},
    Map<String, Map<String, String>>? snapshots,
    int life = 2,
  }) => pendingExcuseFailure(
    pageId: 'p1',
    pending: pending ?? [item()],
    visibleRows: rows ?? {normPath(copy)},
    life: life,
    outsideWrites: writes,
    armedFaults: faults,
    stillEvicted: evicted,
    onlyInReload: onlyInReload,
    copySnapshots:
        snapshots ??
        {
          normPath(copy): {x: 'text of x'},
        },
  );

  final writeAfter = <OutsideWrite>[
    (path: normPath(original), life: 2, seq: 5),
  ];

  test('a transient copy with a harness writer after the failure was recorded excuses the difference', () {
    expect(run(writes: writeAfter), isNull);
    expect(run(writes: [(path: normPath(copy), life: 2, seq: 9)]), isNull);
  });

  test('a failing retry with no outside writer is not excused (a live-only stale state)', () {
    expect(run(), contains('its cause is not in force'));
  });

  test('a write before the failure was recorded (the attempt itself, such as a replacement before the read-back), in another life, or to another file does not count', () {
    expect(
      run(writes: [(path: normPath(original), life: 2, seq: 4)]),
      isNotNull,
    );
    expect(
      run(writes: [(path: normPath(original), life: 1, seq: 9)]),
      isNotNull,
    );
    expect(
      run(writes: [(path: normPath('/w/Drive/p2.canvas'), life: 2, seq: 9)]),
      isNotNull,
    );
  });

  test('an armed fault excuses only on that item\'s path and of its exception type', () {
    expect(
      run(faults: [(path: normPath(original), type: '_PassingFailure')]),
      isNull,
    );
    expect(
      run(faults: [(path: normPath(original), type: 'StorageBusy')]),
      isNotNull,
      reason: 'another type',
    );
    expect(
      run(
        faults: [
          (path: normPath('/w/Drive/p2.canvas'), type: '_PassingFailure'),
        ],
      ),
      isNotNull,
      reason: 'another path',
    );
  });

  test(
    'a dataless item is excused only while its original is still evicted',
    () {
      final d = [item(kind: PendingKind.dataless, lastError: 'StorageBusy')];
      expect(run(pending: d, evicted: {normPath(original)}), isNull);
      expect(run(pending: d), isNotNull);
    },
  );

  test('a versionsPending item needs its own cause in force too', () {
    final v = [
      item(kind: PendingKind.versionsPending, lastError: 'StorageBusy'),
    ];
    expect(run(pending: v), isNotNull);
    expect(run(pending: v, writes: writeAfter), isNull);
  });

  test('a permanent, stillDownloading or duplicate item, an own-file item and an unlisted row do not excuse', () {
    for (final k in [
      PendingKind.permanent,
      PendingKind.stillDownloading,
      PendingKind.duplicate,
    ]) {
      expect(
        run(
          pending: [item(kind: k)],
          writes: writeAfter,
        ),
        isNotNull,
        reason: k.name,
      );
    }
    expect(run(pending: [item(own: true)], writes: writeAfter), isNotNull);
    expect(
      run(rows: {}, writes: writeAfter),
      isNotNull,
      reason: 'no visible row',
    );
    expect(
      run(pending: const [], writes: writeAfter),
      isNotNull,
      reason: 'no pending item at all',
    );
  });

  test('the owned copy must hold the box with the same text', () {
    expect(
      run(
        writes: writeAfter,
        snapshots: {
          normPath(copy): {x: 'other text'},
        },
      ),
      contains('not held'),
    );
    expect(
      run(writes: writeAfter, snapshots: {normPath(copy): {}}),
      contains('not held'),
    );
    expect(run(writes: writeAfter, snapshots: {}), contains('not held'));
    expect(
      run(writes: writeAfter, onlyInReload: {x: 'text of x', 'b2@1': 't'}),
      contains('b2@1'),
    );
  });

  test('another page\'s item excuses nothing', () {
    expect(
      run(
        pending: [item(path: '/w/Drive/p9-icloud-ab.canvas')],
        writes: writeAfter,
        rows: {normPath('/w/Drive/p9-icloud-ab.canvas')},
      ),
      isNotNull,
    );
  });

  // The harness's settle runs a folder check after the versions resolve in a round
  // (`versionAskIdle`, then `checkFolders`, ends in a flush), so a copy refused for
  // versionsPending is retried before the live capture.
  test('the reload harness settle checks the folders after the version asks are idle', () {
    final text = File('test/icloud_reload_equivalence_test.dart')
        .readAsStringSync();
    final settle = text.substring(
      text.indexOf('Future<void> settle() async {'),
    );
    final idle = settle.indexOf('await f.versionAskIdle;');
    final check = settle.indexOf('await nb.checkFolders();');
    final flush = settle.indexOf('await nb.flush();');
    expect(idle, greaterThan(0));
    expect(check, greaterThan(idle));
    expect(flush, greaterThan(check));
    expect(sep, '/');
  });
}
