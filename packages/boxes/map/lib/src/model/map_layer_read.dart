// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_core/noted_core.dart';

import 'kml_reader.dart';
import 'map_crs.dart';
import 'map_crs_list.dart';
import 'map_features.dart';
import 'map_files.dart';
import 'map_items.dart';
import 'map_limits.dart';
import 'map_prepared.dart';
import 'shapefile_reader.dart';

/// One of a layer's files with its bytes: read from the folder, or the base64
/// embedded in the page. [hash] is what they must hold.
typedef MapPartData = ({String name, String hash, Uint8List? bytes, String? data});

/// What the reading isolate is given: plain values.
typedef MapLayerRequest = ({
  MapLayerFormat format,
  String? member,
  MapLayerSystem system,
  Map<String, MapPartData> parts,
  MapLimits limits,
});

/// Why a layer can't be shown.
enum MapReadProblem { damaged, tooLarge, needsNewer }

sealed class MapLayerRead {
  const MapLayerRead();
}

final class MapLayerReadDone extends MapLayerRead {
  const MapLayerReadDone(this.layer);
  final MapPreparedLayer layer;
}

final class MapLayerReadFailed extends MapLayerRead {
  const MapLayerReadFailed(this.problem, this.reason, {this.isOtherBytes = false});
  final MapReadProblem problem;

  /// A file doesn't hold what the map saved. The right one can be as long.
  final bool isOtherBytes;

  /// For the user, with the file it is about.
  final String reason;
}

/// Reads a layer's files and makes it ready to draw. It never throws: what a
/// file does is an answer.
MapLayerRead readMapLayer(MapLayerRequest request) {
  try {
    return MapLayerReadDone(MapPreparedLayer(_features(request)));
  } on _OtherBytes catch (e) {
    return MapLayerReadFailed(MapReadProblem.damaged, e.failure.message, isOtherBytes: true);
  } on MapFileException catch (e) {
    return MapLayerReadFailed(
      e.problem == MapFileProblem.tooLarge ? MapReadProblem.tooLarge : MapReadProblem.damaged,
      e.message,
    );
  } on _NeedsNewer {
    return const MapLayerReadFailed(MapReadProblem.needsNewer, 'This layer needs a newer version of Noted.');
  } on Object {
    // A file from a stranger that a reader didn't foresee, or no memory for it.
    return const MapLayerReadFailed(MapReadProblem.damaged, 'This layer\'s files can\'t be read.');
  }
}

final class _NeedsNewer implements Exception {
  const _NeedsNewer();
}

/// What is said of a file that isn't the one the map saved.
MapFileException otherBytes(String name) =>
    MapFileException.damaged(name, 'doesn’t hold what the map saved: it is damaged.');

final class _OtherBytes implements Exception {
  const _OtherBytes(this.failure);
  final MapFileException failure;
}

MapFeatures _features(MapLayerRequest request) {
  final limits = request.limits;
  ({String name, Uint8List bytes})? part(String key) {
    final part = request.parts[key];
    if (part == null) return null;
    final name = shownFileName(part.name);
    var bytes = part.bytes;
    if (bytes == null) {
      try {
        bytes = base64Decode(part.data ?? '');
      } on FormatException {
        throw MapFileException.damaged(name, 'is damaged in the page.');
      }
    }
    if (contentHash(bytes) != part.hash) {
      throw _OtherBytes(otherBytes(name));
    }
    return (name: name, bytes: bytes);
  }

  ({String name, Uint8List bytes}) need(String key) =>
      part(key) ?? (throw MapFileException.damaged('This layer', 'has no .$key file.'));

  switch (request.format) {
    case MapLayerFormat.kml:
      final file = need('kml');
      return readKml(file.name, file.bytes, limits);
    case MapLayerFormat.kmz:
      final file = need('kmz');
      return readKmz(file.name, file.bytes, limits);
    case MapLayerFormat.shapefile:
      final ShapefileParts parts;
      Uint8List? prj;
      if (request.parts.containsKey('zip')) {
        final file = need('zip');
        final read = ShapefileZip(file.name, file.bytes, limits).read(request.member ?? '');
        parts = read.parts;
        prj = read.prj;
      } else {
        final shp = need('shp');
        final dot = shp.name.lastIndexOf('.');
        parts = (
          name: dot > 0 ? shp.name.substring(0, dot) : shp.name,
          shp: shp.bytes,
          shx: part('shx')?.bytes,
          dbf: part('dbf')?.bytes,
          cpg: part('cpg')?.bytes,
        );
        prj = part('prj')?.bytes;
      }
      return readShapefile(parts, limits, projector: _system(request.system, parts.name, prj).projector());
  }
}

MapCrs _system(MapLayerSystem system, String name, Uint8List? prj) {
  if (system.from == MapSystemSource.user) return findMapCrs(system.id!)?.crs ?? (throw const _NeedsNewer());
  if (prj == null) throw MapFileException.damaged('$name.prj', 'isn’t there.');
  checkFileLength('$name.prj', prj.length, MapLimits.prjBytes);
  return switch (readMapCrs(utf8.decode(prj, allowMalformed: true))) {
    MapCrsRead(:final crs) => crs,
    MapCrsRefused(:final reason) => throw MapFileException.unsupported('$name.prj', '$reason.'),
  };
}
