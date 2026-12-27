// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'map_camera.dart';
import 'map_features.dart';
import 'map_prepared.dart';
import 'map_scene.dart';

/// What takes the shapes of a drawing. Coordinates are logical pixels from the
/// view's top left, already cut to the area that is drawn, so they stay small
/// enough for 32 bits.
abstract interface class MapDrawSink {
  /// A line or an area starts. Areas are filled by the even-odd rule, so a ring
  /// inside another is a hole; with [byWinding] by the non-zero rule, for one
  /// whose outlines overlap. With [fillOnly] the area gets no outline here: its
  /// outline follows as a line.
  void begin(MapStyle style, MapFeatureKind kind, {bool fillOnly = false, bool byWinding = false});
  void moveTo(double x, double y);
  void lineTo(double x, double y);
  void close();
  void end();

  /// A point, or what is too small for a shape.
  void dot(double x, double y, MapStyle style, MapFeatureKind kind);
}

/// How far past the drawn area shapes are cut, so that no cut edge shows.
const double _bleed = 16;

/// A line or an area smaller than this each way is drawn as a dot.
const double _leastShape = 2;

/// What a feature costs besides its vertices: it is a call to the canvas.
const int _featureCost = 4;

/// The drawing of the layers for a camera, done in as many steps as it takes.
final class MapDrawJob {
  /// Draws what is in the view and [marginX], [marginY] around it. With [only],
  /// that feature of the one layer and nothing else.
  MapDrawJob(this.camera, this.layers, {this.marginX = 0, this.marginY = 0, this.only}) {
    _work = _walk().iterator;
  }

  final MapCamera camera;
  final List<MapSceneLayer> layers;
  final double marginX;
  final double marginY;
  final int? only;

  /// Vertices and features visited, for the tests that count work.
  int vertices = 0;
  int features = 0;

  late final Iterator<int> _work;
  late MapDrawSink _sink;
  bool _done = false;

  /// Does at most about [budget] units of work, a vertex being one. Whether all
  /// is drawn. The same [sink] is given each time.
  bool step(int budget, MapDrawSink sink) {
    _sink = sink;
    var spent = 0;
    while (!_done && spent < budget) {
      if (!_work.moveNext()) {
        _done = true;
      } else {
        spent += _work.current;
      }
    }
    return _done;
  }

