// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_files.dart';

ModelMesh _text(String text, [ModelLimits limits = ModelLimits.desktop]) => readStl(bytesOf(text), limits);

/// The bytes of a binary STL with one of its numbers replaced.
Uint8List _withNumber(Uint8List stl, int at, double value) {
  ByteData.sublistView(stl).setFloat32(at, value, Endian.little);
  return stl;
}

const String _one = 'facet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nvertex 0 1 0\nendloop\nendfacet\n';

void main() {
  group('binary', () {
    test('a cube', () {
      final mesh = readStl(binaryStl(box(10, 20, 30)), ModelLimits.desktop);
      expectWhole(mesh);
      expect((mesh.triangleCount, mesh.vertexCount, mesh.skipped), (12, 8, 0));
      expect(sizeOf(mesh), [10, 20, 30]);
      expect(volume6(mesh), 6 * 6000);
      expect([mesh.format, mesh.unit, mesh.notes], [ModelFormat.stl, null, isEmpty]);
      expect((mesh.parts.single.key, mesh.parts.single.name), ('0', 'Part 1'));
    });

    test('begins with "solid" and is still binary', () {
      expect(readStl(binaryStl(box(1, 1, 1), header: 'solid cube'), ModelLimits.desktop).triangleCount, 12);
      // Also when its length doesn't show it.
      final longer = binaryStl(box(1, 1, 1), header: 'solid cube', trailing: [1, 2]);
      expect(readStl(longer, ModelLimits.desktop).triangleCount, 12);
      final shorter = binaryStl(box(1, 1, 1), header: 'solid cube', count: 13);
      expect(() => readStl(shorter, ModelLimits.desktop), refuses('is cut off'));
      // A header full of letters leaves only the length to decide.
      final full = binaryStl(box(1, 1, 1), header: 'solid ${'x' * 74}');
      expect(readStl(full, ModelLimits.desktop).triangleCount, 12);
    });

    test('what follows the last triangle is noted', () {
      final mesh = readStl(binaryStl(box(1, 1, 1), trailing: List.filled(70, 7)), ModelLimits.desktop);
      expect(
        [mesh.triangleCount, mesh.notes],
        [
          12,
          [ModelNote.trailing],
        ],
      );
    });

    test('a normal that isn’t a number is no matter', () {
      expect(readStl(_withNumber(binaryStl(box(1, 1, 1)), 84, double.nan), ModelLimits.desktop).triangleCount, 12);
    });

    test('refusals', () {
      final cube = binaryStl(box(1, 1, 1));
      for (final value in [double.nan, double.infinity]) {
        expect(
          () => readStl(_withNumber(Uint8List.fromList(cube), 96, value), ModelLimits.desktop),
          refuses('has a number that can’t be read'),
        );
      }
      expect(
        () => readStl(Uint8List.sublistView(cube, 0, cube.length - 1), ModelLimits.desktop),
        refuses('is cut off'),
      );
      expect(() => readStl(Uint8List.sublistView(cube, 0, 60), ModelLimits.desktop), refuses('isn’t an STL file'));
      expect(() => readStl(Uint8List(0), ModelLimits.desktop), refuses('is empty'));
      expect(() => readStl(binaryStl(const []), ModelLimits.desktop), refuses('has no triangles'));
      expect(() => readStl(binaryStl(List.filled(9, 1)), ModelLimits.desktop), refuses('has no triangles'));
    });

    test('a count is checked before anything is taken for it', () {
      final meter = ModelReadMeter();
      final claims = binaryStl(box(1, 1, 1), count: 0xFFFFFFFF);
      expect(() => readStl(claims, ModelLimits.desktop, meter: meter), refuses('is cut off'));
      final many = binaryStl([for (var i = 0; i < 101; i++) ...box(1, 1, 1).sublist(0, 9)]);
      expect(
        () => readStl(many, smallLimits(triangles: 100), meter: meter),
        refuses('has 101 triangles. A model holds 100'),
      );
      expect((meter.steps, meter.taken), (0, 0));
      expect(readStl(many, smallLimits(triangles: 101)).triangleCount, 101);
    });

    test('a file over its length is refused unread', () {
      final cube = binaryStl(box(1, 1, 1));
      expect(readStl(cube, smallLimits(stlBytes: cube.length)).triangleCount, 12);
      final meter = ModelReadMeter();
      expect(
        () => readStl(cube, smallLimits(stlBytes: cube.length - 1), meter: meter),
        refuses('The most this device reads is'),
      );
      expect(meter.steps, 0);
    });
  });

  group('text', () {
    test('solids are parts, by their place and name', () {
      final mesh = _text(textStl([('Plate', box(10, 20, 30)), ('My  rib\t2', prism(3, 4, 5)), ('', box(1, 1, 1))]));
      expectWhole(mesh);
      expect(namesOf(mesh), ['Plate', 'My rib 2', 'Part 3']);
      expect(keysOf(mesh), ['0', '1', '2']);
      expect([for (final part in mesh.parts) part.triangles], [12, 8, 12]);
      expect(volume6(mesh), closeTo(6 * (6000 + 30 + 1), 1e-9));
    });

    test('any white space, capitals or not', () {
      final plain = textStl([('a', box(1, 2, 3))]);
      for (final text in [
        plain.replaceAll('\n', '\r\n'),
        plain.replaceAll('\n', '\r'),
        plain.replaceAll(' ', '\t \t'),
        plain.replaceAll('\n', '\n\n  '),
        plain.toUpperCase(),
        '\uFEFF$plain',
        '\n $plain\n\t\r\n',
        plain.trimRight(),
      ]) {
        final mesh = _text(text);
        expect([...sizeOf(mesh), mesh.vertexCount], [1, 2, 3, 8]);
        expect(mesh.parts.single.name.toLowerCase(), 'a');
      }
    });

    test('a file of one line', () {
      final text = textStl([('my solid part', box(1, 1, 1)), ('other', box(1, 1, 1, 5))]).replaceAll('\n', ' ');
      final mesh = _text(text);
      expect(namesOf(mesh), ['my solid part', 'other']);
      expect(sizeOf(mesh), [6, 1, 1]);
    });

    test('names are cleaned and cut', () {
      expect(namesOf(_text('solid \u202Eevil\u0007 name\n${_one}endsolid\n')), ['evil name']);
      final long = namesOf(_text('solid ${'ab' * 200}\n${_one}endsolid')).single;
      expect(long, 'ab' * 50);
      // Not in the middle of a character.
      expect(namesOf(_text('solid ${'a' * 99}😀\n${_one}endsolid')).single, 'a' * 99);
      // Bytes that aren't UTF-8 only cost their own characters.
      final bytes = bytesOf('solid a?b\n${_one}endsolid');
      bytes[bytes.indexOf(0x3F)] = 0xFF;
      expect(namesOf(readStl(bytes, ModelLimits.desktop)), ['a\uFFFDb']);
    });

    test('an empty solid is noted, and the others keep their place', () {
      final mesh = _text('solid a\nendsolid a\nsolid b\n${_one}endsolid b\n');
      expect([...keysOf(mesh), ...namesOf(mesh), ...mesh.notes], ['1', 'b', ModelNote.empty]);
    });

    test('triangles without an area are skipped and counted', () {
      final flat = facet([0, 0, 0, 1, 1, 1, 2, 2, 2]);
      final mesh = _text('solid a\n$flat$_one${facet([1, 1, 1, 1, 1, 1, 5, 0, 0])}endsolid a');
      expect((mesh.triangleCount, mesh.skipped), (1, 2));
      expect(sizeOf(mesh), [1, 1, 0]);
      expect(() => _text('solid a\n${flat}endsolid a'), refuses('has no triangles'));
    });

    test('a normal of "nan", as programs write it, is no matter', () {
      expect(_text('solid a\n${_one.replaceFirst('0 0 1', '-nan nan nan')}endsolid').triangleCount, 1);
    });

    test('refusals', () {
      String solid(String content) => 'solid a\n${content}endsolid a\n';
      for (final (text, reason) in [
        (solid(_one.replaceFirst('vertex 0 1 0\n', '')), 'without three corners'),
        (solid(_one.replaceFirst('endloop', 'vertex 1 1 0\nendloop')), 'more than three corners'),
        (solid(_one.replaceFirst('1 0 0', '1 0')), 'has a number that can’t be read'),
        (solid(_one.replaceFirst('1 0 0', '1 0 0 0')), 'has text that isn’t part of an STL'),
        for (final number in ['nan', 'inf', '0x10', '1e999', '1,5'])
          (solid(_one.replaceFirst('vertex 1', 'vertex $number')), 'has a number that can’t be read'),
        (solid(_one.replaceFirst('vertex 1', 'vertex 1e39')), 'too far away'),
        (solid(_one.replaceFirst('outer', 'inner')), 'has text that isn’t part of an STL'),
        (solid('<svg>'), 'has text that isn’t part of an STL'),
        ('${solid(_one)}and more', 'has text after its last solid'),
        ('${solid(_one)}facet normal', 'has text after its last solid'),
        ('solid a\n$_one', 'is cut off'),
        (solid(_one).substring(0, 60), 'is cut off'),
        (solid(_one).substring(0, 65), 'is cut off'),
        (solid(''), 'has no triangles'),
        ('solid', 'is cut off'),
      ]) {
        expect(() => _text(text), refuses(reason), reason: text);
      }
    });

    test('one facet over the cap is refused', () {
      final text = 'solid a\n${_one * 101}endsolid';
      expect(
        () => _text(text, smallLimits(triangles: 100)),
        refuses('has more than 100 triangles. A model holds 100'),
      );
    });

    test('facets are counted one by one, up to the cap', () {
      final meter = ModelReadMeter();
      final text = 'solid a\n${_one * 5000}endsolid';
      expect(
        () => readStl(bytesOf(text), smallLimits(triangles: 100), meter: meter),
        refuses('has more than 100 triangles. A model holds 100'),
      );
      // 21 words and the triangle for each of the hundred.
      expect(meter.steps, lessThan(23 * 101));
      expect(meter.taken, lessThan(100 * 100));
      expect(readStl(bytesOf('solid a\n${_one * 100}endsolid'), smallLimits(triangles: 100)).triangleCount, 100);
    });

    test('corners are counted up to the cap', () {
      final text = textStl([('a', box(1, 1, 1))]);
      expect(_text(text, smallLimits(vertices: 8)).vertexCount, 8);
      expect(() => _text(text, smallLimits(vertices: 7)), refuses('has more than 7 corners. A model holds 7'));
    });

    test('solids are counted up to the cap', () {
      String solids(int count) => 'solid\n${_one}endsolid\n' * count;
      expect(_text(solids(ModelLimits.parts)).parts, hasLength(ModelLimits.parts));
      expect(() => _text(solids(ModelLimits.parts + 1)), refuses('has more than 1,000 parts'));
    });

    test('every byte is looked at a few times at most, whatever is written', () {
      for (final text in [
        'solid ${'facet ' * 20000}',
        'solid ${'solid ' * 20000}',
        'solid a\n${_one}endsolid ${'solid facet ' * 20000}',
        'solid a endsolid a ' * 20000,
      ]) {
        final meter = ModelReadMeter();
        try {
          readStl(bytesOf(text), ModelLimits.desktop, meter: meter);
        } on Object catch (_) {}
        expect(meter.steps, lessThan(text.length));
        expect(meter.taken, lessThan(1000));
      }
    });
  });
}
