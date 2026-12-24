// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// One import, from the files the user gave to the layers in the map. It has
/// no widgets: a dialog, or a test, drives it step by step.
///
/// Nothing is stored before [MapImportFlow.add], and every end but
/// [MapImportAdded] leaves the map as it was.
library;

import 'package:flutter/foundation.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart' show AttachmentRef, storeIncoming;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' show attachmentFileName, contentHash, normalizedExtension;

import '../../../map_model.dart';
import 'map_import_target.dart';

/// Runs [job] off the UI thread. On the web there are no isolates, and it runs
/// on the UI thread after the next frame, so that what is being waited for
/// shows.
typedef MapImportRunner = Future<R> Function<R>(R Function() job);

Future<R> runOffUi<R>(R Function() job) async {
  if (kIsWeb) await Future<void>.delayed(const Duration(milliseconds: 50));
  return compute(_call<R>, job);
}

R _call<R>(R Function() job) => job();

/// Where an import stands.
sealed class MapImportStep {
  const MapImportStep();
}

/// A shapefile has no `.prj`: the user has to say its system.
final class MapImportAsking extends MapImportStep {
  const MapImportAsking({required this.file, required this.waiting, required this.takesPrj, this.problem});

  /// The `.shp` that is asked about.
  final String file;

  /// The layers without a system, this one included.
  final int waiting;

  /// Whether a `.prj` can be picked for it: a zipped shapefile keeps its
  /// parts in the zip, so it takes none.
  final bool takesPrj;

  /// Why the last answer didn't do, or null.
  final String? problem;
}

/// Everything was read: what would be added.
final class MapImportReport extends MapImportStep {
  const MapImportReport(this.layers, {this.leftOut});

  final List<MapLayerReport> layers;

  /// What a zip had that makes no layer, or null.
  final String? leftOut;
}

/// The import is over.
sealed class MapImportEnd extends MapImportStep {
  const MapImportEnd();
}

final class MapImportAdded extends MapImportEnd {
  const MapImportAdded(this.ids);

  /// Of the new layers.
  final List<String> ids;
}

final class MapImportRefused extends MapImportEnd {
  const MapImportRefused(this.reason);

  /// Whole sentences, for the user.
  final String reason;
}

final class MapImportCanceled extends MapImportEnd {
  const MapImportCanceled();
}

/// Where the coordinates land under a system, or why they can't.
typedef MapPlacement = ({MapBounds? bounds, String? problem});

/// A file the layers are made from: one of the picked ones. Its bytes aren't
/// kept; [hash] tells the ones that were read from any other.
final class _Source {
  _Source(this.file, this.name);

  final OfferedFile file;
  final String name;
  String hash = '';
}

final class _Layer {
  _Layer(this.read, this.parts);

  MapReadLayer read;

  /// By part, as the layer's `files` has them.
  final Map<String, _Source> parts;
}

/// Calls of [read], [choose], [usePrj] and [add] come one at a time; [cancel]
/// and [checkTarget] come at any time.
final class MapImportFlow {
  MapImportFlow(this.target, {required this.limits, required this.palette, this.run = runOffUi});

  final MapImportTarget target;

  /// The colors layers are drawn in, which a layer without styles gets one of.
  final List<int> palette;
  final MapLimits limits;
  final MapImportRunner run;

  /// Told the name of the file that is read, or stored, next.
  void Function(String file)? onReading;
  void Function(String file)? onStoring;

  final List<_Layer> _layers = [];
  final List<String> _leftOutOfZips = [];
  MapImportStep? _step;
  MapImportEnd? _end;
  bool _isAdding = false;

  /// How it ended, or null while it goes on.
  MapImportEnd? get end => _end;

  /// Ends it with nothing added. What is being read or stored is dropped.
  void cancel() => _finish(const MapImportCanceled());

  /// Ends it with nothing added because the map's view is gone.
  void leave() => _refuse(MapImportText.closed);

  /// Ends it when the map can't be added to any more.
  MapImportEnd? checkTarget() {
    if (_end == null && target.current() == null) _refuse(MapImportText.gone);
    return _end;
  }

  MapImportEnd _finish(MapImportEnd end) {
    if (_end == null) {
      _end = end;
      _layers.clear();
    }
    return _end!;
  }

  MapImportEnd _refuse(String reason) => _finish(MapImportRefused(reason));

