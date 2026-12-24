// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:noted_core/foreign_files.dart';

import 'map_data_limits.dart';
import 'map_limits.dart';
import 'map_text.dart';
import 'shapefile_reader.dart';

/// The parts of a shapefile a map keeps.
enum ShapefilePart { shp, shx, dbf, prj, cpg }

/// A file by its name and its length. Nothing here needs its bytes.
typedef MapFileInfo = ({String name, int length});

/// The files that make one import, or one layer of it.
sealed class MapFileGroup {
  const MapFileGroup();
}

/// A KML file, a KMZ or a zip, by its [index] in what was picked.
final class SingleMapFile extends MapFileGroup {
  const SingleMapFile(this.kind, this.index);

  final SingleMapFileKind kind;
  final int index;
}

enum SingleMapFileKind { kml, kmz, zip }

/// One shapefile.
final class ShapefileGroup extends MapFileGroup {
  const ShapefileGroup({required this.name, required this.member, required this.parts});

  /// The `.shp`'s name without its folders and its extension.
  final String name;

  /// The `.shp`'s name in its zip without its extension: what a layer saves to
  /// find the shapefile again. It is a key, never a path. Picked files have
  /// their [name] here.
  final String member;

  /// The index of each part in the list that was grouped.
  final Map<ShapefilePart, int> parts;
}

/// Groups what was picked or dropped, before a byte of it is read. The files of
/// a shapefile have one name before the extension, compared without case. Throws
/// a [MapFileException] for a set that isn't whole or clear, and for a file over
/// its cap.
List<MapFileGroup> groupMapFiles(List<MapFileInfo> files, MapLimits limits) {
  final groups = <Object>[];
  final sets = <String, _Set>{};
  for (final (index, file) in files.indexed) {
    final name = _FileName(file.name);
    if (name.isCompanion) continue;
    if (name.part case final part?) {
      final set = sets.putIfAbsent(name.key, () {
        final set = _Set();
        groups.add(set);
        return set;
      });
      set.add(part, index, name);
      continue;
    }
    final (kind, most) = switch (name.extension) {
      'kml' => (SingleMapFileKind.kml, limits.kmlBytes),
      'kmz' => (SingleMapFileKind.kmz, limits.zipBytes),
      'zip' => (SingleMapFileKind.zip, limits.zipBytes),
      _ => throw MapFileException.unsupported(
        file.name,
        'isn’t a file a map reads. It reads KML, KMZ, shapefiles and a .zip of shapefiles.',
      ),
    };
    checkFileLength(file.name, file.length, most);
    groups.add(SingleMapFile(kind, index));
  }
  if (groups.isEmpty) {
    throw MapFileException.unsupported(files.firstOrNull?.name ?? 'The selection', 'has no map in it.');
  }
  _checkLayers('The selection', groups.length);
  // Whether they are the zip's own parts, or meant for what is in it, isn't
  // said anywhere.
  for (final group in groups) {
    if (group is! SingleMapFile || group.kind != SingleMapFileKind.zip) continue;
    final zip = files[group.index].name;
    final loose = sets[_FileName(zip).key];
    if (loose != null) {
      throw MapFileException.unsupported(
        files[loose.parts.values.first].name,
        'is loose beside ${shownFileName(zip)}. Put it in the zip, or import one of the two.',
      );
    }
  }
  return [
    for (final group in groups)
      if (group is _Set) group.whole(files, limits) else group as SingleMapFile,
  ];
}

/// What a zip has for a map: its shapefiles, whose parts are indexes in the
/// zip's entries, and the names of the parts that belong to none of them.
typedef ZipLayers = ({List<ShapefileGroup> shapefiles, List<String> leftOut});

/// Finds the shapefiles in the zip [file], in any folder, before any entry is
/// inflated. Entries of other kinds are ignored: a download often has a licence
/// or a picture beside its data. Throws a [MapFileException] when there is no
/// shapefile, when two entries are the same part, and when a part, or all of them
/// together, would be over a cap.
ZipLayers groupZipEntries(String file, List<MapFileInfo> entries, MapLimits limits) {
  if (entries.length > MapLimits.zipEntries) {
    throw MapFileException(
      file,
      MapFileProblem.tooLarge,
      'has more than ${groupedCount(MapLimits.zipEntries)} files in it.',
    );
  }
  final sets = <String, _Set>{};
  for (final (index, entry) in entries.indexed) {
    final name = _FileName(entry.name);
    final part = name.part;
    if (part == null || name.isCompanion || !name.isInside) continue;
    sets.putIfAbsent(name.key, _Set.new).add(part, index, name);
  }
  final whole = [
    for (final set in sets.values)
      if (set.isWhole) set.whole(entries, limits),
  ];
  if (whole.isEmpty) throw MapFileException.unsupported(file, 'has no shapefile in it.');
  _checkLayers(file, whole.length);
  var total = 0;
  for (final group in whole) {
    for (final index in group.parts.values) {
      total += entries[index].length;
    }
  }
  if (total > limits.unzippedBytes) {
    final size = groupedCount((limits.unzippedBytes / (1024 * 1024)).floor());
    throw MapFileException(file, MapFileProblem.tooLarge, 'unpacks to more than the $size MB this device reads.');
  }
  return (
    shapefiles: whole,
    leftOut: [
      for (final set in sets.values)
        if (!set.isWhole)
          // Its folders go before the cut, which would take the name.
          for (final index in set.parts.values) shownFileName(_FileName(entries[index].name)._own),
    ],
  );
}

/// The shapefiles in a zip, and their parts' bytes.
final class ShapefileZip {
  ShapefileZip._(this._file, this._zip, this.layers);

