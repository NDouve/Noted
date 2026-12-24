// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What an import reads from a file: enough to show it and to add it. The
/// features themselves aren't kept; the map reads the stored files to draw.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'kml_reader.dart';
import 'map_crs.dart';
import 'map_data.dart';
import 'map_features.dart';
import 'map_files.dart';
import 'map_items.dart';
import 'map_limits.dart';
import 'shapefile_reader.dart';

/// A layer as it was read, before it is added.
final class MapReadLayer {
  const MapReadLayer({
    required this.name,
    required this.file,
    required this.format,
    required this.summary,
    this.notes = const [],
    this.member,
    this.system,
    this.treatedAsWgs84 = false,
    this.unplaced,
    this.hasOwnStyles = false,
  });

  /// Whether the file gives a feature a style of its own.
  final bool hasOwnStyles;

  /// The name the layer gets.
  final String name;

  /// The file a message about it names.
  final String file;

  final MapLayerFormat format;

  /// The shapefile inside a zip.
  final String? member;

  /// Null when the file doesn't say and the user has to.
  final MapLayerSystem? system;

  /// Whether its datum is another one that is treated as WGS84.
  final bool treatedAsWgs84;

  /// Without bounds while [system] is null.
  final MapSummary summary;
  final List<MapNoteCount> notes;

  /// The file's own x, y pairs, while [system] is null.
  final Float64List? unplaced;

  MapReadLayer placed(MapLayerSystem system, {required bool treatedAsWgs84, required MapBounds? bounds}) =>
      MapReadLayer(
        name: name,
        file: file,
        format: format,
        member: member,
        system: system,
        treatedAsWgs84: treatedAsWgs84,
        hasOwnStyles: hasOwnStyles,
        notes: notes,
        summary: MapSummary(
          features: summary.features,
          points: summary.points,
          lines: summary.lines,
          polygons: summary.polygons,
          empty: summary.empty,
          bounds: bounds,
          fields: summary.fields,
          notes: summary.notes,
        ),
      );
}

/// A KML file, or the KML in a KMZ.
MapReadLayer readKmlImport(String file, Uint8List bytes, MapLimits limits, {required bool isKmz}) {
  final features = isKmz ? readKmz(file, bytes, limits) : readKml(file, bytes, limits);
  final dot = file.lastIndexOf('.');
  return MapReadLayer(
    name: shownFileName(dot > 0 ? file.substring(0, dot) : file),
    file: shownFileName(file),
    format: isKmz ? MapLayerFormat.kmz : MapLayerFormat.kml,
    system: const MapLayerSystem.file(),
    summary: _summaryOf(features, boundsOfCoordinates(features.coordinates)),
    notes: features.notes,
    hasOwnStyles: features.styleOf != null,
  );
}

/// The color each new layer gets on a map that has [data]: null for one whose
/// file has styles, so that they show; else the color of [palette] that the
/// fewest layers have, the earlier one of equals, the new ones counted too.
List<int?> newLayerColors(MapData data, List<MapReadLayer> layers, List<int> palette) {
  final colors = [for (final color in palette) color & 0xFFFFFF];
  final used = {for (final color in colors) color: 0};
  void count(int? color) {
    if (used[color] case final times?) used[color!] = times + 1;
  }

  for (final layer in data.layers) {
    count(layer.color);
  }
  return [
    for (final layer in layers)
      () {
        if (layer.hasOwnStyles || colors.isEmpty) return null;
        var best = colors.first;
        for (final color in colors) {
          if (used[color]! < used[best]!) best = color;
        }
        count(best);
        return best;
      }(),
  ];
}

/// One shapefile, with its `.prj` if it has one. Without one the layer has no
/// system yet, and keeps the file's coordinates for [placedBounds].
MapReadLayer readShapefileImport(ShapefileParts parts, Uint8List? prj, MapLimits limits, {String? member}) {
  final crs = prj == null ? null : readPrj('${parts.name}.prj', prj);
  final keeper = _Keeper();
  final features = readShapefile(parts, limits, projector: crs?.projector() ?? keeper);
  return MapReadLayer(
    name: shownFileName(parts.name),
    file: shownFileName('${parts.name}.shp'),
    format: MapLayerFormat.shapefile,
    member: member,
    system: crs == null ? null : MapLayerSystem.prj(crs.name),
    treatedAsWgs84: crs?.treatedAsWgs84 ?? false,
    summary: _summaryOf(features, crs == null ? null : boundsOfCoordinates(features.coordinates)),
    notes: features.notes,
    unplaced: crs == null ? keeper.xy : null,
  );
}

/// Every shapefile in a zip, and the names of the parts that belong to none.
({List<MapReadLayer> layers, List<String> leftOut}) readZipImport(String file, Uint8List bytes, MapLimits limits) {
  final zip = ShapefileZip(file, bytes, limits);
  return (
    layers: [
      for (final group in zip.layers.shapefiles)
        () {
          final (:parts, :prj) = zip.read(group.member);
          return readShapefileImport(parts, prj, limits, member: group.member);
        }(),
    ],
    leftOut: [for (final name in zip.layers.leftOut) name.substring(name.lastIndexOf(RegExp(r'[/\\]')) + 1)],
  );
}

/// The system a `.prj` file gives. Throws a [MapFileException] that says why
/// it gives none.
MapCrs readPrj(String file, Uint8List bytes) {
  checkFileLength(file, bytes.length, MapLimits.prjBytes);
  var text = utf8.decode(bytes, allowMalformed: true);
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  return switch (readMapCrs(text)) {
    MapCrsRead(:final crs) => crs,
    MapCrsRefused(:final reason) => throw MapFileException.unsupported(file, '$reason.'),
  };
}

/// The bounds [xy], a file's own x, y pairs, has under [crs]; [xy] stays as it
/// is. Throws a [MapFileException] naming [file] for a coordinate the system
/// can't have.
MapBounds? placedBounds(String file, Float64List xy, MapCrs crs) {
  final converted = Float64List.fromList(xy);
  toCheckedWgs84(file, converted, crs.projector());
  return boundsOfCoordinates(converted);
}

/// The area around longitude, latitude pairs; null for none.
MapBounds? boundsOfCoordinates(Float64List coordinates) {
  if (coordinates.isEmpty) return null;
  var west = coordinates[0], east = west, south = coordinates[1], north = south;
  for (var i = 2; i + 1 < coordinates.length; i += 2) {
    final x = coordinates[i], y = coordinates[i + 1];
    if (x < west) west = x;
    if (x > east) east = x;
    if (y < south) south = y;
    if (y > north) north = y;
  }
  return MapBounds.tryOf(west, south, east, north);
}

MapSummary _summaryOf(MapFeatures features, MapBounds? bounds) {
  final counts = List.filled(MapFeatureKind.values.length, 0);
  for (final kind in features.kinds) {
    counts[kind]++;
  }
  return MapSummary(
    features: features.length,
    points: counts[MapFeatureKind.point.index],
    lines: counts[MapFeatureKind.line.index],
    polygons: counts[MapFeatureKind.polygon.index],
    empty: counts[MapFeatureKind.empty.index],
    bounds: bounds,
    fields: features.fields,
    notes: [for (final note in features.notes) note.note.name],
  );
}

/// Keeps a file's coordinates for later, and leaves ones that pass the checks.
final class _Keeper implements MapProjector {
  Float64List xy = Float64List(0);

  @override
  void toWgs84(Float64List values) {
    xy = Float64List.fromList(values);
    values.fillRange(0, values.length, 0);
  }
}
