// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_files.dart';
import 'raster_support.dart';

void _expectWithin(ModelBounds bounds, ModelBounds all, double by) {
  for (final (light, full, isLow) in [
    (bounds.min.x, all.min.x, true),
    (bounds.min.y, all.min.y, true),
    (bounds.min.z, all.min.z, true),
    (bounds.max.x, all.max.x, false),
    (bounds.max.y, all.max.y, false),
    (bounds.max.z, all.max.z, false),
  ]) {
    final off = isLow ? light - full : full - light;
    expect(off, inInclusiveRange(-1e-9 * all.diagonal, by));
  }
}

void main() {
  test('a model that is small enough stays as it is', () {
    final shape = shapeOf(meshOf([for (final (_, solid) in rack) solid]));
    expect(lighterShape(shape), same(shape));
    expect(lighterShape(shape, mostTriangles: 84), same(shape));
  });

  test('at most so many triangles, close to it, and the same shape', () {
    final random = math.Random(7);
    for (final (i, solid) in [
      ellipsoid(120, 80, 10, 10, 10),
      ellipsoid(150, 60, 50, 3, 8, ripple: 0.1),
      fineBox(40, 30, 20, 10),
      [for (var j = 0; j < 9 * 20000; j++) 10 * random.nextDouble()],
    ].indexed) {
      final mesh = soupOf(solid);
      final joined = i == 3 ? mesh : readStl(binaryStl(solid), ModelLimits.desktop);
      final all = boundsOf(joined)!;
      final longest = [all.width, all.depth, all.height].reduce(math.max);
      for (final most in [500, 3000, 10000]) {
        final light = lighterShape(shapeOf(joined), mostTriangles: most).mesh;
        final reason = 'shape $i, $most';
        expectWhole(light);
        expect(light.triangleCount, lessThanOrEqualTo(most), reason: reason);
        // Between random triangles hardly any corners can be joined.
        if (i < 3) expect(light.triangleCount, greaterThan(most ~/ 3), reason: reason);
        // A cell isn't larger than what so many triangles make of a cube.
        _expectWithin(boundsOf(light)!, all, longest / math.sqrt(most / 12) * 1.5);
      }
    }
  });

  test('it looks the same: its outline is the full one’s but for a few pixels', () {
    final shape = shapeOf(readStl(binaryStl(ellipsoid(200, 100, 10, 6, 8)), ModelLimits.desktop));
    final light = lighterShape(shape, mostTriangles: 5000);
    final camera = ModelCamera.fit(boundsOf(shape.mesh)!, width: 200, height: 200);
    final one = drawn(shape, camera), other = drawn(light, camera);
    var off = 0, shades = 0;
    for (var i = 0; i < one.shades.length; i++) {
      if ((one.shades[i] == 0) != (other.shades[i] == 0)) off++;
      if (one.shades[i] != 0 && other.shades[i] != 0) shades += (one.shades[i] - other.shades[i]).abs();
    }
    expect(off, lessThan(one.covered * 0.02));
    expect(shades / one.covered, lessThan(6));
  });

  test('sharp edges and corners stay where they are', () {
    final mesh = readStl(binaryStl(fineBox(50, 30, 20, 10)), ModelLimits.desktop);
    final full = shapeOf(mesh), light = lighterShape(full, mostTriangles: 3000);
    expect(light.mesh.triangleCount, inInclusiveRange(1000, 3000));
    expect(boundsOf(light.mesh), boundsOf(mesh));
    final places = {for (var i = 0; i < light.mesh.vertexCount; i++) pointOfVertex(light.mesh, i)};
    for (final x in [0.0, 30.0]) {
      for (final y in [0.0, 20.0]) {
        for (final z in [0.0, 10.0]) {
          expect(places, contains((x: x, y: y, z: z)));
        }
      }
    }
    expect(light.edges.length, inInclusiveRange(12, full.edges.length ~/ 2));
    // Each once, and with an end on two sides of the box.
    final ends = {
      for (var i = 0; i < light.edges.length; i++) '${light.edges.ends[2 * i]} ${light.edges.ends[2 * i + 1]}',
    };
    expect(ends, hasLength(light.edges.length));
    for (final vertex in light.edges.ends) {
      final (:x, :y, :z) = pointOfVertex(light.mesh, vertex);
      expect([x == 0 || x == 30, y == 0 || y == 20, z == 0 || z == 10].where((on) => on).length, greaterThan(1));
    }
    // Each line pixel of one drawing is a line in the other, or right beside one.
    final camera = ModelCamera.fit(boundsOf(mesh)!, width: 200, height: 200);
    final one = drawn(light, camera), other = drawn(full, camera);
    for (final (a, b) in [(one, other), (other, one)]) {
      var lines = 0;
      for (var y = 1; y < 199; y++) {
        for (var x = 1; x < 199; x++) {
          if (a.at(x, y) != ModelRaster.edge) continue;
          lines++;
          final near = [for (var i = 0; i < 9; i++) b.at(x - 1 + i % 3, y - 1 + i ~/ 3)];
          expect(near, contains(ModelRaster.edge));
        }
      }
      expect(lines, greaterThan(500));
    }
  });

  test('parts stay apart, in their order; a small one is kept as it is or becomes its box', () {
    final one = ellipsoid(60, 40, 10, 10, 10);
    List<double> moved(List<double> solid, double by) => [
      for (final (i, value) in solid.indexed) i % 3 == 0 ? value + by : value,
    ];
    final mesh = meshOf([
      one,
      // Touches the first.
      moved(one, 20),
      moved(prism(0.01, 0.02, 0.03), 40),
      // Many triangles, much smaller than a cell.
      moved(ellipsoid(40, 30, 1e-3, 2e-3, 3e-3), 50),
    ]);
    final light = lighterShape(shapeOf(mesh), mostTriangles: 2000);
    expectWhole(light.mesh);
    expect(light.mesh.triangleCount, lessThanOrEqualTo(2000));
    expect(keysOf(light.mesh), keysOf(mesh));
    expect(namesOf(light.mesh), namesOf(mesh));
    for (final part in mesh.parts) {
      final bounds = boundsOf(light.mesh, shown: {part.key})!;
      _expectWithin(bounds, boundsOf(mesh, shown: {part.key})!, part.key == '0' || part.key == '1' ? 4 : 0);
    }
    final whole = mesh.parts[2], kept = light.mesh.parts[2];
    expect(kept.triangles, 8);
    for (var i = 0; i < 24; i++) {
      expect(
        pointOfVertex(light.mesh, light.mesh.corners[3 * kept.firstTriangle + i]),
        pointOfVertex(mesh, mesh.corners[3 * whole.firstTriangle + i]),
      );
    }
    expect(light.mesh.parts[3].triangles, 12);
    final camera = ModelCamera(turn: ModelTurn.front, center: (x: 50, y: 0, z: 0), span: 0.01, width: 90, height: 90);
    // The box is as large as the part.
    expect(drawn(light, camera, edges: false).outline, [36, 18, 53, 71]);
    // Nothing of the second is in the first.
    final first = ModelCamera(turn: ModelTurn.front, center: (x: 20, y: 0, z: 0), span: 60, width: 90, height: 90);
    expect(drawn(light, first, hidden: {'1', '2', '3'}, edges: false).outline[2], lessThanOrEqualTo(60));
  });

  test('a grid of blocks, whose triangles go all at once, keeps some shape', () {
    final blocks = <double>[
      for (var x = 0; x < 12; x++)
        for (var y = 0; y < 12; y++)
          for (var z = 0; z < 12; z++) ...box(0.7, 0.7, 0.7, x.toDouble(), y.toDouble(), z.toDouble()),
    ];
    final shape = shapeOf(readStl(binaryStl(blocks), ModelLimits.desktop));
    expect(shape.mesh.triangleCount, 12 * 1728);
    for (final most in [4000, 10000, 20000]) {
      final light = lighterShape(shape, mostTriangles: most);
      expect(light.mesh.triangleCount, inInclusiveRange(most ~/ 10, most));
      // Lines that fell together are one.
      final ends = light.edges.ends;
      expect({for (var i = 0; i < ends.length; i += 2) '${ends[i]} ${ends[i + 1]}'}, hasLength(light.edges.length));
    }
  });

  test('too many lines: the longest are kept, also when the triangles are few enough', () {
    final solid = [for (var i = 0; i < 40; i++) ...box(1 + i.toDouble(), 1, 1, 0, 3.0 * i, 0)];
    final shape = shapeOf(readStl(binaryStl(solid), ModelLimits.desktop));
    expect(shape.edges.length, 480);
    // The four long lines of the 20 longest blocks.
    final light = lighterShape(shape, mostEdges: 80);
    expect(light.mesh, same(shape.mesh));
    expect(light.edges.length, 80);
    for (var i = 0; i < 80; i++) {
      final a = pointOfVertex(light.mesh, light.edges.ends[2 * i]);
      final b = pointOfVertex(light.mesh, light.edges.ends[2 * i + 1]);
      expect((a.x - b.x).abs(), greaterThan(20.5));
    }
    // All as long as each other: still no more.
    final same12 = lighterShape(shapeOf(meshOf([box(5, 5, 5)])), mostEdges: 7);
    expect(same12.edges.length, 7);
    final both = lighterShape(shape, mostTriangles: 300, mostEdges: 30);
    expect(both.edges.length, lessThanOrEqualTo(30));
    expect(both.mesh.triangleCount, lessThanOrEqualTo(300));
  });

  test('it is the same each time', () {
    final shape = shapeOf(readStl(binaryStl(ellipsoid(60, 40, 10, 6, 8)), ModelLimits.desktop));
    final one = lighterShape(shape, mostTriangles: 900), other = lighterShape(shape, mostTriangles: 900);
    expect(one.mesh.positions, other.mesh.positions);
    expect(one.mesh.corners, other.mesh.corners);
  });

  test('corners as far out as a file can have them', () {
    final random = math.Random(8);
    const far = 3.4028234663852886e38;
    final mesh = soupOf([for (var j = 0; j < 9 * 3000; j++) (random.nextBool() ? far : -far) * random.nextDouble()]);
    final light = lighterShape(shapeOf(mesh), mostTriangles: 1000).mesh;
    expectWhole(light);
    expect(light.triangleCount, lessThanOrEqualTo(1000));
  });

  test('too few triangles for the parts is a mistake of the caller', () {
    final shape = shapeOf(meshOf([for (final (_, solid) in rack) solid]));
    expect(() => lighterShape(shape, mostTriangles: 83), throwsArgumentError);
  });
}
