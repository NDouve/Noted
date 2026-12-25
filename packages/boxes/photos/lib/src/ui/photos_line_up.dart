// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import '../../photos_model.dart';
import 'photos_session.dart';

/// A line-up under way: the same 2 or 3 places on both photos of a comparison,
/// one after the other. Nothing of it is written before it is finished.
final class PhotosLineUp {
  /// A place on one photo waits for its match before the next one is taken.
  static const int most = 3;

  final Map<PhotoSide, List<PhotoPoint>> _points = {
    for (final side in PhotoSide.values) side: [],
  };

  List<PhotoPoint> get before => _points[PhotoSide.before]!;
  List<PhotoPoint> get after => _points[PhotoSide.after]!;
  List<PhotoPoint> of(PhotoSide side) => _points[side]!;

  /// The places there are on both photos.
  int get pairs => math.min(before.length, after.length);

  bool get isEmpty => before.isEmpty && after.isEmpty;

  /// Goes up with each change.
  int get revision => _revision;
  int _revision = 0;

  /// The photo the next place is asked on: the one that has fewer. Null when
  /// there are all of them.
  PhotoSide? get next => pairs == most
      ? null
      : before.length > after.length
      ? PhotoSide.after
      : PhotoSide.before;

  /// Takes [at] on [side]: the next place there, or in place of the last one
  /// while that has no match on the other photo. False when there are all.
  bool put(PhotoSide side, PhotoPoint at) {
    final points = of(side);
    if (points.length > of(side.other).length) {
      points.last = at;
    } else if (points.length < most) {
      points.add(at);
    } else {
      return false;
    }
    _revision++;
    return true;
  }

  void move(PhotoSide side, int index, PhotoPoint to) {
    of(side)[index] = to;
    _revision++;
  }

  /// What to do now.
  String textFor({required bool isTouch}) {
    final press = isTouch ? 'tap' : 'click', number = pairs + 1;
    if (isEmpty) return '${isTouch ? 'Tap' : 'Click'} the same spot on both photos, such as a corner.';
    if (before.length != after.length) return 'Point $number: now $press the same spot on ${next!.label}.';
    return switch (pairs) {
      1 => 'Point 2: $press another spot on both photos, far from the first.',
      2 => 'Finish, or $press a third spot on both photos to check the fit.',
      _ => 'Drag a point to move it, or finish.',
    };
  }
}
