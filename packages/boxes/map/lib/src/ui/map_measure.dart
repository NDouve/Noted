// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import '../../map_model.dart';

typedef MapPosition = ({double longitude, double latitude});

/// A distance or an area being measured. Never saved.
final class MapMeasure {
  MapMeasure({required this.isArea, this.points = const [], this.isFinished = false});

  final bool isArea;
  final List<MapPosition> points;
  final bool isFinished;

  MapMeasure add(MapPosition point) => MapMeasure(isArea: isArea, points: [...points, point]);

  MapMeasure stepBack() =>
      MapMeasure(isArea: isArea, points: points.isEmpty ? points : points.sublist(0, points.length - 1));

  MapMeasure finish() => MapMeasure(isArea: isArea, points: points, isFinished: true);

  /// What was measured, in [units], with [pointer] as the next point while
  /// one is moved.
  String words(MapUnits units, [MapPosition? pointer]) {
    final all = [...points, if (!isFinished) ?pointer];
    if (all.length < 2) {
      return isArea ? 'Pick the corners of the area.' : 'Pick the points to measure between.';
    }
    final coordinates = Float64List.fromList([
      for (final point in all) ...[point.longitude, point.latitude],
    ]);
    final starts = Int32List.fromList([0, all.length]);
    if (!isArea) {
      final length = measureLine(coordinates, starts, 0, 1);
      return length == null ? 'Distance isn\'t available between these points.' : 'Distance: ${units.length(length)}';
    }
    if (all.length < 3) {
      final side = measureLine(coordinates, starts, 0, 1);
      return side == null
          ? 'Area isn\'t available for these points.'
          : 'Side: ${units.length(side)}. Pick a third corner.';
    }
    // One ring: there is nothing for it to overlap.
    final (:area, :perimeter, gap: _) = measurePolygon(coordinates, starts, 0, 1);
    return area == null || perimeter == null
        ? 'Area isn\'t available for these points.'
        : 'Area: ${units.area(area)}, ${units.length(perimeter)} around';
  }
}