  // Yields the cost of each thing it has done, and stops there.
  Iterable<int> _walk() sync* {
    if (camera.isEmpty || camera.scale <= 0) return;
    final scale = camera.scale, halfW = camera.width / 2, halfH = camera.height / 2;
    final left = -marginX - _bleed, right = camera.width + marginX + _bleed;
    final top = -marginY - _bleed, bottom = camera.height + marginY + _bleed;
    final west = camera.centerX + (left - halfW) / scale, east = camera.centerX + (right - halfW) / scale;
    final north = camera.centerY + (top - halfH) / scale, south = camera.centerY + (bottom - halfH) / scale;
    final ring = _RingClip(left, top, right, bottom);

    for (final layer in layers) {
      final prepared = layer.prepared, world = prepared.world;
      final level = prepared.levelFor(camera.zoom);
      final Int32List found;
      if (only case final one?) {
        final has =
            one >= 0 && one < prepared.features.length && prepared.boxes[4 * one] <= prepared.boxes[4 * one + 2];
        found = has ? (Int32List(1)..[0] = one) : Int32List(0);
      } else {
        found = prepared.index.query(west, north, east, south);
      }
      // Relative to the camera while they are still 64 bits.
      double x(int v) => (world[2 * v] - camera.centerX) * scale + halfW;
      double y(int v) => (world[2 * v + 1] - camera.centerY) * scale + halfH;

      for (final f in found) {
        features++;
        final kind = prepared.features.kindOf(f);
        final style = layer.styleOf(f);
        var open = false;
        var first = level.featureParts[f];
        // Under two pixels, whatever its vertices: one dot for all of them.
        final boxes = prepared.boxes;
        if (kind != MapFeatureKind.point &&
            first < level.featureParts[f + 1] &&
            (boxes[4 * f + 2] - boxes[4 * f]) * scale < _leastShape &&
            (boxes[4 * f + 3] - boxes[4 * f + 1]) * scale < _leastShape) {
          vertices++;
          final v = level.vertexAt(level.partStarts[first]), px = x(v), py = y(v);
          if (px >= left && px <= right && py >= top && py <= bottom) _sink.dot(px, py, style, kind);
          first = level.featureParts[f + 1];
          yield 1;
        }
        final last = level.featureParts[f + 1];
        final from = first < last ? level.partStarts[first] : 0, to = first < last ? level.partStarts[last] : 0;
        final area = kind == MapFeatureKind.polygon;
        // Too many vertices for one path that is filled and stroked.
        final isLarge = area && to - from > mapPathMost;
        final byWinding = area && prepared.overlapping.contains(f);
        // Where part [p] is gone through from: its end, for a ring that must run
        // the other way.
        bool isBackward(int p) =>
            byWinding && prepared.backward![prepared.partOfVertex(level.vertexAt(level.partStarts[p]))] == 1;
        if (isLarge) {
          // The fill alone. A hole goes in one path with its outline, and no
          // ring is left out. A group over mapPathMost has its path to itself:
          // each of its rings then holds at most that many vertices in view
          // and those outside, so the area's own vertices bound it. Outlines
          // that overlap are filled twice where they do when they are in
          // different paths.
          final together = <int, List<int>>{};
          for (var p = first; p < last; p++) {
            final start = level.partStarts[p];
            if (level.partStarts[p + 1] - start > 1) {
              (together[prepared.groupOfVertex(level.vertexAt(start))] ??= []).add(p);
            }
            yield 1;
          }
          var held = 0;
          for (final rings in together.values) {
            var size = 0;
            for (final p in rings) {
              size += math.min(level.partStarts[p + 1] - level.partStarts[p], mapPathMost);
            }
            if (open && held + size > mapPathMost) {
              _sink.end();
              open = false;
              held = 0;
              yield _featureCost;
            }
            if (!open) {
              _sink.begin(style, kind, fillOnly: true, byWinding: byWinding);
              open = true;
            }
            held += size;
            for (final p in rings) {
              final start = level.partStarts[p], end = level.partStarts[p + 1];
              // Only a ring that is too large by itself is thinned.
              var thinning = 1;
              if (end - start > mapPathMost) {
                var inside = 0;
                for (var i = start; i < end; i++) {
                  final v = level.vertexAt(i), px = x(v), py = y(v);
                  if (px >= left && px <= right && py >= top && py <= bottom) inside++;
                  vertices++;
                  yield 1;
                }
                thinning = math.max(1, (inside / mapPathMost).ceil());
              }
              var seen = 0;
              final backward = isBackward(p);
              ring.start(_sink);
              for (var i = start; i < end; i++) {
                vertices++;
                final v = level.vertexAt(backward ? start + end - 1 - i : i), px = x(v), py = y(v);
                final isInside = px >= left && px <= right && py >= top && py <= bottom;
                if (!isInside || seen++ % thinning == 0) ring.add(px, py);
                yield 1;
              }
              ring.finish();
            }
          }
          if (open) _sink.end();
          open = false;
        }
        // A large area's outline is a line, which a sink can stroke in pieces.
        final outline = isLarge ? MapFeatureKind.line : kind;
        final isRing = area && !isLarge;
        for (var p = first; p < last; p++) {
          final start = level.partStarts[p], end = level.partStarts[p + 1];
          if (end - start == 1 || kind == MapFeatureKind.point) {
            for (var i = start; i < end; i++) {
              vertices++;
              final v = level.vertexAt(i), px = x(v), py = y(v);
              if (px >= left && px <= right && py >= top && py <= bottom) _sink.dot(px, py, style, kind);
              yield 1;
            }
            continue;
          }
          if (!open) {
            _sink.begin(style, outline, byWinding: byWinding);
            open = true;
          }
          if (isRing) ring.start(_sink);
          var lastX = 0.0, lastY = 0.0;
          var penX = double.nan, penY = double.nan;
          final backward = isRing && isBackward(p);
          for (var i = start; i < end; i++) {
            vertices++;
            final v = level.vertexAt(backward ? start + end - 1 - i : i), px = x(v), py = y(v);
            // Closer than a quarter pixel to the last one changes nothing.
            final isNear = i > start && i < end - 1 && (px - lastX).abs() < 0.25 && (py - lastY).abs() < 0.25;
            if (!isNear) {
              if (isRing) {
                ring.add(px, py);
              } else if (i > start) {
                final cut = _cutSegment(lastX, lastY, px, py, left, top, right, bottom);
                if (cut != null) {
                  final (ax, ay, bx, by) = cut;
                  if (ax != penX || ay != penY) _sink.moveTo(ax, ay);
                  _sink.lineTo(bx, by);
                  penX = bx;
                  penY = by;
                }
              }
              lastX = px;
              lastY = py;
            }
            yield 1;
          }
          if (isRing) ring.finish();
        }
        if (open) _sink.end();
        yield _featureCost;
      }
    }
  }
}

