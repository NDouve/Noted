// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'dbf_reader.dart';
import 'map_features.dart';
import 'map_limits.dart';
import 'map_text.dart';

/// The parts of one shapefile, and its [name] without an extension. The `.prj`
/// isn't here: whoever reads it gives [readShapefile] a projector.
typedef ShapefileParts = ({String name, Uint8List shp, Uint8List? shx, Uint8List? dbf, Uint8List? cpg});

/// How long the parts are, where [ShapefileParts] holds only their beginnings.
typedef ShapefileLengths = ({int shp, int? shx, int? dbf});

/// What a shapefile says before its first shape. [features] is null without an
/// index and a table, since the `.shp` itself has no count.
typedef ShapefileHead = ({MapFeatureKind kind, int? features, List<MapField> fields});

/// The bytes of a `.shp` and a `.shx` before the first record.
const int shapefileHeadBytes = 100;

/// Refuses a shapefile whose parts are too long for this device, before a byte
/// of them is read. The index has eight bytes for each shape, so its length
/// gives their number.
void checkShapefileLengths(String name, ShapefileLengths lengths, MapLimits limits) {
  final (:shp, :shx, :dbf) = lengths;
  if (shx != null && shx > shapefileHeadBytes) {
    final count = (shx - shapefileHeadBytes) ~/ 8;
    if (count > limits.features) throw MapFileException.tooManyFeatures('$name.shp', count, limits.features);
  }
  checkFileLength('$name.shp', shp, limits.shpBytes);
  if (shx != null) checkFileLength('$name.shx', shx, MapLimits.shxBytes);
  if (dbf != null) checkFileLength('$name.dbf', dbf, limits.dbfBytes);
}

/// Checks a shapefile from its headers alone: the first [shapefileHeadBytes] of
/// the `.shp` and the `.shx` and the first [DbfHead.mostBytes] of the `.dbf`
/// are enough, with the whole files' [lengths].
ShapefileHead readShapefileHead(ShapefileParts parts, MapLimits limits, {ShapefileLengths? lengths}) {
  final ShapefileParts(:name, :shp, :shx, :dbf, :cpg) = parts;
  final whole = lengths ?? _lengthsOf(parts);
  checkShapefileLengths(name, whole, limits);
  final type = _readHead('$name.shp', shp, whole.shp);
  int? count;
  if (shx != null) {
    if (_readHead('$name.shx', shx, whole.shx!) != type) {
      throw MapFileException.damaged('$name.shx', 'is for another kind of shape than $name.shp.');
    }
    if ((whole.shx! - shapefileHeadBytes) % 8 != 0) {
      throw MapFileException.damaged('$name.shx', 'ends in the middle of an entry.');
    }
    count = (whole.shx! - shapefileHeadBytes) ~/ 8;
  }
  var fields = const <MapField>[];
  if (dbf != null) {
    final rows = readDbfRows('$name.dbf', dbf, whole.dbf!);
    if (rows > limits.features) throw MapFileException.tooManyFeatures('$name.shp', rows, limits.features);
    if (count != null && count != rows) throw _rowsDiffer(name, rows, count);
    count = rows;
    fields = readDbfHead('$name.dbf', dbf, whole.dbf!, cpgFile: '$name.cpg', cpg: cpg).fields;
  }
  return (kind: type.kind, features: count, fields: fields);
}

