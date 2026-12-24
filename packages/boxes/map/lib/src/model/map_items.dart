// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'json_value.dart';
import 'map_data_limits.dart';
import 'map_features.dart';
import 'map_text.dart';

/// The map's lists; the name is the key in the data.
enum MapList { layers, pins }

/// The place of an entry in one of the map's lists.
typedef MapPlace = ({MapList list, int index});

/// The file a layer was imported from; the name is the value in the data.
enum MapLayerFormat { shapefile, kml, kmz }

/// Where a layer's coordinate system comes from; the name is the value in the
/// data.
enum MapSystemSource {
  /// The format says it: KML is always WGS84.
  file,

  /// The shapefile's `.prj`.
  prj,

  /// The user picked it from the list.
  user,
}

/// An area in WGS84 longitude and latitude, in degrees.
final class MapBounds {
  const MapBounds._(this.west, this.south, this.east, this.north);

  /// Null for numbers that aren't an area on the earth. One of no size is.
  static MapBounds? tryOf(double west, double south, double east, double north) =>
      isLongitude(west) && isLatitude(south) && isLongitude(east) && isLatitude(north) && west <= east && south <= north
      ? MapBounds._(west, south, east, north)
      : null;

  static MapBounds? tryRead(Object? json) => switch (json) {
    [final num west, final num south, final num east, final num north] => tryOf(
      west.toDouble(),
      south.toDouble(),
      east.toDouble(),
      north.toDouble(),
    ),
    _ => null,
  };

  final double west;
  final double south;
  final double east;
  final double north;

  /// Whether it has a width and a height.
  bool get isArea => west < east && south < north;

  /// The area around this one and [other].
  MapBounds around(MapBounds other) => MapBounds._(
    west < other.west ? west : other.west,
    south < other.south ? south : other.south,
    east > other.east ? east : other.east,
    north > other.north ? north : other.north,
  );

  List<num> toJson() => [jsonNumber(west), jsonNumber(south), jsonNumber(east), jsonNumber(north)];

  @override
  bool operator ==(Object other) =>
      other is MapBounds && other.west == west && other.south == south && other.east == east && other.north == north;

  @override
  int get hashCode => Object.hash(west, south, east, north);

  @override
  String toString() => 'MapBounds($west, $south, $east, $north)';
}

/// Whether [value] is finite and within ±180. No NaN is.
bool isLongitude(double value) => value.abs() <= 180;

/// Whether [value] is finite and within ±90. No NaN is.
bool isLatitude(double value) => value.abs() <= 90;

/// A layer's coordinate system, to show. What converts the file works from the
/// file itself, or from [id].
final class MapLayerSystem {
  const MapLayerSystem.file() : this._(MapSystemSource.file, null, 'WGS84');
  const MapLayerSystem.prj(String name) : this._(MapSystemSource.prj, null, name);
  const MapLayerSystem.user(String id, String name) : this._(MapSystemSource.user, id, name);
  const MapLayerSystem._(this.from, this.id, this.name);

  final MapSystemSource from;

  /// `EPSG:<code>` of the one the user picked, else null. A stored one may not
  /// be in this version's list: then the layer needs a newer Noted.
  final String? id;

  final String name;

  MapLayerSystem named(String name) => MapLayerSystem._(from, id, name);

  Map<String, Object?> toJson() => {'from': from.name, 'id': ?id, 'name': name};
}

/// What was read from a layer's files at the import. The file is the truth;
/// this is what shows before it is read, so what can't be used of a stored one
/// is left out instead of making the layer unusable.
final class MapSummary {
  /// [fields] can be every field: [toJson] keeps the first
  /// [MapDataLimits.summaryFields] and the count.
  MapSummary({
    this.features = 0,
    this.points = 0,
    this.lines = 0,
    this.polygons = 0,
    this.empty = 0,
    this.bounds,
    this.fields = const [],
    int? fieldCount,
    this.notes = const [],
  }) : fieldCount = fieldCount ?? fields.length;

  factory MapSummary.read(Object? json) {
    if (json is! Map) return MapSummary();
    int count(String key) => switch (json[key]) {
      final int count when count >= 0 => count,
      _ => 0,
    };
    List<Object?> list(String key) => switch (json[key]) {
      final List<Object?> list => list,
      _ => const [],
    };
    final fields = [
      for (final field in list('fields'))
        if (field case {'name': final String name})
          (name: name, type: MapFieldType.values.asNameMap()[(field as Map)['type']] ?? MapFieldType.text),
    ];
    final total = count('fieldCount');
    return MapSummary(
      features: count('features'),
      points: count('points'),
      lines: count('lines'),
      polygons: count('polygons'),
      empty: count('empty'),
      bounds: MapBounds.tryRead(json['bounds']),
      fields: List.unmodifiable(fields),
      fieldCount: total > fields.length ? total : fields.length,
      notes: List.unmodifiable(list('notes').whereType<String>()),
    );
  }

