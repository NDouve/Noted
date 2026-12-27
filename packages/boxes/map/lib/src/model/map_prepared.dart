// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'map_anchors.dart';
import 'map_camera.dart';
import 'map_features.dart';
import 'map_index.dart';
import 'map_items.dart';
import 'map_limits.dart' show MapReadMeter;
import 'ring_groups.dart';

/// The zooms a layer has simplified copies for, coarse to fine. Each is within
/// a pixel of the file at its zoom; closer than the last, the file's own
/// vertices are drawn.
const List<int> mapLevelZooms = [4, 6, 8, 10, 12, 14, 16];

/// The most points one path is meant to hold: a path is rasterized in one
/// frame. A sink strokes a longer line in pieces. An area with more vertices
/// than this is outlined as such a line, and filled a group of rings at a time,
/// small groups sharing a path.
const int mapPathMost = 5000;

/// The geometry of a layer at one level of detail. It names the layer's own
/// vertices, so a level costs four bytes a vertex.
///
/// Feature `f` has the parts `featureParts[f]` to `featureParts[f + 1]`, and
/// part `p` the vertices `partStarts[p]` to `partStarts[p + 1]`: indexes into
/// [vertices], or vertex numbers when that is null. A part of one vertex is a
/// dot.
final class MapLevel {
  const MapLevel(this.featureParts, this.partStarts, this.vertices);

  final Int32List featureParts;
  final Int32List partStarts;
  final Int32List? vertices;

  int get vertexCount => partStarts.isEmpty ? 0 : partStarts.last;

  int vertexAt(int i) => vertices?[i] ?? i;

  int get heldBytes => featureParts.lengthInBytes + partStarts.lengthInBytes + (vertices?.lengthInBytes ?? 0);
}

/// A layer made ready to draw, in the isolate that read it: it holds typed
/// lists and plain values, so it can be sent back.
final class MapPreparedLayer {
  MapPreparedLayer._(
    this.features,
    this.world,
    this.boxes,
    this.index,
    this.full,
    this.levels,
    this.bounds,
    this.ringGroup,
    this.overlapping,
    this.backward,
    this.anchors,
  );

  factory MapPreparedLayer(MapFeatures features) {
    final coordinates = features.coordinates;
    final world = Float64List(coordinates.length);
    var bad = false;
    for (var i = 0; i + 1 < coordinates.length; i += 2) {
      final longitude = coordinates[i], latitude = coordinates[i + 1];
      if (longitude.isFinite && latitude.isFinite) {
        world[i] = mercatorX(longitude).clamp(0.0, 1.0);
        world[i + 1] = mercatorY(latitude);
      } else {
        world[i] = world[i + 1] = double.nan;
        bad = true;
      }
    }
    var hasEmptyPart = false;
    for (var p = 1; p < features.partStarts.length; p++) {
      hasEmptyPart = hasEmptyPart || features.partStarts[p] == features.partStarts[p - 1];
    }
    // A vertex that is no number is in no level, and no part is empty.
    final full = bad || hasEmptyPart
        ? _finiteOnly(features, world)
        : MapLevel(features.featureParts, features.partStarts, null);

    final count = features.length;
    final boxes = Float64List(4 * count);
    var west = 180.0, south = 90.0, east = -180.0, north = -90.0;
    for (var f = 0; f < count; f++) {
      var left = double.infinity, top = double.infinity, right = -double.infinity, bottom = -double.infinity;
      if (features.kindOf(f) != MapFeatureKind.empty) {
        for (var p = full.featureParts[f]; p < full.featureParts[f + 1]; p++) {
          for (var i = full.partStarts[p]; i < full.partStarts[p + 1]; i++) {
            final v = full.vertexAt(i);
            left = math.min(left, world[2 * v]);
            top = math.min(top, world[2 * v + 1]);
            right = math.max(right, world[2 * v]);
            bottom = math.max(bottom, world[2 * v + 1]);
            west = math.min(west, coordinates[2 * v]);
            south = math.min(south, coordinates[2 * v + 1]);
            east = math.max(east, coordinates[2 * v]);
            north = math.max(north, coordinates[2 * v + 1]);
          }
        }
      }
      boxes
        ..[4 * f] = left
        ..[4 * f + 1] = top
        ..[4 * f + 2] = right
        ..[4 * f + 3] = bottom;
    }

    final levels = List<MapLevel>.filled(mapLevelZooms.length, full);
    var finer = full;
    for (var at = mapLevelZooms.length - 1; at >= 0; at--) {
      final tolerance = 1 / (mapTileSize * (1 << mapLevelZooms[at]));
      final simpler = _simplify(features, world, boxes, finer, tolerance);
      // A copy that saves little isn't worth its room.
      if (simpler.vertexCount * 4 < finer.vertexCount * 3) finer = simpler;
      levels[at] = finer;
    }
    final (:ringGroup, :overlapping, :backward) = _sortRings(features, world);
    return MapPreparedLayer._(
      features,
      world,
      boxes,
      MapFeatureIndex(boxes),
      full,
      levels,
      west <= east && south <= north
          ? MapBounds.tryOf(math.max(-180, west), math.max(-90, south), math.min(180, east), math.min(90, north))
          : null,
      ringGroup,
      overlapping,
      backward,
      labelAnchors(
        world,
        count,
        features.kindOf,
        full.featureParts,
        full.partStarts,
        full.vertexAt,
        // A level's parts aren't the features' where an empty one was left out.
        ringGroup == null ? null : (p) => ringGroup[_partOf(features, full.vertexAt(full.partStarts[p]))],
      ),
    );
  }

