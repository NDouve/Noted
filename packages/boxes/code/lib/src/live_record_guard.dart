// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'json_equal.dart';

/// What [liveRecordMatches] found.
sealed class LiveCheck<D> {
  const LiveCheck();
}

/// The page's record is the one the caller last wrote or loaded: a write may
/// go ahead. [raw] is the record's data (the caller's next `ownRaw`).
final class LiveMatch<D> extends LiveCheck<D> {
  const LiveMatch(this.raw);

  final RawJson raw;
}

/// The page holds other data than the caller's: [data] is that data decoded
/// and [raw] its record's data. Nothing is written over it.
final class LiveOutside<D> extends LiveCheck<D> {
  const LiveOutside(this.data, this.raw);

  final D data;
  final RawJson raw;
}

/// The record can't be written by this module (gone, sealed, marked encrypted,
/// another type, off, disallowed, a newer data version, or unreadable). Nothing was decoded
/// unless the data itself failed to decode.
final class LiveBlocked<D> extends LiveCheck<D> {
  const LiveBlocked();
}

/// Whether the live record of box [boxId] is still what its owner (a code
/// editor or the text file's save) last wrote or loaded, checked before every
/// write: `applyExternal` replaces the controller's page at once, a widget
/// learns of it only at its next build.
///
/// With no [canvas] (a box hosted alone) the answer is a match. Otherwise:
/// 1. the node must be an unsealed, unmarked [BoxRecord] of [codec]'s type, the type
///    switched on and not disallowed on the page, and its data version not
///    newer than [codec]'s. These decode nothing.
/// 2. fast path: the record's data is [ownRaw] (the same object, or the same
///    text): a match, nothing decoded. Another box's edit, a move or a reflow
///    keeps the record's data object.
/// 3. slow path: the record is decoded and its encoding compared with
///    [ownJson]. Equal: a match; else [LiveOutside] with the decoded data. A
///    decode that throws is [LiveBlocked].
LiveCheck<D> liveRecordMatches<D>(
  CanvasController? canvas,
  String boxId,
  BoxCodec<D> codec, {
  required RawJson? ownRaw,
  required Object? ownJson,
}) {
  if (canvas == null) return LiveMatch(ownRaw ?? RawJson.encode(ownJson));
  final node = canvas.page.node(boxId);
  if (node is! BoxRecord ||
      node.isSealed ||
      hasEncryptionMark(node) ||
      node.typeId != codec.typeId ||
      !canvas.modules.codecs.isEnabled(node.typeId) ||
      canvas.disallowedTypes.contains(node.typeId) ||
      node.dataVersion > codec.dataVersion) {
    return const LiveBlocked();
  }
  final raw = node.data;
  if (raw == null) return const LiveBlocked();
  if (identical(raw, ownRaw) || raw == ownRaw) return LiveMatch(raw);
  final D decoded;
  try {
    decoded = codec.decode(raw.decode(), node.dataVersion);
    if (jsonDeepEquals(codec.encode(decoded), ownJson)) return LiveMatch(raw);
  } on Object {
    return const LiveBlocked();
  }
  return LiveOutside(decoded, raw);
}