  final int features;
  final int points;
  final int lines;
  final int polygons;

  /// Features without a shape.
  final int empty;

  /// Null when nothing has a place.
  final MapBounds? bounds;

  /// The first fields. A long name is cut, so the name for a label comes from
  /// the file.
  final List<MapField> fields;

  /// How many fields the file has.
  final int fieldCount;

  /// The names of `MapNote`s, also of ones this version doesn't know.
  final List<String> notes;

  Map<String, Object?> toJson() => {
    'features': features,
    'points': points,
    'lines': lines,
    'polygons': polygons,
    'empty': empty,
    'bounds': ?bounds?.toJson(),
    'fields': [
      for (final field in fields.take(MapDataLimits.summaryFields))
        {'name': cutText(field.name, MapDataLimits.summaryFieldLength), 'type': field.type.name},
    ],
    if (fieldCount > MapDataLimits.summaryFields) 'fieldCount': fieldCount,
    'notes': notes,
  };
}

/// An entry of one of the map's lists.
///
/// It is a view of its [json], which keeps the keys and the order it was read
/// with. A change makes a new entry from the changed JSON, so an entry is
/// always what a later read gives.
sealed class MapItem {
  MapItem(this.json);

  /// Unmodifiable.
  final Object? json;

  /// The UTF-8 bytes of [json] without the bytes of embedded files. Throws for
  /// a number JSON can't write.
  late final int bytes = jsonBytes(_withoutFileData());

  /// The characters of its embedded files' base64.
  late final int embeddedLength = _fileData.fold(0, (sum, data) => sum + data.length);

  /// Whether JSON can write it: a file can hold `1e999`, which it can't.
  late final bool isWritable = isJsonWritable(json);

  Map<String, Object?> get _files => switch (json) {
    {'files': final Map<String, Object?> files} => files,
    _ => const {},
  };

  Iterable<String> get _fileData sync* {
    for (final ref in _files.values) {
      if (ref case {'data': final String data}) yield data;
    }
  }

  Object? _withoutFileData() {
    if (_fileData.isEmpty) return json;
    return changedJson(json! as Map<String, Object?>, {
      'files': {
        for (final MapEntry(:key, :value) in _files.entries)
          key: value is Map<String, Object?> && value['data'] is String
              ? changedJson(value, const {'data': null})
              : value,
      },
    });
  }

  /// The files it keeps in the page's folder, as stored. A later version may
  /// nest them deeper: a copy of the page needs those too.
  late final List<String> folderFiles = () {
    final names = <String>[];
    void collect(Object? value) {
      switch (value) {
        case Map():
          if (value['file'] case final String name when name.isNotEmpty) names.add(name);
          value.values.forEach(collect);
        case List():
          value.forEach(collect);
      }
    }

    if (json case {'files': final Object? files}) collect(files);
    return List<String>.unmodifiable(names);
  }();
}

/// Why this version can't use an entry.
enum MapUnusableReason { notAnObject, noId, repeatedId, badValue }

/// An entry this version can't use, kept as it was read. It has no address but
/// its place in the list, and can only be deleted.
final class UnusableMapItem extends MapItem {
  UnusableMapItem(super.json, this.reason);

  final MapUnusableReason reason;

  /// The usable entry's id it repeats, or null.
  String? get repeats => switch (json) {
    {'id': final String id} when reason == MapUnusableReason.repeatedId => id,
    _ => null,
  };

  /// Its name to show, or null.
  String? get name => switch (json) {
    {'name': final String name} => name,
    _ => null,
  };
}

/// An entry with an id of its own and values this version knows.
sealed class UsableMapItem extends MapItem {
  UsableMapItem(super.json, this.id, this.name);

  final String id;

  /// As stored: a file can hold any text. A pin's may be empty.
  final String name;

  @override
  Map<String, Object?> get json => super.json! as Map<String, Object?>;
}

final class MapLayer extends UsableMapItem {
  MapLayer._(
    super.json,
    super.id,
    super.name, {
    required this.isVisible,
    required this.color,
    required this.width,
    required this.label,
    required this.format,
    required this.member,
    required this.system,
  });

  final bool isVisible;

  /// 0xRRGGBB; null for the file's own, else the palette's.
  final int? color;

  /// The line width in logical pixels, within the limits; null for the file's
  /// own, else the default.
  final double? width;

  /// The field its labels show, or null.
  final String? label;

  final MapLayerFormat format;

  /// The shapefile inside a zip, else null.
  final String? member;

  final MapLayerSystem system;

  late final MapSummary summary = MapSummary.read(json['summary']);

  /// The files by part (`shp`, `dbf`, `kml`, `zip` and so on), each the JSON of
  /// an attachment reference as stored: this library knows no attachments.
  late final Map<String, Map<String, Object?>> files = Map.unmodifiable({
    for (final MapEntry(:key, :value) in _files.entries)
      if (value is Map<String, Object?>) key: value,
  });
}

