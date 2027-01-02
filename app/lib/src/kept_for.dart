// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart' show debugPrint;

import 'recovery_store.dart';

/// Which binder each kept entry's edits are of, when its folder may hold another
/// one: they never go into that.
///
/// An entry's file says it ([RecoveryEntry.binder]). For one that doesn't (kept by
/// an earlier build, or once its binder was out of the list), what is noted here
/// holds until Noted closes.
///
/// Every question about that is asked here ([idOf] and what is made of it), or a
/// place that compares in its own way takes one binder's edits for another's.
class KeptFor {
  KeptFor(this._binderAt);

  // The id of the binder that a folder is listed for, or was last.
  final String? Function(String folder) _binderAt;

  // By [RecoveryEntry.key]: entries that name no binder, and those given to another.
  final Map<String, String> _noted = {};

  // The titles of the binders taken out of the list, by binder id.
  final Map<String, String> _gone = {};

  /// The id of the binder [e] was kept for; null: not known.
  String? idOf(RecoveryEntry e) => _noted[e.key] ?? e.binder;

  /// Whether [e] is known to be of another binder than [id] (null: not known, so no).
  bool isNotOf(RecoveryEntry e, String? id) => {idOf(e), id}.nonNulls.length > 1;

  /// Whether [e] is of another binder than the one its folder is listed for, or was last.
  bool isAnothers(RecoveryEntry e) => isNotOf(e, _binderAt(e.folder));

  /// Whether [a] and [b] are of one binder; of two that aren't known, yes.
  bool isSame(RecoveryEntry a, RecoveryEntry b) => idOf(a) == idOf(b);

  /// Asked later: whether [e] is still of the binder it is of now.
  bool Function() stays(RecoveryEntry e) {
    final was = idOf(e);
    return () => idOf(e) == was;
  }

  /// The one noted here for the entry [key] ([RecoveryStore.notedBinder]).
  String? noted(String key) => _noted[key];

  /// The title binder [id] had when it was taken out of the list; null: not since the start.
  String? goneTitle(String id) => _gone[id];

  /// Binder [id], called [title], is taken out of the list, and [entries] are what
  /// is kept for its folder.
  void removed(String id, String title, Iterable<RecoveryEntry> entries) {
    _gone[id] = title;
    note(id, entries);
  }

  /// The [entries] kept for a folder so far are those of binder [id], unless they
  /// are another one's.
  void note(String id, Iterable<RecoveryEntry> entries) {
    for (final e in entries) {
      if (e.binder == null) _noted.putIfAbsent(e.key, () => id);
    }
  }

  /// The user gives binder [id] what of [entries] was kept for [old], the one in the
  /// folder before it. Those of them whose file still names [old].
  List<RecoveryEntry> give(Iterable<RecoveryEntry> entries, {required String? old, required String id}) {
    final named = <RecoveryEntry>[];
    for (final e in entries) {
      if (old == null || idOf(e) != old) continue;
      _noted[e.key] = id;
      if (e.binder != null) named.add(e);
    }
    return named;
  }

  /// Writes in the files of [entries] that they are of binder [id]. One that can't be
  /// written still names the binder before: after a restart it waits for that.
  Future<void> write(RecoveryStore? rec, List<RecoveryEntry> entries, String id) async {
    for (final e in entries) {
      try {
        final done = await rec!.transaction((tx) => tx.markBinder(e, id));
        if (done != LandedMarkOutcome.published) debugPrint('The kept entry of page ${e.pageId} was not given to its new binder: $done');
      } on Object catch (x) {
        debugPrint('Giving the kept entry of page ${e.pageId} to its new binder failed: $x');
      }
    }
  }
}
