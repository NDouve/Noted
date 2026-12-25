// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/foreign_files.dart';

import 'decimal_number.dart';
import 'model_file_unit.dart';
import 'model_limits.dart';
import 'model_read_meter.dart';
import 'model_transform.dart';
import 'model_words.dart';
import 'number_buffers.dart';
import 'three_mf_names.dart';

/// The highest id and vertex number a 3MF can write.
const int _highest = 0x7FFFFFFF;

/// Refers to an object: a build item, or a component of another object.
final class ThreeMfReference {
  const ThreeMfReference(this.objectId, this.path, this.transform);

  final int objectId;

  /// The part the object is in; null for the part that refers to it.
  final String? path;
  final ModelTransform transform;
}

/// An object of a model part: a mesh, or a group of components.
final class ThreeMfObject {
  ThreeMfObject(this.id, this.name, {required this.isSupport});

  final int id;
  final String name;

  /// Whether it only holds the print up.
  final bool isSupport;

  /// Three coordinates for each vertex, three vertices for each triangle. Null
  /// for a group.
  DoubleBuffer? vertices;
  IndexBuffer? triangles;
  final List<ThreeMfReference> components = [];
}

/// One `.model` part.
final class ThreeMfPart {
  ModelFileUnit unit = ModelFileUnit.mm;
  final Map<int, ThreeMfObject> objects = {};
  final List<ThreeMfReference> items = [];
  bool hasMaterials = false;
}

/// What all parts read of one file hold together, unused objects included.
final class ThreeMfCounts {
  int objects = 0;
  int components = 0;
  int items = 0;
  int vertices = 0;
  int triangles = 0;
}

/// Reads the XML of one model part. [counts] goes on from the parts read
/// before.
ThreeMfPart readThreeMfPart(String xml, ModelLimits limits, ThreeMfCounts counts, ModelReadMeter? meter) {
  final reader = _PartReader(limits, counts, meter);
  parseXml(xml, reader, maxDepth: ModelLimits.xmlDepth, keepPrefixes: true, maxAttributes: ModelLimits.xmlAttributes);
  if (!reader.found) throw const ImportException('has a part that isn’t a 3MF model');
  return reader.part;
}

/// The elements that are open. Everything under [skip] is skipped, so an
/// element counts only where the format has it.
enum _In { model, resources, object, mesh, vertices, triangles, components, build, skip }

final class _PartReader implements XmlHandler {
  _PartReader(this._limits, this._counts, this._meter);

  final ModelLimits _limits;
  final ThreeMfCounts _counts;
  final ModelReadMeter? _meter;
  final XmlNames _names = XmlNames(ThreeMfNamespace.core);
  final List<_In> _open = [];
  final ThreeMfPart part = ThreeMfPart();
  bool found = false;
  ThreeMfObject? _object;
  bool _hasComponents = false;
  int _highestVertex = -1;

  @override
  void start(String name, Map<String, String> attributes) {
    _meter?.steps++;
    _names.enter(attributes);
    _open.add(_open.isEmpty ? _root(name, attributes) : _child(_open.last, name, attributes));
  }

  @override
  void end(String name) {
    _names.leave();
    switch (_open.removeLast()) {
      case _In.mesh:
        final object = _object!;
        if (_highestVertex >= (object.vertices?.length ?? 0) ~/ 3) {
          throw const ImportException('has a triangle with a corner that doesn’t exist');
        }
      case _In.object:
        _object = null;
      default:
    }
  }

  @override
  void text(String text) {}

  _In _root(String name, Map<String, String> attributes) {
    if (found) throw const ImportException('has XML that can’t be read');
    if (_names.main(name) != 'model') throw const ImportException('has a part that isn’t a 3MF model');
    found = true;
    // An extension that is needed is refused before anything of it is met.
    final required = attributes['requiredextensions'] ?? '';
    if (required.length > 4000) throw const ImportException('has XML that can’t be read');
    for (final prefix in required.split(RegExp(r'[ \t\r\n]+'))) {
      if (prefix.isEmpty) continue;
      ThreeMfNamespace.checkRequired(_names.namespaceOfPrefix(prefix) ?? prefix);
    }
    final unit = attributes['unit'];
    if (unit != null) {
      part.unit =
          ModelFileUnit.tryParse3mf(trimXmlSpace(unit)) ??
          (throw ImportException('has the unit “${shownName(unit)}”, which isn’t known'));
    }
    return _In.model;
  }

