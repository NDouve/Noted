// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_files.dart';

ModelMesh _meshOf(List<Solid> solids) =>
    readStl(bytesOf(textStl([for (final solid in solids) ('', solid)])), ModelLimits.desktop);

SharpEdges _edges(Solid solid) => sharpEdgesOf(_meshOf([solid]));

int _corners(Solid solid) {
  final mesh = _meshOf([solid]);
  return snapCornersOf(mesh, sharpEdgesOf(mesh)).length;
}

/// The side of a roof with [angle] degrees between its two planes, that meet
/// on the Y axis; the second one the wrong way round if [turned].
Solid _fold(double angle, {bool turned = false}) {
  final x = math.cos(angle * math.pi / 180), z = math.sin(angle * math.pi / 180);
  return [
    ...[0, 0, 0, 0, 1, 0, -1, 0, 0],
    ...turned ? [0, 0, 0, 0, 1, 0, x, 0, z] : [0, 1, 0, 0, 0, 0, x, 0, z],
  ].map((value) => value.toDouble()).toList();
}

/// A round bar with [sides] sides.
Solid _bar(int sides) {
  List<double> at(int i, double z) => [
    10 * math.cos(2 * math.pi * (i % sides) / sides),
    10 * math.sin(2 * math.pi * (i % sides) / sides),
    z,
  ];
  return [
    for (var i = 0; i < sides; i++) ...[
      ...[...at(i, 0), ...at(i + 1, 0), ...at(i + 1, 5), ...at(i, 0), ...at(i + 1, 5), ...at(i, 5)],
      if (i > 0 && i < sides - 1) ...[
        ...at(0, 5),
        ...at(i, 5),
        ...at(i + 1, 5),
        ...at(0, 0),
        ...at(i + 1, 0),
        ...at(i, 0),
      ],
    ],
  ];
}

