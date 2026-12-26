// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Meshes and pictures for the tests of drawing.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:noted_box_model/model_model.dart';

import 'model_files.dart';

/// A mesh of [solids], a part each, with keys "0", "1" and so on.
ModelMesh meshOf(List<Solid> solids) => readThreeMf(
  plainThreeMf([for (final (i, solid) in solids.indexed) ('Part $i', solid)], deflate: false),
  ModelLimits.desktop,
);

/// A mesh of triangles that share no corners, each [size] of them a part.
ModelMesh soupOf(List<double> numbers, {int? size}) {
  final count = numbers.length ~/ 9, each = size ?? count;
  return ModelMesh(
    format: ModelFormat.stl,
    unit: null,
    positions: Float64List.fromList(numbers),
    corners: Uint32List.fromList([for (var i = 0; i < 3 * count; i++) i]),
    parts: [
      for (var first = 0; first < count; first += each)
        ModelPart(key: '${first ~/ each}', name: 'x', firstTriangle: first, triangles: math.min(each, count - first)),
    ],
    skipped: 0,
    notes: const [],
  );
}

/// Parts that share the vertices of one mesh, as PrusaSlicer's volumes do:
/// triangle i of [solid] is in the part i modulo [parts], so that their numbers
/// are mixed.
ModelMesh sharedMesh(Solid solid, int parts) {
  final mesh = readStl(binaryStl(solid), ModelLimits.desktop);
  final of = [
    for (var part = 0; part < parts; part++) [for (var i = part; i < mesh.triangleCount; i += parts) i],
  ];
  var first = 0;
  return ModelMesh(
    format: ModelFormat.threeMf,
    unit: ModelFileUnit.mm,
    positions: mesh.positions,
    corners: Uint32List.fromList([
      for (final triangles in of)
        for (final triangle in triangles) ...mesh.corners.sublist(3 * triangle, 3 * triangle + 3),
    ]),
    parts: [
      for (final (i, triangles) in of.indexed)
        ModelPart(
          key: '0.v$i',
          name: 'Volume $i',
          firstTriangle: (first += triangles.length) - triangles.length,
          triangles: triangles.length,
        ),
    ],
    skipped: 0,
    notes: const [],
  );
}

ModelShape shapeOf(ModelMesh mesh) => ModelShape(mesh, sharpEdgesOf(mesh));

/// A closed surface of [across] by [down] squares on the ellipsoid with these
/// radii, whose outline is convex when [ripple] is 0.
Solid ellipsoid(int across, int down, double width, double depth, double height, {double ripple = 0}) {
  List<double> at(int i, int j) {
    if (j == 0 || j == down) return [0, 0, j == 0 ? -height : height];
    final a = 2 * math.pi * (i % across) / across, b = math.pi * (j / down - 0.5);
    final r = 1 + ripple * math.sin(5 * a) * math.sin(4 * b);
    return [r * width * math.cos(b) * math.cos(a), r * depth * math.cos(b) * math.sin(a), r * height * math.sin(b)];
  }

  return [
    for (var i = 0; i < across; i++)
      for (var j = 0; j < down; j++) ...[
        if (j > 0) ...[...at(i, j), ...at(i + 1, j), ...at(i + 1, j + 1)],
        if (j < down - 1) ...[...at(i, j), ...at(i + 1, j + 1), ...at(i, j + 1)],
      ],
  ];
}

/// A box whose sides are [cells] by [cells] squares.
Solid fineBox(int cells, double width, double depth, double height) {
  final size = [width, depth, height];
  return [
    for (var axis = 0; axis < 3; axis++)
      for (final far in [0, 1])
        for (var i = 0; i < cells; i++)
          for (var j = 0; j < cells; j++)
            for (final (a, b)
                in far == 1
                    ? [(0, 0), (1, 0), (1, 1), (0, 0), (1, 1), (0, 1)]
                    : [(0, 0), (1, 1), (1, 0), (0, 0), (0, 1), (1, 1)])
              ...() {
                final place = [0.0, 0.0, 0.0];
                place[axis] = far * size[axis];
                place[(axis + 1) % 3] = size[(axis + 1) % 3] * (i + a) / cells;
                place[(axis + 2) % 3] = size[(axis + 2) % 3] * (j + b) / cells;
                return place;
              }(),
  ];
}

ModelTurn randomTurn(math.Random random) {
  double next() => 2 * random.nextDouble() - 1;
  return ModelTurn.of(next(), next(), next(), next()) ?? ModelTurn.corner;
}

/// A drawing on its own buffers.
ModelRaster drawn(
  ModelShape shape,
  ModelCamera camera, {
  Set<String> hidden = const {},
  bool edges = true,
  int? width,
  int? height,
}) => ModelRaster()
  ..draw(shape, camera, width ?? camera.width.round(), height ?? camera.height.round(), hidden: hidden, edges: edges);

extension PixelAt on ModelRaster {
  int at(int x, int y) => shades[y * width + x];

  /// The first and last column and row with something: left, top, right, bottom.
  List<int> get outline {
    final columns = [
      for (var x = 0; x < width; x++)
        if ([for (var y = 0; y < height; y++) at(x, y)].any((shade) => shade != 0)) x,
    ];
    final rows = [
      for (var y = 0; y < height; y++)
        if ([for (var x = 0; x < width; x++) at(x, y)].any((shade) => shade != 0)) y,
    ];
    return [columns.first, rows.first, columns.last, rows.last];
  }

  int get covered => shades.where((shade) => shade != 0).length;
}
