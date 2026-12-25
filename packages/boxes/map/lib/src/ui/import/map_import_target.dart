// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../../map_model.dart';

/// The map an import adds to. An import waits for files and for the user, so
/// it asks again before every step that matters.
abstract interface class MapImportTarget {
  /// The box it imports into: equal for every target of that box.
  Object get box;

  /// The map as the page holds it now, or null when its box, its page or the
  /// right to edit it is gone.
  MapData? current();

  /// Commits [change], made from what [current] just gave, as one undo step.
  /// False when nothing changed.
  bool commit(MapChanged change);

  /// The files of the map's page; null for a page that keeps none.
  AttachmentStore? get attachments;

  /// Notifies when [current] may have changed.
  Listenable get changes;
}

/// The map in box [boxId] of the open page.
final class CanvasMapImportTarget implements MapImportTarget {
  CanvasMapImportTarget(
    this.canvas,
    this.boxId, {
    required this.attachments,
    this.codec = const MapCodec(),
    this.onCommitted,
  });

  final CanvasController canvas;
  final String boxId;
  final BoxCodec<MapData> codec;

  /// Told what was committed: a content commit notifies no one.
  final void Function(MapData data)? onCommitted;

  @override
  final AttachmentStore? attachments;

  @override
  Object get box => (canvas, boxId);

  @override
  Listenable get changes => canvas;

  @override
  MapData? current() {
    if (canvas.isDisposed || canvas.readOnly) return null;
    final node = canvas.page.node(boxId);
    if (node is! BoxRecord ||
        node.isSealed ||
        node.typeId != codec.typeId ||
        !canvas.modules.codecs.isEnabled(node.typeId) ||
        canvas.disallowedTypes.contains(node.typeId) ||
        node.dataVersion > codec.dataVersion) {
      return null;
    }
    final raw = node.data;
    if (raw == null) return null;
    try {
      return codec.decode(raw.decode(), node.dataVersion);
    } on Object {
      return null;
    }
  }

  @override
  bool commit(MapChanged change) {
    if (canvas.isDisposed || canvas.editBox(boxId, change.data, undo: change.undo) == null) return false;
    onCommitted?.call(change.data);
    return true;
  }
}
