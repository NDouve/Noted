// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Model files made in code, and the fixtures.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_core/foreign_files.dart' show ImportException, zipCrc32;

Uint8List fixture(String name) => File('test/fixtures/$name').readAsBytesSync();

/// A refusal whose reason has [text] in it, and can follow a file's name.
Matcher refuses(String text) => throwsA(
  isA<ImportException>()
      .having((e) => e.reason, 'reason', contains(text))
      .having((e) => e.reason, 'reason', matches(RegExp(r'^(is|has|isn’t|uses|refers|can’t) .*[^.]$'))),
);

/// Limits that a small file is over.
ModelLimits smallLimits({
  int stlBytes = 1 << 24,
  int threeMfBytes = 1 << 24,
  int partBytes = 1 << 24,
  int unpackedBytes = 1 << 25,
  int triangles = 100000,
  int vertices = 100000,
}) => ModelLimits(
  stlBytes: stlBytes,
  threeMfBytes: threeMfBytes,
  partBytes: partBytes,
  unpackedBytes: unpackedBytes,
  triangles: triangles,
  vertices: vertices,
  heldBytes: 1 << 26,
  allHeldBytes: 1 << 26,
);

/// Triangles, nine numbers each, counterclockwise from outside.
typedef Solid = List<double>;

/// Two triangles for each side; corners in order from outside.
Solid _faces(List<List<double>> points, List<List<int>> faces) => [
  for (final face in faces)
    for (var i = 1; i + 1 < face.length; i++) ...[...points[face[0]], ...points[face[i]], ...points[face[i + 1]]],
];

/// A box with its lowest corner at [x], [y], [z]: 12 triangles.
Solid box(double width, double depth, double height, [double x = 0, double y = 0, double z = 0]) => _faces(
  [
    for (final up in [0.0, height])
      for (final [a, b] in [
        [0.0, 0.0],
        [width, 0.0],
        [width, depth],
        [0.0, depth],
      ])
        [x + a, y + b, z + up],
  ],
  const [
    [3, 2, 1, 0],
    [4, 5, 6, 7],
    [0, 1, 5, 4],
    [1, 2, 6, 5],
    [2, 3, 7, 6],
    [3, 0, 4, 7],
  ],
);

/// A prism on the triangle 0,0 – [width],0 – 0,[depth]: 8 triangles.
Solid prism(double width, double depth, double height) => _faces(
  [
    for (final up in [0.0, height])
      for (final [a, b] in [
        [0.0, 0.0],
        [width, 0.0],
        [0.0, depth],
      ])
        [a, b, up],
  ],
  const [
    [2, 1, 0],
    [3, 4, 5],
    [0, 1, 4, 3],
    [1, 2, 5, 4],
    [2, 0, 3, 5],
  ],
);

/// The acceptance case: a rack of 450 x 600 x 180 mm in seven parts, none of
/// which is that size.
final List<(String, Solid)> rack = [
  ('Base', box(450, 600, 6)),
  for (final (i, [x, y]) in [
    [0.0, 0.0],
    [430.0, 0.0],
    [0.0, 580.0],
    [430.0, 580.0],
  ].indexed)
    ('Post ${i + 1}', box(20, 20, 168, x, y, 6)),
  ('Left rail', box(20, 600, 6, 0, 0, 174)),
  ('Right rail', box(20, 600, 6, 430, 0, 174)),
];

// STL.

/// A binary STL. [count] replaces the number of triangles in its head.
Uint8List binaryStl(Solid solid, {String header = '', int? count, List<int> trailing = const []}) {
  final triangles = solid.length ~/ 9;
  final data = ByteData(84 + 50 * triangles);
  for (final (i, unit) in header.codeUnits.indexed) {
    data.setUint8(i, unit);
  }
  data.setUint32(80, count ?? triangles, Endian.little);
  for (var i = 0; i < triangles; i++) {
    for (var j = 0; j < 9; j++) {
      data.setFloat32(84 + 50 * i + 12 + 4 * j, solid[9 * i + j], Endian.little);
    }
  }
  return Uint8List.fromList([...data.buffer.asUint8List(), ...trailing]);
}

String facet(List<double> triangle) => [
  'facet normal 0 0 0',
  'outer loop',
  for (var i = 0; i < 9; i += 3) 'vertex ${triangle[i]} ${triangle[i + 1]} ${triangle[i + 2]}',
  'endloop',
  'endfacet',
  '',
].join('\n');

