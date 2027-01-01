// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math' as math;

import 'plan_geometry.dart';
import 'plan_items.dart';
import 'plan_limits.dart';

/// How many pairs of walls were tested, for the tests that count work.
int debugSegmentTests = 0;

/// How many pairs of wall ends were compared, for the same tests.
int debugEndTests = 0;

/// A place where another wall meets a wall between its ends.
final class WallStation {
  const WallStation(this.distance, this.other, this.joint);

  /// From the wall's `a`.
  final double distance;

  /// The other wall's index in [WallGraph.walls].
  final int other;

  /// The joint that is on the wall, or null where the two cross.
  final int? joint;
}

/// A closed room: a bounded face of the walls' centerlines.
final class PlanFace {
  PlanFace._(this.key, this.points, this._size);

  /// The ids of the walls along its boundary, counter-clockwise, in the
  /// rotation that comes first. The same walls the other way round are another
  /// room.
  final List<String> key;

  /// The corners, one where each wall of [key] begins.
  final List<PlanPoint> points;

  final double _size;

  /// Whether another loop of walls is inside it, apart from its boundary.
  bool get ambiguous => _ambiguous;
  bool _ambiguous = false;

  /// The centerline area in square meters; null when [ambiguous].
  double? get area => ambiguous ? null : _size;

  /// The length of the boundary in meters; null when [ambiguous].
  double? get perimeter => ambiguous ? null : ringLength(points);

  /// Where its name is drawn.
  late final PlanPoint labelPoint = pointInside(points).normalized;

  bool contains(PlanPoint point) => ringContains(points, point);
}

/// Two walls that lie on each other, by index.
typedef WallPair = ({int first, int second});

/// What a list of walls makes: joints, crossings and closed faces. Worked out
/// once, never stored, and a wall is never split in the data.
///
/// A file can hold any walls. Past a cap the work stops, see [overCap].
final class WallGraph {
  WallGraph(Iterable<PlanWall> walls) : walls = List.unmodifiable(walls);

  final List<PlanWall> walls;

  /// The cap the walls are over, or null. There are no [faces] then, and the
  /// meetings are the ones found before the check stopped: none of more than
  /// [PlanLimits.walls] walls.
  PlanRefusalReason? get overCap => _isOverFull ? PlanRefusalReason.tooManyWalls : _meetings.overCap;

  bool get _isOverFull => walls.length > PlanLimits.walls;

  late final Map<String, int> _indexes = {for (final (i, wall) in walls.indexed) wall.id: i};

  /// The index of the wall with [id].
  int? indexOf(String id) => _indexes[id];

  // Joints

  /// The joint of every wall end: `a` of wall i at 2i, `b` at 2i + 1.
  late final List<int> _jointOf = _joinEnds();
  final List<PlanPoint> _joints = [];

  int jointOf(int wall, WallEnd end) => _jointOf[2 * wall + end.index];

  /// Where each joint is.
  List<PlanPoint> get joints {
    _jointOf;
    return _joints;
  }

  List<int> _joinEnds() {
    final ends = [
      for (final wall in walls) ...[wall.a, wall.b],
    ];
    // Too many to compare: each is a joint of its own.
    if (_isOverFull) {
      _joints.addAll(ends);
      return [for (var i = 0; i < ends.length; i++) i];
    }
    final parent = [for (var i = 0; i < ends.length; i++) i];
    int root(int i) {
      while (parent[i] != i) {
        i = parent[i] = parent[parent[i]];
      }
      return i;
    }

    // Each end looks for others in its own cell and the ones around it.
    const cell = 4 * touchDistance;
    final cells = <(double, double), List<int>>{};
    for (final (i, end) in ends.indexed) {
      final column = (end.x / cell).floorToDouble(), row = (end.y / cell).floorToDouble();
      for (var dx = -1; dx <= 1; dx++) {
        for (var dy = -1; dy <= 1; dy++) {
          for (final other in cells[(column + dx, row + dy)] ?? const <int>[]) {
            debugEndTests++;
            if (end.distanceTo(ends[other]) > joinDistance) continue;
            // The lower index stays the root, so the order is the walls' own.
            final a = root(i), b = root(other);
            parent[math.max(a, b)] = math.min(a, b);
          }
        }
      }
      (cells[(column, row)] ??= []).add(i);
    }
    final numbers = <int, int>{};
    return [
      for (var i = 0; i < ends.length; i++)
        numbers.putIfAbsent(root(i), () {
          _joints.add(ends[root(i)]);
          return _joints.length - 1;
        }),
    ];
  }

