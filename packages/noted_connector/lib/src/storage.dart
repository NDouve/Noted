// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_mcp/noted_mcp.dart' show FolderSource, InboxRequest, InboxStore;

/// A binder the storage holds. [folderId] is what a grant keeps of it, [folder] the
/// name of its folder for a person.
typedef FoundBinder = ({String binderId, String folderId, String folder, String name, bool allGuarded});

/// The binder folders the storage holds at one time.
final class FoundBinders {
  const FoundBinders(this.all, {this.unreadable = const {}, this.settled = true, this.note});

  /// Those whose binder file can be read. One id can be there twice.
  final List<FoundBinder> all;

  /// The folders that hold pages but no binder file that can be read now: the last
  /// part of their ids.
  final Set<String> unreadable;

  /// Whether they held still while they were read. Nothing is allowed from what
  /// didn't: a copy may have been missed.
  final bool settled;

  /// What the owner should know of how they were read, when there is something.
  final String? note;

  /// Why nothing can be chosen while they aren't [settled].
  String get unsettledText => note ?? 'The binder folders are changing just now. Try again in a moment.';

  static const FoundBinders none = FoundBinders([]);

  /// The binder [id], in the one folder it is read from.
  BinderPlace placeOf(String id, String? grantedId) {
    final (:folderId, :holding) = folderFor(id, grantedId, [for (final b in all) b.folderId], unreadable);
    return BinderPlace(all.where((b) => b.folderId == folderId).firstOrNull, [
      for (final b in all)
        if (holding.contains(b.folderId)) b,
    ]);
  }
}

/// Where a binder is: [at], or null when no folder is read for it.
final class BinderPlace {
  const BinderPlace(this.at, this.holding);

  final FoundBinder? at;

  /// Every folder that holds the binder.
  final List<FoundBinder> holding;

  /// Whether several folders hold it and none was chosen, so none is read.
  bool get isAmbiguous => at == null && holding.length > 1;
}

/// The one folder the binder [id] is read from, of [folderIds]: the rule of a
/// read, of consent and of setup. A folder id is `<binder id>/<the folder's name>`,
/// or in a cloud account what stands for the folder there.
///
/// The folder that was granted ([grantedId]) while it holds the binder, or else the
/// only one that does. None while the granted folder is there with a binder file
/// that can't be read ([unreadable] has it): another folder may be a copy.
({String? folderId, List<String> holding}) folderFor(
  String id,
  String? grantedId,
  Iterable<String> folderIds,
  Set<String> unreadable,
) {
  final holding = [
    for (final f in folderIds)
      if (f.substring(0, f.lastIndexOf('/')) == id) f,
  ];
  final granted = grantedId == null ? null : '$id/${folderNameOf(grantedId)}';
  if (holding.contains(granted)) return (folderId: granted, holding: holding);
  if (granted != null && unreadable.contains(folderNameOf(granted))) return (folderId: null, holding: const []);
  return (folderId: holding.length == 1 ? holding.single : null, holding: holding);
}

String folderNameOf(String folderId) => folderId.substring(folderId.lastIndexOf('/') + 1);

/// Where the binders are: a folder here, or a cloud account later.
abstract interface class ConnectorStorage implements FolderSource {
  /// The name of the kind, as setup keeps it.
  String get kind;

  /// Whether [inbox] can write.
  bool get canFile;

  /// The binders that are there now.
  Future<FoundBinders> discover();

  /// The inboxes. The store asks [stillGranted] in the same uninterrupted step as
  /// it sends a write to the storage, and writes nothing when that says no.
  InboxStore inbox(bool Function(InboxRequest request) stillGranted);

  /// Ends what the storage does by itself. When it completes nothing of it runs any
  /// more, and it has let go of the data folder.
  Future<void> close();
}
