// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io' show ZLibEncoder;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:noted_core/foreign_files.dart' show zipCrc32;

import 'model_items.dart';
import 'model_raster.dart';

/// The caps on a saved picture (design section 3).
const int mostPictureBytes = 64 * 1024;
const int mostPictureSide = 480;

/// Makes the picture of a view of [width] by [height], in any unit: as large as
/// the caps allow, in the view's proportions. [draw] gives the pixels of a size,
/// as [ModelRaster] has them, at once or later, or none. It is asked again for a smaller one while the
/// PNG is too long, and gives null when there is no picture of a size. A view
/// without a size gives one pixel. The browser has no `ZLibEncoder`: there this throws an
/// [UnsupportedError].
Future<ModelPicture?> makeModelPicture(
  double width,
  double height,
  Object? Function(int width, int height) draw, {
  int mostBytes = mostPictureBytes,
  int mostSide = mostPictureSide,
}) async {
  final longer = math.max(width, height);
  // Also false for what isn't a number.
  if (!(width > 0 && height > 0 && longer < double.infinity)) return makeModelPicture(1, 1, draw, mostSide: 1);
  for (var side = mostSide; ;) {
    int pixels(double length) => (length / longer * side).round().clamp(1, side);
    final across = pixels(width), down = pixels(height);
    var drawn = draw(across, down);
    if (drawn is Future<Uint8List?>) drawn = await drawn;
    if (drawn == null) return null;
    final shades = drawn as Uint8List;
    final png = encodeShades(shades, across, down);
    // Null only past the box's own caps, which these are within.
    if (png.length <= mostBytes || side == 1) return ModelPicture.tryOf(png);
    // The length goes with the pixels, about.
    final guess = side * math.min(0.9, 0.95 * math.sqrt(mostBytes / png.length));
    side = math.max(1, guess.toInt());
  }
}

/// A PNG of [shades], indexes into [ModelRaster.palette]: 8 bits for a pixel.
Uint8List encodeShades(Uint8List shades, int width, int height) {
  final palette = ModelRaster.palette, colors = palette.length ~/ 4;
  final rgb = Uint8List(3 * colors), alpha = Uint8List(colors);
  for (var i = 0; i < colors; i++) {
    rgb.setRange(3 * i, 3 * i + 3, palette, 4 * i);
    alpha[i] = palette[4 * i + 3];
  }
  // Each row begins with its filter: 0, none.
  final rows = Uint8List((width + 1) * height);
  for (var row = 0; row < height; row++) {
    rows.setRange((width + 1) * row + 1, (width + 1) * (row + 1), shades, width * row);
  }
  final head = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // Bits for a pixel.
    ..setUint8(9, 3); // By a palette. The rest is 0.
  final out = BytesBuilder(copy: false)..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  _addChunk(out, 'IHDR', head.buffer.asUint8List());
  _addChunk(out, 'PLTE', rgb);
  _addChunk(out, 'tRNS', alpha);
  _addChunk(out, 'IDAT', ZLibEncoder(level: 9).convert(rows));
  _addChunk(out, 'IEND', const []);
  return out.takeBytes();
}

void _addChunk(BytesBuilder out, String name, List<int> data) {
  final chunk = Uint8List(12 + data.length);
  chunk.setRange(4, 8, name.codeUnits);
  chunk.setRange(8, 8 + data.length, data);
  ByteData.sublistView(chunk)
    ..setUint32(0, data.length)
    ..setUint32(8 + data.length, zipCrc32(Uint8List.sublistView(chunk, 4, 8 + data.length)));
  out.add(chunk);
}
