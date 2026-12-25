// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

import 'photos_data.dart';

/// A Photo comparison box's undoable change: puts [before] back in place of
/// [after]. What the edit didn't touch is the same objects in both.
final class PhotosSwap implements BoxEdit {
  const PhotosSwap({required this.before, required this.after});

  final PhotosData before;
  final PhotosData after;

  @override
  (Object?, BoxEdit) apply(Object? data) => applyTo(data! as PhotosData);

  /// Changes nothing when the box holds other data than [after]. History
  /// decodes the box again before a step, so this compares values.
  (PhotosData, PhotosSwap) applyTo(PhotosData data) => data == after
      ? (before, PhotosSwap(before: after, after: before))
      : (data, PhotosSwap(before: data, after: data));
}
