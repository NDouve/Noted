// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'plan_geometry.dart';
import 'plan_items.dart';
import 'plan_walls.dart';

/// A change of every selected point at once: a turn, a shift, a flip or a
/// scale.
typedef PointChange = PlanPoint Function(PlanPoint point);

/// Where the joints of [graph] in [moved] go under [change]. Each is changed
/// as one point, so the wall ends in it stay together, and a T-joint that
/// moved with the wall it is on is put back on that wall when rounding took it
/// off. Null when one can't be.
Map<int, PlanPoint>? moveJoints(WallGraph graph, Set<int> moved, PointChange change) {
  final at = {for (final joint in moved) joint: change(graph.joints[joint]).normalized};
  // The walls that moved whole under each T-joint that did.
  final hosts = <int, Set<int>>{};
  for (var wall = 0; wall < graph.walls.length; wall++) {
    if (!WallEnd.values.every((end) => moved.contains(graph.jointOf(wall, end)))) continue;
    for (final station in graph.stationsOf(wall)) {
      if (moved.contains(station.joint)) (hosts[station.joint!] ??= {}).add(wall);
    }
  }
  bool isOn(PlanPoint point, int host) =>
      isOnSegment(point, at[graph.jointOf(host, WallEnd.a)]!, at[graph.jointOf(host, WallEnd.b)]!);

  // A wall put back can carry a T-joint of its own, so this goes on until none
  // is off.
  for (var round = 0; round < 50; round++) {
    var settled = true;
    hosts.forEach((joint, walls) {
      if (walls.every((host) => isOn(at[joint]!, host))) return;
      settled = false;
      at[joint] = _putBack(at[joint]!, [
        for (final host in walls) (at[graph.jointOf(host, WallEnd.a)]!, at[graph.jointOf(host, WallEnd.b)]!),
      ]);
    });
    if (settled) return at;
  }
  return null;
}

/// The point nearest to [point] that is on every one of [walls], or as good as.
PlanPoint _putBack(PlanPoint point, List<(PlanPoint, PlanPoint)> walls) {
  final (a, b) = walls.first;
  var target = nearestOn(point, a, b);
  if (walls.length > 1) {
    final (c, d) = walls[1];
    final crossing = lineCrossing(a, b, c, d);
    // Two walls almost in line cross far away: not there.
    if (crossing != null && crossing.distanceTo(point) < 0.01) target = crossing;
  }
  double off(PlanPoint from) =>
      walls.map((wall) => from.distanceTo(nearestOn(from, wall.$1, wall.$2))).reduce(math.max);
  final rounded = target.normalized;
  var best = rounded, least = off(rounded);
  // The nearest point can be off one of several walls where one beside it isn't.
  for (var dx = -2; dx <= 2 && least > joinDistance; dx++) {
    for (var dy = -2; dy <= 2; dy++) {
      final near = PlanPoint(rounded.x + dx * touchDistance, rounded.y + dy * touchDistance).normalized;
      if (off(near) >= least) continue;
      best = near;
      least = off(near);
    }
  }
  return best;
}
