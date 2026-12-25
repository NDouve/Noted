// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:noted_core/foreign_files.dart' show ImportException;

import 'model_file_unit.dart';
import 'model_limits.dart';
import 'model_mesh.dart';
import 'model_read_meter.dart';
import 'model_transform.dart';
import 'model_words.dart';
import 'three_mf_model.dart';
import 'three_mf_package.dart';
import 'three_mf_settings.dart';
import 'three_mf_volumes.dart';
import 'vertex_joiner.dart';

/// Reads a 3MF. Throws an [ImportException] for a file it refuses.
ModelMesh readThreeMf(Uint8List bytes, ModelLimits limits, {ModelReadMeter? meter}) =>
    _ThreeMfReader(ThreeMfPackage(bytes, limits), limits, meter).read();

/// A mesh, or some of its triangles, at its place in the model.
typedef _Leaf = ({
  ThreeMfObject object,
  List<TriangleRange> ranges,
  ModelTransform transform,
  int side,
  String key,
  String name,

  /// Whether the next one is another volume of the same mesh at the same place.
  bool sharesNext,
});

final class _ThreeMfReader {
  _ThreeMfReader(this._package, this._limits, this._meter);

  final ThreeMfPackage _package;
  final ModelLimits _limits;
  final ModelReadMeter? _meter;

  /// The model parts read so far, by their names in the zip.
  final Map<String, ThreeMfPart> _parts = {};
  final ThreeMfCounts _counts = ThreeMfCounts();
  late final ModelFileUnit _unit;
  late final String _start;

  /// Bambu Studio's settings, and PrusaSlicer's.
  late final ThreeMfSettings _settings;
  late final ThreeMfSettings _prusa;
  final Map<ThreeMfObject, ThreeMfDivision> _divisions = {};

  final List<_Leaf> _leaves = [];
  final Set<String> _notes = {};
  int _visits = 0;
  int _vertices = 0;
  int _triangles = 0;

  /// The objects from the build item down to the one being looked at.
  final Set<ThreeMfObject> _above = {};

  ModelMesh read() {
    _start = _package.startPart();
    final model = _read(_start);
    _unit = model.unit;
    _settings = _readSettings(const [ThreeMfSettings.bambuPart]);
    _prusa = _readSettings(ThreeMfSettings.prusaParts);
    if (model.items.isEmpty) throw const ImportException('has nothing in its list of what to build');
    for (final (i, item) in model.items.indexed) {
      _visit(item, _start, ModelTransform.identity, '$i', item: item, parentName: '');
    }
    if (_leaves.isEmpty) {
      throw ImportException(
        _notes.contains(ModelNote.support) || _notes.contains(ModelNote.modifier)
            ? 'has nothing to show besides supports and modifiers'
            : 'has no triangles',
      );
    }
    if (_parts.values.any((part) => part.hasMaterials)) _notes.add(ModelNote.materials);
    return _build();
  }

  ThreeMfPart _read(String name) => _parts[name] ??= readThreeMfPart(_package.text(name), _limits, _counts, _meter);

  /// The first of [places] that is there. Settings that can't be read don't
  /// refuse the file. They cost names, and what they would have left out is
  /// shown, so it is noted.
  ThreeMfSettings _readSettings(List<String> places) {
    try {
      final name = places.map(_package.find).nonNulls.firstOrNull;
      if (name == null) return ThreeMfSettings.none;
      if (_package.sizeOf(name) <= ThreeMfSettings.mostBytes) return ThreeMfSettings.parse(_package.text(name));
    } on ImportException {
      // As one that is too large.
    }
    _notes.add(ModelNote.settings);
    return ThreeMfSettings.none;
  }