  // Meetings of two walls

  late final _Meetings _meetings = _Meetings(this);

  bool isOutOfBounds(int wall) => [walls[wall].a, walls[wall].b].any(isPointOutOfBounds);

  bool isTooShort(int wall) => walls[wall].length < PlanLimits.wallLength - 1e-9;

  List<WallPair> get overlaps => _meetings.overlaps;

  /// Where other walls meet [wall] between its ends.
  List<WallStation> stationsOf(int wall) => _meetings.stations[wall];

  /// The wall crossings and T-joints.
  int get crossingCount => _meetings.count;

  // Faces

  /// The closed rooms; none when the walls are [overCap].
  late final List<PlanFace> faces = overCap == null ? _FaceFinder(this).find() : const [];

  /// The smallest face around [point].
  PlanFace? faceAt(PlanPoint point) {
    PlanFace? smallest;
    for (final face in faces) {
      if (face.contains(point) && (smallest == null || face._size < smallest._size)) smallest = face;
    }
    return smallest;
  }

  late final Map<String, List<PlanFace>> _facesByKey = () {
    final byKey = <String, List<PlanFace>>{};
    for (final face in faces) {
      (byKey[keyText(face.key)] ??= []).add(face);
    }
    return byKey;
  }();

  /// The only face with [key].
  PlanFace? faceOf(List<String> key) => switch (_facesByKey[keyText(key)]) {
    [final face] => face,
    _ => null,
  };
}

/// How many keys were written as text, for the tests that count work.
int debugKeyTexts = 0;

/// A face's key as one text. An id can be long, so work it out once for a face.
String keyText(List<String> key) {
  debugKeyTexts++;
  return jsonEncode(key);
}

bool isPointOutOfBounds(PlanPoint point) =>
    !(point.x.abs() <= PlanLimits.coordinate && point.y.abs() <= PlanLimits.coordinate);

/// Every pair of walls that touch, cross or lie on each other. Walls out of
/// bounds or too short take no part. It stops as soon as there are too many.
final class _Meetings {
  _Meetings(this.graph) {
    if (graph._isOverFull) return;
    final walls = graph.walls;
    final order = [
      for (var i = 0; i < walls.length; i++)
        if (!graph.isOutOfBounds(i) && !graph.isTooShort(i)) i,
    ]..sort((i, j) => _left(walls[i]).compareTo(_left(walls[j])));
    for (var p = 0; p < order.length; p++) {
      final right = math.max(walls[order[p]].a.x, walls[order[p]].b.x) + joinDistance;
      for (var q = p + 1; q < order.length && _left(walls[order[q]]) <= right; q++) {
        _test(math.min(order[p], order[q]), math.max(order[p], order[q]));
        if (overCap != null) return;
      }
    }
  }

  final WallGraph graph;

  final List<WallPair> overlaps = [];
  late final List<List<WallStation>> stations = List.generate(graph.walls.length, (_) => []);
  final Set<(int joint, int host)> _tJoints = {};
  final List<(int, int, PlanPoint)> crossings = [];

  int get count => _tJoints.length + crossings.length;

  PlanRefusalReason? get overCap => count > PlanLimits.crossings
      ? PlanRefusalReason.tooManyCrossings
      : overlaps.length > PlanLimits.problems
      ? PlanRefusalReason.tooManyProblems
      : null;

  static double _left(PlanWall wall) => math.min(wall.a.x, wall.b.x);

  void _test(int i, int j) {
    debugSegmentTests++;
    final first = graph.walls[i], second = graph.walls[j];
    if (math.max(first.a.y, first.b.y) + joinDistance < math.min(second.a.y, second.b.y) ||
        math.max(second.a.y, second.b.y) + joinDistance < math.min(first.a.y, first.b.y)) {
      return;
    }
    // The ends of one that are on the other.
    final touches = [
      for (final end in WallEnd.values)
        if (isOnSegment(second.end(end), first.a, first.b)) (wall: j, end: end, host: i, at: second.end(end)),
      for (final end in WallEnd.values)
        if (isOnSegment(first.end(end), second.a, second.b)) (wall: i, end: end, host: j, at: first.end(end)),
    ];
    if (touches.isEmpty) {
      _cross(i, j);
      return;
    }
    // Two walls that aren't on one line touch in one place.
    if (touches.any((touch) => touch.at.distanceTo(touches.first.at) > 4 * joinDistance)) {
      overlaps.add((first: i, second: j));
      return;
    }
    for (final a in WallEnd.values) {
      for (final b in WallEnd.values) {
        if (graph.jointOf(i, a) == graph.jointOf(j, b)) return;
      }
    }
    // Two ends a hair from each other are each on the other's wall: one T-joint.
    final touch = touches.first;
    final joint = graph.jointOf(touch.wall, touch.end), host = graph.walls[touch.host];
    _tJoints.add((joint, touch.host));
    stations[touch.host].add(WallStation(host.a.distanceTo(nearestOn(touch.at, host.a, host.b)), touch.wall, joint));
  }