/// The part of a segment inside the rectangle, or null (Liang and Barsky).
(double, double, double, double)? _cutSegment(
  double ax,
  double ay,
  double bx,
  double by,
  double left,
  double top,
  double right,
  double bottom,
) {
  final dx = bx - ax, dy = by - ay;
  var from = 0.0, to = 1.0;
  bool cut(double p, double q) {
    if (p == 0) return q >= 0;
    final t = q / p;
    if (p < 0) {
      if (t > to) return false;
      if (t > from) from = t;
    } else {
      if (t < from) return false;
      if (t < to) to = t;
    }
    return true;
  }

  if (!cut(-dx, ax - left) || !cut(dx, right - ax) || !cut(-dy, ay - top) || !cut(dy, bottom - ay)) return null;
  return (
    from == 0 ? ax : ax + from * dx,
    from == 0 ? ay : ay + from * dy,
    to == 1 ? bx : ax + to * dx,
    to == 1 ? by : ay + to * dy,
  );
}

/// Cuts a ring to the rectangle a vertex at a time (Sutherland and Hodgman), so
/// that a ring of any size can be drawn over many steps.
final class _RingClip {
  _RingClip(double left, double top, double right, double bottom) {
    final out = _RingEnd();
    final below = _Edge(out, isX: false, limit: bottom, isLow: false);
    final above = _Edge(below, isX: false, limit: top, isLow: true);
    final east = _Edge(above, isX: true, limit: right, isLow: false);
    _first = _Edge(east, isX: true, limit: left, isLow: true);
    _out = out;
  }

  late final _RingStage _first;
  late final _RingEnd _out;

  void start(MapDrawSink sink) {
    _out
      ..sink = sink
      ..isEmpty = true;
  }

  void add(double x, double y) => _first.add(x, y);
  void finish() => _first.finish();
}

abstract interface class _RingStage {
  void add(double x, double y);
  void finish();
}

final class _Edge implements _RingStage {
  _Edge(this.next, {required this.isX, required this.limit, required this.isLow});

  final _RingStage next;
  final bool isX;
  final double limit;
  final bool isLow;

  double _firstX = 0, _firstY = 0, _x = 0, _y = 0;
  bool _has = false;

  bool _inside(double x, double y) {
    final value = isX ? x : y;
    return isLow ? value >= limit : value <= limit;
  }

  void _edgeTo(double x, double y) {
    if (_inside(x, y) == _inside(_x, _y)) return;
    if (isX) {
      next.add(limit, _y + (y - _y) * (limit - _x) / (x - _x));
    } else {
      next.add(_x + (x - _x) * (limit - _y) / (y - _y), limit);
    }
  }

  @override
  void add(double x, double y) {
    if (_has) {
      _edgeTo(x, y);
    } else {
      _firstX = x;
      _firstY = y;
      _has = true;
    }
    _x = x;
    _y = y;
    if (_inside(x, y)) next.add(x, y);
  }

  @override
  void finish() {
    if (_has) _edgeTo(_firstX, _firstY);
    _has = false;
    next.finish();
  }
}

final class _RingEnd implements _RingStage {
  late MapDrawSink sink;
  bool isEmpty = true;

  @override
  void add(double x, double y) {
    if (isEmpty) {
      sink.moveTo(x, y);
      isEmpty = false;
    } else {
      sink.lineTo(x, y);
    }
  }

  @override
  void finish() {
    if (!isEmpty) sink.close();
  }
}
