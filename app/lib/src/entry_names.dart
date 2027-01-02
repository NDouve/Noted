// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What each kept entry is called while Noted runs ([RecoveryEntry.name]): the hash of its edits, or that
/// with a number where the files of two binders in one folder hold the same edits,
/// kept at the same time. A mark is looked up by it, so that of one binder's entry
/// never counts for another's. A file keeps its name while it holds those edits.
class EntryNames {
  // By the hash and the file's name. [binders]: those it names, and was given to.
  final Map<(String, String), ({String name, Set<String?> binders})> _files = {};

  // By the hash, the name of each binder's entries (null: those that name none).
  final Map<String, Map<String?, String>> _ofBinder = {};
  int _last = 0;

  /// The name of the entry in [file] that holds the edits [hash] and names [binder].
  String of(String hash, String file, String? binder) {
    final known = _files[(hash, file)];
    if (known != null && known.binders.contains(binder)) return known.name;
    final first = !_ofBinder.containsKey(hash);
    final name = (_ofBinder[hash] ??= {})[binder] ??= first ? hash : '$hash ${++_last}';
    _files[(hash, file)] = (name: name, binders: {binder});
    return name;
  }

  /// The entry in [file] is about to name [binder]: it is the same one.
  void given(String hash, String file, String binder) {
    final known = _files[(hash, file)];
    if (known == null) return;
    known.binders.add(binder);
    _ofBinder[hash]!
      ..removeWhere((_, name) => name == known.name)
      ..putIfAbsent(binder, () => known.name);
  }
}
