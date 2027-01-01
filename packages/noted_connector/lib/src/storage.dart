// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:noted_mcp/noted_mcp.dart' show FolderSource, InboxRequest, InboxStore;

/// A binder the storage holds. [folderId] is what a grant keeps of it, [folder] the
/// name of its folder for a person.
typedef FoundBinder = ({String binderId, String folderId, String folder, String name, bool allGuarded});

/// The binder folders the storage holds at one time.
final class FoundBinders {
  const FoundBinders(this.all, {this.unreadable = const {}, this.settled = true, this.note, this.areChosen = false, this.areNames = false, this.labels = const {}, this.removedLabels = const {}});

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

  /// Whether the owner chose the folders one by one, where otherwise every folder in
  /// one place counts.
  final bool areChosen;

  /// Whether the last part of a folder's id is its name, so that another folder with that
  /// name counts as the same one.
  final bool areNames;

  /// The names of all folders for a person, by the last part of their ids: those
  /// without a binder that can be read too, and with [areChosen] every chosen one.
  final Map<String, String> labels;

  /// The last names of folders that aren't chosen any more, likewise.
  final Map<String, String> removedLabels;

  /// The name of the folder [folderId] for a person, the last one that is known. Never
  /// the last part of its id where that is no name.
  String labelOf(String folderId) {
    final key = folderNameOf(folderId);
    return labels[key] ?? removedLabels[key] ?? (areNames ? key : 'a folder whose name isn\'t known');
  }

  /// Whether the folder [folderId] was chosen once and isn't any more.
  bool isRemoved(String folderId) => areChosen && !labels.containsKey(folderNameOf(folderId));

  /// Why nothing can be chosen while they aren't [settled].
  String get unsettledText => note ?? 'The binder folders are changing just now. Try again in a moment.';

  static const FoundBinders none = FoundBinders([]);

  /// The binder [id], in the one folder it is read from.
  BinderPlace placeOf(String id, String? grantedId) {
    final (:folderId, :holding) = folderFor(id, grantedId, [for (final b in all) b.folderId], unreadable);
    return BinderPlace(all.where((b) => b.folderId == folderId).firstOrNull, [
      for (final b in all)
        if (holding.contains(b.folderId)) b,
    ], areChosen: areChosen);
  }
}

/// Where a binder is: [at], or null when no folder is read for it.
final class BinderPlace {
  const BinderPlace(this.at, this.holding, {this.areChosen = false});

  final FoundBinder? at;

  /// Every folder that holds the binder.
  final List<FoundBinder> holding;

  /// As [FoundBinders.areChosen].
  final bool areChosen;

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

/// A OneDrive account: a hash that tells it from others, its drive, and whether it
/// is a personal one.
typedef OneDriveAccount = ({String account, String drive, bool isPersonal});

/// What the owner chose of OneDrive.
final class OneDriveChoice {
  const OneDriveChoice(this.account, {this.isSignedIn = true, this.folders = const {}, this.removed = const {}});

  final OneDriveAccount account;

  /// False from the owner's sign-out on. The folders stay chosen, for the same
  /// account.
  final bool isSignedIn;

  /// The binder folders: each one's last known name, by its item id.
  final Map<String, String> folders;

  /// The last names of folders that aren't chosen any more, by what stands for them in
  /// a grant, as long as something is allowed in them.
  final Map<String, String> removed;

  OneDriveChoice copyWith({bool? isSignedIn, Map<String, String>? folders, Map<String, String>? removed}) => OneDriveChoice(
    account,
    isSignedIn: isSignedIn ?? this.isSignedIn,
    folders: folders ?? this.folders,
    removed: removed ?? this.removed,
  );
}

/// The choice as the storage sees it, and nothing else of the store.
abstract interface class OneDriveChoices {
  OneDriveChoice? get now;

  /// Records that the server signed in to [account].
  void signedIn(OneDriveAccount account);

  /// Records that the chosen folder [item] is called [name] now. Nothing under way ends
  /// for it.
  void renamed(String item, String name);
}

/// Where the binders are: a folder here, or the owner's OneDrive.
abstract interface class ConnectorStorage implements FolderSource {
  /// The name of the kind, as setup keeps it.
  String get kind;

  /// Why [inbox] writes nothing, for the owner, or null when it can write.
  String? get whyNoFiling;

  /// Whether [inbox] can write.
  bool get canFile;

  /// How often the storage began to refuse a folder. An answer made before that isn't
  /// given out, and a filing under way is withdrawn.
  int get refusals;

  /// The binders that are there now, for a page of the owner's: names that are new are
  /// kept for when their folders are gone.
  Future<FoundBinders> discover();

  /// The inboxes. The store asks [stillGranted] in the same uninterrupted step as
  /// it sends a write to the storage, and writes nothing when that says no.
  InboxStore inbox(bool Function(InboxRequest request) stillGranted);

  /// Ends what the storage does by itself. When it completes nothing of it runs any
  /// more, and it has let go of the data folder.
  Future<void> close();
}

/// What `--change-requests` switched on: requests for binder folders in
/// [binderRoot], on this computer's own disk.
final class ChangeSwitch {
  const ChangeSwitch({required this.binderRoot, this.notedData});

  /// The folder the binder folders are in.
  final String binderRoot;

  /// The data folder of the Noted on this computer, whose lock tells whether it
  /// runs. Null: the owner said that no Noted runs on this computer.
  final Directory? notedData;

  /// The path of the binder folder [folderId].
  String pathOf(String folderId) => '$binderRoot${Platform.pathSeparator}${folderNameOf(folderId)}';
}