  /// Groups [files] and reads them, one at a time.
  Future<MapImportStep> read(List<OfferedFile> files) async {
    assert(_step == null, 'An import reads once.');
    if (_end != null) return _end!;
    final data = target.current();
    if (data == null) return _refuse(MapImportText.gone);
    if (target.attachments == null) return _refuse(MapImportText.noStore);
    if (files.isEmpty) return _finish(const MapImportCanceled());

    final names = [for (final file in files) _baseName(file.name)];
    final List<MapFileGroup> groups;
    try {
      groups = groupMapFiles([for (final (i, file) in files.indexed) (name: names[i], length: file.length)], limits);
    } on MapFileException catch (e) {
      return _refuse(e.message);
    }
    // A zip is one group and can hold more, which is seen once it is read.
    if (data.itemsOf(MapList.layers).length + groups.length > MapDataLimits.layers) {
      return _refuse(const MapRefused(MapRefusalReason.tooManyLayers).message);
    }

    _Source source(int index) => _Source(files[index], names[index]);
    for (final group in groups) {
      switch (group) {
        case SingleMapFile(:final kind, :final index):
          final file = source(index), shown = shownFileName(file.name), limits = this.limits;
          final bytes = await _bytes(file);
          if (bytes == null) return _end!;
          if (kind == SingleMapFileKind.zip) {
            final read = await _parse(shown, _zipJob(file.name, bytes, limits));
            if (read == null) return _end!;
            file.hash = read.hash;
            _layers.addAll([
              for (final layer in read.layers) _Layer(layer, {'zip': file}),
            ]);
            if (read.leftOut.isNotEmpty) _leftOutOfZips.addAll(read.leftOut);
          } else {
            final isKmz = kind == SingleMapFileKind.kmz;
            final read = await _parse(shown, _kmlJob(file.name, bytes, limits, isKmz));
            if (read == null) return _end!;
            file.hash = read.hash;
            _layers.add(_Layer(read.layer, {isKmz ? 'kmz' : 'kml': file}));
          }
        case ShapefileGroup(:final name, :final parts):
          final sources = {for (final MapEntry(:key, :value) in parts.entries) key: source(value)};
          final bytes = <ShapefilePart, Uint8List>{};
          for (final MapEntry(:key, :value) in sources.entries) {
            final read = await _bytes(value);
            if (read == null) return _end!;
            bytes[key] = read;
          }
          final read = await _parse(shownFileName('$name.shp'), _shapefileJob(name, bytes, limits));
          if (read == null) return _end!;
          for (final MapEntry(:key, :value) in sources.entries) {
            value.hash = read.hashes[key]!;
          }
          _layers.add(_Layer(read.layer, {for (final MapEntry(:key, :value) in sources.entries) key.name: value}));
      }
    }
    return _next();
  }

  /// Where the layers that wait for a system land under [crs]: the first one,
  /// or all of them with [forAll].
  Future<MapPlacement> preview(MapCrs crs, {required bool forAll}) => _place(_asked(forAll: forAll), crs);

  /// Takes [entry] for the layer that is asked about, and with [forAll] for
  /// every layer without a system.
  Future<MapImportStep> choose(MapCrsEntry entry, {required bool forAll}) async {
    if (_end != null) return _end!;
    final asked = _asked(forAll: forAll);
    return _take(asked, entry.crs, MapLayerSystem.user(entry.id, entry.name));
  }

  /// Takes the system of a `.prj` file the user picked, and keeps the file
  /// with the layers. One that can't be taken is said at the question, which
  /// stays.
  Future<MapImportStep> usePrj(OfferedFile file, {required bool forAll}) async {
    if (_end != null) return _end!;
    final asked = [
      for (final layer in _asked(forAll: forAll))
        if (!layer.parts.containsKey('zip')) layer,
    ];
    if (asked.isEmpty) return _next();
    final name = _baseName(file.name), shown = shownFileName(name);
    if (normalizedExtension(name) != 'prj') return _next(problem: MapImportText.notPrj(shown));
    if (file.length > MapLimits.prjBytes) {
      return _next(problem: MapFileException.tooManyBytes(name, file.length, MapLimits.prjBytes).message);
    }
    final source = _Source(file, name);
    onReading?.call(shown);
    final (:bytes, :problem) = await _read(source);
    if (checkTarget() case final end?) return end;
    if (bytes == null) return _next(problem: problem);
    final MapCrs crs;
    try {
      crs = readPrj(name, bytes);
    } on MapFileException catch (e) {
      return _next(problem: e.message);
    }
    source.hash = contentHash(bytes);
    return _take(asked, crs, MapLayerSystem.prj(crs.name), prj: source);
  }