  final MapFeatures features;

  /// Each vertex in Web Mercator, x and y; NaN for one that is no number.
  final Float64List world;

  /// West, north, east and south of each feature in Web Mercator; the first
  /// over the third for one without a place.
  final Float64List boxes;

  final MapFeatureIndex index;
  final MapLevel full;
  final List<MapLevel> levels;

  /// Null when nothing has a place.
  final MapBounds? bounds;

  /// For each ring of an area with several, the part of the outline it is filled
  /// with: see [ringGroups]. -1 for the rings of an area where that isn't worked
  /// out, or where a ring crosses itself: they are filled together by even and
  /// odd. Null without an area of several.
  final Int32List? ringGroup;

  /// The areas whose outlines overlap. They are filled by winding, outlines one
  /// way round and holes the other, so that all the ground of each outline shows.
  final Set<int> overlapping;

  /// For each ring of such an area, 1 where it is gone through from its end to
  /// run the right way. Null without such an area.
  final Uint8List? backward;

  /// Where each feature's label goes, x and y in Web Mercator: [labelAnchors].
  final Float64List anchors;

  /// The part of the features that has vertex [v].
  int partOfVertex(int v) => _partOf(features, v);

  /// The group of the ring that has vertex [v], of an area with several.
  int groupOfVertex(int v) => ringGroup?[partOfVertex(v)] ?? -1;

  MapLevel levelFor(double zoom) {
    for (var at = 0; at < levels.length; at++) {
      if (zoom <= mapLevelZooms[at]) return levels[at];
    }
    return full;
  }

  /// Where feature [f] is, to zoom to it.
  MapBounds? boundsOf(int f) {
    if (f < 0 || f >= features.length || !(boxes[4 * f] <= boxes[4 * f + 2])) return null;
    return MapBounds.tryOf(
      longitudeOfMercator(boxes[4 * f]),
      latitudeOfMercator(boxes[4 * f + 3]),
      longitudeOfMercator(boxes[4 * f + 2]),
      latitudeOfMercator(boxes[4 * f + 1]),
    );
  }