/// Reads a shapefile whole. Its coordinates go through [projector]; null is for
/// a file that is in WGS84 longitude and latitude. Which it is, the caller
/// knows: a shapefile without a `.prj` doesn't say, and this doesn't guess.
MapFeatures readShapefile(
  ShapefileParts parts,
  MapLimits limits, {
  required MapProjector? projector,
  MapReadMeter? meter,
}) {
  final ShapefileParts(:name, :shp, :shx, :dbf, :cpg) = parts;
  readShapefileHead(parts, limits);
  final type = _readHead('$name.shp', shp, shp.length);
  final table = dbf == null ? null : readDbf('$name.dbf', dbf, cpgFile: '$name.cpg', cpg: cpg, meter: meter);
  final shapes = _ShapeReader(name, type, shp, shx, table, limits, meter);

  // Once to check and count, once to fill arrays of exactly that size.
  final size = shapes.measure();
  if (table != null && table.head.rows != size.features) throw _rowsDiffer(name, table.head.rows, size.features);
  final kinds = Uint8List(size.features);
  final featureParts = Int32List(size.features + 1);
  final partStarts = Int32List(size.parts + 1);
  final coordinates = Float64List(size.vertices * 2);
  shapes.fill(kinds, featureParts, partStarts, coordinates);
  toCheckedWgs84('$name.shp', coordinates, projector);

  final deleted = table?.deletedRows ?? 0;
  return MapFeatures(
    kinds: kinds,
    featureParts: featureParts,
    partStarts: partStarts,
    coordinates: coordinates,
    fields: table?.head.fields ?? const [],
    values: table ?? const _NoValues(),
    notes: [
      if (size.zValues > 0) (note: MapNote.zValues, count: size.zValues, names: const []),
      if (size.mValues > 0) (note: MapNote.mValues, count: size.mValues, names: const []),
      if (shx == null) (note: MapNote.noIndex, count: 1, names: const []),
      if (table == null) (note: MapNote.noFields, count: 1, names: const []),
      if (deleted > 0) (note: MapNote.deletedRows, count: deleted, names: const []),
      if (table != null && table.head.leftOut.isNotEmpty)
        (note: MapNote.binaryFields, count: table.head.leftOut.length, names: table.head.leftOut),
    ],
  );
}

/// Turns [xy] into longitude and latitude in place, and refuses [file] when one
/// of them isn't on the earth.
void toCheckedWgs84(String file, Float64List xy, MapProjector? projector) {
  try {
    projector?.toWgs84(xy);
  } on MapCoordinateException {
    throw MapFileException.damaged(file, 'has a coordinate that its coordinate system can’t have.');
  }
  for (var i = 0; i < xy.length; i += 2) {
    // Written so that NaN fails.
    if (!(xy[i].abs() <= 180 && xy[i + 1].abs() <= 90)) {
      throw MapFileException.damaged(
        file,
        projector == null
            ? 'has a coordinate that isn’t a longitude and latitude.'
            : 'has a coordinate that isn’t on the earth in its coordinate system.',
      );
    }
  }
}

ShapefileLengths _lengthsOf(ShapefileParts parts) =>
    (shp: parts.shp.length, shx: parts.shx?.length, dbf: parts.dbf?.length);

MapFileException _rowsDiffer(String name, int rows, int shapes) => MapFileException.damaged(
  '$name.dbf',
  'has ${groupedCount(rows)} rows for the ${groupedCount(shapes)} shapes of $name.shp.',
);

final class _NoValues implements MapFieldValues {
  const _NoValues();

  @override
  String valueOf(int feature, int field) => '';

  @override
  int get heldBytes => 0;
}

/// The shape types a map shows. Those with Z can have M as well.
enum _ShapeType {
  none(0, MapFeatureKind.empty),
  point(1, MapFeatureKind.point),
  line(3, MapFeatureKind.line),
  polygon(5, MapFeatureKind.polygon),
  points(8, MapFeatureKind.point),
  pointZ(11, MapFeatureKind.point, z: true),
  lineZ(13, MapFeatureKind.line, z: true),
  polygonZ(15, MapFeatureKind.polygon, z: true),
  pointsZ(18, MapFeatureKind.point, z: true),
  pointM(21, MapFeatureKind.point, m: true),
  lineM(23, MapFeatureKind.line, m: true),
  polygonM(25, MapFeatureKind.polygon, m: true),
  pointsM(28, MapFeatureKind.point, m: true);

  const _ShapeType(this.code, this.kind, {this.z = false, this.m = false});

  final int code;
  final MapFeatureKind kind;
  final bool z;
  final bool m;

  bool get single => this == point || this == pointZ || this == pointM;
}

/// The shape type of a `.shp` or a `.shx`, which begin alike.
_ShapeType _readHead(String file, Uint8List bytes, int length) {
  if (bytes.length < shapefileHeadBytes) {
    throw MapFileException.damaged(file, 'is too short to be part of a shapefile.');
  }
  final data = ByteData.sublistView(bytes);
  if (data.getInt32(0) != 9994 || data.getInt32(28, Endian.little) != 1000) {
    throw MapFileException.damaged(file, 'isn’t part of a shapefile.');
  }
  // Lengths are in words of two bytes.
  final stated = data.getInt32(24) * 2;
  if (stated != length) {
    throw MapFileException.damaged(
      file,
      stated > length ? 'is cut short: its header states more than there is.' : 'is longer than its header states.',
    );
  }
  final code = data.getInt32(32, Endian.little);
  for (final type in _ShapeType.values) {
    if (type.code == code) return type;
  }
  if (code == 31) throw MapFileException.unsupported(file, 'has 3D surfaces (MultiPatch), which a map can’t show.');
  throw MapFileException.damaged(file, 'has a kind of shape there isn’t.');
}

