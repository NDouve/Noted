// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'attachment_ref.dart';

/// Stores [file] through [store] the way the page's setting says and
/// returns the ref to keep in the box.
Future<AttachmentRef> storeIncoming(
  IncomingFile file,
  AttachmentStore store,
) async {
  final s = await store.put(file.bytes, extension: file.extension);
  final ref = AttachmentRef(
    name: file.name,
    size: file.bytes.length,
    hash: s.hash,
  );
  final embedded = s.embedded;
  return embedded != null ? ref.embedded(embedded) : ref.inFolder(s.fileName);
}

/// What reading an attachment found: its [bytes] when [state] is
/// [AttachmentState.ok].
typedef AttachmentRead = ({AttachmentState state, Uint8List? bytes});

final RegExp _hashFileName = RegExp(r'^([0-9a-f]{64})(\.[a-z0-9]+)?$');

/// Whether [hash] is a SHA-256 in lowercase hex: the only form that may be
/// used in a file name or cache path.
bool isContentHash(String hash) => RegExp(r'^[0-9a-f]{64}$').hasMatch(hash);

/// Whether [ref]'s folder file is named by another hash than the box
/// records: the file is then not the one the box means, whatever it holds.
bool namedByOtherHash(AttachmentRef ref) {
  final m = _hashFileName.firstMatch(ref.file ?? '');
  return m != null && m.group(1) != ref.hash;
}

/// Reads [ref]'s bytes and checks them against the hash stored in the box
/// (once; callers load a file, never per frame). Embedded bytes were checked
/// when the ref was read. A folder file shorter than the box's recorded size,
/// or one still changing, is [AttachmentState.syncing]; one at its full size
/// with another hash is [AttachmentState.damaged] and the user is told, with
/// the file's name from the box. A [VerifyingAttachmentStore] does the check
/// and keeps the damaged file aside; for any other store it is done here and
/// the file stays where it is. A file whose name carries another hash than
/// the box's is never read as this attachment.
Future<AttachmentRead> readAttachment(AttachmentRef ref, AttachmentStore? store) async {
  const syncing = (state: AttachmentState.syncing, bytes: null);
  const damaged = (state: AttachmentState.damaged, bytes: null);
  final embedded = ref.bytes;
  if (embedded != null) return (state: AttachmentState.ok, bytes: embedded);
  if (ref.isDamaged) {
    store?.notify(_embeddedDamagedNotice(ref));
    return damaged;
  }
  final file = ref.file;
  if (file == null || store == null) return syncing;
  // Not a name this app writes: a missing file, never looked for.
  if (!isAttachmentFileName(file)) return syncing;
  if (namedByOtherHash(ref)) {
    store.notify(_otherFileNotice(ref));
    return damaged;
  }
  if (store is VerifyingAttachmentStore) {
    final v = await store.readVerified(file, size: ref.size);
    if (v.state == AttachmentState.damaged || _keptAside(v)) store.notify(_folderDamagedNotice(ref, v));
    return (state: v.state, bytes: v.bytes);
  }
  final bytes = await store.read(file);
  if (bytes == null || bytes.length < ref.size) return syncing;
  if (contentHash(bytes) != ref.hash) {
    store.notify(_folderDamagedNotice(ref, null));
    return damaged;
  }
  return (state: AttachmentState.ok, bytes: bytes);
}

/// The same check as [readAttachment] without keeping the bytes, before a
/// file is handed to another program. [notify] is told instead of the user.
Future<AttachmentState> verifyAttachment(
  AttachmentRef ref,
  AttachmentStore? store, {
  void Function(String message)? notify,
}) async {
  final file = ref.file;
  if (ref.isEmbedded ||
      file == null ||
      store is! VerifyingAttachmentStore ||
      !isAttachmentFileName(file) ||
      namedByOtherHash(ref)) {
    return (await readAttachment(ref, store)).state;
  }
  final v = await store.verify(file, size: ref.size);
  if (v.state == AttachmentState.damaged || _keptAside(v)) (notify ?? store.notify)(_folderDamagedNotice(ref, v));
  return v.state;
}

/// Whether a check that came out fine still met a damaged file (the store then
/// served a verified copy: from the recovery folder, or one kept beside it).
bool _keptAside(VerifiedAttachment v) =>
    v.state == AttachmentState.ok && (v.keptAs != null || v.leftAt != null);

String _embeddedDamagedNotice(AttachmentRef ref) =>
    '"${ref.name}" is damaged: the data stored in the page does not match its hash, so it was not used. The page still holds it unchanged.';

String _otherFileNotice(AttachmentRef ref) =>
    '"${ref.name}" was not shown: the file it points to belongs to different content, so it was not used.';

