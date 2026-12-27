// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

import 'map_data.dart';

/// A Map box's undoable change: puts [before] back in place of [after]. What
/// the edit didn't touch is the same objects in both.
final class MapSwap implements BoxEdit {
  const MapSwap({required this.before, required this.after});

  final MapData before;
  final MapData after;

  @override
  (Object?, BoxEdit) apply(Object? data) => applyTo(data! as MapData);

  /// Changes nothing when the box holds another map than [after]. Page
  /// history refuses a step over an outside change (0204), so that isn't
  /// reached in practice. History decodes the box again before a step, so this
  /// compares values.
  (MapData, MapSwap) applyTo(MapData data) =>
      data == after ? (before, MapSwap(before: after, after: before)) : (data, MapSwap(before: data, after: data));
}