  _In _child(_In place, String name, Map<String, String> attributes) {
    if (place == _In.skip) return _In.skip;
    final own = _names.main(name);
    switch ((place, own)) {
      case (_In.vertices, 'vertex'):
        _vertex(attributes);
      case (_In.triangles, 'triangle'):
        _triangle(attributes);
      case (_In.model, 'resources'):
        return _In.resources;
      case (_In.model, 'build'):
        return _In.build;
      case (_In.resources, 'object'):
        _startObject(attributes);
        return _In.object;
      case (_In.resources, _):
        if (own == 'basematerials' || _names.namespaceOf(name) == ThreeMfNamespace.materials) part.hasMaterials = true;
      case (_In.object, 'mesh'):
        if (_object!.vertices != null || _hasComponents) throw _twoShapes;
        _object!
          ..vertices = DoubleBuffer(_meter)
          ..triangles = IndexBuffer(_meter);
        _highestVertex = -1;
        return _In.mesh;
      case (_In.object, 'components'):
        if (_object!.vertices != null || _hasComponents) throw _twoShapes;
        _hasComponents = true;
        return _In.components;
      case (_In.mesh, 'vertices'):
        if (_object!.vertices!.length > 0) throw _twoShapes;
        return _In.vertices;
      case (_In.mesh, 'triangles'):
        if (_object!.triangles!.length > 0) throw _twoShapes;
        return _In.triangles;
      case (_In.components, 'component'):
        if (++_counts.components > ModelLimits.componentVisits) {
          throw _tooMany('components', ModelLimits.componentVisits);
        }
        _object!.components.add(_reference(attributes));
      case (_In.build, 'item'):
        if (++_counts.items > ModelLimits.buildItems) throw _tooMany('items to build', ModelLimits.buildItems);
        part.items.add(_reference(attributes));
      default:
    }
    return _In.skip;
  }

  static const ImportException _twoShapes = ImportException('has an object with two shapes');

  static ImportException _tooMany(String what, int most) => ImportException('has more than ${grouped(most)} $what');

  void _startObject(Map<String, String> attributes) {
    if (++_counts.objects > ModelLimits.objects) throw _tooMany('objects', ModelLimits.objects);
    final id = _id(attributes['id']);
    if (part.objects.containsKey(id)) throw ImportException('has two objects with the id $id');
    final type = attributes['type'];
    part.objects[id] = _object = ThreeMfObject(
      id,
      shownName(attributes['name'] ?? ''),
      isSupport: type == 'support' || type == 'solidsupport',
    );
    _hasComponents = false;
  }

  ThreeMfReference _reference(Map<String, String> attributes) {
    final id = _id(attributes['objectid']);
    final text = attributes['transform'];
    final transform = text == null ? ModelTransform.identity : ModelTransform.tryParse(text);
    if (transform == null) throw const ImportException('has a transform that can’t be read');
    return ThreeMfReference(id, _names.attribute(attributes, ThreeMfNamespace.production, 'path'), transform);
  }

  static int _id(String? text) {
    final id = parseWhole(text, _highest);
    if (id == null || id == 0) throw const ImportException('has an object id that can’t be read');
    return id;
  }

  void _vertex(Map<String, String> attributes) {
    if (_counts.vertices == _limits.vertices) throw tooManyCorners(null, _limits.vertices);
    _counts.vertices++;
    _object!.vertices!.add3(_number(attributes['x']), _number(attributes['y']), _number(attributes['z']));
  }

  static double _number(String? text) =>
      (text == null ? null : parseDecimalText(text)) ??
      (throw const ImportException('has a number that can’t be read'));

  void _triangle(Map<String, String> attributes) {
    if (_counts.triangles == _limits.triangles) throw tooManyTriangles(null, _limits.triangles);
    _counts.triangles++;
    _object!.triangles!.add3(_corner(attributes['v1']), _corner(attributes['v2']), _corner(attributes['v3']));
  }

  int _corner(String? text) {
    final vertex = parseWhole(text, _highest);
    if (vertex == null) throw const ImportException('has a number that can’t be read');
    if (vertex > _highestVertex) _highestVertex = vertex;
    return vertex;
  }
}
