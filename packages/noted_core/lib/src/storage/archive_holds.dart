// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import '../steward/rollover.dart';

/// A test seam: called with the path right after [archiveHoldsSync] read the
/// archive's bytes, before the identity is taken again. Null in production.
void Function(String path)? archiveReadHookForTest;

/// Whether the archive page file at [path] holds the rollover copy now
/// (`archiveHolds`, task 8): the file read directly with `readAsBytesSync`,
/// parsed and checked, outside the folder lock and any coordination. A lock, a
/// missing file or any error is false (it fails closed). Synchronous, so it can
/// run inside the publish's last check and the old bytes' retirement.
bool archiveHoldsSync(
  String path, {
  required String pageId,
  required String boxId,
  required String typeId,
  required List<Object?> blocks,
  required String rollover,
}) {
  try {
    final bytes = File(path).readAsBytesSync();
    archiveReadHookForTest?.call(path);
    return archiveHoldsBytes(bytes, pageId: pageId, boxId: boxId, typeId: typeId, blocks: blocks, rollover: rollover);
  } on Object {
    return false;
  }
}