  /// About all the bytes this keeps in memory.
  late final int heldBytes = () {
    var bytes = features.heldBytes + world.lengthInBytes + boxes.lengthInBytes + anchors.lengthInBytes + index.heldBytes;
    // A level can share its lists with another, or with the features.
    final counted = <Object>{features.featureParts, features.partStarts};
    for (final level in [full, ...levels]) {
      for (final list in [level.featureParts, level.partStarts, level.vertices]) {
        if (list != null && counted.add(list)) bytes += list.lengthInBytes;
      }
    }
    bytes += (ringGroup?.lengthInBytes ?? 0) + (backward?.lengthInBytes ?? 0) + 8 * overlapping.length;
    for (final field in features.fields) {
      bytes += 32 + 2 * field.name.length;
    }
    return bytes;
  }();
}

int _partOf(MapFeatures features, int v) {
  var low = 0, high = features.partStarts.length;
  while (low < high) {
    final middle = (low + high) >> 1;
    if (features.partStarts[middle] <= v) {
      low = middle + 1;
    } else {
      high = middle;
    }
  }
  return low - 1;
}

({Int32List? ringGroup, Set<int> overlapping, Uint8List? backward}) _sortRings(MapFeatures features, Float64List world) {
  Int32List? groups;
  Uint8List? backward;
  final overlapping = <int>{};
  // One cap on the work, whatever the number of areas.
  final meter = MapReadMeter();
  final parts = features.partStarts.length - 1;
  for (var f = 0; f < features.length; f++) {
    final first = features.featureParts[f], end = features.featureParts[f + 1];
    if (features.kindOf(f) != MapFeatureKind.polygon || end - first < 2) continue;
    final all = groups ??= Int32List(parts);
    final sorting = ringGroups(features.coordinates, features.partStarts, first, end, all, meter);
    // A ring that crosses itself has no inside to sort by: by even and odd, the
    // map draws and clicks the same.
    if (sorting == null || sorting.isCrossing) {
      all.fillRange(first, end, -1);
      continue;
    }
    if (!sorting.isOverlapping) continue;
    overlapping.add(f);
    final turned = backward ??= Uint8List(parts);
    for (var p = first; p < end; p++) {
      // Which way the ring runs as it is drawn.
      final start = features.partStarts[p], stop = features.partStarts[p + 1];
      var sum = 0.0;
      for (var v = start; v < stop; v++) {
        final next = v + 1 < stop ? v + 1 : start;
        sum += (world[2 * next] - world[2 * v]) * (world[2 * next + 1] + world[2 * v + 1] - 2 * world[2 * start + 1]);
      }
      turned[p] = (sum > 0) != (all[p] == p) ? 1 : 0;
    }
  }
  return (ringGroup: groups, overlapping: overlapping, backward: backward);
}

MapLevel _finiteOnly(MapFeatures features, Float64List world) {
  final featureParts = Int32List(features.length + 1);
  final partStarts = <int>[0];
  final vertices = <int>[];
  for (var f = 0; f < features.length; f++) {
    for (var p = features.featureParts[f]; p < features.featureParts[f + 1]; p++) {
      for (var v = features.partStarts[p]; v < features.partStarts[p + 1]; v++) {
        if (!world[2 * v].isNaN) vertices.add(v);
      }
      if (vertices.length > partStarts.last) partStarts.add(vertices.length);
    }
    featureParts[f + 1] = partStarts.length - 1;
  }
  return MapLevel(featureParts, Int32List.fromList(partStarts), Int32List.fromList(vertices));
}

