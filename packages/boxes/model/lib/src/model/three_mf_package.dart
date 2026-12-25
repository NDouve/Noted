// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_core/foreign_files.dart';

import 'model_limits.dart';
import 'model_words.dart';
import 'three_mf_names.dart';

/// The parts of a 3MF, which is a zip. Only the parts that are asked for are
/// unpacked.
final class ThreeMfPackage {
  factory ThreeMfPackage(Uint8List bytes, ModelLimits limits) {
    checkFileLength(bytes.length, limits.threeMfBytes);
    final zip = ZipReader(
      bytes,
      ZipLimits(entryBytes: limits.partBytes, archiveBytes: limits.unpackedBytes, entries: ModelLimits.zipParts),
      // Slicers write their files with miniz, some in this form.
      zip64: true,
    );
    final package = ThreeMfPackage._(zip);
    for (final entry in zip.entries) {
      if (entry.encrypted) throw const ImportException('is encrypted');
      if (entry.invalidName) continue;
      if (entry.name.toLowerCase() == 'secure/keystore.xml') throw const ImportException('is encrypted');
      package._sizes[entry.name] = entry.size;
      if (!package._exact.add(entry.name)) package._twice.add(entry.name);
      (package._folded[entry.name.toLowerCase()] ??= {}).add(entry.name);
    }
    return package;
  }

  ThreeMfPackage._(this._zip);

  final ZipReader _zip;
  final Set<String> _exact = {};
  final Set<String> _twice = {};
  final Map<String, Set<String>> _folded = {};
  final Map<String, int> _sizes = {};

  /// The name in the zip of the part at [name], without a slash before it: the
  /// very same, or the only one that differs in capitals. Null when there is
  /// none.
  String? find(String name) {
    if (_exact.contains(name)) {
      // Which of the two another program reads isn't known.
      if (_twice.contains(name)) throw ImportException('has the part “${shownName(name)}” twice');
      return name;
    }
    final close = _folded[name.toLowerCase()];
    return close != null && close.length == 1 ? find(close.first) : null;
  }

  /// The part a `path` in the file names: from the package's root, never out of
  /// it or to somewhere else.
  String partAt(String path) {
    if (!path.startsWith('/')) throw _badPath(path);
    return _partAt(path.substring(1), path);
  }

  String _partAt(String name, String shown) {
    if (name.length > 1000 ||
        _notInPath.hasMatch(name) ||
        name.split('/').any((segment) => segment.isEmpty || segment == '.' || segment == '..')) {
      throw _badPath(shown);
    }
    return find(name) ?? (throw ImportException('has no part “${shownName(name)}”, which it refers to'));
  }

  /// The model part to begin with: what the package's relationships name, else
  /// the usual one.
  String startPart() {
    final relationships = find('_rels/.rels');
    if (relationships != null) {
      final reader = _Relationships();
      parseXml(
        text(relationships),
        reader,
        maxDepth: ModelLimits.xmlDepth,
        keepPrefixes: true,
        maxAttributes: ModelLimits.xmlAttributes,
      );
      final target = reader.target;
      // Relative to the root, with a slash or without.
      if (target != null) return _partAt(target.startsWith('/') ? target.substring(1) : target, target);
    }
    return find('3D/3dmodel.model') ?? (throw const ImportException('has no model in it'));
  }

  /// The bytes the part [name] says it has when it is unpacked.
  int sizeOf(String name) => _sizes[name]!;

  /// The text of the part [name]: UTF-8, or UTF-16 with its mark.
  String text(String name) {
    final bytes = _zip.read(name)!;
    const bad = ImportException('has text that can’t be read');
    final mark = bytes.length < 2 ? 0 : bytes[0] << 8 | bytes[1];
    if (mark == 0xFEFF || mark == 0xFFFE) {
      if (bytes.length.isOdd) throw bad;
      final data = ByteData.sublistView(bytes, 2);
      final units = Uint16List(data.lengthInBytes ~/ 2);
      final endian = mark == 0xFEFF ? Endian.big : Endian.little;
      for (var i = 0; i < units.length; i++) {
        units[i] = data.getUint16(2 * i, endian);
      }
      return String.fromCharCodes(units);
    }
    try {
      return utf8.decode(bytes);
    } on FormatException {
      throw bad;
    }
  }
}

/// Backslashes, schemes and drives, escapes, queries and control characters.
final RegExp _notInPath = RegExp(r'[\\:%?#\u0000-\u001F\u007F]');

ImportException _badPath(String path) => ImportException('refers to “${shownName(path)}”, which isn’t a part of it');

/// Finds the relationship to the 3D model.
final class _Relationships implements XmlHandler {
  final XmlNames _names = XmlNames(ThreeMfNamespace.relationships);
  int _depth = 0;
  bool _inside = false;
  String? target;

  static const String _model = 'http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel';

  @override
  void start(String name, Map<String, String> attributes) {
    _names.enter(attributes);
    final own = _names.main(name);
    if (_depth++ == 0) _inside = own == 'Relationships';
    if (_depth != 2 || !_inside || own != 'Relationship' || attributes['Type'] != _model) return;
    if (attributes['TargetMode'] == 'External') throw _badPath(attributes['Target'] ?? '');
    target ??= attributes['Target'];
  }

  @override
  void end(String name) {
    _names.leave();
    _depth--;
  }

  @override
  void text(String text) {}
}
