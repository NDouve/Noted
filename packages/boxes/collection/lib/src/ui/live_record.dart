// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../collection_model.dart';

/// What [LiveRecord.check] found.
enum LiveState {
  /// The page has the data the editor last wrote or loaded.
  same,

  /// The page has other data: [LiveRecord.outside].
  changed,

  /// The box can't be written: gone, sealed, marked encrypted, switched off,
  /// disallowed, of a newer version or unreadable.
  blocked,
}

/// Whether the page still holds what a Collection editor last wrote or loaded.
/// `applyExternal` replaces the page at once and a widget learns of it only at
/// its next build, so the editor asks before every write (as the code box
/// does).
final class LiveRecord {
  LiveRecord(this.codec);

  final BoxCodec<CollectionData> codec;

  /// The record's data the editor last wrote or loaded.
  RawJson? own;

  /// The page's data after [LiveState.changed].
  CollectionData? outside;

  LiveState check(CanvasController canvas, String boxId, CollectionData data) {
    final node = canvas.page.node(boxId);
    if (canvas.readOnly ||
        node is! BoxRecord ||
        node.isSealed ||
        hasEncryptionMark(node) ||
        node.typeId != codec.typeId ||
        !canvas.modules.codecs.isEnabled(node.typeId) ||
        canvas.disallowedTypes.contains(node.typeId) ||
        node.dataVersion > codec.dataVersion) {
      return LiveState.blocked;
    }
    final raw = node.data;
    if (raw == null) return LiveState.blocked;
    if (identical(raw, own) || raw == own) return LiveState.same;
    final CollectionData read;
    try {
      read = codec.decode(raw.decode(), node.dataVersion);
    } on Object {
      return LiveState.blocked;
    }
    own = raw;
    if (read == data) return LiveState.same;
    outside = read;
    return LiveState.changed;
  }
}
