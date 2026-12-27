// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Shapefiles, tables and zips made in code, and the fixtures.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_core/foreign_files.dart' show zipCrc32;

Uint8List fixture(String name) => File('test/fixtures/$name').readAsBytesSync();

/// The parts of a fixture shapefile.
ShapefileParts fixtureParts(String name) => (
  name: name,
  shp: fixture('$name.shp'),
  shx: fixture('$name.shx'),
  dbf: fixture('$name.dbf'),
  cpg: fixture('$name.cpg'),
);

ShapefileParts partsOf(Uint8List shp, {Uint8List? shx, Uint8List? dbf, String? cpg}) =>
    (name: 'Parcels', shp: shp, shx: shx, dbf: dbf, cpg: cpg == null ? null : utf8.encode(cpg));

/// A refusal of [problem] whose message has [text] in it.
Matcher refuses(MapFileProblem problem, String text) => throwsA(
  isA<MapFileException>()
      .having((e) => e.problem, 'problem', problem)
      .having((e) => e.message, 'message', contains(text)),
);

MapLimits smallLimits({int features = 1000, int vertices = 1000, int bytes = 1 << 20, int? zipBytes, int? unzipped}) =>
    MapLimits(
      shpBytes: bytes,
      dbfBytes: bytes,
      kmlBytes: bytes,
      zipBytes: zipBytes ?? bytes,
      unzippedBytes: unzipped ?? 4 * bytes,
      vertices: vertices,
      mapVertices: vertices,
      heldBytes: bytes,
      allHeldBytes: bytes,
      features: features,
      mapFeatures: features,
    );

/// Keeps what it is given, and divides it by [by] so that it is on the earth.
final class FakeProjector implements MapProjector {
  FakeProjector([this.by = 1e5]);

  final double by;
  List<double> raw = const [];

  @override
  void toWgs84(Float64List xy) {
    raw = List.of(xy);
    for (var i = 0; i < xy.length; i++) {
      xy[i] /= by;
    }
  }
}

final class RefusingProjector implements MapProjector {
  const RefusingProjector();

  @override
  void toWgs84(Float64List xy) => throw const MapCoordinateException();
}

Uint8List _join(Iterable<List<int>> pieces) => (BytesBuilder()..also(pieces)).takeBytes();

extension on BytesBuilder {
  void also(Iterable<List<int>> pieces) => pieces.forEach(add);
}

Uint8List _doubles(Iterable<double> values) {
  final list = values.toList();
  final data = ByteData(8 * list.length);
  for (final (i, value) in list.indexed) {
    data.setFloat64(8 * i, value, Endian.little);
  }
  return data.buffer.asUint8List();
}

Uint8List _ints(List<int> values) {
  final data = ByteData(4 * values.length);
  for (final (i, value) in values.indexed) {
    data.setInt32(4 * i, value, Endian.little);
  }
  return data.buffer.asUint8List();
}

final Uint8List nullShape = _ints([0]);

/// A point; [extra] is its Z, its M or both.
Uint8List pointShape(double x, double y, {int type = 1, List<double> extra = const []}) => _join([
  _ints([type]),
  _doubles([x, y, ...extra]),
]);

/// A set of points: x, y after x, y.
Uint8List pointsShape(List<double> xy, {int type = 8, List<double> extra = const []}) => _join([
  _ints([type]),
  Uint8List(32),
  _ints([xy.length ~/ 2]),
  _doubles([...xy, ...extra]),
]);

/// Lines or rings, each x, y after x, y. [starts] and [points] replace what the
/// parts give; [extra] is the Z and M blocks.
Uint8List partsShape(
  int type,
  List<List<double>> parts, {
  List<int>? starts,
  int? count,
  int? points,
  List<double> extra = const [],
}) {
  final given = <int>[];
  var total = 0;
  for (final part in parts) {
    given.add(total);
    total += part.length ~/ 2;
  }
  return _join([
    _ints([type]),
    Uint8List(32),
    _ints([count ?? parts.length, points ?? total, ...starts ?? given]),
    _doubles([for (final part in parts) ...part, ...extra]),
  ]);
}

/// A closed square with its corner at [x], [y].
List<double> square(double x, double y, [double size = 1]) => [
  ...[x, y],
  ...[x, y + size],
  ...[x + size, y + size],
  ...[x + size, y],
  ...[x, y],
];

Uint8List _shapeHead(int type, int length) {
  final data = ByteData(100)
    ..setInt32(0, 9994)
    ..setInt32(24, length ~/ 2)
    ..setInt32(28, 1000, Endian.little)
    ..setInt32(32, type, Endian.little);
  return data.buffer.asUint8List();
}

Uint8List buildShp(int type, List<Uint8List> shapes) {
  final records = [
    for (final (i, shape) in shapes.indexed) ...[
      (ByteData(8)
            ..setInt32(0, i + 1)
            ..setInt32(4, shape.length ~/ 2))
          .buffer
          .asUint8List(),
      shape,
    ],
  ];
  return _join([_shapeHead(type, 100 + records.fold(0, (sum, r) => sum + r.length)), ...records]);
}

