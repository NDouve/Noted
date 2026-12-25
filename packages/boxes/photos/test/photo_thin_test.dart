// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/photos_model.dart';
import 'package:noted_box_photos/src/model/json_value.dart' show debugWork;

import 'photos_test_support.dart';

double distanceToPiece(PhotoPoint point, PhotoPoint a, PhotoPoint b) {
  final along = b - a, size = along.x * along.x + along.y * along.y;
  if (size == 0) return point.distanceTo(a);
  final t = (((point.x - a.x) * along.x + (point.y - a.y) * along.y) / size).clamp(0.0, 1.0);
  return point.distanceTo(PhotoPoint(a.x + along.x * t, a.y + along.y * t));
}

/// The farthest a point of [drawn] is from the line through [thin].
double farthest(List<PhotoPoint> drawn, List<PhotoPoint> thin) => drawn
    .map((p) => [for (var i = 1; i < thin.length; i++) distanceToPiece(p, thin[i - 1], thin[i])].reduce(math.min))
    .reduce(math.max);

List<PhotoPoint> scribble(int seed, int count) {
  final random = math.Random(seed);
  var direction = 0.0, point = at(1000, 1000);
  return [
    for (var i = 0; i < count; i++)
      () {
        direction += (random.nextDouble() - 0.5) * (seed.isEven ? 0.4 : 4);
        return point = point + PhotoPoint(math.cos(direction) * 3, math.sin(direction) * 3);
      }(),
  ];
}

void main() {
  test('every drawn point stays within the tolerance, and the ends stay', () {
    for (var seed = 0; seed < 60; seed++) {
      final drawn = scribble(seed, 400);
      for (final tolerance in [0.2, 0.75, 6.0]) {
        final thin = thinLine(drawn, tolerance: tolerance);
        expect(farthest(drawn, thin), lessThanOrEqualTo(tolerance), reason: 'seed $seed, $tolerance');
        expect((thin.first, thin.last), (drawn.first.rounded, drawn.last.rounded));
        if (tolerance == 6 && seed.isEven) expect(thin.length, lessThan(100));
      }
    }
  });

  test('a straight line is its ends, and one that comes back keeps its turn', () {
    expect(thinLine([for (var i = 0; i <= 100; i++) at(i, i)], tolerance: 0.75), [at(0, 0), at(100, 100)]);
    final back = [for (var i = 0; i <= 100; i++) at(i, 0), for (var i = 99; i >= 50; i--) at(i, 0)];
    final thin = thinLine(back, tolerance: 0.75);
    expect(farthest(back, thin), lessThanOrEqualTo(0.75));
    expect(thin.length, lessThanOrEqualTo(4));
  });

  test('to the cap, with as large a tolerance as that takes', () {
    final random = math.Random(3);
    final drawn = [for (var i = 0; i < 5000; i++) at(random.nextDouble() * 400, random.nextDouble() * 300)];
    expect(thinLine(drawn, tolerance: 0.75).length, inInclusiveRange(2, 1000));
    expect(thinLine(drawn, tolerance: 0.75, most: 2), hasLength(2));
  });

  test('the work grows with the points, not with their square', () {
    int workOf(int count) {
      final drawn = [for (var i = 0; i < count; i++) at(i / 100, 0)];
      debugWork = 0;
      thinLine(drawn, tolerance: 0.75);
      return debugWork;
    }

    expect(workOf(20000), lessThanOrEqualTo(2 * 20000));
    final random = math.Random(5);
    final wild = [for (var i = 0; i < 20000; i++) at(random.nextDouble() * 400, random.nextDouble() * 300)];
    debugWork = 0;
    thinLine(wild, tolerance: 0.75);
    expect(debugWork, lessThan(2 * 20000 * 12));
  });

  test('points that are no numbers are left out; one point stays one', () {
    expect(thinLine([at(1, 1), at(double.nan, 1), at(9, 1.001)], tolerance: 1), [at(1, 1), at(9, 1)]);
    expect(thinLine([at(1, 1)], tolerance: 1), [at(1, 1)]);
    expect(thinLine(const [], tolerance: 1), isEmpty);
  });

  test('huge points stay finite, and the thinning ends', () {
    expect(thinLine([at(1e307, 1), at(0, 0)], tolerance: 1), [at(1e307, 1), at(0, 0)]);
    final far = [for (var i = 0; i < 9; i++) at(i.isEven ? 1.7e308 : -1.7e308, i)];
    expect(thinLine(far, tolerance: 1, most: 2), [far.first, far.last]);
  });

  test('a thinned line becomes an outline', () {
    final data = boxOf(photos: [photo('p')]);
    final thin = thinLine([for (var i = 0; i < 300; i++) at(i, 50 + 40 * math.sin(i / 20))], tolerance: 0.75);
    final after = changed(data, (edit) => edit.addMark('p', MarkKind.outline, thin)).data;
    expect(after.photos.single.marks.single.points, thin);
  });
}