String _folderDamagedNotice(AttachmentRef ref, VerifiedAttachment? v) {
  // The damaged file still has its own name, so [keptAs] is not its copy: it is
  // the good one that was used.
  if (v != null && v.state == AttachmentState.ok && v.keptAs != null && v.leftAt == ref.file) {
    return '"${ref.name}": the file "${v.leftAt}" does not match its hash, so the good copy "${v.keptAs}" beside it was used. The damaged file was left where it is.';
  }
  final head = v != null && v.state == AttachmentState.ok
      ? '"${ref.name}": the file in the page\'s folder does not match its hash, so the copy kept for recovery was used.'
      : '"${ref.name}" is damaged: the file in the page\'s folder does not match its hash, so it was not used.';
  if (v == null) return '$head It was left where it is.';
  final kept = v.keptAs;
  if (kept != null) return '$head The damaged copy was kept as "$kept" beside it.';
  final at = v.leftAt;
  // It left its name, and what is at the new one may be another writer's.
  if (at != null && at != ref.file) return '$head It may have been kept as "$at", but the file there now may be another one. Check it.';
  return '$head It could not be moved aside; it is at "$at".';
}

/// The bytes of [ref], or null if its folder file isn't there (yet), is
/// still arriving or is damaged (see [readAttachment]).
Future<Uint8List?> loadAttachment(AttachmentRef ref, AttachmentStore? store) async =>
    (await readAttachment(ref, store)).bytes;

/// Whether [ref] points at a folder file by a name that is not an attachment
/// name ([isAttachmentFileName]): a file that can't be found and never will
/// be. The box says so; it is not "still syncing".
bool attachmentNameInvalid(AttachmentRef ref) {
  final file = ref.file;
  return !ref.isEmbedded && file != null && !isAttachmentFileName(file);
}

/// Whether [ref]'s file is in the folder but not there yet, for example
/// still syncing from another device.
bool attachmentMissing(AttachmentRef ref, AttachmentStore? store) {
  if (ref.isEmbedded || ref.isDamaged) return false;
  final file = ref.file;
  return file == null ||
      store == null ||
      !isAttachmentFileName(file) ||
      !store.exists(file) ||
      downloadOf(ref, store) != AttachmentDownload.onDevice;
}

const String _unreadStoredValue =
    "its box also holds file data this version of Noted can't read, which is kept as it is.";

// Tells the user why [ref] was [notDone] and ends its conversion: thrown, so
// the box counts as one that couldn't be converted (0134).
Never _refuse(AttachmentRef ref, AttachmentStore store, String notDone, String why) {
  final message = '"${ref.name}" was $notDone: $why';
  store.notify(message);
  throw FileSystemException(message);
}

const String _damagedStoredData = 'the data stored in the page is damaged, and is kept as it is.';

/// [ref] kept the [to] way, or null if it stays as it is: already that way,
/// still syncing, damaged in the folder, or (embedding) over [embedLimitBytes],
/// in which case its name is added to [overLimit]. Throws a
/// [FileSystemException] when its file can't be stored, and, after telling the
/// user, when the move would lose a stored value or damaged data.
Future<AttachmentRef?> convertAttachment(
  AttachmentRef ref,
  AttachmentStorage to,
  AttachmentStore store,
  List<String> overLimit,
) async {
  switch (to) {
    case AttachmentStorage.embedded:
      final file = ref.file;
      if (ref.isEmbedded || file == null || !isAttachmentFileName(file)) return null;
      // Too large to embed: not read at all.
      if (ref.size > embedLimitBytes) {
        overLimit.add(ref.name);
        return null;
      }
      // Embedding would replace the ref and drop the damaged data the page
      // still holds, so that box is left as it is and the user is told.
      if (ref.damagedData != null) _refuse(ref, store, 'not embedded', _damagedStoredData);
      if (ref.moveLosesStored) _refuse(ref, store, 'not embedded', _unreadStoredValue);
      // Verified first: a damaged or still arriving file is never embedded.
      final read = await readAttachment(ref, store);
      final bytes = read.bytes;
      if (bytes == null) return null;
      if (!canEmbed(bytes)) {
        overLimit.add(ref.name);
        return null;
      }
      return ref.embedded(bytes).withSize(bytes.length);
    case AttachmentStorage.folder:
      final bytes = ref.bytes;
      if (ref.isDamaged) _refuse(ref, store, 'not moved to the folder', _damagedStoredData);
      if (bytes == null) return null;
      if (ref.moveLosesStored) _refuse(ref, store, 'not moved to the folder', _unreadStoredValue);
      // The embedded copy is dropped only for a file that is stored and
      // verified by hash in the page's own assets folder (never a copy that
      // only reached the recovery folder). A store that cannot prove that is
      // refused: the box keeps its data.
      if (store is! PageFolderAttachmentStore) {
        throw FileSystemException('This store cannot confirm a file in the page folder', ref.name);
      }
      final s = await store.putInPageFolder(
        bytes,
        extension: ref.extension,
        storage: AttachmentStorage.folder,
      );
      // The store must have kept these bytes under this box's own name: a
      // file under another hash, name or length is not this attachment.
      if (s.embedded != null ||
          s.hash != ref.hash ||
          s.fileName != attachmentFileName(ref.hash, ref.extension) ||
          bytes.length != ref.size) {
        throw FileSystemException('"${ref.name}" was stored under another name', s.fileName);
      }
      final v = await store.verifyInPageFolder(s.fileName, size: ref.size);
      if (v.state != AttachmentState.ok) {
        throw FileSystemException('"${ref.name}" was not stored in the page folder', s.fileName);
      }
      return ref.inFolder(s.fileName).withSize(bytes.length);
  }
}

