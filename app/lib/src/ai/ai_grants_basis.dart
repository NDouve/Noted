// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:noted_core/noted_core.dart';

// What a change made on the strength of this computer's grants rests on: the
// grants at one revision, and the folder that was chosen (verification R-14,
// R-15).

/// Whether the grants file of the store in [dir] still has [revision]. One that
/// can't be read has none. A change that names no revision rests on no grant.
bool grantsStandAt(Directory? dir, String? revision) =>
    revision == null || (dir != null && LocalGrantStore(dir).read().grants?.revision == revision);

/// Whether the folder at [path] may take a change made for the folder with
/// [identity] (null: made for none). A folder that isn't there may: nothing can
/// be published into it, and a write kept for it is asked again at replay. One
/// that is there and can't be told is not the one.
bool folderStandsFor(String? path, String? identity) =>
    identity == null ||
    (path != null &&
        path.isNotEmpty &&
        (isFolderOfIdentity(path, identity) || FileSystemEntity.typeSync(path) == FileSystemEntityType.notFound));

// The requests refused because a folder was another one than was chosen.
final Expando<bool> _elsewhere = Expando('grantsFolderRefused');

/// Whether every one of [folders], where the change of [request] goes, is the
/// folder its grant was chosen for. Synchronous, to stand right before a change.
bool grantsFolderStands(AiLinkRequest? request, Iterable<String?> folders) {
  final identity = request?.grantsFolder;
  if (identity == null || folders.every((f) => folderStandsFor(f, identity))) return true;
  _elsewhere[request!] = true;
  return false;
}

/// Whether [grantsFolderStands] refused [request]: it is not tried again, and
/// its answer says why.
bool grantsFolderRefused(AiLinkRequest request) => _elsewhere[request] ?? false;
