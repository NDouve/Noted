// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
// Web spike stub of folder_walk_native.dart.

import 'dart:io' show FileSystemEntity;

bool? debugAppleMode;
List<FileSystemEntity> Function(String dir)? debugListDir;
bool appleMode() => false;

final class FolderWalk {
  FolderWalk(this.files, this.notDownloaded, this.stubs, {this.unreadable = const []});
  final List<String> files;
  final List<String> notDownloaded;
  final List<String> stubs;
  final List<String> unreadable;
  bool get hasNotDownloaded => notDownloaded.isNotEmpty;
}

/// A browser has no folder to walk: the real one would list OPFS.
FolderWalk folderWalk(String dir) => FolderWalk(const [], const [], const []);