/// One record, its numbers checked against its length. A part of a set of
/// points is a point.
typedef _Shape = ({int parts, int points, int partsAt, int pointsAt, int? measuresAt});

const _Shape _noShape = (parts: 0, points: 0, partsAt: 0, pointsAt: 0, measuresAt: null);

final class _ShapeReader {
  _ShapeReader(this._name, this._type, Uint8List shp, Uint8List? shx, this._table, this._limits, this._meter)
    : _data = ByteData.sublistView(shp),
      _index = shx == null ? null : ByteData.sublistView(shx);

  final String _name;
  final _ShapeType _type;
  final ByteData _data;
  final ByteData? _index;
  final DbfValues? _table;
  final MapLimits _limits;
  final MapReadMeter? _meter;

  MapFileException _damaged(int record, String reason) =>
      MapFileException.damaged('$_name.shp', 'has a damaged shape (${groupedCount(record + 1)}): $reason.');

  ({int features, int parts, int vertices, int zValues, int mValues}) measure() {
    final index = _index;
    final indexed = index == null ? null : (index.lengthInBytes - shapefileHeadBytes) ~/ 8;
    final disagrees = MapFileException.damaged('$_name.shx', 'doesn’t agree with $_name.shp.');
    var features = 0, parts = 0, vertices = 0, zValues = 0, mValues = 0;
    var at = shapefileHeadBytes;
    while (at < _data.lengthInBytes) {
      if (features == _limits.features) throw MapFileException.tooManyFeatures('$_name.shp', null, _limits.features);
      final room = _data.lengthInBytes - at - 8;
      if (room < 4) throw _damaged(features, 'it is cut short');
      if (_data.getInt32(at) != features + 1) throw _damaged(features, 'its number is wrong');
      final words = _data.getInt32(at + 4);
      if (words < 2 || words > room ~/ 2) throw _damaged(features, 'its length is wrong');
      if (index != null) {
        if (features == indexed) throw disagrees;
        final entry = shapefileHeadBytes + features * 8;
        if (index.getInt32(entry) * 2 != at || index.getInt32(entry + 4) != words) throw disagrees;
      }
      final shape = _shapeAt(features, at + 8, words * 2);
      _checkPoints(features, shape);
      // A deleted row takes its shape with it.
      if (!_isDeleted(features) && shape.points > 0) {
        parts += shape.parts;
        vertices += shape.points;
        for (var part = 0; part < shape.parts; part++) {
          if (_isOpenRing(shape, part)) vertices++;
        }
        if (vertices > _limits.vertices) throw MapFileException.tooManyVertices('$_name.shp', _limits.vertices);
        if (_type.z) zValues++;
        if (_hasMeasure(shape)) mValues++;
      }
      features++;
      at += 8 + words * 2;
    }
    if (indexed != null && indexed != features) throw disagrees;
    return (features: features, parts: parts, vertices: vertices, zValues: zValues, mValues: mValues);
  }

  /// Fills arrays of the size [measure] gave.
  void fill(Uint8List kinds, Int32List featureParts, Int32List partStarts, Float64List coordinates) {
    var at = shapefileHeadBytes, part = 0, vertex = 0;
    void add(int point) {
      coordinates[2 * vertex] = _data.getFloat64(point, Endian.little);
      coordinates[2 * vertex + 1] = _data.getFloat64(point + 8, Endian.little);
      vertex++;
    }

    for (var feature = 0; feature < kinds.length; feature++) {
      final bytes = _data.getInt32(at + 4) * 2;
      final shape = _isDeleted(feature) ? _noShape : _shapeAt(feature, at + 8, bytes);
      if (shape.points > 0) kinds[feature] = _type.kind.index;
      for (var p = 0; p < shape.parts; p++) {
        partStarts[part++] = vertex;
        final start = _partStart(shape, p);
        for (var point = start; point < _partStart(shape, p + 1); point++) {
          add(shape.pointsAt + 16 * point);
        }
        if (_isOpenRing(shape, p)) add(shape.pointsAt + 16 * start);
      }
      featureParts[feature + 1] = part;
      at += 8 + bytes;
    }
    partStarts[part] = vertex;
  }

