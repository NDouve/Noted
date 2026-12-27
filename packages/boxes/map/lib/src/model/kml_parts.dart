// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'map_features.dart';
import 'map_limits.dart';
import 'map_text.dart';

/// What a `Style` says; null is what it doesn't say.
final class KmlStyle {
  int? line;
  double? width;
  int? fill;
  bool? filled;
  bool? outlined;

  /// This style, with what it doesn't say taken from [base].
  KmlStyle over(KmlStyle? base) => base == null
      ? this
      : (KmlStyle()
          ..line = line ?? base.line
          ..width = width ?? base.width
          ..fill = fill ?? base.fill
          ..filled = filled ?? base.filled
          ..outlined = outlined ?? base.outlined);
}

/// What a placemark or a style map asks for: the style at [url], under [own].
final class KmlSelector {
  const KmlSelector(this.url, this.own);

  final String? url;
  final KmlStyle? own;
}

/// The styles that features use, each once. It is made when the whole file is
/// read, since a style can come after what uses it.
final class KmlStyleTable {
  KmlStyleTable(this._shared, this._meter);

  final Map<String, KmlSelector> _shared;
  final MapReadMeter? _meter;
  final Map<String, KmlStyle?> _resolved = {};
  final Map<MapFeatureStyle, int> _indexes = {};

  List<MapFeatureStyle> get styles => _indexes.keys.toList();

  /// The index in [styles] for a feature of [kind], or -1 for no style.
  int indexOf(KmlSelector? selector, MapFeatureKind kind) {
    if (selector == null) return -1;
    final shared = _resolve(selector.url);
    final style = selector.own?.over(shared) ?? shared;
    if (style == null) return -1;
    final area = kind == MapFeatureKind.polygon;
    final MapFeatureStyle given = (
      line: area && style.outlined == false ? 0 : style.line,
      width: style.width,
      fill: area && style.filled == false ? 0 : style.fill,
    );
    if (given == (line: null, width: null, fill: null)) return -1;
    return _indexes.putIfAbsent(given, () => _indexes.length);
  }

  /// Follows style maps to the end of their chain. Each id is followed once; one
  /// that comes back to itself has no style there.
  KmlStyle? _resolve(String? url) {
    final chain = <(String, KmlSelector)>[];
    var id = _localId(url);
    while (id != null && !_resolved.containsKey(id)) {
      _meter?.steps++;
      final selector = _shared[id];
      _resolved[id] = null;
      if (selector == null) break;
      chain.add((id, selector));
      id = _localId(selector.url);
    }
    var style = id == null ? null : _resolved[id];
    for (final (id, selector) in chain.reversed) {
      _resolved[id] = style = selector.own?.over(style) ?? style;
    }
    return style;
  }

  /// Only a style of this file: one elsewhere would have to be fetched.
  static String? _localId(String? url) =>
      url != null && url.length > 1 && url.startsWith('#') ? url.substring(1) : null;
}

/// KML's `aabbggrr` as 0xAARRGGBB; null for anything else.
int? kmlColor(String text) {
  final digits = _color.firstMatch(text)?[1];
  if (digits == null) return null;
  int byte(int at) => int.parse(digits.substring(at, at + 2), radix: 16);
  return byte(0) * 0x1000000 + byte(6) * 0x10000 + byte(4) * 0x100 + byte(2);
}

final RegExp _color = RegExp(r'^\s*#?([0-9A-Fa-f]{8})\s*$');

bool? kmlFlag(String text) => switch (text.trim()) {
  '1' || 'true' => true,
  '0' || 'false' => false,
  _ => null,
};

/// A folder or document that is open while the file is read.
final class KmlFolder {
  int? _id;
  String _name = '';
}

/// The folders that hold placemarks. A path is put together when it is asked
/// for: written out for each folder, deep ones would take far more room than
/// the file.
final class KmlFolders {
  final List<int> _parents = [];
  final List<String> _names = [];

  bool get hasNames => _names.any((name) => name.isNotEmpty);

  /// A name can come after what is in the folder.
  void setName(KmlFolder folder, String name) {
    folder._name = name;
    if (folder._id case final id?) _names[id] = name;
  }

  /// The number of the last of the [open] folders.
  int idOf(List<KmlFolder> open) {
    var id = -1;
    for (final folder in open) {
      final parent = id;
      id = folder._id ??= _add(parent, folder._name);
    }
    return id;
  }

  int _add(int parent, String name) {
    _parents.add(parent);
    _names.add(name);
    return _names.length - 1;
  }

  /// `Document / Folder / Folder`, without those that have no name.
  String pathOf(int id) {
    final names = <String>[];
    for (var at = id; at >= 0; at = _parents[at]) {
      if (_names[at].isNotEmpty) names.add(_names[at]);
    }
    return names.reversed.join(' / ');
  }

  int get heldBytes => _names.fold(0, (sum, name) => sum + 8 + _heldBy(name));
}

/// The values of a KML layer. Placemarks have different fields, so each row has
/// only its own: a table of all fields could be thousands of times the file.
final class KmlValues implements MapFieldValues {
  KmlValues({
    required this._rowOf,
    required this._names,
    required this._folderOf,
    required this._folders,
    required this._valueStart,
    required this._valueField,
    required this._values,
  }) : heldBytes =
           4 * (_rowOf.length + (_folderOf?.length ?? 0) + _valueStart.length + _valueField.length) +
           _folders.heldBytes +
           _names.fold<int>(0, (sum, name) => sum + _heldBy(name)) +
           _values.fold<int>(0, (sum, value) => sum + _heldBy(value));

  /// The placemark of each feature: one that mixes kinds is several features.
  final Int32List _rowOf;
  final List<String> _names;

  /// The folder of each placemark; null when no placemark is in one.
  final Int32List? _folderOf;
  final KmlFolders _folders;

  /// Row `r` has the values `_valueStart[r]` to `_valueStart[r + 1]`.
  final Int32List _valueStart;
  final Int32List _valueField;
  final List<String> _values;

  @override
  final int heldBytes;

  @override
  String valueOf(int feature, int field) {
    if (feature < 0 || feature >= _rowOf.length || field < 0) return '';
    final row = _rowOf[feature];
    if (field == 0) return _names[row];
    final folderOf = _folderOf;
    if (folderOf != null && field == 1) return cutText(_folders.pathOf(folderOf[row]), MapLimits.valueLength);
    final wanted = field - (folderOf == null ? 1 : 2);
    for (var i = _valueStart[row]; i < _valueStart[row + 1]; i++) {
      if (_valueField[i] == wanted) return _values[i];
    }
    return '';
  }
}

/// About what a text takes in memory.
int _heldBy(String text) => 24 + 2 * text.length;
