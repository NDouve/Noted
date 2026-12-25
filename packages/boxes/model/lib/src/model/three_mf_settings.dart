// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/foreign_files.dart';

import 'decimal_number.dart';
import 'model_limits.dart';
import 'model_mesh.dart';
import 'model_words.dart';

/// The highest id and triangle number that settings can write.
const int _highest = 0x7FFFFFFF;

/// A run of an object's triangles that PrusaSlicer keeps as a volume: those from
/// [first] to [last], both included. A place that can't be read is -1.
final class ThreeMfVolume {
  ThreeMfVolume(this.first, this.last);

  final int first;
  final int last;
  String name = '';

  String? _type;
  bool _isModifier = false;

  /// Why it is left out, as a [ModelNote], or null when it isn't. The type
  /// comes before the older mark.
  String? get leftOut => switch (_type) {
    'SupportBlocker' || 'SupportEnforcer' => ModelNote.support,
    'ParameterModifier' || 'NegativeVolume' || '1' => ModelNote.modifier,
    null when _isModifier => ModelNote.modifier,
    _ => null,
  };
}

/// What slicers keep about objects beside the model: names, and the parts that
/// only change how others are printed.
///
/// Bambu Studio's object id is that of the object a build item names, its part
/// id that of the component's object. PrusaSlicer's object id is that of a mesh
/// in the start part, whose triangles are divided into volumes.
final class ThreeMfSettings implements XmlHandler {
  ThreeMfSettings._();

  /// Throws an [ImportException] for settings that can't be read.
  factory ThreeMfSettings.parse(String xml) {
    final settings = ThreeMfSettings._();
    parseXml(
      xml,
      settings,
      maxDepth: ModelLimits.xmlDepth,
      keepPrefixes: true,
      maxAttributes: ModelLimits.xmlAttributes,
    );
    if (!settings._found) throw _bad;
    return settings;
  }

  static final ThreeMfSettings none = ThreeMfSettings._();

  static const String bambuPart = 'Metadata/model_settings.config';

  /// PrusaSlicer's, SuperSlicer's and Slic3r's. A file can have several that say
  /// the same, for the other programs.
  static const List<String> prusaParts = [
    'Metadata/Slic3r_PE_model.config',
    'Metadata/SuperSlicer_model.config',
    'Metadata/Slic3r_model.config',
  ];

  /// A larger one isn't read.
  static const int mostBytes = 8 * 1024 * 1024;

  static const ImportException _bad = ImportException('has settings that can’t be read');

  /// Names and notes by object, and by object and part.
  final Map<(int, int?), String> _names = {};
  final Map<(int, int?), String> _notes = {};
  final Map<int, List<ThreeMfVolume>> _volumes = {};
  bool _found = false;
  int _objects = 0;
  int _parts = 0;

  final List<String> _open = [];
  int? _object;
  int? _part;
  ThreeMfVolume? _volume;

  String nameOf(int object, [int? part]) => _names[(object, part)] ?? '';

  /// Why the part is left out, as a [ModelNote], or null when it isn't.
  String? leftOut(int object, int part) => _notes[(object, part)];

  /// The volumes of an object, in the order of the file.
  List<ThreeMfVolume> volumesOf(int object) => _volumes[object] ?? const [];

  @override
  void start(String name, Map<String, String> attributes) {
    _open.add(name);
    if (_open.first != 'config') return;
    _found = true;
    switch ((_open.length, name)) {
      case (2, 'object'):
        if (++_objects > ModelLimits.objects) throw _bad;
        _object = parseWhole(attributes['id'], _highest) ?? (throw _bad);
      case (3, 'part' || 'volume') when _object != null:
        if (++_parts > ModelLimits.componentVisits) throw _bad;
        name == 'part' ? _startPart(attributes) : _startVolume(attributes);
      case (3, 'metadata') when _object != null && attributes['key'] == 'name':
        _name(null, attributes);
      case (4, 'metadata') when _part != null && attributes['key'] == 'name':
        _name(_part, attributes);
      case (4, 'metadata') when _volume != null:
        final volume = _volume!, value = attributes['value'] ?? '';
        switch (attributes['key']) {
          case 'name':
            volume.name = shownPartName(value);
          case 'volume_type':
            volume._type = value;
          case 'modifier':
            volume._isModifier = value == '1';
        }
    }
  }

  void _startPart(Map<String, String> attributes) {
    final part = _part = parseWhole(attributes['id'], _highest) ?? (throw _bad);
    final note = switch (attributes['subtype']) {
      'support_blocker' || 'support_enforcer' => ModelNote.support,
      'modifier_part' || 'negative_part' => ModelNote.modifier,
      _ => null,
    };
    if (note != null) _notes[(_object!, part)] = note;
  }

  void _startVolume(Map<String, String> attributes) {
    final volume = _volume = ThreeMfVolume(
      parseWhole(attributes['firstid'], _highest) ?? -1,
      parseWhole(attributes['lastid'], _highest) ?? -1,
    );
    (_volumes[_object!] ??= []).add(volume);
  }

  void _name(int? part, Map<String, String> attributes) {
    final name = shownPartName(attributes['value'] ?? '');
    if (name.isNotEmpty) _names[(_object!, part)] ??= name;
  }

  @override
  void end(String name) {
    _open.removeLast();
    if (_open.length == 2) _part = _volume = null;
    if (_open.length == 1) _object = null;
  }

  @override
  void text(String text) {}
}
