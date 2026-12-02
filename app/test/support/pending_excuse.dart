// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted/src/notebook.dart';

// The reload equivalence harness's rule for a live notebook that lacks a box a
// reload has (A1, design 2026-12-01-02-t3-a1-reconcile, section 8). It is not
// "every superset": a difference is excused only by a pending conflict copy
// that the live notebook lists and owns the content of, whose cause is still in
// force at the live capture.

/// A write to a page-folder file by a harness actor (the sync daemon, the
/// server, the test), never by the app: its path (normalised), the life it was
/// made in and the notebook's merge-attempt counter when it was made.
typedef OutsideWrite = ({String path, int life, int seq});

/// A fault the harness holds armed: the path it is armed on and the runtime type
/// of the exception it throws.
typedef ArmedFault = ({String path, String type});

/// The normalisation the harness uses for paths.
String normPath(String p) => p.replaceAll(r'\', '/').toLowerCase();

String _baseOf(String p) => normPath(p).split('/').last;

/// Null when the difference of page [pageId] (boxes only the reload has, as
/// `id@rev` -> text, [onlyInReload]) is excused; else why it is not.
///
/// An item excuses it only if all hold: its kind is transient, dataless or
/// versionsPending; its row is listed ([visibleRows], normalised paths); its
/// cause is in force (an armed fault on its copy or original of its exception's
/// type; a harness actor's write to its copy or original after its last failed
/// attempt began, in this [life]; or the original still not downloaded); and the
/// copy it owns, as it was at the live capture ([copySnapshots], by normalised
/// path, `id@rev` -> text), holds every box of the difference with the same text.
/// The write rule uses the notebook's own attempt counter, not a count of
/// retries: a live-only state that fails every retry has no writer to point at.
String? pendingExcuseFailure({
  required String pageId,
  required List<PendingReconcile> pending,
  required Set<String> visibleRows,
  required int life,
  required List<OutsideWrite> outsideWrites,
  required List<ArmedFault> armedFaults,
  required Set<String> stillEvicted,
  required Map<String, String> onlyInReload,
  required Map<String, Map<String, String>> copySnapshots,
}) {
  final why = <String>[];
  final covered = <String, String>{};
  for (final p in pending) {
    final name = _baseOf(p.ownedCopy);
    if (p.own || !(name.startsWith('$pageId-') || name.startsWith('$pageId.'))) {
      continue;
    }
    final copy = normPath(p.ownedCopy);
    final original = p.originalPath == null ? null : normPath(p.originalPath!);
    if (p.kind != PendingKind.transient &&
        p.kind != PendingKind.dataless &&
        p.kind != PendingKind.versionsPending) {
      why.add('${p.ownedCopy}: ${p.kind.name} does not excuse');
      continue;
    }
    if (!visibleRows.contains(copy)) {
      why.add('${p.ownedCopy}: no row is listed for it');
      continue;
    }
    final faulted = armedFaults.any(
      (f) => (f.path == copy || f.path == original) && f.type == p.lastError,
    );
    final written = outsideWrites.any(
      (w) =>
          w.life == life &&
          w.seq >= p.failedSeq &&
          (w.path == copy || w.path == original),
    );
    final evicted =
        p.kind == PendingKind.dataless &&
        original != null &&
        stillEvicted.contains(original);
    if (!faulted && !written && !evicted) {
      why.add(
        '${p.ownedCopy}: its cause is not in force (${p.kind.name}, ${p.lastError}, attempt ${p.attemptSeq}, retries ${p.retries}; no armed fault of that type, no outside write after the failure was recorded, not still evicted)',
      );
      continue;
    }
    covered.addAll(copySnapshots[copy] ?? const {});
  }
  final missing = [
    for (final e in onlyInReload.entries)
      if (covered[e.key] != e.value) e.key,
  ];
  if (missing.isEmpty && covered.isNotEmpty) return null;
  final parts = [
    ...why,
    if (missing.isNotEmpty)
      'not held by an excusing copy: ${missing.join(', ')}',
  ];
  return parts.isEmpty
      ? 'no pending item of the page owns anything'
      : parts.join('; ');
}
