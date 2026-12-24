// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'map_camera.dart';
import 'map_features.dart';
import 'map_prepared.dart';
import 'map_scene.dart';

/// How near a click is to a feature, within what counts.
const double mapHitRadius = 8;
const double mapTouchHitRadius = 16;

/// A feature under a point; [distance] is in logical pixels, 0 inside an area.
typedef MapHit = ({String layer, int feature, MapFeatureKind kind, double distance});

/// Every feature within [radius] of the point of the view, the one a click
/// takes first: points before lines before areas, then the topmost layer, then
/// the nearest, then the one drawn last. It measures the file's own geometry,
/// whatever is drawn.
List<MapHit> hitTestMap(
  List<MapSceneLayer> layers,
  MapCamera camera,
  double x,
  double y, {
  double radius = mapHitRadius,
}) {
  if (camera.isEmpty || !x.isFinite || !y.isFinite || !(radius >= 0 && radius.isFinite)) return const [];
  final scale = camera.scale;
  final px = camera.worldX(x), py = camera.worldY(y), reach = radius / scale;
  final found = <({MapHit hit, int place})>[];
  for (final (place, layer) in layers.indexed) {
    final prepared = layer.prepared;
    for (final f in prepared.index.query(px - reach, py - reach, px + reach, py + reach)) {
      final kind = prepared.features.kindOf(f);
      final distance = _distance(prepared, f, kind, px, py);
      if (distance <= reach) {
        found.add((hit: (layer: layer.id, feature: f, kind: kind, distance: distance * scale), place: place));
      }
    }
  }
  found.sort((a, b) {
    var order = a.hit.kind.index - b.hit.kind.index;
    if (order == 0) order = b.place - a.place;
    if (order == 0) order = a.hit.distance.compareTo(b.hit.distance);
    return order == 0 ? b.hit.feature - a.hit.feature : order;
  });
  return [for (final entry in found) entry.hit];
}

/// The distance in Web Mercator from the point to feature [f].
double _distance(MapPreparedLayer prepared, int f, MapFeatureKind kind, double px, double py) {
  final level = prepared.full, world = prepared.world;
  var best = double.infinity;
  var isInside = false;
  for (var p = level.featureParts[f]; p < level.featureParts[f + 1]; p++) {
    final start = level.partStarts[p], end = level.partStarts[p + 1];
    var ax = 0.0, ay = 0.0;
    for (var i = start; i < end; i++) {
      final v = level.vertexAt(i), bx = world[2 * v] - px, by = world[2 * v + 1] - py;
      if (kind == MapFeatureKind.point || end - start == 1) {
        best = math.min(best, bx * bx + by * by);
      } else if (i > start) {
        final dx = bx - ax, dy = by - ay, length = dx * dx + dy * dy;
        final t = length == 0 ? 0.0 : (-(ax * dx + ay * dy) / length).clamp(0.0, 1.0);
        final nx = ax + t * dx, ny = ay + t * dy;
        best = math.min(best, nx * nx + ny * ny);
        // Even and odd over all rings, so a hole is outside.
        if (kind == MapFeatureKind.polygon && (ay > 0) != (by > 0) && ax - ay * dx / dy > 0) isInside = !isInside;
      }
      ax = bx;
      ay = by;
    }
  }
  return isInside ? 0 : math.sqrt(best);
}
