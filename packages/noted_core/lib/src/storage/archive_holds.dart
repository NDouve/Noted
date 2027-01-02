// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import '../model/page.dart';
import '../steward/rollover.dart';
import 'dataless.dart' show isDataless;
import 'file_stamp.dart' show publicationIdentity;

/// A test seam: called with the path right after [archiveHoldsSync] read the
/// archive's bytes, before they are validated. Null in production.
void Function(String path)? archiveReadHookForTest;

/// A test seam: called with the path right after [archiveHoldsSync] validated
/// those bytes, before the identity is taken again. Null in production.
void Function(String path)? archiveValidatedHookForTest;

/// Whether the archive page file at [path] holds the rollover copy now
/// (`archiveHolds`, task 8): the file read directly with `readAsBytesSync`,
/// parsed and checked, outside the folder lock and any coordination. A lock, a
/// missing file or any error is false (it fails closed). Synchronous, so it can
/// run inside the publish's last check and the old bytes' retirement. The read
/// and the check of its bytes are bracketed by the file's identity
/// (verification R-1, VR-1): a file replaced meanwhile, or an identity in
/// doubt, is false. On a volume that gives no identity, both times, the bytes
/// decide. [allowedAbove]: as `archiveHolds` asks it, before the decode.
bool archiveHoldsSync(
  String path, {
  required String pageId,
  required String boxId,
  required String typeId,
  required List<Object?> blocks,
  required String rollover,
  required bool Function(PageMeta header) allowedAbove,
}) {
  try {
    final before = publicationIdentity(path);
    if (before == null) return false;
    final bytes = File(path).readAsBytesSync();
    archiveReadHookForTest?.call(path);
    final holds = archiveHoldsBytes(bytes, pageId: pageId, boxId: boxId, typeId: typeId, blocks: blocks, rollover: rollover, allowedAbove: allowedAbove);
    archiveValidatedHookForTest?.call(path);
    return holds && publicationIdentity(path) == before;
  } on Object {
    return false;
  }
}

/// [typeAllowedAbove] with each file read directly, as [archiveHoldsSync] reads
/// the archive's. A file that is online only counts as unreadable: reading it
/// here would wait for its download.
bool typeAllowedAboveSync(
  PageMeta page,
  String typeId, {
  required Iterable<String> Function(String id) filesOf,
  required String? binderFile,
}) => typeAllowedAbove(
  page,
  typeId,
  filesOf: filesOf,
  binderFile: binderFile,
  read: (path) => isDataless(path) ? throw FileSystemException('Not downloaded', path) : File(path).readAsBytesSync(),
);
