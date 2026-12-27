// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'map_camera.dart';
import 'map_items.dart';

/// A pin's mark, the same size at every zoom: a round head of this radius, this
/// far above its tip, which is at the pin's place.
const double mapPinHeadRadius = 8;
const double mapPinHeadRise = 18;

/// The ring around the head of a selected pin.
const double mapPinRingRadius = mapPinHeadRadius + 5;

/// How much more than for a feature a click counts near a pin's mark, so that
/// a finger finds it.
const double _pinReach = 6;

/// Whether a click at [x], [y] of the view is on the mark of [pin], within
/// [radius] as a click on a feature counts.
bool hitsMapPin(MapCamera camera, MapPin pin, double x, double y, {required double radius}) {
  if (camera.isEmpty || !x.isFinite || !y.isFinite) return false;
  final tip = camera.toScreen(pin.longitude, pin.latitude);
  // The nearest point of the line from the tip to the middle of the head.
  final up = (tip.y - y).clamp(0.0, mapPinHeadRise);
  final dx = x - tip.x, dy = y - (tip.y - up);
  return math.sqrt(dx * dx + dy * dy) <= radius + _pinReach;
}
