// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import '../steward/rollover.dart';
import 'file_stamp.dart' show noFileStampsForTest, rawFileInfo;

/// A test seam: called with the path right after [archiveHoldsSync] read the
/// archive's bytes, before the identity is taken again. Null in production.
void Function(String path)? archiveReadHookForTest;

// The archive's file identity (metadata only), as the publication's: null for
// a folder, a link, a placeholder or a file that can't be looked at.
Object? _archiveStamp(String path) {
  if (noFileStampsForTest) return null;
  final info = rawFileInfo(path);
  if (info == null || info.isDirectory || info.isLink || info.placeholder) return null;
  return info.stamp;
}

/// Whether the archive page file at [path] holds the rollover copy now
/// (`archiveHolds`, task 8): the file read directly with `readAsBytesSync`,
/// parsed and checked, outside the folder lock and any coordination. A lock, a
/// missing file or any error is false (it fails closed). Synchronous, so it can
/// run inside the publish's last check and the old bytes' retirement. The read
/// is bracketed by the file's identity (verification R-1): a file replaced
/// while it was read, or no identity, is false.
bool archiveHoldsSync(
  String path, {
  required String pageId,
  required String boxId,
  required String typeId,
  required List<Object?> blocks,
  required String rollover,
}) {
  try {
    final before = _archiveStamp(path);
    if (before == null) return false;
    final bytes = File(path).readAsBytesSync();
    archiveReadHookForTest?.call(path);
    if (_archiveStamp(path) != before) return false;
    return archiveHoldsBytes(bytes, pageId: pageId, boxId: boxId, typeId: typeId, blocks: blocks, rollover: rollover);
  } on Object {
    return false;
  }
}
