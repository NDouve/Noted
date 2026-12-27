// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'model_file_unit.dart';

/// The two kinds of file a Model box reads, as `format` in the data.
enum ModelFormat {
  stl,
  threeMf;

  String get code => this == stl ? 'stl' : '3mf';
  static ModelFormat? tryParse(Object? code) => switch (code) {
    'stl' => stl,
    '3mf' => threeMf,
    _ => null,
  };
}

/// What a reader left out or changed, as codes in `summary.notes`.
abstract final class ModelNote {
  static const String support = 'support';
  static const String modifier = 'modifier';
  static const String empty = 'empty';
  static const String singular = 'singular';
  static const String materials = 'materials';

  /// A slicer's settings in a 3MF that can't be read or don't fit its meshes:
  /// supports and modifiers they name may be shown.
  static const String settings = 'settings';

  /// Bytes after the last triangle of a binary STL.
  static const String trailing = 'trailing';
}

/// A part of a model: a run of its triangles.
final class ModelPart {
  const ModelPart({required this.key, required this.name, required this.firstTriangle, required this.triangles});

  /// Its place in the file (design section 2, `hidden`).
  final String key;
  final String name;

  /// The index of its first triangle, and how many follow.
  final int firstTriangle;
  final int triangles;
}

/// A model as read: triangles over shared corners, in the file's own unit and
/// axes (Z up). Nothing is rounded. It can be sent to another isolate.
final class ModelMesh {
  const ModelMesh({
    required this.format,
    required this.unit,
    required this.positions,
    required this.corners,
    required this.parts,
    required this.skipped,
    required this.notes,
  });

  final ModelFormat format;

  /// The file's unit; null for an STL, which has none.
  final ModelFileUnit? unit;

  /// x, y and z of each vertex. Corners of one part at the same place are one
  /// vertex. Two parts share one only when they are volumes of one mesh in a
  /// 3MF, at one place of it in the model.
  final Float64List positions;

  /// Three indexes into the vertices for each triangle, seen from outside
  /// counterclockwise where the file says so.
  final Uint32List corners;

  /// In the order of their triangles, covering all of them.
  final List<ModelPart> parts;

  /// Triangles without an area, which were left out.
  final int skipped;

  /// [ModelNote] codes, each once.
  final List<String> notes;

  int get triangleCount => corners.length ~/ 3;
  int get vertexCount => positions.length ~/ 3;
  int get bytes => positions.lengthInBytes + corners.lengthInBytes;
}
