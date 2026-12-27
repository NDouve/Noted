// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_files.dart';
import 'raster_support.dart';

const List<(String, ModelTurn)> _views = [
  ('front', ModelTurn.front),
  ('back', ModelTurn.back),
  ('left', ModelTurn.left),
  ('right', ModelTurn.right),
  ('top', ModelTurn.top),
  ('bottom', ModelTurn.bottom),
];

/// 10 pixels for a unit, with the model's zero in the middle of 200 by 200.
ModelCamera _camera(ModelTurn turn, {ModelPoint center = (x: 0, y: 0, z: 0), double span = 20, double side = 200}) =>
    ModelCamera(turn: turn, center: center, span: span, width: side, height: side);

/// The shade of [triangle], worked out from what the design says.
int _shade(ModelMesh mesh, ModelCamera camera, int triangle) {
  final [a, b, c] = [for (var i = 0; i < 3; i++) pointOfVertex(mesh, mesh.corners[3 * triangle + i])];
  final u = (x: b.x - a.x, y: b.y - a.y, z: b.z - a.z), v = (x: c.x - a.x, y: c.y - a.y, z: c.z - a.z);
  final n = (x: u.y * v.z - u.z * v.y, y: u.z * v.x - u.x * v.z, z: u.x * v.y - u.y * v.x);
  double dot(ModelPoint p, ModelPoint q) => p.x * q.x + p.y * q.y + p.z * q.z;
  final turn = camera.turn;
  final light = -0.2 * dot(n, turn.toRight) + 0.35 * dot(n, turn.toTop) + dot(n, turn.toViewer);
  final share = light.abs() / math.sqrt(dot(n, n) * (0.04 + 0.1225 + 1));
  return ModelRaster.darkest + ((ModelRaster.lightest - ModelRaster.darkest) * share).round();
}

/// Holds every pixel of [raster] against a ray through its middle. Where a
/// hundredth of a pixel changes what the ray meets, either is right.
void _expectAsPicked(ModelRaster raster, ModelMesh mesh, ModelCamera camera, {Set<String>? shown, String reason = ''}) {
  var checked = 0;
  final across = camera.width / raster.width, down = camera.height / raster.height;
  for (var y = 0; y < raster.height; y++) {
    for (var x = 0; x < raster.width; x++) {
      final found = {
        for (final (dx, dy) in const [(0, 0), (0.01, 0.01), (-0.01, 0.01), (0.01, -0.01), (-0.01, -0.01)])
          pickPoint(mesh, camera, (x + 0.5 + dx) * across, (y + 0.5 + dy) * down, shown: shown)?.triangle,
      };
      if (found.length > 1) continue;
      checked++;
      final triangle = found.single;
      expect(
        raster.at(x, y),
        triangle == null ? ModelRaster.nothing : closeTo(_shade(mesh, camera, triangle), 1),
        reason: '$reason at $x, $y',
      );
    }
  }
  expect(checked, greaterThan(raster.width * raster.height * 0.5), reason: reason);
}