  /// Stores the files unchanged and adds the layers, as one undo step.
  Future<MapImportStep> add() async {
    if (_end != null) return _end!;
    if (_step is! MapImportReport || _isAdding) return _step!;
    _isAdding = true;
    final data = target.current(), store = target.attachments;
    if (data == null || store == null) return _refuse(MapImportText.gone);
    // Nothing is stored for layers the map won't take.
    if (MapCommands(data).addLayers(_newLayers(data, _expected)) case MapRefused(:final message)) {
      return _refuse(message);
    }

    final sources = {for (final layer in _layers) ...layer.parts.values};
    // Every file is checked before the first one is stored.
    for (final source in sources) {
      if (await _unchanged(source) == null) return _end!;
    }
    final stored = <_Source, AttachmentRef>{};
    for (final source in sources) {
      final shown = shownFileName(source.name);
      onStoring?.call(shown);
      // Checked again: a file can change at any time.
      final bytes = await _unchanged(source, isStoring: true);
      if (bytes == null) return _end!;
      try {
        stored[source] = await storeIncoming(IncomingFile(source.name, bytes), store);
      } on Object catch (e) {
        debugPrint('Noted: storing a map file failed: ${e.runtimeType}');
        return _refuse(MapImportText.unsaved(shown));
      }
    }

    // Canceled, or the box gone, while the last file was stored.
    if (checkTarget() case final end?) return end;
    // The map as it is now: it may have changed while the files were stored.
    final now = target.current()!;
    switch (MapCommands(now).addLayers(_newLayers(now, (source) => stored[source]!.toJson()))) {
      case MapRefused(:final message):
        return _refuse(message);
      case final MapChanged change:
        if (!target.commit(change)) return _refuse(MapImportText.commitRefused);
        return _finish(MapImportAdded(change.created));
      case MapUnchanged():
        return _refuse(MapImportText.commitRefused);
    }
  }

  // The parts of a step

  /// The bytes of [source], or why they can't be had.
  Future<({Uint8List? bytes, String? problem})> _read(_Source source) async {
    final shown = shownFileName(source.name);
    final Uint8List bytes;
    try {
      bytes = await source.file.read();
    } on Object catch (e) {
      debugPrint('Noted: reading a map file failed: ${e.runtimeType}');
      return (bytes: null, problem: MapImportText.unreadable(shown));
    }
    // The caps were checked against the length it was offered with.
    if (bytes.length != source.file.length) return (bytes: null, problem: MapImportText.changed(shown));
    return (bytes: bytes, problem: null);
  }

  /// The bytes of [source], or null when the import ended instead. While
  /// files are stored, [onStoring] says which.
  Future<Uint8List?> _bytes(_Source source, {bool isStoring = false}) async {
    if (checkTarget() != null) return null;
    if (!isStoring) onReading?.call(shownFileName(source.name));
    final (:bytes, :problem) = await _read(source);
    if (checkTarget() != null) return null;
    if (problem != null) _refuse(problem);
    return bytes;
  }

  /// The bytes of [source] if they are still the ones that were read, or null
  /// with the import ended.
  Future<Uint8List?> _unchanged(_Source source, {bool isStoring = false}) async {
    final bytes = await _bytes(source, isStoring: isStoring);
    if (bytes == null) return null;
    final shown = shownFileName(source.name);
    final hash = await _parse(shown, _hashJob(bytes));
    if (hash == null) return null;
    if (hash == source.hash) return bytes;
    _refuse(MapImportText.changed(shown));
    return null;
  }

  /// Runs [job] off the UI thread; null when the import ended instead.
  Future<R?> _parse<R>(String file, R Function() job) async {
    if (_end != null) return null;
    final R result;
    try {
      result = await run(job);
    } on MapFileException catch (e) {
      _refuse(e.message);
      return null;
    } on Object catch (e) {
      debugPrint('Noted: reading a map file failed: ${e.runtimeType}');
      _refuse(MapImportText.unreadable(file));
      return null;
    }
    return checkTarget() == null ? result : null;
  }

  List<_Layer> _asked({required bool forAll}) {
    final waiting = [
      for (final layer in _layers)
        if (layer.read.system == null) layer,
    ];
    return forAll ? waiting : waiting.take(1).toList();
  }

  Future<MapPlacement> _place(List<_Layer> layers, MapCrs crs) async {
    final job = _placeJob([for (final layer in layers) (layer.read.file, layer.read.unplaced!)], crs);
    try {
      final all = await run(job);
      return (bounds: _around(all), problem: null);
    } on MapFileException catch (e) {
      return (bounds: null, problem: e.message);
    } on Object catch (e) {
      debugPrint('Noted: placing a map layer failed: ${e.runtimeType}');
      return (bounds: null, problem: MapImportText.unreadable(layers.first.read.file));
    }
  }

