// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Where each feature's label goes: on the feature, not in the middle of its
/// box, which for a ring is its hole and for two islands the sea between them.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'map_features.dart';

/// The heights in an area's largest ring that are tried, as parts of its box:
/// the middle first, which stays unless another is clearly wider.
const List<double> _heights = [0.5, 0.3, 0.7, 0.15, 0.85];

/// How much wider another height must be to move the label off an earlier one.
const double _clearly = 1.25;

/// An x and a y in Web Mercator for each feature: inside the largest ring of an
/// area, on the middle vertex of a line's longest part, the first vertex of a
/// point. NaN for a feature without a place. [world] has x and y of each
/// vertex; the parts are a level's, with [vertexAt] naming their vertices.
///
/// It takes a few passes over the vertices, whatever the file.
Float64List labelAnchors(
  Float64List world,
  int count,
  MapFeatureKind Function(int feature) kindOf,
  Int32List featureParts,
  Int32List partStarts,
  int Function(int i) vertexAt, [
  int Function(int part)? groupOf,
]) {
  final anchors = Float64List(2 * count)..fillRange(0, 2 * count, double.nan);
  for (var f = 0; f < count; f++) {
    final first = featureParts[f], end = featureParts[f + 1];
    final kind = kindOf(f);
    if (first >= end || kind == MapFeatureKind.empty) continue;
    var part = first;
    if (kind != MapFeatureKind.point && end - first > 1) {
      var most = -1.0;
      for (var p = first; p < end; p++) {
        final size = kind == MapFeatureKind.line
            ? _length(world, partStarts[p], partStarts[p + 1], vertexAt)
            : _area(world, partStarts[p], partStarts[p + 1], vertexAt);
        // The largest ring is an outline: a hole is smaller than its own.
        if (size > most) {
          most = size;
          part = p;
        }
      }
    }
    final start = partStarts[part], stop = partStarts[part + 1];
    if (kind == MapFeatureKind.polygon) {
      _inside(world, featureParts, partStarts, vertexAt, groupOf, f, part, anchors);
    } else {
      final v = vertexAt(kind == MapFeatureKind.line ? start + (stop - start) ~/ 2 : start);
      anchors[2 * f] = world[2 * v];
      anchors[2 * f + 1] = world[2 * v + 1];
    }
  }
  return anchors;
}

double _length(Float64List world, int start, int stop, int Function(int) vertexAt) {
  var length = 0.0;
  for (var i = start + 1; i < stop; i++) {
    final a = vertexAt(i - 1), b = vertexAt(i);
    final dx = world[2 * b] - world[2 * a], dy = world[2 * b + 1] - world[2 * a + 1];
    length += math.sqrt(dx * dx + dy * dy);
  }
  return length;
}

double _area(Float64List world, int start, int stop, int Function(int) vertexAt) {
  if (stop - start < 3) return 0;
  // From the first vertex, so that a small ring keeps its digits.
  final origin = vertexAt(start);
  final x0 = world[2 * origin], y0 = world[2 * origin + 1];
  var sum = 0.0;
  for (var i = start + 1; i < stop; i++) {
    final a = vertexAt(i - 1), b = vertexAt(i);
    sum += (world[2 * a] - x0) * (world[2 * b + 1] - y0) - (world[2 * b] - x0) * (world[2 * a + 1] - y0);
  }
  return sum.abs();
}

/// The middle of the widest stretch inside ring [largest] and outside its
/// holes, on a few level lines through it.
void _inside(
  Float64List world,
  Int32List featureParts,
  Int32List partStarts,
  int Function(int) vertexAt,
  int Function(int)? groupOf,
  int f,
  int largest,
  Float64List anchors,
) {
  ({double left, double top, double right, double bottom}) boxOf(int p) {
    var left = double.infinity, top = double.infinity, right = -double.infinity, bottom = -double.infinity;
    for (var i = partStarts[p]; i < partStarts[p + 1]; i++) {
      final v = vertexAt(i);
      left = math.min(left, world[2 * v]);
      top = math.min(top, world[2 * v + 1]);
      right = math.max(right, world[2 * v]);
      bottom = math.max(bottom, world[2 * v + 1]);
    }
    return (left: left, top: top, right: right, bottom: bottom);
  }

  final box = boxOf(largest);
  // The largest ring and its holes. Where the rings aren't sorted, what lies
  // within its box: its holes are among these.
  final group = featureParts[f + 1] - featureParts[f] > 1 ? groupOf?.call(largest) ?? -1 : -1;
  final rings = [largest];
  for (var p = featureParts[f]; p < featureParts[f + 1]; p++) {
    if (p == largest) continue;
    if (group >= 0) {
      if (groupOf!(p) == group) rings.add(p);
      continue;
    }
    final other = boxOf(p);
    if (other.left >= box.left && other.right <= box.right && other.top >= box.top && other.bottom <= box.bottom) {
      rings.add(p);
    }
  }
  // Without a stretch, a ring of no height: the middle of its box.
  var best = 0.0, x = (box.left + box.right) / 2, y = (box.top + box.bottom) / 2;
  for (final height in _heights) {
    final line = box.top + (box.bottom - box.top) * height;
    // Where the line crosses the largest ring, and where the others.
    final outline = <double>[], others = <double>[];
    for (final p in rings) {
      final into = p == largest ? outline : others;
      final start = partStarts[p], stop = partStarts[p + 1];
      var a = vertexAt(stop - 1);
      for (var i = start; i < stop; i++) {
        final b = vertexAt(i);
        final ay = world[2 * a + 1], by = world[2 * b + 1];
        if ((ay > line) != (by > line)) {
          into.add(world[2 * a] + (line - ay) / (by - ay) * (world[2 * b] - world[2 * a]));
        }
        a = b;
      }
    }
    outline.sort();
    others.sort();
    // Inside is an odd number of crossings to the left, of all rings together
    // and of the largest one.
    var i = 0, j = 0;
    var from = 0.0;
    while (i < outline.length || j < others.length) {
      final isOutline = j >= others.length || (i < outline.length && outline[i] <= others[j]);
      final at = isOutline ? outline[i] : others[j];
      if (i.isOdd && (i + j).isOdd && at - from > best * _clearly) {
        best = at - from;
        x = (from + at) / 2;
        y = line;
      }
      from = at;
      isOutline ? i++ : j++;
    }
  }
  anchors[2 * f] = x;
  anchors[2 * f + 1] = y;
}