Uint8List buildShx(int type, List<Uint8List> shapes) {
  final data = ByteData(8 * shapes.length);
  var at = 50;
  for (final (i, shape) in shapes.indexed) {
    data
      ..setInt32(8 * i, at)
      ..setInt32(8 * i + 4, shape.length ~/ 2);
    at += 4 + shape.length ~/ 2;
  }
  return _join([_shapeHead(type, 100 + data.lengthInBytes), data.buffer.asUint8List()]);
}

typedef Column = ({String name, String type, int length});

/// A table. Values are bytes or text, padded with spaces; a row that starts with
/// null is a deleted one.
Uint8List buildDbf(List<Column> columns, List<List<Object?>> rows, {int version = 3, int language = 0}) {
  final head = ByteData(32 + 32 * columns.length + 1)..setUint8(0, version);
  final rowLength = columns.fold(1, (sum, column) => sum + column.length);
  head
    ..setUint32(4, rows.length, Endian.little)
    ..setUint16(8, head.lengthInBytes, Endian.little)
    ..setUint16(10, rowLength, Endian.little)
    ..setUint8(29, language)
    ..setUint8(head.lengthInBytes - 1, 0x0D);
  for (final (i, column) in columns.indexed) {
    for (final (j, unit) in column.name.codeUnits.indexed) {
      head.setUint8(32 + 32 * i + j, unit);
    }
    head
      ..setUint8(32 + 32 * i + 11, column.type.codeUnitAt(0))
      ..setUint8(32 + 32 * i + 16, column.length);
  }
  final out = BytesBuilder()..add(head.buffer.asUint8List());
  for (final row in rows) {
    final deleted = row.isNotEmpty && row.first == null;
    out.addByte(deleted ? 0x2A : 0x20);
    for (final (i, value) in (deleted ? row.skip(1) : row).indexed) {
      final bytes = value is String ? latin1.encode(value) : value! as List<int>;
      out
        ..add(bytes)
        ..add(List.filled(columns[i].length - bytes.length, 0x20));
    }
  }
  return out.takeBytes();
}

/// A table with one text column.
Uint8List textTable(List<Object> values, {int language = 0, int length = 20}) => buildDbf(
  [(name: 'LABEL', type: 'C', length: length)],
  [
    for (final value in values) [value],
  ],
  language: language,
);

/// [bytes] with the change [edit] makes.
Uint8List changed(Uint8List bytes, void Function(ByteData data) edit) {
  final copy = Uint8List.fromList(bytes);
  edit(ByteData.sublistView(copy));
  return copy;
}

/// A zip in which names can repeat. [claimed] replaces the size each entry
/// states.
Uint8List buildZip(List<(String, List<int>)> entries, {bool deflate = true, int? claimed}) {
  final out = BytesBuilder(), central = BytesBuilder();
  for (final (name, data) in entries) {
    final nameBytes = utf8.encode(name);
    final packed = deflate ? ZLibEncoder(raw: true).convert(data) : data;
    final offset = out.length;
    // From the flags to the length of the extra field, the two headers agree.
    final common = ByteData(24)
      ..setUint16(0, 0x0800, Endian.little)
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
  return _join([out.takeBytes(), central.takeBytes(), end.buffer.asUint8List()]);
}

/// Everything about [features] that can be compared, so that two reads can be.
String describe(MapFeatures features) => [
  features.kinds,
  features.featureParts,
  features.partStarts,
  features.coordinates,
  features.fields,
  for (var f = 0; f < features.length; f++)
    [for (var i = 0; i < features.fields.length; i++) features.values.valueOf(f, i)],
  features.styleOf,
  features.styles,
  features.descriptions,
  features.notes,
].join('\n');

/// That the arrays fit each other, as [MapFeatures] says they do, and that every
/// coordinate is on the earth.
void expectWhole(MapFeatures features) {
  expect(features.featureParts, hasLength(features.length + 1));
  expect(features.featureParts.first, 0);
  expect(features.featureParts.last, features.partStarts.length - 1);
  expect(features.partStarts.first, 0);
  expect(features.partStarts.last, features.vertexCount);
  final xy = features.coordinates;
  for (var f = 0; f < features.length; f++) {
    final from = features.featureParts[f], to = features.featureParts[f + 1];
    if ((features.kindOf(f) == MapFeatureKind.empty) != (from == to)) fail('feature $f: kind and parts');
    for (var p = from; p < to; p++) {
      final start = features.partStarts[p], end = features.partStarts[p + 1];
      if (end <= start) fail('part $p is empty');
      if (features.kindOf(f) == MapFeatureKind.point && end != start + 1) fail('part $p of a point');
      if (features.kindOf(f) == MapFeatureKind.polygon &&
          (xy[2 * start] != xy[2 * end - 2] || xy[2 * start + 1] != xy[2 * end - 1])) {
        fail('ring $p is open');
      }
    }
    final style = features.styleOf?[f] ?? -1;
    if (style < -1 || style >= features.styles.length) fail('style of $f');
    for (var i = 0; i < features.fields.length; i++) {
      final value = features.values.valueOf(f, i);
      if (value.length > MapLimits.valueLength || wellFormed(value) != value) fail('value $f, $i');
    }
  }
  for (var i = 0; i < xy.length; i += 2) {
    if (!(xy[i].abs() <= 180 && xy[i + 1].abs() <= 90)) fail('vertex ${i ~/ 2}');
  }
}