String facets(Solid solid) => [for (var i = 0; i < solid.length; i += 9) facet(solid.sublist(i, i + 9))].join();

String textStl(List<(String, Solid)> solids) =>
    [for (final (name, solid) in solids) 'solid $name\n${facets(solid)}endsolid $name\n'].join();

Uint8List bytesOf(String text) => utf8.encode(text);

// 3MF.

const String coreNamespace = 'http://schemas.microsoft.com/3dmanufacturing/core/2015/02';
const String productionNamespace = 'http://schemas.microsoft.com/3dmanufacturing/production/2015/06';
const String materialsNamespace = 'http://schemas.microsoft.com/3dmanufacturing/material/2015/02';
const String modelType = 'http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel';

String modelXml({String resources = '', String build = '', String attributes = 'unit="millimeter"'}) =>
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<model $attributes xmlns="$coreNamespace" xmlns:p="$productionNamespace" xmlns:m="$materialsNamespace">\n'
    '<resources>\n$resources</resources>\n<build>\n$build</build>\n</model>\n';

/// `<mesh>` with each place once.
String meshXml(Solid solid) {
  final vertices = <String, int>{};
  final triangles = StringBuffer();
  for (var i = 0; i < solid.length; i += 9) {
    final at = [
      for (var j = i; j < i + 9; j += 3)
        vertices.putIfAbsent('x="${solid[j]}" y="${solid[j + 1]}" z="${solid[j + 2]}"', () => vertices.length),
    ];
    triangles.write('<triangle v1="${at[0]}" v2="${at[1]}" v3="${at[2]}"/>\n');
  }
  return '<mesh>\n<vertices>\n${vertices.keys.map((v) => '<vertex $v/>\n').join()}</vertices>\n'
      '<triangles>\n$triangles</triangles>\n</mesh>';
}

/// An object; [content] is [meshXml], or components.
String objectXml(int id, String content, {String? name, String type = 'model'}) =>
    '<object id="$id" type="$type"${name == null ? '' : ' name="$name"'}>$content</object>\n';

String _reference(String element, int id, String? path, String? transform) =>
    '<$element objectid="$id"${path == null ? '' : ' p:path="$path"'}'
    '${transform == null ? '' : ' transform="$transform"'}/>\n';

String item(int id, {String? path, String? transform}) => _reference('item', id, path, transform);

String component(int id, {String? path, String? transform}) => _reference('component', id, path, transform);

String components(List<String> all) => '<components>\n${all.join()}</components>';

String moveBy(num x, num y, num z) => '1 0 0 0 1 0 0 0 1 $x $y $z';

String relationships(String target, {String type = modelType, String more = ''}) =>
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
    '<Relationship Target="$target" Id="rel0" Type="$type"$more/></Relationships>';

/// A 3MF whose start part is [model]; [more] are its other parts.
Uint8List threeMf(
  String model, {
  Map<String, String> more = const {},
  String start = '3D/3dmodel.model',
  String? rels,
  bool deflate = true,
}) => buildZip([
  ('[Content_Types].xml', bytesOf('<Types/>')),
  ('_rels/.rels', bytesOf(rels ?? relationships('/$start'))),
  (start, bytesOf(model)),
  for (final MapEntry(:key, :value) in more.entries) (key, bytesOf(value)),
], deflate: deflate);

/// A 3MF of one object for each solid.
Uint8List plainThreeMf(List<(String, Solid)> solids, {String unit = 'millimeter', bool deflate = true}) => threeMf(
  modelXml(
    attributes: 'unit="$unit"',
    resources: [for (final (i, (name, solid)) in solids.indexed) objectXml(i + 1, meshXml(solid), name: name)].join(),
    build: [for (var i = 0; i < solids.length; i++) item(i + 1)].join(),
  ),
  deflate: deflate,
);

/// A 3MF with one mesh, and one build item for it.
Uint8List oneMesh(String mesh) => threeMf(modelXml(resources: objectXml(1, mesh), build: item(1)));

/// `Metadata/model_settings.config` for one object: its name, and the id, name
/// and subtype of its parts.
String bambuSettings(int object, String name, List<(int, String, String)> parts) =>
    '<?xml version="1.0" encoding="UTF-8"?>\n<config>\n<object id="$object">\n'
    '<metadata key="name" value="$name"/>\n<metadata key="extruder" value="1"/>\n'
    '${[for (final (id, name, subtype) in parts) '<part id="$id" subtype="$subtype">\n<metadata key="name" value="$name"/>\n</part>\n'].join()}'
    '</object>\n</config>\n';

