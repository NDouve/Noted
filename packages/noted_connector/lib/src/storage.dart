// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_mcp/noted_mcp.dart' show FolderSource, InboxRequest, InboxStore;

/// A binder the storage holds. [folderId] is what a grant keeps of it.
typedef FoundBinder = ({String binderId, String folderId, String name, bool allGuarded});

/// Where the binders are: a folder here, or a cloud account later.
abstract interface class ConnectorStorage implements FolderSource {
  /// The name of the kind, as setup keeps it.
  String get kind;

  /// Whether [inbox] can write.
  bool get canFile;

  /// Every binder that can be read now. One id can be there twice.
  Future<List<FoundBinder>> discover();

  /// The inboxes. The store asks [stillGranted] in the same uninterrupted step as
  /// it sends a write to the storage, and writes nothing when that says no.
  InboxStore inbox(bool Function(InboxRequest request) stillGranted);
}