/// What [store] says of the download of [ref]'s folder file: not onDevice when
/// the file is only a cloud placeholder (see [DownloadingAttachmentStore]). A
/// plain store, an embedded file or a bad name is [AttachmentDownload.onDevice].
AttachmentDownload downloadOf(AttachmentRef ref, AttachmentStore? store) {
  final file = ref.file;
  if (store is! DownloadingAttachmentStore || ref.isEmbedded || file == null || !isAttachmentFileName(file)) {
    return AttachmentDownload.onDevice;
  }
  return store.download(file);
}

/// Shown when a file that is not downloaded yet is opened.
const String downloadingOpenNotice = "This file is still downloading. Open it again once it's here.";

/// Shown when a file that is not downloaded yet is pasted onto a page.
const String downloadingPasteNotice = 'This file is still downloading. Try again in a moment.';

/// [storeIncoming], or null (with a notice) when the page already holds the
/// file under its name and that copy is not downloaded yet: nothing is stored.
Future<AttachmentRef?> storeIncomingOrNotify(IncomingFile file, AttachmentStore store) async {
  try {
    return await storeIncoming(file, store);
  } on StorageBusy catch (e) {
    if (e.reason != StorageBusyReason.dataless) rethrow;
    store.notify(downloadingPasteNotice);
    return null;
  }
}

/// The label of the download state: "Downloading…" or "Can't download", and
/// null for [AttachmentDownload.onDevice].
String? downloadLabel(AttachmentDownload d) => switch (d) {
  AttachmentDownload.onDevice => null,
  AttachmentDownload.downloading => 'Downloading…',
  AttachmentDownload.failed => "Can't download",
};

/// The "Retry" button of a file that is not downloaded: asks for it again.
class DownloadRetry extends StatelessWidget {
  const DownloadRetry({super.key, required this.store, required this.fileName});

  final DownloadingAttachmentStore store;
  final String fileName;

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    return TextButton(
      key: const ValueKey('download-retry'),
      style: TextButton.styleFrom(
        padding: EdgeInsets.symmetric(horizontal: m.space2),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: () => store.retryDownload(fileName),
      child: const Text('Retry'),
    );
  }
}

/// Shown in place of a file that hasn't arrived: "Still syncing". It fills
/// in by itself once the file is there (the box listens to
/// [AttachmentStore.changes]). With a [DownloadingAttachmentStore] and the
/// file's [fileName], a file that is only a placeholder shows "Downloading…",
/// or "Can't download" (the message as its tooltip), each with "Retry".
class StillSyncing extends StatelessWidget {
  const StillSyncing({super.key, required this.name, this.store, this.fileName, this.missingLabel});

  final String name;
  final AttachmentStore? store;
  final String? fileName;

  /// Said in place of "Still syncing" when set.
  final String? missingLabel;

  @override
  Widget build(BuildContext context) {
    final s = store, f = fileName;
    if (s is DownloadingAttachmentStore && f != null) {
      return ListenableBuilder(listenable: s.changes, builder: (c, _) => _content(c, s, f));
    }
    return _content(context, null, null);
  }

  Widget _content(BuildContext context, DownloadingAttachmentStore? s, String? f) {
    final scheme = Theme.of(context).colorScheme;
    final m = NotedMetrics.of(context);
    final type = NotedTypography.of(context);
    final state = s != null && f != null ? s.download(f) : AttachmentDownload.onDevice;
    final label = downloadLabel(state);
    Widget text = Text(
      label ?? missingLabel ?? 'Still syncing',
      key: ValueKey(switch (state) {
        AttachmentDownload.onDevice => 'still-syncing',
        AttachmentDownload.downloading => 'still-downloading',
        AttachmentDownload.failed => 'download-failed',
      }),
      overflow: TextOverflow.ellipsis,
      style: type.small.copyWith(color: scheme.onSurfaceVariant),
    );
    if (state == AttachmentDownload.failed && f != null) {
      final why = s?.downloadError(f);
      if (why != null && why.isNotEmpty) text = NotedTooltip(message: why, child: text);
    }
    return Semantics(
      label: '${label ?? missingLabel ?? 'Still syncing'}: $name',
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(m.space2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.cloud_sync_rounded,
                size: m.icon,
                color: scheme.onSurfaceVariant,
              ),
              SizedBox(width: m.space2),
              Flexible(child: text),
              if (state != AttachmentDownload.onDevice && s != null && f != null) ...[
                SizedBox(width: m.space2),
                DownloadRetry(store: s, fileName: f),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Shown when a picker returned after the page changed and the insert was dropped.
const String insertStoppedNotice = 'The insert stopped; nothing was added to another page.';