/// A zip. [claimed] replaces the unpacked sizes in the headers; [encrypted]
/// entries say so in their flags, which are [mark].
Uint8List buildZip(
  List<(String, List<int>)> entries, {
  bool deflate = true,
  int? claimed,
  Set<String> encrypted = const {},
  int mark = 0x0801,
}) {
  final out = BytesBuilder(), central = BytesBuilder();
  for (final (name, data) in entries) {
    final nameBytes = utf8.encode(name);
    final packed = deflate ? ZLibEncoder(raw: true).convert(data) : data;
    final offset = out.length;
    // From the flags to the length of the extra field, the two headers agree.
    final common = ByteData(24)
      ..setUint16(0, encrypted.contains(name) ? mark : 0x0800, Endian.little)
      ..setUint16(2, deflate ? 8 : 0, Endian.little)
      ..setUint32(8, zipCrc32(data), Endian.little)
      ..setUint32(12, packed.length, Endian.little)
      ..setUint32(16, claimed ?? data.length, Endian.little)
      ..setUint16(20, nameBytes.length, Endian.little);
    out
      ..add([0x50, 0x4B, 3, 4, 20, 0])
      ..add(common.buffer.asUint8List())
      ..add(nameBytes)
      ..add(packed);
    central
      ..add([0x50, 0x4B, 1, 2, 20, 0, 20, 0])
      ..add(common.buffer.asUint8List())
      ..add(Uint8List(10))
      ..add((ByteData(4)..setUint32(0, offset, Endian.little)).buffer.asUint8List())
      ..add(nameBytes);
  }
  final end = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, entries.length, Endian.little)
    ..setUint16(10, entries.length, Endian.little)
    ..setUint32(12, central.length, Endian.little)
    ..setUint32(16, out.length, Endian.little);
  return Uint8List.fromList([...out.takeBytes(), ...central.takeBytes(), ...end.buffer.asUint8List()]);
}

/// A zip laid out byte for byte as miniz writes it, whose source this follows.
/// Common to both forms: the local headers have no checksum and sizes, bit 3 of
/// the flags says that a data descriptor with them follows each entry, and the
/// names are UTF-8.
///
/// Without [zip64]: `mz_zip_writer_add_staged_open` and `..._finish` in the
/// `src/miniz/miniz.c` of PrusaSlicer 2.4.2 and 2.7.4, BambuStudio 1.9 and
/// OrcaSlicer's main branch. For a model of up to 16 GiB, as they announce it,
/// it sets 20 bytes aside in the local header: a field 0x9999 of zeros, to be
/// replaced if the model gets that large. There is no zip64 record.
///
/// With [zip64]: `mz_zip_writer_add_read_buf_callback` and
/// `mz_zip_writer_finalize_archive` of miniz 3.0.2 for the same announcement.
/// Every entry has an empty zip64 field, 64-bit sizes in its descriptor, and
/// the archive ends with a zip64 record and its locator, though all the 32-bit
/// fields hold their values.
Uint8List minizZip(List<(String, List<int>)> entries, {required bool zip64}) {
  final out = BytesBuilder(), central = BytesBuilder();
  Uint8List numbers(List<(int bytes, int value)> all) {
    final bytes = BytesBuilder();
    for (final (size, value) in all) {
      for (var i = 0; i < size; i++) {
        bytes.addByte(i < 6 ? (value >> (8 * i)) & 0xFF : 0);
      }
    }
    return bytes.takeBytes();
  }

  for (final (name, data) in entries) {
    final nameBytes = utf8.encode(name), packed = ZLibEncoder(raw: true).convert(data), offset = out.length;
    final crc = zipCrc32(data), size = zip64 ? 8 : 4;
    final localExtra = switch (zip64) {
      true => numbers([(2, 1), (2, 0)]),
      false when name.endsWith('.model') => numbers([(2, 0x9999), (2, 16), (8, 0), (8, 0)]),
      _ => Uint8List(0),
    };
    final centralExtra = zip64 ? localExtra : Uint8List(0);
    // The version needed, the flags, deflate, and a time and date.
    const common = [(2, 20), (2, 0x0808), (2, 8), (2, 0x6000), (2, 0x5B99)];
    out
      ..add(
        numbers([(4, 0x04034b50), ...common, (4, 0), (4, 0), (4, 0), (2, nameBytes.length), (2, localExtra.length)]),
      )
      ..add(nameBytes)
      ..add(localExtra)
      ..add(packed)
      ..add(numbers([(4, 0x08074b50), (4, crc), (size, packed.length), (size, data.length)]));
    central
      ..add(numbers([(4, 0x02014b50), (2, 0), ...common, (4, crc), (4, packed.length), (4, data.length)]))
      // No comment, disk 0, no attributes.
      ..add(numbers([(2, nameBytes.length), (2, centralExtra.length), (2, 0), (2, 0), (2, 0), (4, 0), (4, offset)]))
      ..add(nameBytes)
      ..add(centralExtra);
  }
  final place = out.length, size = central.length, count = entries.length;
  out.add(central.takeBytes());
  if (zip64) {
    final record = out.length;
    out
      ..add(numbers([(4, 0x06064b50), (8, 44), (2, 0x031E), (2, 45), (4, 0), (4, 0)]))
      ..add(numbers([(8, count), (8, count), (8, size), (8, place)]))
      ..add(numbers([(4, 0x07064b50), (4, 0), (8, record), (4, 1)]));
  }
  out.add(numbers([(4, 0x06054b50), (2, 0), (2, 0), (2, count), (2, count), (4, size), (4, place), (2, 0)]));
  return out.takeBytes();
}