/// [from] with vertices closer than [tolerance] to the last one kept left out.
/// Each part keeps its first, its last and the ones farthest to each side, so
/// its box stays: a hole never grows over its outline's. What is smaller than
/// two pixels becomes a dot, one for each place. It takes one pass, whatever
/// the file.
MapLevel _simplify(MapFeatures features, Float64List world, Float64List boxes, MapLevel from, double tolerance) {
  final featureParts = Int32List(features.length + 1);
  final partStarts = Int32List(from.partStarts.length);
  final vertices = Int32List(from.vertexCount);
  var parts = 0, used = 0;
  void keep(int v) => vertices[used++] = v;
  void close() => partStarts[++parts] = used;

  for (var f = 0; f < features.length; f++) {
    final first = from.featureParts[f], end = from.featureParts[f + 1];
    final kind = features.kindOf(f);
    if (first < end && kind == MapFeatureKind.point) {
      for (var p = first; p < end; p++) {
        for (var i = from.partStarts[p]; i < from.partStarts[p + 1]; i++) {
          keep(from.vertexAt(i));
        }
        close();
      }
    } else if (first < end) {
      final small = math.max(boxes[4 * f + 2] - boxes[4 * f], boxes[4 * f + 3] - boxes[4 * f + 1]) < 2 * tolerance;
      // Which parts are large enough to have a shape.
      final large = <int>{};
      if (!small) {
        for (var p = first; p < end; p++) {
          if (_extent(world, from, p) >= 2 * tolerance) large.add(p);
        }
      }
      // A line's small parts stay as dots, and so do all the parts of what has
      // no large one; a small hole or island beside a large ring goes.
      final keepsSmall = large.isEmpty || kind == MapFeatureKind.line;
      var x = double.infinity, y = double.infinity;
      for (var p = first; p < end; p++) {
        if (large.contains(p)) {
          _simplifyPart(world, from, p, tolerance, keep);
          close();
        } else if (keepsSmall) {
          final v = from.vertexAt(from.partStarts[p]);
          if ((world[2 * v] - x).abs() < tolerance && (world[2 * v + 1] - y).abs() < tolerance) continue;
          x = world[2 * v];
          y = world[2 * v + 1];
          keep(v);
          close();
          // A small feature is one dot.
          if (small) break;
        }
      }
    }
    featureParts[f + 1] = parts;
  }
  return MapLevel(
    featureParts,
    Int32List.fromList(Int32List.sublistView(partStarts, 0, parts + 1)),
    Int32List.fromList(Int32List.sublistView(vertices, 0, used)),
  );
}

/// The larger of a part's width and height.
double _extent(Float64List world, MapLevel level, int part) {
  var left = double.infinity, top = double.infinity, right = -double.infinity, bottom = -double.infinity;
  for (var i = level.partStarts[part]; i < level.partStarts[part + 1]; i++) {
    final v = level.vertexAt(i);
    left = math.min(left, world[2 * v]);
    top = math.min(top, world[2 * v + 1]);
    right = math.max(right, world[2 * v]);
    bottom = math.max(bottom, world[2 * v + 1]);
  }
  return math.max(right - left, bottom - top);
}

void _simplifyPart(Float64List world, MapLevel from, int part, double tolerance, void Function(int v) keep) {
  final start = from.partStarts[part], end = from.partStarts[part + 1];
  var west = start, north = start, east = start, south = start;
  for (var i = start + 1; i < end; i++) {
    final v = from.vertexAt(i);
    if (world[2 * v] < world[2 * from.vertexAt(west)]) west = i;
    if (world[2 * v] > world[2 * from.vertexAt(east)]) east = i;
    if (world[2 * v + 1] < world[2 * from.vertexAt(north) + 1]) north = i;
    if (world[2 * v + 1] > world[2 * from.vertexAt(south) + 1]) south = i;
  }
  var x = double.infinity, y = double.infinity;
  for (var i = start; i < end; i++) {
    final v = from.vertexAt(i);
    final isKept =
        i == end - 1 ||
        i == west ||
        i == east ||
        i == north ||
        i == south ||
        (world[2 * v] - x).abs() > tolerance ||
        (world[2 * v + 1] - y).abs() > tolerance;
    if (!isKept) continue;
    x = world[2 * v];
    y = world[2 * v + 1];
    keep(v);
  }
}
