// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../sheet_model.dart';

/// What [LiveRecord.check] found.
enum LiveState {
  /// The page has the data the editor last wrote or loaded.
  same,

  /// The page has other data: [LiveRecord.outside].
  changed,

  /// The box can't be written: gone, sealed, marked encrypted, switched off, disallowed, of a
  /// newer version or unreadable.
  blocked,
}

/// Whether the page still holds what a Sheet editor last wrote or loaded.
/// `applyExternal` replaces the page at once and a widget learns of it only at
/// its next build, so the editor asks before every write (as the code box
/// does).
final class LiveRecord {
  LiveRecord(this.codec);

  final BoxCodec<SheetData> codec;

  /// The record's data the editor last wrote or loaded.
  RawJson? own;

  /// The page's data after [LiveState.changed].
  SheetData? outside;

  LiveState check(CanvasController canvas, String boxId, SheetData data) {
    final node = canvas.page.node(boxId);
    if (canvas.readOnly ||
        node is! BoxRecord ||
        !_readable(node) ||
        !canvas.modules.codecs.isEnabled(node.typeId) ||
        canvas.disallowedTypes.contains(node.typeId)) {
      return LiveState.blocked;
    }
    final raw = node.data;
    if (identical(raw, own) || raw == own) return LiveState.same;
    final now = read(node);
    if (now == null) return LiveState.blocked;
    own = raw;
    if (now == data) return LiveState.same;
    outside = now;
    return LiveState.changed;
  }

  bool _readable(BoxRecord node) =>
      !node.isSealed &&
      !hasEncryptionMark(node) &&
      node.typeId == codec.typeId &&
      node.dataVersion <= codec.dataVersion &&
      node.data != null;

  /// The data of [node], or null when it is sealed, marked encrypted, of
  /// another type or a newer version, or unreadable.
  SheetData? read(BoxRecord node) {
    if (!_readable(node)) return null;
    try {
      return codec.decode(node.data!.decode(), node.dataVersion);
    } on Object {
      return null;
    }
  }
}
