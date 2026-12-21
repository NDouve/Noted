// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'attachment_codecs.dart';
import 'attachment_io.dart';
import 'attachment_ref.dart';
import 'file_module.dart' show newFileBoxSize;

/// The label of the button that lists [count] copies edited in another app.
String editedCopiesLabel(int count) => count == 1 ? '1 edited copy' : '$count edited copies';

/// Shown when the page or the file box changed while a copy was imported.
const String importCopyStoppedNotice =
    'The import stopped: the page or the box changed. The edited copy was kept.';

/// Shown when an edited copy could not be read as it was listed.
const String importCopyChangedNotice =
    'The edited copy changed or could not be read, so it was not imported. It was kept; try again in a moment.';

/// Shown when the page could not store an edited copy.
const String importCopyFailedNotice =
    'The edited copy could not be stored on this page. It was kept.';

/// What a working copy is made from for [ref] in box [boxId]; null for a file
/// that can't be opened (its data is damaged, or a name or hash is not one or
/// not the box's).
CopySource? copySourceOf(AttachmentRef ref, String boxId) {
  final file = ref.file;
  if (ref.isDamaged || !isContentHash(ref.hash)) return null;
  if (!ref.isEmbedded && (file == null || !isAttachmentFileName(file) || namedByOtherHash(ref))) return null;
  return CopySource(
    boxId: boxId,
    name: ref.name,
    hash: ref.hash,
    size: ref.size,
    fileName: ref.isEmbedded ? null : file,
    bytes: ref.bytes,
  );
}

/// The hashes of the files in the file boxes of [c]'s page: a copy that holds
/// one of these was imported already.
Set<String> fileBoxHashes(CanvasController c) => {
  for (final n in c.page.nodes)
    if (n is BoxRecord && n.typeId == FileCodec.id)
      if (c.modules.codecs.resolve(n) case LiveBox(data: FileData(:final ref))) ref.hash,
};

/// A small text button for the line under a file's name.
class FileLineButton extends StatelessWidget {
  const FileLineButton({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    return TextButton(
      style: TextButton.styleFrom(
        padding: EdgeInsets.symmetric(horizontal: m.space2),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: onPressed,
      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }
}

/// Lists the edited copies [edits] of the file [name]. Answers the one to
/// import, or null; only listed when [canImport] is false (a read-only page).
Future<CopyEdit?> showEditedCopies(
  BuildContext context, {
  required String name,
  required List<CopyEdit> edits,
  required bool canImport,
}) => showDialog<CopyEdit>(
  context: context,
  useRootNavigator: true,
  builder: (context) {
    final m = NotedMetrics.of(context);
    final type = NotedTypography.of(context);
    final quiet = type.small.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final l = MaterialLocalizations.of(context);
    String when(DateTime t) =>
        '${l.formatShortDate(t)}, ${l.formatTimeOfDay(TimeOfDay.fromDateTime(t), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context))}';
    return AlertDialog(
      key: const ValueKey('edited-copies-dialog'),
      title: const Text('Edited copies'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '"${cleanNameForDisplay(name)}" was saved in another app. The file on this page has not changed.',
              style: type.body,
            ),
            SizedBox(height: m.space2),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final e in edits)
                    Padding(
                      key: ValueKey('edited-copy-${e.id}'),
                      padding: EdgeInsets.symmetric(vertical: m.space1),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  cleanNameForDisplay(e.name ?? name),
                                  overflow: TextOverflow.ellipsis,
                                  style: type.body,
                                ),
                                Text(
                                  [
                                    if (e.modified case final t?) when(t.toLocal()),
                                    formatByteSize(e.length ?? 0),
                                  ].join(' · '),
                                  overflow: TextOverflow.ellipsis,
                                  style: type.body,
                                ),
                                Text(e.id, overflow: TextOverflow.ellipsis, style: quiet),
                              ],
                            ),
                          ),
                          if (canImport)
                            TextButton(
                              key: ValueKey('import-copy-${e.id}'),
                              onPressed: () => Navigator.pop(context, e),
                              child: const Text('Import as new version'),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('edited-copies-close'),
          autofocus: true,
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  },
);

/// Adds the edited copy [edit] to [canvas]'s page as a new file box beside
/// [boxId], in one undo step. The box it came from, its file and the working
/// copy all stay. Whatever stops it is told to the user, and nothing is added.
Future<void> importEditedCopy(
  PageCanvasState canvas,
  String boxId,
  WorkingCopyStore store,
  CopySource source,
  CopyEdit edit,
) async {
  final target = canvas.captureImportTarget(null);
  BoxRecord? record() {
    final n = canvas.controller.page.node(boxId);
    return n is BoxRecord ? n : null;
  }

  final c = canvas.controller;
  final from = record();
  if (target == null || !identical(target.store, store) || from == null) {
    store.notify(importCopyStoppedNotice);
    return;
  }
  // The same page and box, still open to changes and to file boxes.
  bool holds() =>
      target.holds &&
      record()?.rev == from.rev &&
      c.modules.moduleFor(FileCodec.id) != null &&
      !(canvas.captureImportTarget(null)?.disallowed.contains(FileCodec.id) ?? true);

  final IncomingFile file;
  try {
    file = await store.snapshot(source, edit);
  } on FileSystemException {
    store.notify(importCopyChangedNotice);
    return;
  }
  if (contentHash(file.bytes) != edit.hash) {
    store.notify(importCopyChangedNotice);
    return;
  }
  if (!holds()) {
    store.notify(importCopyStoppedNotice);
    return;
  }
  final AttachmentRef ref;
  try {
    ref = await storeIncoming(file, store);
    if (!await _stored(ref, edit.hash!, store)) {
      store.notify(importCopyFailedNotice);
      return;
    }
  } on StorageBusy catch (e) {
    store.notify(e.reason == StorageBusyReason.dataless ? downloadingPasteNotice : importCopyFailedNotice);
    return;
  } on FileSystemException {
    store.notify(importCopyFailedNotice);
    return;
  }
  if (!holds()) {
    store.notify(importCopyStoppedNotice);
    return;
  }
  const codec = FileCodec();
  final box = commitBox(
    createBox(codec, _beside(c, from.bounds), device: c.deviceName),
    codec,
    FileData(ref: ref),
    device: c.deviceName,
  ).withFixedHeight(true);
  c.insertBox(box);
  c.select(box.id);
}

// Whether [ref] is the attachment [hash], and the store has it.
Future<bool> _stored(AttachmentRef ref, String hash, AttachmentStore store) async {
  if (ref.hash != hash) return false;
  final bytes = ref.bytes;
  if (bytes != null) return contentHash(bytes) == hash;
  if (ref.file != attachmentFileName(hash, ref.extension)) return false;
  return store is! VerifyingAttachmentStore ||
      (await store.verify(ref.file!, size: ref.size)).state == AttachmentState.ok;
}

// Beside [at], or below that place when it is taken.
Bounds _beside(CanvasController c, Bounds at) {
  const gap = 24.0;
  final size = newFileBoxSize;
  final x = at.right + gap;
  var y = at.y;
  bool taken() => c.page.nodes.any((n) {
    final b = n.bounds;
    return b != null &&
        Rect.fromLTWH(b.x, b.y, b.width, b.height).overlaps(Rect.fromLTWH(x, y, size.width, size.height));
  });
  for (var i = 0; i < 50 && taken(); i++) {
    y += size.height + gap;
  }
  return Bounds(x, y, size.width, size.height);
}