  bool _isDeleted(int record) {
    final table = _table;
    return table != null && record < table.head.rows && table.isDeleted(record);
  }

  _Shape _shapeAt(int record, int at, int bytes) {
    final code = _data.getInt32(at, Endian.little);
    if (code == 0) {
      if (bytes != 4) throw _damaged(record, 'its length is wrong');
      return _noShape;
    }
    if (code != _type.code) throw _damaged(record, 'it isn’t the kind of shape the file holds');
    if (_type.single) {
      final plain = 20 + (_type.z ? 8 : 0);
      final measured = plain + 8;
      final hasMeasure = (_type.z || _type.m) && bytes == measured;
      if (!hasMeasure && (_type.m || bytes != plain)) throw _damaged(record, 'its length is wrong');
      return (parts: 1, points: 1, partsAt: 0, pointsAt: at + 4, measuresAt: hasMeasure ? at + plain : null);
    }
    final inParts = _type.kind != MapFeatureKind.point;
    final head = inParts ? 44 : 40;
    if (bytes < head) throw _damaged(record, 'its length is wrong');
    final points = _data.getInt32(at + head - 4, Endian.little);
    final parts = inParts ? _data.getInt32(at + 36, Endian.little) : points;
    if (points < 0 || points > (bytes - head) ~/ 16) throw _damaged(record, 'its number of points is wrong');
    if (parts < 0 || parts > points || (parts == 0 && points > 0)) {
      throw _damaged(record, 'its number of parts is wrong');
    }
    final pointsAt = at + head + (inParts ? 4 * parts : 0);
    // Z and M are each a range and a value for every point. M can be left out.
    final plain = pointsAt - at + 16 * points + (_type.z ? 16 + 8 * points : 0);
    final measured = plain + 16 + 8 * points;
    final hasMeasures = (_type.z || _type.m) && bytes == measured;
    if (bytes != plain && !hasMeasures) throw _damaged(record, 'its length is wrong');
    return (
      parts: parts,
      points: points,
      partsAt: at + head,
      pointsAt: pointsAt,
      measuresAt: hasMeasures ? at + plain + 16 : null,
    );
  }

  /// The first point of [part], or for the part after the last, the end.
  int _partStart(_Shape shape, int part) => switch (_type) {
    _ when part == shape.parts => shape.points,
    _ when _type.kind == MapFeatureKind.point => part,
    _ => _data.getInt32(shape.partsAt + 4 * part, Endian.little),
  };

  void _checkPoints(int record, _Shape shape) {
    if (shape.points == 0) return;
    _meter?.steps += shape.points + shape.parts;
    if (_partStart(shape, 0) != 0) throw _damaged(record, 'its parts don’t start at its first point');
    for (var part = 1; part < shape.parts; part++) {
      final start = _partStart(shape, part);
      if (start <= _partStart(shape, part - 1) || start >= shape.points) {
        throw _damaged(record, 'its parts aren’t in order');
      }
    }
    for (var i = 0; i < 2 * shape.points; i++) {
      final value = _data.getFloat64(shape.pointsAt + 8 * i, Endian.little);
      if (!value.isFinite || value < _noData) throw _damaged(record, 'it has a coordinate that isn’t a number');
    }
  }

  /// Whether a ring doesn't end where it starts, as the format requires. It has
  /// only one reading, so it is closed.
  bool _isOpenRing(_Shape shape, int part) {
    if (_type.kind != MapFeatureKind.polygon) return false;
    final first = shape.pointsAt + 16 * _partStart(shape, part);
    final last = shape.pointsAt + 16 * (_partStart(shape, part + 1) - 1);
    return _data.getFloat64(first, Endian.little) != _data.getFloat64(last, Endian.little) ||
        _data.getFloat64(first + 8, Endian.little) != _data.getFloat64(last + 8, Endian.little);
  }

  bool _hasMeasure(_Shape shape) {
    final at = shape.measuresAt;
    if (at == null) return false;
    for (var i = 0; i < shape.points; i++) {
      if (_data.getFloat64(at + 8 * i, Endian.little) >= _noData) return true;
    }
    return false;
  }

  /// Anything less stands for "no data".
  static const double _noData = -1e38;
}
