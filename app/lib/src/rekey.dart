// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

import 'recovery_store.dart';

// A kept entry of page [id] that a move wrote again for the page's new folder:
// [old], and the key and the file of the new one.
class Rekey {
  Rekey(this.id, this.old, this.freshGen, this.preexisting, [this.file]);

  final String id;
  final RecoveryEntry old;
  final String freshGen;

  // The copy's file: an entry of another binder in the folder may have its key.
  // Null where the edits were merged into the folder's entry ([preexisting]).
  final String? file;

  // The new entry as it is now, or null when it is gone.
  RecoveryEntry? freshIn(RecoveryStore rec) => rec.indexEntries.where((x) => x.key == freshGen && (file == null || x.file.path == file)).firstOrNull;

  // The target already held an entry for the page: the new key was merged
  // into it, so it is never deleted as the page's own copy.
  final bool preexisting;
}

/// Where the exact copy of [e] for [toFolder] goes: [left], the very copy that a
/// move the app died in left there ([usable]), or a new one with [time]. Two
/// entries never get one key, as their marks are looked up by it: where one that isn't usable (another binder's) has that of the copy,
/// the copy's time is a little later than [e]'s.
({DateTime time, RecoveryEntry? left}) slotForCopy(RecoveryStore rec, RecoveryEntry e, String toFolder, bool Function(RecoveryEntry x) usable) {
  final text = writePage(e.page);
  for (var time = e.time; ; time = time.add(const Duration(microseconds: 1))) {
    final key = RecoveryEntry.keyOf(rec.generationFor(toFolder, time, e.baseText, text), e.ai);
    final same = rec.entriesFor(toFolder, e.pageId).where((x) => x.key == key);
    final left = same.where(usable).firstOrNull;
    if (left != null || same.isEmpty) return (time: time, left: left);
  }
}
