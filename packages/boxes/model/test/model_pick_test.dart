// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_files.dart';

ModelMesh _meshOf(List<Solid> solids) =>
    readStl(bytesOf(textStl([for (final solid in solids) ('', solid)])), ModelLimits.desktop);

/// A view of [mesh], 200 x 200 pixels, one pixel to a unit, around [center].
ModelCamera _camera(ModelTurn turn, [ModelPoint center = (x: 0, y: 0, z: 0)]) =>
    ModelCamera(turn: turn, center: center, span: 200, width: 200, height: 200);

ModelHit? _snap(ModelMesh mesh, ModelCamera camera, double x, double y, {double radius = 12, Set<String>? shown}) =>
    snapToCorner(mesh, snapCornersOf(mesh, sharpEdgesOf(mesh)), camera, x, y, radius: radius, shown: shown);

/// All triangles the other way round.
Solid _turned(Solid solid) => [
  for (var i = 0; i < solid.length; i += 9) ...[
    ...solid.sublist(i, i + 3),
    ...solid.sublist(i + 6, i + 9),
    ...solid.sublist(i + 3, i + 6),
  ],
];

void main() {
  group('a point', () {
    test('is on the nearest side from each view, whichever way its triangles face', () {
      for (final solid in [box(20, 30, 40), _turned(box(20, 30, 40))]) {
        final mesh = _meshOf([solid]);
        for (final (turn, point) in [
          (ModelTurn.front, (x: 5.0, y: 0.0, z: 7.0)),
          (ModelTurn.back, (x: 5.0, y: 30.0, z: 7.0)),
          (ModelTurn.left, (x: 0.0, y: 5.0, z: 7.0)),
          (ModelTurn.right, (x: 20.0, y: 5.0, z: 7.0)),
          (ModelTurn.bottom, (x: 5.0, y: 7.0, z: 0.0)),
          (ModelTurn.top, (x: 5.0, y: 7.0, z: 40.0)),
        ]) {
          final camera = _camera(turn, (x: 1, y: 2, z: 3));
          final place = camera.toScreen(point);
          final hit = pickPoint(mesh, camera, place.x, place.y)!;
          expect(hit.point.x, closeTo(point.x, 1e-12));
          expect(hit.point.y, closeTo(point.y, 1e-12));
          expect(hit.point.z, closeTo(point.z, 1e-12));
          expect((hit.part, hit.vertex), (0, null));
          final corners = [for (var i = 0; i < 3; i++) pointOfVertex(mesh, mesh.corners[3 * hit.triangle! + i])];
          // The triangle is of that side.
          final viewer = turn.toViewer;
          double along(ModelPoint p) => p.x * viewer.x + p.y * viewer.y + p.z * viewer.z;
          expect(corners.every((corner) => (along(corner) - along(point)).abs() < 1e-9), isTrue);
        }
      }
    });

    test('is nothing beside the model', () {
      final mesh = _meshOf([box(20, 20, 20)]);
      expect(pickPoint(mesh, _camera(ModelTurn.front), 99, 90), isNull);
      expect(pickPoint(mesh, _camera(ModelTurn.front), 101, 90), isNotNull);
    });

    test('is of a shown part', () {
      final mesh = _meshOf([box(20, 5, 20), box(20, 5, 20, 0, 10)]);
      final camera = _camera(ModelTurn.front);
      expect(pickPoint(mesh, camera, 105, 95)!.part, 0);
      final behind = pickPoint(mesh, camera, 105, 95, shown: {'1'})!;
      expect((behind.part, behind.point.y), (1, 10));
      expect(pickPoint(mesh, camera, 105, 95, shown: {}), isNull);
    });

    test('never falls between two triangles', () {
      // Just on the line across a side.
      final hit = pickPoint(_meshOf([box(20, 20, 20)]), _camera(ModelTurn.top), 110, 90);
      expect(hit?.point, (x: 10, y: 10, z: 20));
      // Turned so that no number is round; places on the edges between them.
      final mesh = _meshOf([box(50, 50, 50, -25, -25, -25)]);
      final random = Random(3);
      for (var i = 0; i < 500; i++) {
        final turn = ModelTurn.of(random.nextDouble() - .5, random.nextDouble() - .5, random.nextDouble() - .5, 1)!;
        final triangle = random.nextInt(mesh.triangleCount), along = random.nextDouble();
        final a = pointOfVertex(mesh, mesh.corners[3 * triangle]);
        final b = pointOfVertex(mesh, mesh.corners[3 * triangle + 2]);
        final camera = _camera(turn);
        final place = camera.toScreen((
          x: a.x + (b.x - a.x) * along,
          y: a.y + (b.y - a.y) * along,
          z: a.z + (b.z - a.z) * along,
        ));
        // The outline itself may be missed by rounding; just inside may not.
        final hit = pickPoint(mesh, camera, 100 + (place.x - 100) * 0.999999, 100 + (place.y - 100) * 0.999999);
        expect(hit, isNotNull, reason: '$turn');
      }
    });

    test('is exact far from zero', () {
      final mesh = _meshOf([
        [for (final value in box(8, 8, 8)) value + 1e6],
      ]);
      final hit = pickPoint(mesh, _camera(ModelTurn.top, (x: 1e6, y: 1e6, z: 1e6)), 102.5, 96.25)!;
      expect(hit.point, (x: 1000002.5, y: 1000003.75, z: 1000008.0));
    });
  });

  group('a snap', () {
    test('gives the nearest corner within the radius, with its own coordinates', () {
      final mesh = _meshOf([box(20.1, 30, 40.7)]);
      final camera = _camera(ModelTurn.front);
      // The top right corner is at 120.1, 59.3.
      final hit = _snap(mesh, camera, 115, 65)!;
      expect(hit.point, (x: 20.1, y: 0, z: 40.7));
      expect((hit.part, hit.triangle), (0, null));
      expect(pointOfVertex(mesh, hit.vertex!), hit.point);
      expect(_snap(mesh, camera, 132, 59.3), isNotNull);
      expect(_snap(mesh, camera, 132.2, 59.3), isNull);
      expect(_snap(mesh, camera, 110, 80, radius: 24)!.point, isNotNull);
      expect(_snap(mesh, camera, 110, 80), isNull);
    });

    test('is never a corner behind the model, at whatever angle', () {
      final mesh = _meshOf([box(40, 40, 40, -20, -20, -20)]);
      final random = Random(5);
      for (var i = 0; i < 300; i++) {
        final turn = i < 6
            ? [
                ...[ModelTurn.front, ModelTurn.back, ModelTurn.left, ModelTurn.right, ModelTurn.top, ModelTurn.bottom],
              ][i]
            : i < 60
            // From the front with the head to one side: four sides are looked at
            // from their edges, but for rounding.
            ? ModelTurn.of(-cos(i), -sin(i), sin(i), cos(i))!
            : ModelTurn.of(random.nextDouble() - .5, random.nextDouble() - .5, random.nextDouble() - .5, .6)!;
        final viewer = turn.toViewer;
        for (final x in [-20.0, 20.0]) {
          for (final y in [-20.0, 20.0]) {
            for (final z in [-20.0, 20.0]) {
              // A corner is seen when one of its three sides faces the viewer.
              final facing = [x * viewer.x, y * viewer.y, z * viewer.z].reduce(max);
              if (facing.abs() < 0.1 && facing.abs() > 1e-9) continue;
              final camera = _camera(turn), place = camera.toScreen((x: x, y: y, z: z));
              final hit = _snap(mesh, camera, place.x, place.y, radius: 0.5);
              if (facing > 1e-9) {
                expect(hit?.point, (x: x, y: y, z: z), reason: '$turn');
              } else {
                expect(hit?.point, isNot((x: x, y: y, z: z)), reason: '$turn');
              }
            }
          }
        }
      }
    });

    test('takes the nearest that isn’t covered, and covers only with what is shown', () {
      // A plate in front of the lower half of a box.
      final mesh = _meshOf([box(40, 40, 40), box(60, 1, 20, -10, -10, -10)]);
      final camera = _camera(ModelTurn.front);
      // At the box's lower left corner, which the plate covers.
      expect(_snap(mesh, camera, 100, 100), isNull);
      expect(_snap(mesh, camera, 100, 100, shown: {'0'})!.point, (x: 0, y: 0, z: 0));
      // The plate's own corner is farther, but free.
      final free = _snap(mesh, camera, 100, 99, radius: 20)!;
      expect((free.part, free.point), (1, (x: -10, y: -10, z: 10)));
      expect(_snap(mesh, camera, 100, 100, radius: 20, shown: {}), isNull);
    });

    test('a corner on another part’s side is free', () {
      // A cube standing on a plate, seen from above and from the corner.
      final mesh = _meshOf([box(100, 100, 5, -50, -50, -5), box(10, 10, 10)]);
      for (final turn in [ModelTurn.corner, ModelTurn.front]) {
        final camera = _camera(turn);
        final place = camera.toScreen((x: 10, y: 0, z: 0));
        expect(_snap(mesh, camera, place.x, place.y, radius: 1)?.point, (x: 10, y: 0, z: 0));
      }
    });

    test('a corner just behind the outline of another part is taken only when it is seen', () {
      // Both have a corner behind the middle of the front box's right edge. One
      // box goes on behind the front one, the other comes out beside it.
      final front = box(20, 10, 20);
      final mesh = _meshOf([front, box(10, 10, 10, 10, 50, 5), box(10, 10, 10, 20, 50, 5)]);
      final camera = _camera(ModelTurn.front);
      expect(_snap(mesh, camera, 120, 95, radius: 3, shown: {'0', '1'}), isNull);
      expect(_snap(mesh, camera, 120, 95, radius: 3, shown: {'0', '2'})!.point, (x: 20, y: 50, z: 5));
      expect(_snap(mesh, camera, 120, 95, radius: 3, shown: {'1'})!.point, (x: 20, y: 50, z: 5));
    });

    test('a corner is seen by any of its sides, the last one too', () {
      // The tip of a cone of 200 sides, of which a plate leaves one free.
      Solid sides(int count, double top, double low) => [
        for (var i = 0; i < count; i++) ...[
          ...[0, 0, top],
          for (final angle in [2 * pi * i / 200, 2 * pi * (i + 1) / 200]) ...[30 * cos(angle), 30 * sin(angle), low],
        ],
      ];
      final cone = sides(200, 90, 0), plate = sides(199, 95, 95);
      final mesh = _meshOf([cone, plate]);
      final corners = snapCornersOf(mesh, sharpEdgesOf(mesh));
      final tip = SnapCorners(vertices: Uint32List.fromList([0]), parts: Uint32List(1));
      expect(corners.vertices, isNotEmpty);
      final hit = snapToCorner(mesh, tip, _camera(ModelTurn.top), 100, 100, radius: 5);
      expect(hit?.point, (x: 0, y: 0, z: 90));
    });

    test('a wall in front covers a corner from a millionth of the model’s size on', () {
      // The model is 1,000 across; its corner to the back is at 10, 10, 0.
      for (final (gap, seen) in [(0.0009, true), (0.0011, false)]) {
        final mesh = _meshOf([
          [
            ...const [10.0, 10.0, 0.0],
            ...const [610.0, 10.0, 0.0],
            ...const [10.0, 810.0, 0.0],
          ],
          [
            ...[0.0, 0.0, gap],
            ...[30.0, 0.0, gap],
            ...[0.0, 30.0, gap],
          ],
        ]);
        expect(boundsOf(mesh)!.diagonal, closeTo(1014, 1));
        final back = SnapCorners(vertices: Uint32List.fromList([0]), parts: Uint32List(1));
        final hit = snapToCorner(mesh, back, _camera(ModelTurn.top), 110, 90, radius: 5);
        expect(hit == null, !seen, reason: '$gap');
      }
    });

    test('a side seen from its edge doesn’t show its corner, one just beside that does', () {
      for (final (turn, seen) in [(1.1e-9, true), (0.9e-9, false)]) {
        final mesh = _meshOf([
          [0, 0, 0, 100 * turn, 0, 100, 0, 100, 0],
        ]);
        final hit = snapToCorner(
          mesh,
          SnapCorners(vertices: Uint32List.fromList([0]), parts: Uint32List(1)),
          _camera(ModelTurn.top),
          100,
          100,
          radius: 5,
        );
        expect(hit != null, seen, reason: '$turn');
      }
    });

    /// Snaps to the tips of [count] cones of [sides] sides in a row, from the
    /// first of them, and says which it takes. They are one part, the last cone
    /// first. With [covered] a plate is above all but the last.
    int? tips(int count, int sides, {bool covered = true}) {
      List<double> cone(int i) => [
        for (var side = 0; side < sides; side++) ...[
          ...[i * 0.1, 0, 0],
          for (final angle in [2 * pi * side / sides, 2 * pi * (side + 1) / sides]) ...[
            i * 0.1 + 0.04 * cos(angle),
            0.04 * sin(angle),
            -1,
          ],
        ],
      ];
      final mesh = _meshOf([
        [for (var i = count - 1; i >= 0; i--) ...cone(i)],
        if (covered) box(0.1 * count + 0.85, 2, 1, -1, -1, 5),
      ]);
      final corners = SnapCorners(
        vertices: Uint32List.fromList([for (var i = 0; i < count; i++) mesh.corners[3 * sides * i]]),
        parts: Uint32List(count),
      );
      final hit = snapToCorner(mesh, corners, _camera(ModelTurn.top), 100, 100, radius: 20);
      return hit == null ? null : (hit.point.x / 0.1).round();
    }

    test('looks at 4,096 sides, those of the nearest corners', () {
      // Fifteen covered corners take 3,840 sides, the sixteenth the rest.
      expect(tips(16, 256), 15);
      expect(tips(17, 256), isNull);
      // However late in the file the nearest one is.
      expect(tips(17, 256, covered: false), 0);
      expect(tips(40, 256, covered: false), 0);
    });

    test('looks at 256 sides of one corner', () {
      expect(tips(16, 300), 15);
    });

    test('looks past many covered corners, up to a limit', () {
      Solid behind(int count) => [for (var i = 0; i < count; i++) ...box(1, 1, 1, 10 + 0.01 * i, 20, 10)];
      // Eight corners each, behind a plate whose own corner is farther away.
      final mesh = _meshOf([behind(20), box(40, 1, 40)]);
      expect(_snap(mesh, _camera(ModelTurn.front), 110, 90, radius: 20)?.part, 1);
      final more = _meshOf([behind(80), box(40, 1, 40)]);
      expect(_snap(more, _camera(ModelTurn.front), 110, 90, radius: 20), isNull);
    });
  });
}
