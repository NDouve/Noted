// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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
import 'vertex_joiner.dart';

/// Reads a 3MF. Throws an [ImportException] for a file it refuses.
ModelMesh readThreeMf(Uint8List bytes, ModelLimits limits, {ModelReadMeter? meter}) =>
    _ThreeMfReader(ThreeMfPackage(bytes, limits), limits, meter).read();

/// A mesh at its place in the model.
typedef _Leaf = ({ThreeMfObject object, ModelTransform transform, int side, String key, String name});

final class _ThreeMfReader {
  _ThreeMfReader(this._package, this._limits, this._meter);

  final ThreeMfPackage _package;
  final ModelLimits _limits;
  final ModelReadMeter? _meter;

  /// The model parts read so far, by their names in the zip.
  final Map<String, ThreeMfPart> _parts = {};
  final ThreeMfCounts _counts = ThreeMfCounts();
  late final ModelFileUnit _unit;
  late final ThreeMfSettings _settings;

  final List<_Leaf> _leaves = [];
  final Set<String> _notes = {};
  int _visits = 0;
  int _vertices = 0;
  int _triangles = 0;

  /// The objects from the build item down to the one being looked at.
  final Set<ThreeMfObject> _above = {};

  ModelMesh read() {
    final start = _package.startPart();
    final model = _read(start);
    _unit = model.unit;
    _settings = _readSettings();
    if (model.items.isEmpty) throw const ImportException('has nothing in its list of what to build');
    for (final (i, item) in model.items.indexed) {
      _visit(item, start, ModelTransform.identity, '$i', item: item, parentName: '');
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

  /// Settings that can't be read only cost the names.
  ThreeMfSettings _readSettings() {
    try {
      final name = _package.find(ThreeMfSettings.part);
      if (name == null || _package.sizeOf(name) > ThreeMfSettings.mostBytes) return ThreeMfSettings.none;
      return ThreeMfSettings.parse(_package.text(name));
    } on ImportException {
      return ThreeMfSettings.none;
    }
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
    if (++_visits > ModelLimits.componentVisits) {
      throw ImportException('has more than ${grouped(ModelLimits.componentVisits)} components');
    }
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
    if (object.isSupport) {
      _notes.add(ModelNote.support);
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
    if (shown.isEmpty) shown = parentName;
    if (object.components.isEmpty) {
      _addLeaf(object, transform, key, shown);
      return;
    }
    _above.add(object);
    for (final (i, component) in object.components.indexed) {
      _visit(component, name, transform, '$key.$i', item: item, parentName: shown);
    }
    _above.remove(object);
  }

  void _addLeaf(ThreeMfObject object, ModelTransform transform, String key, String name) {
    final triangles = (object.triangles?.length ?? 0) ~/ 3;
    if (triangles == 0) {
      _notes.add(ModelNote.empty);
      return;
    }
    if (_leaves.length == ModelLimits.parts) throw tooManyParts();
    _triangles += triangles;
    _vertices += object.vertices!.length ~/ 3;
    if (_triangles > _limits.triangles) throw tooManyTriangles(null, _limits.triangles);
    if (_vertices > _limits.vertices) throw tooManyCorners(null, _limits.vertices);
    final side = transform.side;
    if (side == 0) {
      _notes.add(ModelNote.singular);
      return;
    }
    _leaves.add((object: object, transform: transform, side: side, key: key, name: name));
  }

  ModelMesh _build() {
    final mesh = VertexJoiner(_limits, _meter);
    final out = mesh.triangle;
    for (final leaf in _leaves) {
      final vertices = leaf.object.vertices!, triangles = leaf.object.triangles!, transform = leaf.transform;
      for (var i = 0; i < triangles.length; i += 3) {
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
      if (!mesh.endPart(leaf.key, leaf.name)) _notes.add(ModelNote.empty);
    }
    if (mesh.partCount == 0) throw const ImportException('has no triangles');
    return mesh.finish(ModelFormat.threeMf, _unit, _notes);
  }
}
