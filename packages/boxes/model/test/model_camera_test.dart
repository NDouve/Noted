// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

Matcher _near(ModelPoint point, [double by = 1e-12]) => isA<ModelPoint>()
    .having((p) => p.x, 'x', closeTo(point.x, by))
    .having((p) => p.y, 'y', closeTo(point.y, by))
    .having((p) => p.z, 'z', closeTo(point.z, by));

void main() {
  test('the six views: what is to the right, up, and nearest', () {
    for (final (name, turn, right, up, viewer) in [
      ('front', ModelTurn.front, (x: 1, y: 0, z: 0), (x: 0, y: 0, z: 1), (x: 0, y: -1, z: 0)),
      ('back', ModelTurn.back, (x: -1, y: 0, z: 0), (x: 0, y: 0, z: 1), (x: 0, y: 1, z: 0)),
      ('right', ModelTurn.right, (x: 0, y: 1, z: 0), (x: 0, y: 0, z: 1), (x: 1, y: 0, z: 0)),
      ('left', ModelTurn.left, (x: 0, y: -1, z: 0), (x: 0, y: 0, z: 1), (x: -1, y: 0, z: 0)),
      ('top', ModelTurn.top, (x: 1, y: 0, z: 0), (x: 0, y: 1, z: 0), (x: 0, y: 0, z: 1)),
      ('bottom', ModelTurn.bottom, (x: 1, y: 0, z: 0), (x: 0, y: -1, z: 0), (x: 0, y: 0, z: -1)),
    ]) {
      ModelPoint of(({int x, int y, int z}) p) => (x: p.x.toDouble(), y: p.y.toDouble(), z: p.z.toDouble());
      expect(turn.toRight, _near(of(right)), reason: name);
      expect(turn.toTop, _near(of(up)), reason: name);
      expect(turn.toViewer, _near(of(viewer)), reason: name);
    }
  });

  test('the corner view is from the front right, above', () {
    final a = 1 / math.sqrt(3), b = 1 / math.sqrt(2), c = 1 / math.sqrt(6);
    expect(ModelTurn.corner.toViewer, _near((x: a, y: -a, z: a)));
    expect(ModelTurn.corner.toRight, _near((x: b, y: b, z: 0)));
    expect(ModelTurn.corner.toTop, _near((x: -c, y: c, z: 2 * c)));
  });

  test('a turn has length 1, whatever it is made from', () {
    expect(ModelTurn.of(0, 0, 0, 5), ModelTurn.top);
    expect(ModelTurn.of(0, 0, 0, 1e300), ModelTurn.top);
    expect(ModelTurn.of(3e-300, 0, 0, 0), ModelTurn.bottom);
    for (final bad in [0.0, double.nan, double.infinity]) {
      expect(ModelTurn.of(bad, 0, 0, 0), isNull);
    }
    expect(ModelTurn.of(1, 1, 1, double.nan), isNull);
  });

  test('model to view and back', () {
    final camera = ModelCamera(
      turn: ModelTurn.of(0.1, -0.4, 0.3, 0.8)!,
      center: (x: 1e6, y: -20, z: 3),
      span: 50,
      width: 300,
      height: 200,
    );
    // The shorter side is the span.
    expect(camera.scale, 4);
    expect(camera.toScreen(camera.center), (x: 150, y: 100, depth: 0));
    const point = (x: 1000007.0, y: -13.0, z: 21.0);
    final (:x, :y, :depth) = camera.toScreen(point);
    expect(camera.toModel(x, y, depth: depth), _near(point, 1e-8));
    final front = ModelCamera(turn: ModelTurn.front, center: camera.center, span: 50, width: 300, height: 200);
    expect(front.toScreen((x: 1e6 + 10, y: -25, z: 8)), (x: 190, y: 80, depth: 20));
  });

  test('a fit shows all of it with the margin around it, as large as that goes', () {
    const bounds = ModelBounds((x: -100, y: 0, z: 1000), (x: 350, y: 600, z: 1180));
    for (final turn in [ModelTurn.front, ModelTurn.top, ModelTurn.left, ModelTurn.corner, ModelTurn.of(1, 2, 3, 4)!]) {
      for (final (width, height) in [(400.0, 300.0), (300.0, 400.0), (1000.0, 100.0)]) {
        final camera = ModelCamera.fit(bounds, turn: turn, width: width, height: height, margin: 20);
        expect(camera.center, bounds.center);
        final corners = [
          for (final x in [bounds.min.x, bounds.max.x])
            for (final y in [bounds.min.y, bounds.max.y])
              for (final z in [bounds.min.z, bounds.max.z]) camera.toScreen((x: x, y: y, z: z)),
        ];
        final space = math.min(
          [for (final corner in corners) math.min(corner.x, width - corner.x)].reduce(math.min),
          [for (final corner in corners) math.min(corner.y, height - corner.y)].reduce(math.min),
        );
        expect(space, closeTo(20, 1e-6), reason: '$turn in $width x $height');
      }
    }
  });

  test('a fit without a turn is from the corner, and a margin leaves room for the model', () {
    const bounds = ModelBounds((x: 0, y: 0, z: 0), (x: 1, y: 1, z: 1));
    expect(ModelCamera.fit(bounds, width: 100, height: 100).turn, ModelTurn.corner);
    final small = ModelCamera.fit(bounds, turn: ModelTurn.front, width: 40, height: 40, margin: 30);
    expect(small.span, closeTo(2, 1e-12));
  });

  test('a fit of what has no size from there still has a span', () {
    const flat = ModelBounds((x: 0, y: 0, z: 0), (x: 0, y: 5, z: 0));
    const point = ModelBounds((x: 7, y: 7, z: 7), (x: 7, y: 7, z: 7));
    expect(ModelCamera.fit(flat, turn: ModelTurn.front, width: 100, height: 100).span, 5);
    expect(ModelCamera.fit(point, width: 100, height: 100).span, 1);
    expect(ModelCamera.fit(flat, width: 0, height: 0).span, greaterThan(0));
  });
}
