// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_files.dart';
import 'raster_support.dart';

/// The corners of the smallest convex shape around [points], in order.
List<(double, double)> _hull(List<(double, double)> points) {
  points.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
  List<(double, double)> half(Iterable<(double, double)> from) {
    final out = <(double, double)>[];
    for (final p in from) {
      while (out.length > 1 && _side(out[out.length - 2], out.last, p) <= 0) {
        out.removeLast();
      }
      out.add(p);
    }
    return out..removeLast();
  }

  return [...half(points), ...half(points.reversed)];
}

double _side((double, double) a, (double, double) b, (double, double) p) =>
    (b.$1 - a.$1) * (p.$2 - a.$2) - (b.$2 - a.$2) * (p.$1 - a.$1);

/// How far [p] is inside [hull]; below 0 outside.
double _inside(List<(double, double)> hull, (double, double) p) {
  var least = double.infinity;
  for (var i = 0; i < hull.length; i++) {
    final a = hull[i], b = hull[(i + 1) % hull.length];
    final length = math.sqrt(math.pow(b.$1 - a.$1, 2) + math.pow(b.$2 - a.$2, 2));
    if (length > 0) least = math.min(least, _side(a, b, p) / length);
  }
  return least;
}

/// A sheet of [cells] by [cells] squares from 0 to 10, its inner corners moved
/// by up to [by] of a square, or to the middles of pixels when there are 4 to a
/// unit.
List<double> _sheet(math.Random random, int cells, double by, {bool onMiddles = false}) {
  final places = [
    for (var i = 0; i <= cells; i++)
      for (var j = 0; j <= cells; j++)
        () {
          double move(int k) {
            if (k == 0 || k == cells) return 10.0 * k / cells;
            final place = 10 * (k + by * (2 * random.nextDouble() - 1)) / cells;
            return onMiddles ? ((4 * place).floor() + 0.5) / 4 : place;
          }

          return (move(i), move(j));
        }(),
  ];
  (double, double) at(int i, int j) => places[i * (cells + 1) + j];
  return [
    for (var i = 0; i < cells; i++)
      for (var j = 0; j < cells; j++)
        for (final corner in [at(i, j), at(i + 1, j), at(i + 1, j + 1), at(i, j), at(i + 1, j + 1), at(i, j + 1)]) ...[
          corner.$1,
          corner.$2,
          random.nextDouble(),
        ],
  ];
}