final class MapPin extends UsableMapItem {
  MapPin._(super.json, super.id, super.name, this.longitude, this.latitude, this.href);

  final double longitude;
  final double latitude;

  /// As stored, or null: only a strict page link opens anything.
  final String? href;
}

/// Reads an entry of [list]. [taken] holds the ids read before it, and gets
/// this one's when the entry is usable.
MapItem readItem(MapList list, Object? json, Set<String> taken) {
  if (json is! Map<String, Object?>) return UnusableMapItem(json, MapUnusableReason.notAnObject);
  final id = json['id'];
  if (id is! String || id.isEmpty) return UnusableMapItem(json, MapUnusableReason.noId);
  final item = switch (list) {
    MapList.layers => _layer(json, id),
    MapList.pins => _pin(json, id),
  };
  if (item == null) return UnusableMapItem(json, MapUnusableReason.badValue);
  return taken.add(id) ? item : UnusableMapItem(json, MapUnusableReason.repeatedId);
}

final RegExp _color = RegExp(r'^#[0-9A-Fa-f]{6}$');

MapLayer? _layer(Map<String, Object?> json, String id) {
  final name = json['name'], isVisible = _or(json, 'visible', true);
  final format = MapLayerFormat.values.asNameMap()[json['format']];
  final system = _system(json['crs'], format);
  final label = _or(json, 'label', ''), member = json['member'];
  if (name is! String || isVisible is! bool || format == null || system == null) return null;
  if (label is! String || !_hasFiles(json['files'], format, member)) return null;

  final color = json['color'], width = json['width'];
  if (json.containsKey('color') && (color is! String || !_color.hasMatch(color))) return null;
  if (json.containsKey('width') && (width is! num || !width.isFinite)) return null;
  return MapLayer._(
    json,
    id,
    name,
    isVisible: isVisible,
    color: color is String ? int.parse(color.substring(1), radix: 16) : null,
    width: width is num ? width.clamp(MapDataLimits.minWidth, MapDataLimits.maxWidth).toDouble() : null,
    label: label.isEmpty ? null : label,
    format: format,
    member: member is String ? member : null,
    system: system,
  );
}

/// A KML file says its own system and a shapefile never does.
MapLayerSystem? _system(Object? json, MapLayerFormat? format) {
  if (json is! Map<String, Object?>) return null;
  final id = json['id'], name = _or(json, 'name', '');
  if (name is! String) return null;
  final from = MapSystemSource.values.asNameMap()[json['from']];
  if (from == null || (from == MapSystemSource.file) != (format != MapLayerFormat.shapefile)) return null;
  if (from != MapSystemSource.user) return MapLayerSystem._(from, null, name);
  return id is String && id.isNotEmpty ? MapLayerSystem._(from, id, name) : null;
}

const Set<String> _shapefileParts = {'shp', 'shx', 'dbf', 'prj', 'cpg'};
const Set<String> _wholeFiles = {'kml', 'kmz', 'zip'};

/// Whether [files] are those of [format]: a whole file alone, or the parts of a
/// shapefile. Parts this version doesn't know don't matter.
bool _hasFiles(Object? files, MapLayerFormat format, Object? member) {
  if (files is! Map<String, Object?>) return false;
  final known = {...files.keys.where(_shapefileParts.contains), ...files.keys.where(_wholeFiles.contains)};
  if (!known.every((part) => _isFile(files[part]))) return false;
  final whole = format == MapLayerFormat.shapefile ? 'zip' : format.name;
  if (known.contains(whole)) return known.length == 1 && (whole != 'zip' || (member is String && member.isNotEmpty));
  return format == MapLayerFormat.shapefile && known.contains('shp') && _shapefileParts.containsAll(known);
}

/// Whether [json] is an attachment reference. Its bytes aren't decoded here.
bool _isFile(Object? json) {
  if (json is! Map<String, Object?>) return false;
  final size = json['size'], file = json['file'];
  return json['name'] is String &&
      json['hash'] is String &&
      size is int &&
      size >= 0 &&
      ((file is String && file.isNotEmpty) || json['data'] is String);
}

MapPin? _pin(Map<String, Object?> json, String id) {
  final longitude = _number(json['lon']), latitude = _number(json['lat']);
  final name = _or(json, 'name', ''), href = json['href'];
  if (longitude == null || latitude == null || !isLongitude(longitude) || !isLatitude(latitude)) return null;
  if (name is! String || (json.containsKey('href') && href is! String)) return null;
  return MapPin._(json, id, name, longitude, latitude, href as String?);
}

Object? _or(Map<String, Object?> json, String key, Object absent) => json.containsKey(key) ? json[key] : absent;

double? _number(Object? json) => json is num ? json.toDouble() : null;