  Future<MapImportStep> _take(List<_Layer> asked, MapCrs crs, MapLayerSystem system, {_Source? prj}) async {
    if (asked.isEmpty) return _next();
    final job = _placeJob([for (final layer in asked) (layer.read.file, layer.read.unplaced!)], crs);
    final List<MapBounds?> bounds;
    try {
      bounds = await run(job);
    } on MapFileException catch (e) {
      return checkTarget() ?? _next(problem: e.message);
    } on Object catch (e) {
      debugPrint('Noted: placing a map layer failed: ${e.runtimeType}');
      return _refuse(MapImportText.unreadable(asked.first.read.file));
    }
    if (checkTarget() case final end?) return end;
    for (final (i, layer) in asked.indexed) {
      layer.read = layer.read.placed(system, treatedAsWgs84: crs.treatedAsWgs84, bounds: bounds[i]);
      if (prj != null) layer.parts['prj'] = prj;
    }
    return _next();
  }

  /// The next question, or the report.
  MapImportStep _next({String? problem}) {
    if (checkTarget() case final end?) return end;
    // Before anything is asked about layers the map won't take.
    if (target.current()!.itemsOf(MapList.layers).length + _layers.length > MapDataLimits.layers) {
      return _refuse(const MapRefused(MapRefusalReason.tooManyLayers).message);
    }
    final waiting = _asked(forAll: true);
    if (waiting.isNotEmpty) {
      final first = waiting.first;
      return _step = MapImportAsking(
        file: first.read.file,
        waiting: waiting.length,
        takesPrj: !first.parts.containsKey('zip'),
        problem: problem,
      );
    }
    final data = target.current()!;
    if (MapCommands(data).addLayers(_newLayers(data, _expected)) case MapRefused(:final message)) {
      return _refuse(message);
    }
    return _step = MapImportReport([
      for (final layer in _layers) MapImportText.report(layer.read),
    ], leftOut: _leftOutOfZips.isEmpty ? null : MapImportText.leftOutOfZip(_leftOutOfZips));
  }

  /// The reference a source gets when it is stored in the folder, to ask the
  /// map whether it takes the layers before anything is stored.
  Map<String, Object?> _expected(_Source source) => AttachmentRef(
    name: source.name,
    size: source.file.length,
    hash: source.hash,
    file: attachmentFileName(source.hash, normalizedExtension(source.name)),
  ).toJson();

  /// The layers as they go on a map that has [data], with [refOf] each file.
  List<NewMapLayer> _newLayers(MapData data, Map<String, Object?> Function(_Source source) refOf) => [
    for (final (color, layer) in _colored(data))
      NewMapLayer(
        color: color,
        name: layer.read.name,
        format: layer.read.format,
        files: {for (final MapEntry(:key, :value) in layer.parts.entries) key: refOf(value)},
        member: layer.read.member,
        system: layer.read.system!,
        summary: layer.read.summary,
      ),
  ];

  List<(int?, _Layer)> _colored(MapData data) {
    final colors = newLayerColors(data, [for (final layer in _layers) layer.read], palette);
    return [for (final (i, layer) in _layers.indexed) (colors[i], layer)];
  }
}

/// A name without folders: no message shows a path, and nothing opens one.
String _baseName(String name) => name.substring(name.lastIndexOf(RegExp(r'[/\\]')) + 1);

MapBounds? _around(List<MapBounds?> all) {
  MapBounds? around;
  for (final bounds in all.nonNulls) {
    around = around == null ? bounds : around.around(bounds);
  }
  return around;
}

// The jobs are made out here, so that what goes to the other isolate is only
// what they are given.

({MapReadLayer layer, String hash}) Function() _kmlJob(String name, Uint8List bytes, MapLimits limits, bool isKmz) =>
    () => (layer: readKmlImport(name, bytes, limits, isKmz: isKmz), hash: contentHash(bytes));

({List<MapReadLayer> layers, List<String> leftOut, String hash}) Function() _zipJob(
  String name,
  Uint8List bytes,
  MapLimits limits,
) => () {
  final (:layers, :leftOut) = readZipImport(name, bytes, limits);
  return (layers: layers, leftOut: leftOut, hash: contentHash(bytes));
};

({MapReadLayer layer, Map<ShapefilePart, String> hashes}) Function() _shapefileJob(
  String name,
  Map<ShapefilePart, Uint8List> bytes,
  MapLimits limits,
) =>
    () => (
      layer: readShapefileImport(
        (
          name: name,
          shp: bytes[ShapefilePart.shp]!,
          shx: bytes[ShapefilePart.shx],
          dbf: bytes[ShapefilePart.dbf],
          cpg: bytes[ShapefilePart.cpg],
        ),
        bytes[ShapefilePart.prj],
        limits,
      ),
      hashes: {for (final MapEntry(:key, :value) in bytes.entries) key: contentHash(value)},
    );

String Function() _hashJob(Uint8List bytes) =>
    () => contentHash(bytes);

List<MapBounds?> Function() _placeJob(List<(String, Float64List)> layers, MapCrs crs) =>
    () => [for (final (file, xy) in layers) placedBounds(file, xy, crs)];
