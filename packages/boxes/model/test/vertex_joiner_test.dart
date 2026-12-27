// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/src/model/vertex_joiner.dart';

import 'model_files.dart';

void _add(VertexJoiner joiner, List<double> solid) {
  for (var i = 0; i < solid.length; i += 9) {
    joiner.triangle.setRange(0, 9, solid, i);
    joiner.addTriangle();
  }
}

ModelMesh _join(List<double> solid) {
  final joiner = VertexJoiner(ModelLimits.desktop, null);
  _add(joiner, solid);
  joiner.endPart('0', '');
  return joiner.finish(ModelFormat.stl, null, {});
}

void main() {
  test('corners of a part at the same place are one vertex, and -0 is 0', () {
    expect(_join(box(1, 2, 3)).vertexCount, 8);
    final mesh = _join([0, 0, 0, 1, 0, 0, 0, 1, 0, -0.0, -0.0, 0, 0, 1, 0, -1, 0, 0]);
    expect(mesh.vertexCount, 4);
    expect(mesh.positions.any((value) => value == 0 && value.isNegative), isFalse);
    // The next double is another place.
    expect(_join([0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 5e-324, 0, 1, 0, -1, 0, 0]).vertexCount, 5);
  });

  test('two parts never share a vertex', () {
    final joiner = VertexJoiner(ModelLimits.desktop, null);
    for (final key in ['0', '1', '2']) {
      _add(joiner, box(1, 1, 1));
      expect(joiner.endPart(key, ''), isTrue);
    }
    expect(joiner.endPart('3', ''), isFalse);
    final mesh = joiner.finish(ModelFormat.stl, null, {});
    expect(mesh.vertexCount, 24);
    expect(mesh.corners.sublist(36, 72).every((corner) => corner >= 8 && corner < 16), isTrue);
    expect(namesOf(mesh), ['Part 1', 'Part 2', 'Part 3']);
  });

  test('triangles without an area are left out, near zero and far from it', () {
    // Two equal corners, all in one line, and in one line but for rounding.
    const flat = [
      ...[0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 1.0, 1.0],
      ...[0.0, 0.0, 0.0, 1.0, 2.0, 3.0, 2.0, 4.0, 6.0],
      ...[0.1, 0.1, 0.0, 0.2, 0.2, 0.0, 0.3, 0.3, 0.0],
      ...[1e6 + 0.1, 0.1, 0.0, 1e6 + 0.2, 0.2, 0.0, 1e6 + 0.3, 0.3, 0.0],
    ];
    expect(_join([...flat, ...box(1, 1, 1)]).skipped, 4);
    // Thin, but with an area.
    expect(_join([0, 0, 0, 1000, 0, 0, 500, 1e-9, 0]).skipped, 0);
    expect(_join([1e6, 0, 0, 1e6 + 1000, 0, 0, 1e6 + 500, 1e-3, 0]).skipped, 0);
  });

  test('the places of a regular grid don’t crowd', () {
    final joiner = VertexJoiner(ModelLimits.desktop, null);
    const side = 150;
    for (var i = 0; i < side; i++) {
      for (var j = 0; j < side; j++) {
        _add(joiner, [
          ...[i * 0.5, j * 0.5, 0, i * 0.5 + 0.5, j * 0.5, 0, i * 0.5 + 0.5, j * 0.5 + 0.5, 0],
        ]);
      }
    }
    joiner.endPart('0', '');
    // All but the corner that no triangle has.
    expect(joiner.finish(ModelFormat.stl, null, {}).vertexCount, (side + 1) * (side + 1) - 1);
    // Three corners each; a table at most half full needs about 1.5 looks.
    expect(joiner.probes, lessThan(2 * 3 * side * side));
  });

  test('corners farther than a binary STL can write are refused', () {
    expect(_join([0, 0, 0, farthestCorner, 0, 0, 0, farthestCorner, 0]).triangleCount, 1);
    expect(() => _join([0, 0, 0, 1e39, 0, 0, 0, 1, 0]), refuses('too far away'));
    expect(() => _join([0, 0, 0, double.nan, 0, 0, 0, 1, 0]), refuses('too far away'));
  });
}
