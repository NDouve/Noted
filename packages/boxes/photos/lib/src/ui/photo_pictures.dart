// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A TEMPORARY STUB with the real file's signatures: it shows a picture and does
// nothing of design section 11. The real one replaces this file on merge.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../photos_model.dart';

/// Where the picture of a photo is.
enum PhotoPictureState {
  loading,
  shown,
  missing,
  damaged,
  broken;

  /// What is said where the picture would be; null when nothing is.
  String? get text => switch (this) {
    loading || shown => null,
    missing => 'Still syncing',
    damaged => 'The photo is damaged',
    broken => 'The photo can\'t be shown',
  };
}

final class PhotoPictures extends ChangeNotifier {
  final Map<String, ({ui.Image? image, PhotoPictureState state})> _held = {};
  Future<void> _loading = Future.value();
  bool _isDisposed = false;

  void show(Iterable<({Photo photo, int longSide})> wanted, AttachmentStore? store) {
    for (final (:photo, longSide: _) in wanted) {
      if (_held.containsKey(photo.id)) continue;
      _held[photo.id] = (image: null, state: PhotoPictureState.loading);
      _loading = Future.wait([_loading, _load(photo, store)]);
    }
  }

  Future<void> _load(Photo photo, AttachmentStore? store) async {
    ui.Image? image;
    var state = PhotoPictureState.broken;
    final ref = AttachmentRef.fromJson(photo.file);
    if (ref != null) {
      final read = await readAttachment(ref, store);
      if (read.bytes case final bytes?) {
        try {
          image = await decodeWithinCap(bytes, '');
          state = PhotoPictureState.shown;
        } on Object {
          state = PhotoPictureState.broken;
        }
      } else {
        state = read.state == AttachmentState.damaged ? PhotoPictureState.damaged : PhotoPictureState.missing;
      }
    }
    if (_isDisposed) return image?.dispose();
    _held[photo.id] = (image: image, state: state);
    notifyListeners();
  }

  ({ui.Image? image, PhotoPictureState state}) of(String photoId) =>
      _held[photoId] ?? (image: null, state: PhotoPictureState.loading);

  Future<void> settled() async {
    Future<void>? last;
    while (!identical(last, _loading)) {
      await (last = _loading);
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    for (final held in _held.values) {
      held.image?.dispose();
    }
    super.dispose();
  }
}
