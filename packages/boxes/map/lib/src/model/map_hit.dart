// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'map_camera.dart';
import 'map_features.dart';
import 'map_limits.dart' show MapReadMeter;
import 'map_prepared.dart';
import 'map_scene.dart';

/// How near a click is to a feature, within what counts.
const double mapHitRadius = 8;
const double mapTouchHitRadius = 16;

/// The most features one click gives: what a user can go through by clicking.
const int mapMostHits = 50;

/// A feature under a point; [distance] is in logical pixels, 0 inside an area.
typedef MapHit = ({String layer, int feature, MapFeatureKind kind, double distance});

/// The [most] first features within [radius] of the point of the view, the one a
/// click takes first: points before lines before areas, then the topmost layer,
/// then the nearest, then the one drawn last. It measures the file's own
/// geometry, whatever is drawn. [meter] counts the features measured and the
/// places compared to order them.
List<MapHit> hitTestMap(
  List<MapSceneLayer> layers,
  MapCamera camera,
  double x,
  double y, {
  double radius = mapHitRadius,
  int most = mapMostHits,
  MapReadMeter? meter,
}) {
  if (camera.isEmpty || !x.isFinite || !y.isFinite || !(radius >= 0 && radius.isFinite) || most <= 0) return const [];
  final scale = camera.scale;
  final px = camera.worldX(x), py = camera.worldY(y), reach = radius / scale;
  final best = <({MapHit hit, int place})>[];

  // Negative when [a] comes before [b].
  int compare(({MapHit hit, int place}) a, ({MapHit hit, int place}) b) {
    meter?.steps++;
    var order = a.hit.kind.index - b.hit.kind.index;
    if (order == 0) order = b.place - a.place;
    if (order == 0) order = a.hit.distance.compareTo(b.hit.distance);
    return order == 0 ? b.hit.feature - a.hit.feature : order;
  }

  // The topmost layer and the last feature first: what comes later seldom gets
  // in, and often needn't be measured.
  for (var place = layers.length - 1; place >= 0; place--) {
    final layer = layers[place], prepared = layer.prepared;
    final found = prepared.index.query(px - reach, py - reach, px + reach, py + reach);
    for (var i = found.length - 1; i >= 0; i--) {
      final f = found[i], kind = prepared.features.kindOf(f);
      if (best.length == most) {
        final worst = best.last;
        if (kind.index > worst.hit.kind.index) continue;
        if (kind == worst.hit.kind && place < worst.place) continue;
        // Nothing is nearer than inside.
        if (kind == worst.hit.kind && place == worst.place && worst.hit.distance == 0) continue;
      }
      meter?.steps++;
      final distance = _distance(prepared, f, kind, px, py);
      if (!(distance <= reach)) continue;
      final entry = (hit: (layer: layer.id, feature: f, kind: kind, distance: distance * scale), place: place);
      if (best.length == most && compare(entry, best.last) > 0) continue;
      var low = 0, high = best.length;
      while (low < high) {
        final middle = (low + high) >> 1;
        if (compare(entry, best[middle]) < 0) {
          high = middle;
        } else {
          low = middle + 1;
        }
      }
      best.insert(low, entry);
      if (best.length > most) best.removeLast();
    }
  }
  return [for (final entry in best) entry.hit];
}

/// The distance in Web Mercator from the point to feature [f].
double _distance(MapPreparedLayer prepared, int f, MapFeatureKind kind, double px, double py) {
  final level = prepared.full, world = prepared.world;
  var best = double.infinity;
  // The outlines that hold the point an odd number of times, counted with their
  // holes: it is in the area when there is one. Rings that aren't sorted count
  // together.
  final odd = <int>{};
  for (var p = level.featureParts[f]; p < level.featureParts[f + 1]; p++) {
    final start = level.partStarts[p], end = level.partStarts[p + 1];
    var isOdd = false;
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
        if (kind == MapFeatureKind.polygon && (ay > 0) != (by > 0) && ax - ay * dx / dy > 0) isOdd = !isOdd;
      }
      ax = bx;
      ay = by;
    }
    if (isOdd) {
      final group = level.featureParts[f + 1] - level.featureParts[f] > 1
          ? prepared.groupOfVertex(level.vertexAt(start))
          : -1;
      if (!odd.remove(group)) odd.add(group);
    }
  }
  return odd.isNotEmpty ? 0 : math.sqrt(best);
}