  void _cross(int i, int j) {
    final a = graph.walls[i].a, b = graph.walls[i].b, c = graph.walls[j].a, d = graph.walls[j].b;
    final along = b - a, other = d - c;
    if (along.cross(c - a) > 0 == along.cross(d - a) > 0 || other.cross(a - c) > 0 == other.cross(b - c) > 0) return;
    final at = lineCrossing(a, b, c, d);
    if (at == null) return;
    crossings.add((i, j, at));
    stations[i].add(WallStation(a.distanceTo(at), j, null));
    stations[j].add(WallStation(c.distanceTo(at), i, null));
  }
}

/// Walks the bounded faces of the graph the walls make.
final class _FaceFinder {
  _FaceFinder(this.graph) {
    final walls = graph.walls;
    final used = [for (var i = 0; i < walls.length; i++) !graph.isOutOfBounds(i) && !graph.isTooShort(i)];
    for (final pair in graph.overlaps) {
      used[pair.first] = used[pair.second] = false;
    }
    _nodes.addAll(graph.joints);
    final onWall = List.generate(walls.length, (i) => <int, double>{});
    for (var i = 0; i < walls.length; i++) {
      if (!used[i]) continue;
      onWall[i][graph.jointOf(i, WallEnd.a)] = 0;
      onWall[i][graph.jointOf(i, WallEnd.b)] = 1;
    }
    void put(int wall, int node) =>
        onWall[wall].putIfAbsent(node, () => footOf(_nodes[node], walls[wall].a, walls[wall].b));
    for (var i = 0; i < walls.length; i++) {
      if (!used[i]) continue;
      for (final station in graph.stationsOf(i)) {
        if (station.joint != null && used[station.other]) put(i, station.joint!);
      }
    }
    // Two walls meet once, so one that meets i or j elsewhere isn't through
    // their crossing, however near it is there.
    bool takes(int node, int i, int j) => _through[node]!.every(
      (wall) => [i, j].every(
        (other) => wall == other || !onWall[other].keys.any((its) => its != node && onWall[wall].containsKey(its)),
      ),
    );
    final crossingCells = <(double, double), List<int>>{};
    for (final (i, j, at) in graph._meetings.crossings) {
      // Two walls meet once. When a joint is on both, that is the place.
      if (!used[i] || !used[j] || onWall[i].keys.any(onWall[j].containsKey)) continue;
      final node = _crossingNode(at, crossingCells, (node) => takes(node, i, j));
      _through[node]!.addAll([i, j]);
      put(i, node);
      put(j, node);
    }
    for (var i = 0; i < walls.length; i++) {
      final nodes = onWall[i].entries.toList()..sort((a, b) => a.value.compareTo(b.value));
      for (var n = 1; n < nodes.length; n++) {
        _addEdge(i, nodes[n - 1].key, nodes[n].key);
      }
    }
  }

  /// Three walls through one point can cross in three places a hair apart, as
  /// their ends are rounded: those are one.
  static const double _crossingWeld = 5 * touchDistance;

  final WallGraph graph;
  final List<PlanPoint> _nodes = [];

  /// The walls through each crossing.
  final Map<int, Set<int>> _through = {};

  // Half-edges come in pairs, h and h ^ 1, along a wall and back.
  final List<int> _from = [];
  final List<int> _wallOf = [];
  final List<double> _direction = [];

