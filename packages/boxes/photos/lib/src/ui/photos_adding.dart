// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A TEMPORARY STUB with the real file's signatures: it adds what decodes and
// has none of the checks of design section 10. The real one replaces this file
// on merge.

import 'dart:convert' show base64Encode;

import 'package:flutter/foundation.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../photos_model.dart';

/// Adds files to a box as photos.
final class PhotosAdding {
  PhotosAdding({
    required this.canvas,
    required this.boxId,
    required this.codec,
    required this.store,
    required this.isMounted,
    required this.notify,
    this.onAdded,
  });

  final CanvasController canvas;
  final String boxId;
  final BoxCodec<PhotosData> codec;
  final AttachmentStore? Function() store;
  final bool Function() isMounted;
  final void Function(String message) notify;
  final void Function(List<String> photoIds)? onAdded;

  final ValueNotifier<bool> _isBusy = ValueNotifier(false);
  ValueListenable<bool> get isBusy => _isBusy;

  late final FileTaker taker = _Taker(this);

  Future<void> pick() async {
    final files = await store()?.pick(imagesOnly: true) ?? const [];
    if (files.isNotEmpty) await add(FileBatch(files));
  }

  Future<void> add(FileBatch batch) async {
    final store = this.store();
    if (store == null) return;
    _isBusy.value = true;
    final photos = <NewPhoto>[];
    for (final file in batch.files) {
      final size = await imageSize(file.bytes);
      if (size == null) {
        notify('"${file.name}" isn\'t a photo.');
        continue;
      }
      final ref = await storeIncomingOrNotify(file, store);
      if (ref == null) continue;
      photos.add(NewPhoto(file: ref.toJson(), width: size.$1, height: size.$2, date: readPhotoDate(file.bytes)));
    }
    if (!isMounted()) return;
    _isBusy.value = false;
    final box = canvas.page.node(boxId);
    if (box is! BoxRecord || box.data == null) return;
    final added = PhotosCommands(codec.decode(box.data!.decode(), box.dataVersion)).addPhotos(photos);
    for (final left in added.leftOut) {
      notify('${left.photo.name}: ${left.message}');
    }
    if (added.outcome case PhotosChanged(:final data, :final undo, :final created)) {
      if (canvas.editBox(boxId, data, undo: undo) != null) onAdded?.call(created);
    }
  }

  void dispose() => _isBusy.dispose();
}

final class _Taker with FileTaker {
  _Taker(this.adding);

  final PhotosAdding adding;

  @override
  bool takesFile(String name) =>
      const {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'heic'}.contains(normalizedExtension(name));

  @override
  int get maxFileBytes => PhotosLimits.fileBytes;

  @override
  void takeFiles(FileBatch batch) => adding.add(batch);
}

/// [data] with its photos kept the [to] way, or null when nothing changes.
Future<PhotosData?> convertPhotos(
  PhotosData data,
  AttachmentStorage to,
  AttachmentStore store,
  List<String> overLimit,
) async {
  if (!data.isWritable) return null;
  var after = data;
  for (final photo in data.photos) {
    final ref = AttachmentRef.fromJson(photo.file);
    final other = ref == null ? null : await convertAttachment(ref, to, store, overLimit);
    if (other == null) continue;
    final bytes = other.bytes;
    after = after.withPhotoFile(photo.id, file: other.file, data: bytes == null ? null : base64Encode(bytes));
  }
  return identical(after, data) ? null : after;
}