  /// Follows [reference], made in the part [from], down to its meshes. Only
  /// counts and places are kept: nothing is copied until all of it is known to
  /// fit. [item] is the build item it is under, and [parentName] the name of
  /// the nearest object around it that has one.
  void _visit(
    ThreeMfReference reference,
    String from,
    ModelTransform outer,
    String key, {
    required ThreeMfReference item,
    required String parentName,
  }) {
    _meter?.steps++;
    _countVisits(1);
    final path = reference.path;
    final name = path == null ? from : _package.partAt(path);
    final part = _read(name);
    if (part.unit != _unit) throw const ImportException('has parts in different units');
    final object = part.objects[reference.objectId];
    if (object == null) throw ImportException('has no object ${reference.objectId}, which it refers to');
    if (_above.contains(object)) throw const ImportException('has an object that is a part of itself');
    // The build item isn't a component.
    if (_above.length > ModelLimits.componentDepth) {
      throw const ImportException('has components nested too deeply to import');
    }
    final leftOut = object.leftOut;
    if (leftOut != null) {
      _notes.add(leftOut);
      return;
    }
    if (_above.length == 1) {
      final note = _settings.leftOut(item.objectId, object.id);
      if (note != null) {
        _notes.add(note);
        return;
      }
    }
    if (reference.transform.side == 0) {
      _notes.add(ModelNote.singular);
      return;
    }
    final transform = reference.transform.then(outer);
    var shown = object.name;
    if (shown.isEmpty && _above.length == 1) shown = _settings.nameOf(item.objectId, object.id);
    if (shown.isEmpty && _above.isEmpty) shown = _settings.nameOf(object.id);
    if (shown.isEmpty && name == _start) shown = _prusa.nameOf(object.id);
    if (shown.isEmpty) shown = parentName;
    if (object.components.isEmpty) {
      _addMesh(object, name == _start ? _prusa.volumesOf(object.id) : const [], transform, key, shown);
      return;
    }
    _above.add(object);
    for (final (i, component) in object.components.indexed) {
      _visit(component, name, transform, '$key.$i', item: item, parentName: shown);
    }
    _above.remove(object);
  }

  /// Adds the mesh of [object] as one part, or as a part for each of [volumes]
  /// and one for the triangles in none.
  void _addMesh(ThreeMfObject object, List<ThreeMfVolume> volumes, ModelTransform transform, String key, String name) {
    final triangles = (object.triangles?.length ?? 0) ~/ 3;
    if (triangles == 0) {
      _notes.add(ModelNote.empty);
      return;
    }
    // Before anything is counted: what is left out takes no room.
    if (transform.side == 0) {
      _notes.add(ModelNote.singular);
      return;
    }
    _countVisits(volumes.length);
    final division = _divisions[object] ??= ThreeMfDivision(volumes, triangles);
    if (!division.fits) _notes.add(ModelNote.settings);
    final shown = <({List<TriangleRange> ranges, String key, String name})>[];
    for (final (i, volume) in division.volumes.indexed) {
      final note = volume.leftOut;
      if (note != null) {
        _notes.add(note);
      } else {
        shown.add((ranges: [(volume.first, volume.last + 1)], key: '$key.v$i', name: volume.name));
      }
    }
    if (division.rest.isNotEmpty) shown.add((ranges: division.rest, key: key, name: name));
    if (_leaves.length + shown.length > ModelLimits.parts) throw tooManyParts();
    var count = 0;
    for (final (:ranges, key: _, name: _) in shown) {
      count = ranges.fold(count, (sum, range) => sum + range.$2 - range.$1);
    }
    _triangles += count;
    // The parts share the corners of the mesh, so they are counted once. A few
    // triangles of a large mesh don't use all of them.
    _vertices += math.min(object.vertices!.length ~/ 3, 3 * count);
    if (_triangles > _limits.triangles) throw tooManyTriangles(null, _limits.triangles);
    if (_vertices > _limits.vertices) throw tooManyCorners(null, _limits.vertices);
    for (final (i, (:ranges, :key, :name)) in shown.indexed) {
      _leaves.add((
        object: object,
        ranges: ranges,
        transform: transform,
        side: transform.side,
        key: key,
        name: name,
        sharesNext: i < shown.length - 1,
      ));
    }
  }

  void _countVisits(int more) {
    _visits += more;
    if (_visits <= ModelLimits.componentVisits) return;
    throw ImportException('has more than ${grouped(ModelLimits.componentVisits)} components');
  }

  ModelMesh _build() {
    final mesh = VertexJoiner(_limits, _meter);
    final out = mesh.triangle;
    for (final leaf in _leaves) {
      final vertices = leaf.object.vertices!, triangles = leaf.object.triangles!, transform = leaf.transform;
      for (final (first, end) in leaf.ranges) {
        for (var i = 3 * first; i < 3 * end; i += 3) {
          for (var corner = 0; corner < 3; corner++) {
            // One that mirrors turns the triangle round.
            final from = 3 * triangles[i + (leaf.side < 0 ? 2 - corner : corner)];
            final x = vertices[from], y = vertices[from + 1], z = vertices[from + 2];
            out[3 * corner] = transform.x(x, y, z);
            out[3 * corner + 1] = transform.y(x, y, z);
            out[3 * corner + 2] = transform.z(x, y, z);
          }
          mesh.addTriangle();
        }
      }
      if (!mesh.endPart(leaf.key, leaf.name, sharesNext: leaf.sharesNext)) _notes.add(ModelNote.empty);
    }
    if (mesh.partCount == 0) throw const ImportException('has no triangles');
    return mesh.finish(ModelFormat.threeMf, _unit, _notes);
  }
}