  int _crossingNode(PlanPoint at, Map<(double, double), List<int>> cells, bool Function(int node) takes) {
    const cell = 2 * _crossingWeld;
    final column = (at.x / cell).floorToDouble(), row = (at.y / cell).floorToDouble();
    for (var dx = -1; dx <= 1; dx++) {
      for (var dy = -1; dy <= 1; dy++) {
        for (final node in cells[(column + dx, row + dy)] ?? const <int>[]) {
          if (_nodes[node].distanceTo(at) <= _crossingWeld && takes(node)) return node;
        }
      }
    }
    _nodes.add(at);
    _through[_nodes.length - 1] = {};
    (cells[(column, row)] ??= []).add(_nodes.length - 1);
    return _nodes.length - 1;
  }

  void _addEdge(int wall, int from, int to) {
    // The wall's own direction, which a joint a hair off the wall can't turn.
    final along = graph.walls[wall].b - graph.walls[wall].a;
    _from.addAll([from, to]);
    _wallOf.addAll([wall, wall]);
    _direction.addAll([math.atan2(along.y, along.x), math.atan2(-along.y, -along.x)]);
  }

  List<PlanFace> find() {
    final around = List.generate(_nodes.length, (_) => <int>[]);
    for (var h = 0; h < _from.length; h++) {
      around[_from[h]].add(h);
    }
    // Spurs close nothing.
    final loose = [
      for (var node = 0; node < around.length; node++)
        if (around[node].length == 1) node,
    ];
    while (loose.isNotEmpty) {
      final node = loose.removeLast();
      if (around[node].length != 1) continue;
      final h = around[node].single, other = _from[h ^ 1];
      around[node].clear();
      around[other].remove(h ^ 1);
      if (around[other].length == 1) loose.add(other);
    }
    final next = List.filled(_from.length, -1);
    for (final edges in around) {
      edges.sort((g, h) {
        final turn = _direction[g].compareTo(_direction[h]);
        return turn != 0 ? turn : g.compareTo(h);
      });
      // Arriving along the twin of an edge, the walk leaves by the edge next
      // to it clockwise, which keeps the face on its left.
      for (var i = 0; i < edges.length; i++) {
        next[edges[i] ^ 1] = edges[(i - 1) % edges.length];
      }
    }
    final parts = _parts(around);
    final faces = <(PlanFace, int part)>[];
    final seen = List.filled(_from.length, false);
    for (var start = 0; start < next.length; start++) {
      if (seen[start] || next[start] < 0) continue;
      final walk = <int>[];
      for (var h = start; !seen[h]; h = next[h]) {
        seen[h] = true;
        walk.add(h);
      }
      final face = _faceOf(walk);
      if (face != null) faces.add((face, parts[_from[start]]));
    }
    _markAmbiguous(faces, parts);
    return List.unmodifiable([for (final (face, _) in faces) face]);
  }

  /// The connected part each node is in.
  List<int> _parts(List<List<int>> around) {
    final parts = List.filled(_nodes.length, -1);
    for (var start = 0; start < parts.length; start++) {
      if (parts[start] >= 0 || around[start].isEmpty) continue;
      final open = [start];
      parts[start] = start;
      while (open.isNotEmpty) {
        for (final h in around[open.removeLast()]) {
          final other = _from[h ^ 1];
          if (parts[other] >= 0) continue;
          parts[other] = start;
          open.add(other);
        }
      }
    }
    return parts;
  }

  /// The face to the left of [walk], or null for the outside of a part.
  PlanFace? _faceOf(List<int> walk) {
    final ids = <String>[];
    final corners = <PlanPoint>[];
    for (var i = 0; i < walk.length; i++) {
      final wall = _wallOf[walk[i]];
      // Where a wall only goes on, past a spur or a T-joint, is no corner.
      if (wall == _wallOf[walk[(i - 1) % walk.length]]) continue;
      ids.add(graph.walls[wall].id);
      corners.add(_nodes[_from[walk[i]]]);
    }
    if (corners.length < 3) return null;
    final area = signedArea(corners);
    if (area < 1e-9) return null;
    // The corners turn with the key.
    final start = leastRotationStart(ids);
    List<T> turned<T>(List<T> list) => List.unmodifiable([...list.skip(start), ...list.take(start)]);
    return PlanFace._(turned(ids), turned(corners), area);
  }

  void _markAmbiguous(List<(PlanFace, int)> faces, List<int> parts) {
    // One point of each part that closes a room; a part is all inside a face
    // of another one or all outside.
    final loops = {for (final (_, part) in faces) part};
    if (loops.length < 2) return;
    for (final (face, part) in faces) {
      face._ambiguous = loops.any((loop) => loop != part && face.contains(_nodes[loop]));
    }
  }
}