  /// Opens the zip [file]. Throws a [MapFileException] as [groupZipEntries] does.
  factory ShapefileZip(String file, Uint8List bytes, MapLimits limits) {
    checkFileLength(file, bytes.length, limits.zipBytes);
    try {
      final largest = limits.shpBytes > limits.dbfBytes ? limits.shpBytes : limits.dbfBytes;
      final zip = ZipReader(bytes, limits.zip(entryBytes: largest));
      // An entry whose name isn't valid can't be read by name.
      final entries = [
        for (final entry in zip.entries) (name: entry.invalidName ? '' : entry.name, length: entry.size),
      ];
      return ShapefileZip._(file, zip, groupZipEntries(file, entries, limits));
    } on ImportException catch (e) {
      throw MapFileException.of(file, e);
    }
  }

  final String _file;
  final ZipReader _zip;
  final ZipLayers layers;

  /// Inflates the shapefile saved as [member]. The `.prj` comes with it, for
  /// whoever makes the projector.
  ({ShapefileParts parts, Uint8List? prj}) read(String member) {
    final group = layers.shapefiles.where((group) => group.member == member).firstOrNull;
    if (group == null) {
      throw MapFileException.damaged(_file, 'has no shapefile named ${shownFileName(member)} any more.');
    }
    try {
      Uint8List? part(ShapefilePart part) {
        final index = group.parts[part];
        return index == null ? null : _zip.read(_zip.entries[index].name);
      }

      return (
        parts: (
          name: group.name,
          shp: part(ShapefilePart.shp)!,
          shx: part(ShapefilePart.shx),
          dbf: part(ShapefilePart.dbf),
          cpg: part(ShapefilePart.cpg),
        ),
        prj: part(ShapefilePart.prj),
      );
    } on ImportException catch (e) {
      throw MapFileException.of(_file, e);
    }
  }
}

void _checkLayers(String file, int count) {
  if (count > MapDataLimits.layers) {
    throw MapFileException(
      file,
      MapFileProblem.tooLarge,
      'has ${groupedCount(count)} layers. A map holds ${MapDataLimits.layers}.',
    );
  }
}

/// A file's name taken apart. A zip can write its folders with either slash.
final class _FileName {
  factory _FileName(String name) {
    final slash = name.lastIndexOf(RegExp(r'[/\\]'));
    final own = name.substring(slash + 1);
    final dot = own.lastIndexOf('.');
    final extension = dot < 0 ? '' : own.substring(dot + 1).toLowerCase();
    return _FileName._(name, own, extension, dot < 0 ? own : own.substring(0, dot));
  }

  _FileName._(this._name, this._own, this.extension, this.stem);

  final String _name;
  final String _own;
  final String extension;

  /// The file's own name without its extension.
  final String stem;

  String get _withoutExtension => _name.substring(0, _name.length - _own.length + stem.length);

  /// The same for all parts of one shapefile, folders included.
  String get key => _withoutExtension.replaceAll(r'\', '/').toLowerCase();

  /// See [ShapefileGroup.member].
  String get member => _withoutExtension;

  ShapefilePart? get part => ShapefilePart.values.asNameMap()[extension];

  /// Files that go with a shapefile and that a map has no use for, and those
  /// macOS writes beside every file.
  bool get isCompanion =>
      _own.startsWith('._') ||
      _own == '.DS_Store' ||
      _own.toLowerCase().endsWith('.shp.xml') ||
      _companions.contains(extension);

  /// Whether it is an ordinary place in a zip: not absolute, not up and out of
  /// it, not macOS's folder of file details.
  bool get isInside {
    final steps = _name.split(RegExp(r'[/\\]'));
    return !steps.contains('..') && steps.first.isNotEmpty && !steps.first.contains(':') && !steps.contains('__MACOSX');
  }

  static const Set<String> _companions = {
    'sbn', 'sbx', 'fbn', 'fbx', 'ain', 'aih', 'atx', 'ixs', 'mxs', 'idm', 'ind', //
    'qix', 'qpj', 'qmd', 'qml', 'sld', 'lyr', 'cst', 'fix',
  };
}

/// The parts found for one name.
final class _Set {
  final Map<ShapefilePart, int> parts = {};
  late _FileName _first;
  _FileName? _shp;

  bool get isWhole => _shp != null;

  void add(ShapefilePart part, int index, _FileName name) {
    if (parts.isEmpty) _first = name;
    if (parts.containsKey(part)) {
      throw MapFileException.unsupported(name._own, 'is there twice: a shapefile has one .${part.name}.');
    }
    parts[part] = index;
    if (part == ShapefilePart.shp) _shp = name;
  }

  ShapefileGroup whole(List<MapFileInfo> files, MapLimits limits) {
    final shp = _shp;
    if (shp == null) {
      throw MapFileException.unsupported(
        files[parts.values.first].name,
        'is part of a shapefile whose ${shownFileName(_first.stem)}.shp isn’t there.',
      );
    }
    int? length(ShapefilePart part) => switch (parts[part]) {
      null => null,
      final index => files[index].length,
    };
    checkShapefileLengths(shp.stem, (
      shp: length(ShapefilePart.shp)!,
      shx: length(ShapefilePart.shx),
      dbf: length(ShapefilePart.dbf),
    ), limits);
    checkFileLength('${shp.stem}.prj', length(ShapefilePart.prj) ?? 0, MapLimits.prjBytes);
    checkFileLength('${shp.stem}.cpg', length(ShapefilePart.cpg) ?? 0, MapLimits.cpgBytes);
    return ShapefileGroup(name: shp.stem, member: shp.member, parts: parts);
  }
}