void main() {
  test('a closed convex shape has no cracks: just its outline is filled', () {
    final random = math.Random(1);
    for (var i = 0; i < 60; i++) {
      double size() => 1 + 9 * random.nextDouble();
      final solid = i.isEven
          ? ellipsoid(3 + random.nextInt(40), 2 + random.nextInt(30), size(), size(), size())
          : fineBox(1 + random.nextInt(9), size(), size(), size());
      final mesh = readStl(binaryStl(solid), ModelLimits.desktop);
      final fit = ModelCamera.fit(boundsOf(mesh)!, turn: randomTurn(random), width: 90, height: 70, margin: 5);
      final camera = ModelCamera(
        turn: fit.turn,
        center: fit.center,
        // Every third is larger than the view.
        span: i % 3 == 0 ? fit.span / 4 : fit.span,
        width: 90,
        height: 70,
      );
      final hull = _hull([
        for (var vertex = 0; vertex < mesh.vertexCount; vertex++)
          () {
            final (:x, :y, depth: _) = camera.toScreen(pointOfVertex(mesh, vertex));
            return (x, y);
          }(),
      ]);
      final raster = drawn(shapeOf(mesh), camera, edges: false);
      for (var y = 0; y < raster.height; y++) {
        for (var x = 0; x < raster.width; x++) {
          final inside = _inside(hull, (x + 0.5, y + 0.5));
          if (inside.abs() < 0.01) continue;
          expect(raster.at(x, y) != 0, inside > 0, reason: 'shape $i at $x, $y');
        }
      }
    }
  });

  test('neighbors share no pixel and leave none out, also with their side on its middle', () {
    final random = math.Random(2);
    for (var i = 0; i < 6; i++) {
      final cells = 3 + i;
      final mesh = soupOf(_sheet(random, cells, 0.2, onMiddles: i.isEven), size: 1);
      final shape = shapeOf(mesh);
      // 40 by 40 pixels, 4 to a unit; turned the sides are at any angle.
      final camera = ModelCamera(
        turn: i < 4 ? ModelTurn.top : ModelTurn.of(0, 0, random.nextDouble(), 1)!,
        center: (x: 5, y: 5, z: 0),
        span: 15,
        width: 60,
        height: 60,
      );
      final keys = {for (final part in mesh.parts) part.key};
      final counts = List.filled(60 * 60, 0);
      final raster = ModelRaster();
      for (final key in keys) {
        raster.draw(shape, camera, 60, 60, hidden: keys.difference({key}), edges: false);
        for (final (at, shade) in raster.shades.indexed) {
          if (shade != 0) counts[at]++;
        }
      }
      if (i < 4) {
        expect(counts.where((count) => count == 1), hasLength(1600), reason: 'sheet $i');
        expect(counts.where((count) => count > 1), isEmpty, reason: 'sheet $i');
      } else {
        expect(counts.where((count) => count == 1), hasLength(closeTo(1600, 8)), reason: 'sheet $i');
        expect(counts.where((count) => count > 1), isEmpty, reason: 'sheet $i');
      }
    }
  });

  test('neighbors whose corners are far outside leave no crack', () {
    final random = math.Random(4);
    for (var i = 0; i < 200; i++) {
      // Two triangles on the diagonal of a sheet, and views of its middle.
      final size = math.pow(10, 1 + random.nextInt(30)).toDouble();
      final wide = size * (0.2 + random.nextDouble());
      final mesh = soupOf([
        for (final (x, y) in [(-1, -1), (1, -1), (1, 1), (-1, -1), (1, 1), (-1, 1)]) ...[
          x * size,
          y * wide,
          x * size * 0.3,
        ],
      ]);
      final camera = ModelCamera(
        turn: ModelTurn.of(0, 0, random.nextDouble(), 1)!,
        center: (x: 0, y: 0, z: 0),
        span: size * math.pow(10, -1 - random.nextInt(14)),
        width: 50,
        height: 40,
      );
      final raster = drawn(shapeOf(mesh), camera, edges: false);
      expect(raster.covered, 50 * 40, reason: 'sheet $i of $size');
      expect(raster.shades.toSet(), hasLength(1), reason: 'sheet $i of $size');
    }
  });

  test('no model and no view breaks it, however far, large or small', () {
    final random = math.Random(9);
    double number(double largest) {
      final power = largest * (2 * random.nextDouble() - 1);
      return (random.nextBool() ? 1 : -1) * (1 + random.nextDouble()) * math.pow(10, power);
    }

    var filled = 0;
    final raster = ModelRaster();
    for (var i = 0; i < 400; i++) {
      final largest = [2.0, 10.0, 38.0][i % 3];
      final mesh = soupOf([for (var j = 0; j < 9 * 30; j++) random.nextInt(10) == 0 ? 0 : number(largest)], size: 7);
      final fit = ModelCamera.fit(boundsOf(mesh)!, turn: randomTurn(random), width: 40, height: 30);
      final camera = switch (i % 4) {
        0 => fit,
        // As a saved view can be.
        1 => ModelCamera(
          turn: fit.turn,
          center: (x: number(300), y: number(300), z: number(300)),
          span: number(300).abs(),
          width: 40,
          height: 30,
        ),
        2 => ModelCamera(
          turn: fit.turn,
          center: pointOfVertex(mesh, random.nextInt(mesh.vertexCount)),
          span: fit.span * math.pow(10, -random.nextInt(60)),
          width: 40,
          height: 30,
        ),
        _ => ModelCamera(turn: fit.turn, center: fit.center, span: 5e-324, width: 40, height: 30),
      };
      raster.draw(shapeOf(mesh), camera, 1 + random.nextInt(60), 1 + random.nextInt(60));
      expect(raster.shades.every((shade) => shade <= ModelRaster.edge), isTrue);
      expect(raster.pixelsTested, lessThanOrEqualTo(2 * raster.trianglesSetUp * raster.shades.length));
      if (raster.covered > 0) filled++;
    }
    expect(filled, greaterThan(100));
  });

  test('places that are too large for a number, beside others that aren’t', () {
    final random = math.Random(12);
    double number() => (random.nextDouble() - 0.5) * const [0.0, 1.0, 1e38][random.nextInt(3)];
    for (var i = 0; i < 300; i++) {
      final mesh = soupOf([for (var j = 0; j < 9 * 10; j++) number()]);
      final camera = ModelCamera(
        turn: i.isEven ? ModelTurn.front : randomTurn(random),
        center: (x: 0, y: 0, z: 0),
        span: math.pow(10, -267 - random.nextInt(5)).toDouble(),
        width: 40,
        height: 30,
      );
      expect(drawn(shapeOf(mesh), camera).shades.every((shade) => shade <= ModelRaster.edge), isTrue);
    }
  });

  test('a view without a size draws nothing', () {
    final shape = shapeOf(meshOf([box(1, 1, 1)]));
    for (final side in [0.0, -5.0, double.nan]) {
      final camera = ModelCamera(turn: ModelTurn.front, center: (x: 0, y: 0, z: 0), span: 5, width: side, height: side);
      expect(drawn(shape, camera, width: 3, height: 3).covered, 0);
    }
    expect(() => drawn(shape, ModelCamera.fit(boundsOf(shape.mesh)!, width: 9, height: 9), width: 0), throwsRangeError);
    expect(
      () => drawn(shape, ModelCamera.fit(boundsOf(shape.mesh)!, width: 9, height: 9), width: ModelRaster.mostSide + 1),
      throwsRangeError,
    );
  });
}
