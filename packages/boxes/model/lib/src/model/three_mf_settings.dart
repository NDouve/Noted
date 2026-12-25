// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/foreign_files.dart';

import 'decimal_number.dart';
import 'model_limits.dart';
import 'model_mesh.dart';
import 'model_words.dart';

/// What Bambu Studio keeps about objects beside the model: names, and the parts
/// that only change how others are printed. Its object id is that of the object
/// a build item names, its part id that of the component's object.
final class ThreeMfSettings implements XmlHandler {
  ThreeMfSettings._();

  /// Settings that can't be read are none.
  factory ThreeMfSettings.parse(String xml) {
    final settings = ThreeMfSettings._();
    try {
      parseXml(
        xml,
        settings,
        maxDepth: ModelLimits.xmlDepth,
        keepPrefixes: true,
        maxAttributes: ModelLimits.xmlAttributes,
      );
    } on ImportException {
      return none;
    }
    return settings;
  }

  static final ThreeMfSettings none = ThreeMfSettings._();

  static const String part = 'Metadata/model_settings.config';

  /// A larger one isn't read.
  static const int mostBytes = 8 * 1024 * 1024;

  /// Names and notes by object, and by object and part.
  final Map<(int, int?), String> _names = {};
  final Map<(int, int?), String> _notes = {};

  final List<String> _open = [];
  int? _object;
  int? _part;

  String nameOf(int object, [int? part]) => _names[(object, part)] ?? '';

  /// Why the part is left out, as a [ModelNote], or null when it isn't.
  String? leftOut(int object, int part) => _notes[(object, part)];

  @override
  void start(String name, Map<String, String> attributes) {
    _open.add(name);
    if (_open.first != 'config') return;
    switch (_open.length) {
      case 2:
        _object = name == 'object' ? parseWhole(attributes['id'], 0x7FFFFFFF) : null;
        _part = null;
      case 3 when name == 'part':
        _part = parseWhole(attributes['id'], 0x7FFFFFFF);
        final object = _object, part = _part;
        if (object == null || part == null) return;
        final note = switch (attributes['subtype']) {
          'support_blocker' || 'support_enforcer' => ModelNote.support,
          'modifier_part' || 'negative_part' => ModelNote.modifier,
          _ => null,
        };
        if (note != null) _notes[(object, part)] = note;
      case 3 when name == 'metadata':
        _name(null, attributes);
      case 4 when name == 'metadata' && _open[2] == 'part' && _part != null:
        _name(_part, attributes);
    }
  }

  void _name(int? part, Map<String, String> attributes) {
    final object = _object;
    if (object == null || attributes['key'] != 'name') return;
    final name = shownName(attributes['value'] ?? '');
    if (name.isNotEmpty) _names[(object, part)] ??= name;
  }

  @override
  void end(String name) => _open.removeLast();

  @override
  void text(String text) {}
}
