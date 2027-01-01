// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core_read.dart' show AiAccess, Binder, binderFileName, isBinderFolderFile;
import 'package:noted_mcp/noted_mcp.dart';

import 'storage.dart';

/// A folder of the storage at one moment, with its files that count
/// ([isBinderFolderFile]).
final class HeldFolder {
  HeldFolder(this.key, this.files, {String? label})
    : label = label ?? key,
      binder = files == null ? null : NotedLibrary.binderOf(files[binderFileName]);

  /// What tells it from the storage's other folders: the last part of its id.
  final String key;

  /// Its name for a person.
  final String label;

  /// The files' bytes by name, null for one that can't be read now; all null for
  /// a folder that can't be listed.
  final Map<String, List<int>?>? files;

  /// Null when the binder file can't be read. Then the folder serves nothing, and
  /// its pages still count as copies.
  final Binder? binder;

  /// Its folder id, when its binder can be read.
  String get id => '${binder!.id}/$key';
}


/// The binders in [folders], which are all the storage holds. [labels] has the names of
/// others, by key, and [removedLabels] those of [FoundBinders.removedLabels].
FoundBinders foundBinders(
  List<HeldFolder> folders, {
  required bool settled,
  String? note,
  bool areChosen = false,
  bool areNames = false,
  Map<String, String> labels = const {},
  Map<String, String> removedLabels = const {},
}) {
  final out = <FoundBinder>[];
  for (final f in folders) {
    final binder = f.binder;
    if (binder == null) continue;
    final library = NotedLibrary.fromFolders([BinderFolder(binder.id, f.id, FolderState.listed, f.files ?? const {})]);
    out.add((
      binderId: binder.id,
      folderId: f.id,
      folder: f.label,
      name: library.binders.single.name,
      allGuarded: library.pages.isNotEmpty && library.pages.every((p) => p.locked || p.access == AiAccess.guarded),
    ));
  }
  out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return FoundBinders(
    out,
    unreadable: _unreadable(folders),
    settled: settled,
    note: note,
    areChosen: areChosen,
    areNames: areNames,
    labels: {...labels, for (final f in folders) f.key: f.label},
    removedLabels: removedLabels,
  );
}

/// What a connection with [grants] is answered from: a folder for each grant, and
/// every other one of [folders] only for the pages it holds copies of.
List<BinderFolder> servedFolders(List<Grant> grants, List<HeldFolder> folders) {
  final ids = [
    for (final f in folders)
      if (f.binder != null) f.id,
  ];
  final unreadable = _unreadable(folders);
  final used = <HeldFolder>{};
  final out = <BinderFolder>[];
  for (final g in grants) {
    final (:folderId, :holding) = folderFor(g.binderId, g.folderId, ids, unreadable);
    if (folderId == null && holding.length > 1) {
      out.add(BinderFolder(g.binderId, g.folderId, FolderState.failed, const {}));
      continue;
    }
    // With no folder that can be read, the granted one: it serves nothing without
    // its binder file, and its pages count as copies.
    final key = folderNameOf(folderId ?? g.folderId);
    final found = folders.where((f) => f.key == key && (folderId != null || f.binder == null)).firstOrNull;
    if (found == null || !used.add(found)) {
      out.add(BinderFolder(g.binderId, g.folderId, FolderState.absent, const {}));
      continue;
    }
    final state = found.files == null ? FolderState.failed : FolderState.listed;
    out.add(BinderFolder(g.binderId, g.folderId, state, found.files ?? const {}, isElsewhere: key != folderNameOf(g.folderId)));
  }
  for (final f in folders) {
    if (used.contains(f)) continue;
    final state = f.files == null ? FolderState.failed : FolderState.listed;
    out.add(BinderFolder(f.binder?.id ?? '?', '/${f.key}', state, f.files ?? const {}, granted: false));
  }
  return out;
}

Set<String> _unreadable(List<HeldFolder> folders) => {
  for (final f in folders)
    if (f.binder == null) f.key,
};
