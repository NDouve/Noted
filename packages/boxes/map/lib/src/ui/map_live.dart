// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../map_model.dart';

/// What [LiveMap.check] found.
enum MapLiveState {
  /// The page has the data the editor last wrote or loaded.
  same,

  /// The page has other data: [LiveMap.outside].
  changed,

  /// The box can't be written: gone, sealed, switched off, disallowed, of a
  /// newer version or unreadable.
  blocked,
}

/// Whether the page still holds what a map's editor last wrote or loaded.
/// `applyExternal` replaces the page at once and a widget learns of it only at
/// its next build, so the editor asks before every write (as the Plan box
/// does).
final class LiveMap {
  LiveMap(this.codec);

  final BoxCodec<MapData> codec;

  /// The record's data the editor last wrote or loaded.
  RawJson? own;

  /// The page's data after [MapLiveState.changed].
  MapData? outside;

  MapLiveState check(CanvasController canvas, String boxId, MapData data) {
    final node = canvas.page.node(boxId);
    if (canvas.readOnly ||
        node is! BoxRecord ||
        node.isSealed ||
        node.typeId != codec.typeId ||
        !canvas.modules.codecs.isEnabled(node.typeId) ||
        canvas.disallowedTypes.contains(node.typeId) ||
        node.dataVersion > codec.dataVersion) {
      return MapLiveState.blocked;
    }
    final raw = node.data;
    if (raw == null) return MapLiveState.blocked;
    if (identical(raw, own) || raw == own) return MapLiveState.same;
    final MapData read;
    try {
      read = codec.decode(raw.decode(), node.dataVersion);
    } on Object {
      return MapLiveState.blocked;
    }
    own = raw;
    if (read == data) return MapLiveState.same;
    outside = read;
    return MapLiveState.changed;
  }
}
