// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../photos_model.dart';

/// What [LiveRecord.check] found.
enum LiveState {
  /// The page has the data the editor last wrote or loaded.
  same,

  /// The page has other data: [LiveRecord.outside].
  changed,

  /// The box can't be written: gone, sealed, switched off, disallowed, of a
  /// newer version or unreadable.
  blocked,
}

/// Whether the page still holds what a box's editor last wrote or loaded.
/// `applyExternal` replaces the page at once and a widget learns of it only at
/// its next build, so the editor asks before every write (as the Sheet and Plan
/// boxes do).
final class LiveRecord {
  LiveRecord(this.codec);

  final BoxCodec<PhotosData> codec;

  /// The record's data the editor last wrote or loaded.
  RawJson? own;

  /// The page's data after [LiveState.changed].
  PhotosData? outside;

  bool _takes(BoxRecord box) => !box.isSealed && box.typeId == codec.typeId && box.dataVersion <= codec.dataVersion;

  /// Whether the box is one that can be written, whatever the page's state.
  bool isWritable(CanvasController canvas, String boxId) {
    final node = canvas.page.node(boxId);
    return node is BoxRecord &&
        _takes(node) &&
        canvas.modules.codecs.isEnabled(node.typeId) &&
        !canvas.disallowedTypes.contains(node.typeId);
  }

  /// What [box] holds; null when it can't be read, or may not be written. It
  /// changes nothing here.
  PhotosData? read(BoxRecord box) {
    final raw = box.data;
    if (raw == null || !_takes(box)) return null;
    try {
      return codec.decode(raw.decode(), box.dataVersion);
    } on Object {
      return null;
    }
  }

  LiveState check(CanvasController canvas, String boxId, PhotosData data) {
    if (canvas.readOnly || !isWritable(canvas, boxId)) return LiveState.blocked;
    final box = canvas.page.node(boxId)! as BoxRecord, raw = box.data;
    if (raw == null) return LiveState.blocked;
    if (identical(raw, own) || raw == own) return LiveState.same;
    final read = this.read(box);
    if (read == null) return LiveState.blocked;
    own = raw;
    if (read == data) return LiveState.same;
    outside = read;
    return LiveState.changed;
  }
}