void main() {
  test('bounds are of all parts, or of those shown', () {
    final mesh = _meshOf([box(1, 2, 3), box(10, 10, 10, -20, 0, 0)]);
    expect(boundsOf(mesh), const ModelBounds((x: -20, y: 0, z: 0), (x: 1, y: 10, z: 10)));
    expect(boundsOf(mesh, shown: {'0'}), const ModelBounds((x: 0, y: 0, z: 0), (x: 1, y: 2, z: 3)));
    expect(boundsOf(mesh, shown: {'1', 'no such part'})!.center, (x: -15, y: 5, z: 5));
    expect(boundsOf(mesh, shown: {}), isNull);
    // Found once for each part, and still right for others afterward.
    expect(boundsOf(mesh, shown: {'1'})!.min.x, -20);
    expect(boundsOf(_meshOf([box(5, 5, 5)]))!.max.x, 5);
    expect(boundsOf(mesh, shown: {'0'})!.diagonal, math.sqrt(14));
  });

  test('a corner no triangle uses is outside of the bounds’ count', () {
    final mesh = readThreeMf(
      oneMesh(
        '<mesh><vertices><vertex x="0" y="0" z="0"/><vertex x="1" y="0" z="0"/><vertex x="0" y="1" z="0"/>'
        '<vertex x="50" y="50" z="50"/><vertex x="-50" y="0" z="0"/></vertices>'
        // The last one has no area.
        '<triangles><triangle v1="0" v2="1" v3="2"/><triangle v1="4" v2="0" v3="1"/></triangles></mesh>',
      ),
      ModelLimits.desktop,
    );
    expect(sizeOf(mesh), [1, 1, 0]);
    expect(mesh.vertexCount, 3);
    // Also in a mesh that came from elsewhere.
    final other = ModelMesh(
      format: mesh.format,
      unit: mesh.unit,
      positions: _meshOf([box(9, 9, 9)]).positions,
      corners: mesh.corners,
      parts: mesh.parts,
      skipped: 0,
      notes: const [],
    );
    expect(sizeOf(other), isNot([9, 9, 9]));
  });

  test('the edges of a box and a prism are sharp, not those across their sides', () {
    final cube = _edges(box(1, 2, 3));
    expect(cube.length, 12);
    expect(cube.ends, hasLength(24));
    expect(_edges(prism(3, 4, 5)).length, 9);
    expect(_corners(box(1, 2, 3)), 8);
    expect(_corners(prism(3, 4, 5)), 6);
  });

  test('each edge and corner knows its part', () {
    final mesh = _meshOf([box(1, 1, 1), prism(1, 1, 1), box(1, 1, 1)]);
    final edges = sharpEdgesOf(mesh), corners = snapCornersOf(mesh, edges);
    int count(List<int> parts, int part) => parts.where((other) => other == part).length;
    expect([for (var part = 0; part < 3; part++) count(edges.parts, part)], [12, 9, 12]);
    expect([for (var part = 0; part < 3; part++) count(corners.parts, part)], [8, 6, 8]);
    expect([for (final vertex in corners.vertices) vertex], [for (var vertex = 0; vertex < 22; vertex++) vertex]);
  });

  test('two planes make a sharp edge from 30 degrees on', () {
    // Four edges are open; the fifth is the fold.
    for (final (angle, count) in [(0.0, 4), (29.9, 4), (30.0, 5), (30.1, 5), (90.0, 5), (179.0, 5), (180.0, 5)]) {
      expect(_edges(_fold(angle)).length, count, reason: '$angle');
      expect(_edges(_fold(angle, turned: true)).length, count, reason: '$angle, turned');
    }
  });

  test('a round bar has its rims, and its sides from 30 degrees on', () {
    expect(_edges(_bar(12)).length, 36);
    expect(_edges(_bar(13)).length, 26);
    expect(_edges(_bar(64)).length, 128);
  });

  test('an edge of just 30 degrees is sharp in the rounded numbers of a binary STL', () {
    final random = math.Random(9);
    for (var i = 0; i < 400; i++) {
      final radius = 2 + 100 * random.nextDouble(), turn = random.nextDouble();
      final x = 400 * random.nextDouble() - 200, y = 400 * random.nextDouble() - 200;
      List<double> at(int side, double z) => [
        x + radius * math.cos(2 * math.pi * side / 12 + turn),
        y + radius * math.sin(2 * math.pi * side / 12 + turn),
        z,
      ];
      final tube = [
        for (var side = 0; side < 12; side++) ...[
          ...[...at(side, 0), ...at((side + 1) % 12, 0), ...at((side + 1) % 12, 20)],
          ...[...at(side, 0), ...at((side + 1) % 12, 20), ...at(side, 20)],
        ],
      ];
      final mesh = readStl(binaryStl(tube), ModelLimits.desktop);
      // Two open rims and twelve edges between the sides.
      expect(sharpEdgesOf(mesh).length, 36, reason: 'radius $radius at $x, $y');
    }
    // Yet not one that is a little less.
    expect(_edges(_fold(29.98)).length, 4);
  });

  test('an edge with one triangle or more than two is sharp', () {
    // Three flat triangles on one edge.
    const fan = [
      ...[0.0, 0.0, 0.0, 0.0, 1.0, 0.0, -1.0, 0.0, 0.0],
      ...[0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0],
      ...[0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 2.0, 0.0, 0.0],
    ];
    expect(_edges(fan).length, 7);
    expect(_edges(fan.sublist(0, 9)).length, 3);
    // Of these four edges one has two triangles that are in one plane.
    expect(_edges(fan.sublist(0, 18)).length, 4);
  });

  test('a corner is where edges meet that aren’t in line', () {
    // A flat square in four triangles round its middle, with one side divided.
    Solid square(double middle) => [
      for (final [a, b, c, d] in [
        [0.0, 0.0, middle, 0.0],
        [middle, 0.0, 2.0, 0.0],
        [2.0, 0.0, 2.0, 2.0],
        [2.0, 2.0, 0.0, 2.0],
        [0.0, 2.0, 0.0, 0.0],
      ]) ...[
        ...[a, b, 0.0],
        ...[c, d, 0.0],
        ...[1.0, 1.0, 0.0],
      ],
    ];
    expect(_edges(square(1)).length, 5);
    expect(_corners(square(1)), 4);
    // The same with the divided side bent at its middle by 0.2 degrees.
    final bent = square(1);
    bent[4] = bent[10] = 0.0018 * 1.0;
    expect(_corners(bent), 5);
  });

  test('two edges are in line up to a turn of about 0.1 degrees', () {
    for (final (turn, count) in [(0.0019, 4), (0.0021, 5)]) {
      // A flat shape with four corners, and one on a side that turns by that.
      final fan = [
        for (final [a, b, c, d] in [
          [0.0, 0.0, 10.0, 0.0],
          [10.0, 0.0, 20.0, 10 * turn],
          [20.0, 10 * turn, 20.0, 20.0],
          [20.0, 20.0, 0.0, 20.0],
          [0.0, 20.0, 0.0, 0.0],
        ]) ...[
          ...[a, b, 0.0],
          ...[c, d, 0.0],
          ...[10.0, 10.0, 0.0],
        ],
      ];
      expect(_corners(fan), count, reason: '$turn');
    }
  });

  test('a sliver the wrong way back is a corner, not a line', () {
    // The tip of a triangle: two edges in nearly one direction.
    expect(_corners([0, 0, 0, 1000, 0, 0, 1000, 0.1, 0]), 3);
  });
}