/// `Metadata/Slic3r_PE_model.config` for one object, as PrusaSlicer writes it:
/// its name, and the first and last triangle, name and type of its volumes.
String prusaSettings(int object, String name, List<(int, int, String, String)> volumes) => [
  '<?xml version="1.0" encoding="UTF-8"?>\n<config>\n <object id="$object" instances_count="1">\n',
  '  <metadata type="object" key="name" value="$name"/>\n',
  for (final (first, last, name, type) in volumes) ...[
    '  <volume firstid="$first" lastid="$last">\n',
    if (name.isNotEmpty) '   <metadata type="volume" key="name" value="$name"/>\n',
    if (type == 'ParameterModifier') '   <metadata type="volume" key="modifier" value="1"/>\n',
    '   <metadata type="volume" key="volume_type" value="$type"/>\n',
    '   <metadata type="volume" key="matrix" value="1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1"/>\n',
    '   <mesh edges_fixed="0" degenerate_facets="0" facets_removed="0" facets_reversed="0" backwards_edges="0"/>\n',
    '  </volume>\n',
  ],
  ' </object>\n</config>\n',
].join();

// What was read.

/// The width, depth and height of all of [mesh].
List<double> sizeOf(ModelMesh mesh) {
  final bounds = boundsOf(mesh)!;
  return [bounds.width, bounds.depth, bounds.height];
}

/// Six times the volume [mesh] encloses: above 0 when its triangles face out.
double volume6(ModelMesh mesh) {
  var sum = 0.0;
  for (var t = 0; t < mesh.triangleCount; t++) {
    final a = pointOfVertex(mesh, mesh.corners[3 * t]);
    final b = pointOfVertex(mesh, mesh.corners[3 * t + 1]);
    final c = pointOfVertex(mesh, mesh.corners[3 * t + 2]);
    sum += a.x * (b.y * c.z - b.z * c.y) - a.y * (b.x * c.z - b.z * c.x) + a.z * (b.x * c.y - b.y * c.x);
  }
  return sum;
}

List<String> namesOf(ModelMesh mesh) => [for (final part in mesh.parts) part.name];
List<String> keysOf(ModelMesh mesh) => [for (final part in mesh.parts) part.key];

/// Everything a reader promises about a mesh.
void expectWhole(ModelMesh mesh) {
  expect(mesh.triangleCount, greaterThan(0));
  expect(mesh.positions.every((value) => value.isFinite), isTrue);
  expect(mesh.corners.every((corner) => corner < mesh.vertexCount), isTrue);
  var next = 0;
  for (final part in mesh.parts) {
    expect(part.firstTriangle, next);
    expect(part.triangles, greaterThan(0));
    expect(part.name, isNotEmpty);
    expect(part.name.length, lessThanOrEqualTo(ModelLimits.nameLength));
    next += part.triangles;
  }
  expect(next, mesh.triangleCount);
  expect(keysOf(mesh).toSet(), hasLength(mesh.parts.length));
}
