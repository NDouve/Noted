// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_files.dart';
import 'raster_support.dart';

/// What Flutter makes of a PNG: its size, and red, green, blue and alpha.
Future<(int, int, Uint8List)> _decode(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  final data = await image.toByteData();
  final decoded = (image.width, image.height, data!.buffer.asUint8List());
  image.dispose();
  codec.dispose();
  return decoded;
}

void main() {
  test('Flutter reads the drawing’s own pixels from it', () async {
    final mesh = meshOf([for (final (_, solid) in rack) solid]);
    final camera = ModelCamera.fit(boundsOf(mesh)!, width: 400, height: 300);
    final raster = ModelRaster();
    final picture = (await makeModelPicture(400, 300, (width, height) {
      raster.draw(shapeOf(mesh), camera, width, height);
      return raster.shades;
    }))!;
    expect((picture.width, picture.height), (480, 360));
    expect(picture.bytes.length, lessThan(8 * 1024));
    final (width, height, rgba) = await _decode(picture.bytes);
    expect((width, height), (480, 360));
    final pixels = Uint32List(480 * 360);
    raster.writeRgba(pixels);
    expect(rgba, Uint8List.sublistView(pixels));
    expect(raster.covered, greaterThan(20000));
  });

  test('every color, and every width of a row', () async {
    final colors = ModelRaster.palette.length ~/ 4;
    for (final width in [1, 2, 3, 5, colors]) {
      final shades = Uint8List.fromList([for (var i = 0; i < width * colors; i++) i % colors]);
      final (across, down, rgba) = await _decode(encodeShades(shades, width, colors));
      expect((across, down), (width, colors));
      expect(rgba, [for (final shade in shades) ...ModelRaster.palette.sublist(4 * shade, 4 * shade + 4)]);
    }
  });

  test('noise is made smaller until it fits', () async {
    final random = math.Random(6);
    for (final (width, height) in [(4.0, 3.0), (300.0, 300.0), (10.0, 1000.0), (1.0, 1.0)]) {
      final sizes = <(int, int)>[];
      final picture = (await makeModelPicture(width, height, (across, down) {
        sizes.add((across, down));
        return Uint8List.fromList([for (var i = 0; i < across * down; i++) random.nextInt(ModelRaster.edge + 1)]);
      }))!;
      expect(picture.bytes.length, lessThanOrEqualTo(mostPictureBytes));
      expect(sizes.first.$1 > sizes.first.$2 ? sizes.first.$1 : sizes.first.$2, mostPictureSide);
      expect(sizes.last, (picture.width, picture.height));
      expect(sizes.length, lessThan(5));
      if (width * height < 1000) expect(picture.width * picture.height, greaterThan(40000));
      expect(picture.width, closeTo(picture.height * width / height, 1));
      final (across, down, _) = await _decode(picture.bytes);
      expect((across, down), sizes.last);
    }
  });

  test('a view without a size gives one pixel', () async {
    for (final (width, height) in [
      (0.0, 0.0), (0.0, 5.0), (5.0, 0.0), (-3.0, 4.0), (double.nan, 4.0), (4.0, double.infinity), //
    ]) {
      final picture = (await makeModelPicture(width, height, (across, down) => Uint8List(across * down)))!;
      expect((picture.width, picture.height), (1, 1), reason: '$width x $height');
    }
  });

  test('a cap that nothing fits ends with one pixel', () async {
    final picture = (await makeModelPicture(9, 1, (width, height) => Uint8List(width * height), mostBytes: 10))!;
    expect((picture.width, picture.height), (1, 1));
  });
}