void main() {
  test('a box from each named view fills just its pixels, in one shade', () {
    // 6 wide, 8 deep and 10 high, from -3, -4 and -5.
    final mesh = meshOf([box(6, 8, 10, -3, -4, -5)]), shape = shapeOf(mesh);
    for (final (name, turn) in _views) {
      final (across, up) = switch (name) {
        'front' || 'back' => (60, 100),
        'left' || 'right' => (80, 100),
        _ => (60, 80),
      };
      final raster = drawn(shape, _camera(turn), edges: false);
      expect(raster.outline, [100 - across ~/ 2, 100 - up ~/ 2, 99 + across ~/ 2, 99 + up ~/ 2], reason: name);
      expect(raster.covered, across * up, reason: name);
      expect(raster.shades.toSet(), hasLength(2), reason: name);
      // The lines are on the outline, a pixel past it at most.
      final lined = drawn(shape, _camera(turn));
      expect(lined.outline, [100 - across ~/ 2, 100 - up ~/ 2, 100 + across ~/ 2, 100 + up ~/ 2], reason: name);
      expect(lined.at(100, 100 - up ~/ 2), ModelRaster.edge, reason: name);
      expect(lined.at(100, 100), raster.at(100, 100), reason: name);
      expect(lined.shades.where((shade) => shade == ModelRaster.edge), hasLength(2 * (across + up)), reason: name);
    }
  });

  test('each view shows the side that faces it', () {
    // A plate on each side of a block; from a side only its plate is in front.
    final mesh = meshOf([
      box(6, 6, 6, -3, -3, -3),
      box(2, 1, 2, -1, -4, -1),
      box(2, 1, 2, -1, 3, -1),
      box(1, 2, 2, -4, -1, -1),
      box(1, 2, 2, 3, -1, -1),
      box(2, 2, 1, -1, -1, 3),
      box(2, 2, 1, -1, -1, -4),
    ]);
    final shape = shapeOf(mesh);
    for (final (i, (name, turn)) in _views.indexed) {
      final camera = _camera(turn), all = drawn(shape, camera);
      for (var plate = 0; plate < 6; plate++) {
        final without = drawn(shape, camera, hidden: {'${plate + 1}'});
        // The plate's outline is a square of 20 by 20 in the middle.
        expect(all.at(90, 95) == without.at(90, 95), i != plate, reason: '$name, plate $plate');
      }
    }
  });

  test('what is nearest is seen, in its shade', () {
    final mesh = meshOf([
      for (final (_, solid) in rack) solid,
      prism(200, 300, 100).indexed.map((e) => e.$2 + (e.$1 % 3 == 2 ? 50 : 60)).toList(),
    ]);
    final shape = shapeOf(mesh);
    final random = math.Random(5);
    for (var i = 0; i < 6; i++) {
      final camera = ModelCamera.fit(boundsOf(mesh)!, turn: randomTurn(random), width: 80, height: 60, margin: 2);
      _expectAsPicked(drawn(shape, camera, edges: false), mesh, camera, reason: 'turn $i');
    }
  });

  test('triangles through each other, at any place, are as a ray meets them', () {
    final random = math.Random(11);
    for (var i = 0; i < 12; i++) {
      final mesh = soupOf([for (var j = 0; j < 9 * 25; j++) 20 * random.nextDouble() - 10]);
      final camera = ModelCamera(
        turn: randomTurn(random),
        center: (x: random.nextDouble(), y: random.nextDouble(), z: random.nextDouble()),
        span: 5 + 20 * random.nextDouble(),
        width: 30,
        height: 24,
      );
      _expectAsPicked(drawn(shapeOf(mesh), camera, edges: false, width: 60, height: 48), mesh, camera, reason: '$i');
    }
  });

  test('hidden parts are left out, with their lines, and unknown keys do nothing', () {
    final mesh = meshOf([box(6, 6, 6, -7, -3, -3), box(6, 6, 6, 1, -3, -3)]), shape = shapeOf(mesh);
    final camera = _camera(ModelTurn.front);
    expect(drawn(shape, camera).outline, [30, 70, 170, 130]);
    expect(drawn(shape, camera, hidden: {'0', '9.9'}).outline, [110, 70, 170, 130]);
    expect(drawn(shape, camera, hidden: {'1'}).outline, [30, 70, 90, 130]);
    expect(drawn(shape, camera, hidden: {'0', '1'}).covered, 0);
  });

  test('a file with its triangles the wrong way round looks the same', () {
    final mesh = meshOf([for (final (_, solid) in rack) solid]);
    final turned = ModelMesh(
      format: mesh.format,
      unit: mesh.unit,
      positions: mesh.positions,
      corners: Uint32List.fromList([
        for (var i = 0; i < mesh.corners.length; i += 3) ...[mesh.corners[i], mesh.corners[i + 2], mesh.corners[i + 1]],
      ]),
      parts: mesh.parts,
      skipped: 0,
      notes: const [],
    );
    for (final turn in [ModelTurn.corner, ModelTurn.of(0.3, -0.2, 0.5, 0.7)!]) {
      final camera = ModelCamera.fit(boundsOf(mesh)!, turn: turn, width: 200, height: 150);
      expect(drawn(shapeOf(turned), camera).shades, drawn(shapeOf(mesh), camera).shades);
    }
  });

  test('the three sides of a box have three shades', () {
    final mesh = meshOf([box(8, 8, 8, -4, -4, -4)]);
    final shades = drawn(shapeOf(mesh), _camera(ModelTurn.corner), edges: false).shades.toSet()..remove(0);
    expect(shades, hasLength(3));
    final sorted = shades.toList()..sort();
    expect(sorted[1] - sorted[0], greaterThan(15));
    expect(sorted[2] - sorted[1], greaterThan(15));
  });

  test('sharp edges are lines where they are seen, and only there', () {
    const corners = [
      (-4.0, -3.0, -5.0), (4.0, -3.0, -5.0), (4.0, 3.0, -5.0), (-4.0, 3.0, -5.0), //
      (-4.0, -3.0, 5.0), (4.0, -3.0, 5.0), (4.0, 3.0, 5.0), (-4.0, 3.0, 5.0),
    ];
    // Two corners, and the directions of the two sides that meet there.
    const edges = [
      (0, 1, (0, -1, 0), (0, 0, -1)), (1, 2, (1, 0, 0), (0, 0, -1)), //
      (2, 3, (0, 1, 0), (0, 0, -1)), (3, 0, (-1, 0, 0), (0, 0, -1)),
      (4, 5, (0, -1, 0), (0, 0, 1)), (5, 6, (1, 0, 0), (0, 0, 1)),
      (6, 7, (0, 1, 0), (0, 0, 1)), (7, 4, (-1, 0, 0), (0, 0, 1)),
      (0, 4, (0, -1, 0), (-1, 0, 0)), (1, 5, (0, -1, 0), (1, 0, 0)),
      (2, 6, (0, 1, 0), (1, 0, 0)), (3, 7, (0, 1, 0), (-1, 0, 0)),
    ];
    final shape = shapeOf(meshOf([box(8, 6, 10, -4, -3, -5)]));
    final random = math.Random(3);
    var seen = 0, covered = 0;
    for (var i = 0; i < 40; i++) {
      final camera = _camera(randomTurn(random)), raster = drawn(shape, camera);
      final viewer = camera.turn.toViewer;
      final onLines = <(double, double)>[], behind = <(double, double)>[];
      for (final (from, to, one, other) in edges) {
        final facing = math.max(
          one.$1 * viewer.x + one.$2 * viewer.y + one.$3 * viewer.z,
          other.$1 * viewer.x + other.$2 * viewer.y + other.$3 * viewer.z,
        );
        if (facing.abs() < 0.03) continue;
        for (var part = 0.02; part < 1; part += 0.01) {
          final (ax, ay, az) = corners[from];
          final (bx, by, bz) = corners[to];
          final at = camera.toScreen((x: ax + part * (bx - ax), y: ay + part * (by - ay), z: az + part * (bz - az)));
          (facing > 0 ? onLines : behind).add((at.x, at.y));
        }
      }
      bool isLine(int x, int y) => raster.at(x, y) == ModelRaster.edge;
      for (final (x, y) in onLines) {
        seen++;
        final column = x.floor(), row = y.floor();
        expect(
          [
            for (var dx = -1; dx <= 1; dx++)
              for (var dy = -1; dy <= 1; dy++) isLine(column + dx, row + dy),
          ],
          contains(true),
          reason: 'turn $i at $x, $y',
        );
      }
      for (final (x, y) in behind) {
        if (onLines.any((p) => (p.$1 - x).abs() < 5 && (p.$2 - y).abs() < 5)) continue;
        covered++;
        expect(isLine(x.floor(), y.floor()), isFalse, reason: 'turn $i, behind at $x, $y');
      }
    }
    expect(seen, greaterThan(20000));
    expect(covered, greaterThan(1000));
  });

  test('a plate looked at from its edge is a line', () {
    final mesh = soupOf([-5, 0, -5, 5, 0, -5, 5, 0, 5, -5, 0, -5, 5, 0, 5, -5, 0, 5]);
    final raster = drawn(shapeOf(mesh), _camera(ModelTurn.top));
    expect(raster.outline, [50, 100, 150, 100]);
    expect(raster.shades.toSet(), {ModelRaster.nothing, ModelRaster.edge});
  });

  test('zoomed far into a box: its side fills the view, and its edge is where it belongs', () {
    // A side of 6 units is a million and more pixels wide.
    final mesh = meshOf([box(6, 8, 10, -3, -4, -5)]), shape = shapeOf(mesh);
    for (final span in [1e-4, 1e-3, 0.02]) {
      final inside = drawn(shape, _camera(ModelTurn.front, center: (x: 0.7, y: 0, z: 0.3), span: span));
      expect(inside.shades.toSet(), {
        drawn(shape, _camera(ModelTurn.front), edges: false).at(100, 100),
      }, reason: '$span');
      // The model's edge a quarter of the view right of the middle.
      final beside = _camera(ModelTurn.front, center: (x: 3 - span / 4, y: 0, z: 0.3), span: span);
      final raster = drawn(shape, beside);
      expect(raster.outline.last, 199);
      for (var y = 0; y < 200; y++) {
        expect([raster.at(148, y) != 0, raster.at(149, y) != 0, raster.at(152, y)], [true, true, 0], reason: '$span');
        expect([for (var x = 149; x <= 151; x++) raster.at(x, y)], contains(ModelRaster.edge), reason: '$span');
      }
      // Off a corner of the box, a quarter of the view is covered.
      final corner = _camera(ModelTurn.front, center: (x: 3, y: 0, z: 5), span: span);
      expect(drawn(shape, corner, edges: false).covered, closeTo(10000, 200), reason: '$span');
    }
  });

  test('a view a fraction of a pixel off still has the lines’ and surfaces’ places', () {
    final shape = shapeOf(meshOf([box(6, 8, 10, -3, -4, -5)]));
    // 10 pixels for a unit: a move by 0.06 is 0.6 pixels.
    final moved = drawn(shape, _camera(ModelTurn.front, center: (x: -0.06, y: 0, z: 0)), edges: false);
    expect(moved.outline, [71, 50, 130, 149]);
    final less = drawn(shape, _camera(ModelTurn.front, center: (x: -0.04, y: 0, z: 0)), edges: false);
    expect(less.outline, [70, 50, 129, 149]);
  });

  test('the picture covers the camera’s view at any number of pixels', () {
    final shape = shapeOf(meshOf([box(6, 8, 10, -3, -4, -5)]));
    final camera = ModelCamera(turn: ModelTurn.front, center: (x: 0, y: 0, z: 0), span: 20, width: 300, height: 200);
    expect(drawn(shape, camera, edges: false).outline, [120, 50, 179, 149]);
    expect(drawn(shape, camera, edges: false, width: 600, height: 400).outline, [240, 100, 359, 299]);
    expect(drawn(shape, camera, edges: false, width: 150, height: 100).outline, [60, 25, 89, 74]);
  });

  test('its colors are opaque or nothing, and read on a white and a dark page', () {
    final shape = shapeOf(meshOf([box(6, 8, 10, -3, -4, -5)]));
    final raster = drawn(shape, _camera(ModelTurn.corner));
    final pixels = Uint32List(200 * 200);
    raster.writeRgba(pixels);
    final bytes = Uint8List.sublistView(pixels);
    for (var i = 0; i < raster.shades.length; i++) {
      expect(
        bytes.sublist(4 * i, 4 * i + 4),
        ModelRaster.palette.sublist(4 * raster.shades[i], 4 * raster.shades[i] + 4),
      );
    }
    expect(bytes.sublist(0, 4), [0, 0, 0, 0]);
    double luminance(int index) {
      final value = ModelRaster.palette[4 * index] / 255;
      return math.pow((value + 0.055) / 1.055, 2.4).toDouble();
    }

    for (var i = ModelRaster.darkest; i <= ModelRaster.edge; i++) {
      expect(ModelRaster.palette[4 * i + 3], 255);
    }
    expect(1.05 / (luminance(ModelRaster.lightest) + 0.05), greaterThan(1.5));
    // On 1E1E1E.
    expect((luminance(ModelRaster.darkest) + 0.05) / (0.0130 + 0.05), greaterThan(2.4));
  });

  test('a drawing leaves nothing for the next, and takes no more memory for it', () {
    final raster = ModelRaster();
    final large = shapeOf(meshOf([for (final (_, solid) in rack) solid])), small = shapeOf(meshOf([box(6, 8, 10)]));
    ModelCamera fit(ModelShape shape, double side) =>
        ModelCamera.fit(boundsOf(shape.mesh)!, width: side, height: side, margin: 5);
    raster.draw(large, fit(large, 300), 300, 300);
    final held = raster.bytes;
    expect(held, greaterThan(300 * 300 * 5));
    for (final side in [200, 300, 90]) {
      final camera = fit(small, side.toDouble());
      raster.draw(small, camera, side, side);
      expect(raster.shades, drawn(small, camera).shades);
      expect(raster.bytes, held);
    }
    raster.clear();
    expect(raster.bytes, 0);
  });

  test('triangles between the middles of pixels cost nothing more', () {
    final mesh = readStl(binaryStl(ellipsoid(400, 200, 10, 10, 10)), ModelLimits.desktop);
    final camera = ModelCamera.fit(boundsOf(mesh)!, width: 50, height: 50, margin: 5);
    final raster = drawn(shapeOf(mesh), camera);
    expect(mesh.triangleCount, greaterThan(150000));
    // A circle, looked at from the front and the back.
    expect(raster.covered, closeTo(470, 30));
    expect(raster.trianglesSetUp, inInclusiveRange(900, 5000));
    expect(raster.pixelsTested, lessThan(6000));
  });

  test('of a long thin triangle only its own pixels are looked at', () {
    final mesh = soupOf([-9, 0, -9, 9, 0, 9, 9, 0, 8.8]);
    final raster = drawn(shapeOf(mesh), _camera(ModelTurn.front, side: 1000), edges: false);
    expect(raster.covered, greaterThan(3000));
    expect(raster.pixelsTested, raster.covered);
  });

  test('in steps it is the same drawing, and no step does much', () {
    final mesh = meshOf([
      ellipsoid(300, 200, 9, 9, 9),
      for (final (_, solid) in rack) [for (final value in solid) value / 50 - 5],
    ]);
    // Behind each other, so that there is much work in few triangles.
    final sheets = soupOf([
      for (var i = 0; i < 200; i++) ...[-9.0, i / 100, -9.0, 9.0, i / 100, -9.0, 0.0, i / 100, 9.0],
    ], size: 50);
    for (final (mesh, side) in [(mesh, 300), (sheets, 1000)]) {
      final shape = shapeOf(mesh), camera = _camera(ModelTurn.front, side: side.toDouble());
      final raster = ModelRaster()..start(shape, camera, side, side, hidden: {'2'});
      var steps = 1;
      for (var before = 0; !raster.step(); steps++) {
        // A step goes past its end by a triangle at most.
        expect(raster.pixelsTested - before, lessThan(ModelRaster.stepWork + side * side));
        before = raster.pixelsTested;
      }
      expect(steps, greaterThan(2));
      expect(steps, lessThan(40));
      expect(raster.shades, drawn(shape, camera, hidden: {'2'}).shades);
      expect(raster.isComplete, isTrue);
      // One left off in the middle leaves nothing behind.
      raster
        ..start(shape, camera, side, side)
        ..step()
        ..draw(shape, camera, side, side, hidden: {'2'});
      expect(raster.shades, drawn(shape, camera, hidden: {'2'}).shades);
    }
  });

  test('the work of parts that share a mesh is that of the mesh', () {
    // Each part has the mesh’s first and last vertex: 500 times all of them.
    const parts = 500, vertices = 60000;
    final random = math.Random(3);
    final mesh = ModelMesh(
      format: ModelFormat.threeMf,
      unit: null,
      positions: Float64List.fromList([for (var i = 0; i < 3 * vertices; i++) 10 * random.nextDouble() - 5]),
      corners: Uint32List.fromList([
        for (var i = 0; i < parts; i++) ...[0, 1 + i, vertices - 1],
      ]),
      parts: [for (var i = 0; i < parts; i++) ModelPart(key: '$i', name: 'x', firstTriangle: i, triangles: 1)],
      skipped: 0,
      notes: const [],
    );
    final raster = ModelRaster()..start(shapeOf(mesh), _camera(ModelTurn.corner), 200, 200);
    var steps = 1;
    while (!raster.step()) {
      steps++;
    }
    expect(steps, lessThan(4));
    expect(raster.covered, greaterThan(100));
  });

  test('lines, and rows without a pixel in them, count as work too', () {
    final camera = _camera(ModelTurn.front);
    // Seen from their edge: nothing but lines.
    final plates = shapeOf(
      soupOf([
        for (var i = 0; i < 100; i++) ...[-9, 0, i / 10, 9, 0, i / 10, 0, 5, i / 10],
      ]),
    );
    final raster = ModelRaster()..draw(plates, camera, 200, 200);
    expect((raster.isComplete, raster.pixelsTested), (true, 0));
    raster.draw(plates, camera, 200, 200, mostWork: 2000);
    expect(raster.isComplete, isFalse);
    expect(raster.covered, inInclusiveRange(180, 4000));

    // A pixel wide and 180 high.
    final slivers = shapeOf(
      soupOf([
        for (var i = 0; i < 100; i++) ...[i / 20 + 0.01, 0, -9, i / 20 + 0.09, 0, -9, i / 20 + 0.05, 0, 9],
      ]),
    );
    raster.draw(slivers, camera, 200, 200, edges: false);
    expect(raster.isComplete, isTrue);
    raster.draw(slivers, camera, 200, 200, edges: false, mostWork: 3 * raster.pixelsTested);
    expect(raster.isComplete, isFalse);
  });

  test('a drawing stops at its cap on work, and says so', () {
    // 400 sheets behind each other.
    final sheets = [
      for (var i = 0; i < 400; i++) ...[-9.0, i / 100, -9.0, 9.0, i / 100, -9.0, 0.0, i / 100, 9.0],
    ];
    final shape = shapeOf(soupOf(sheets)), camera = _camera(ModelTurn.front);
    final raster = ModelRaster()..draw(shape, camera, 200, 200);
    expect(raster.isComplete, isTrue);
    final all = raster.pixelsTested;
    raster.draw(shape, camera, 200, 200, mostWork: all ~/ 4);
    expect(raster.isComplete, isFalse);
    raster.draw(shape, camera, 200, 200, mostWork: all ~/ 4, edges: false);
    expect(raster.isComplete, isFalse);
    expect(raster.pixelsTested, lessThan(all ~/ 4 + 200 * 200));
    expect(raster.covered, greaterThan(16000));
    raster.draw(shape, camera, 200, 200);
    expect(raster.isComplete, isTrue);
  });
}
