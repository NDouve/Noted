// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_files.dart';
import 'raster_support.dart';

/// Pictures as they are saved in a box. Everything else about them is held by
/// geometry in the other tests.
void main() {
  Future<void> check(String name, ModelMesh mesh) async {
    final shape = shapeOf(mesh), raster = ModelRaster();
    final camera = ModelCamera.fit(boundsOf(mesh)!, width: 320, height: 240, margin: 12);
    final picture = (await makeModelPicture(320, 240, (width, height) {
      raster.draw(shape, camera, width, height);
      return raster.shades;
    }, mostSide: 320))!;
    await expectLater(picture.bytes, matchesGoldenFile('goldens/$name.png'));
  }

  test('a rack', () async {
    await check('rack', meshOf([for (final (_, solid) in rack) solid]));
  });

  test('a round shape with ripples, on a block', () async {
    await check('round', meshOf([ellipsoid(90, 60, 40, 40, 30, ripple: 0.06), box(120, 90, 10, -60, -45, -45)]));
  });
}
