// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/foreign_files.dart' show ImportException;

import 'model_words.dart';

/// The namespaces of a 3MF.
abstract final class ThreeMfNamespace {
  static const String _base = 'http://schemas.microsoft.com/3dmanufacturing/';
  static const Set<String> core = {'${_base}core/2013/01', '${_base}core/2015/02'};
  static const String production = '${_base}production/2015/06';
  static const String materials = '${_base}material/2015/02';
  static const String cura = 'http://software.ultimaker.com/xml/cura/3mf/2015/10';
  static const String _triangleSets = '${_base}trianglesets/2021/07';

  /// What the namespaces of encrypted models begin with.
  static const String _secureContent = '${_base}securecontent/';

  /// The relationships of a package.
  static const Set<String> relationships = {'http://schemas.openxmlformats.org/package/2006/relationships'};

  /// Refuses an extension that changes the shape in a way that isn't read.
  static void checkRequired(String namespace) {
    if (namespace == production || namespace == materials || namespace == _triangleSets || core.contains(namespace)) {
      return;
    }
    if (namespace.startsWith(_secureContent)) throw const ImportException('is encrypted');
    final parts = namespace.startsWith(_base) ? namespace.substring(_base.length).split('/') : [namespace];
    throw ImportException('uses the 3MF extension “${shownName(parts.first)}”, which can’t be read');
  }
}

/// The `xmlns` declarations of one element. Those around it are reached through
/// [around], never copied, so that a deep file takes no more memory.
final class _Scope {
  _Scope(this.around, this.depth, this.declared, Set<String> main)
    : defaultIsMain = declared.containsKey('') ? main.contains(declared['']) : around?.defaultIsMain ?? false;

  final _Scope? around;
  final int depth;
  final Map<String, String> declared;

  /// Whether an element without a prefix is in the main namespace here.
  final bool defaultIsMain;

  String? find(String prefix) {
    for (_Scope? scope = this; scope != null; scope = scope.around) {
      final found = scope.declared[prefix];
      if (found != null) return found.isEmpty ? null : found;
    }
    return null;
  }
}

/// Resolves the prefixes of an XML file, element by element, so that nothing of
/// another vendor passes for the format's own. An attribute without a prefix
/// belongs to its element and is found by its plain name; elements without one
/// are in the default namespace.
final class XmlNames {
  /// [main] are the names of the namespace the file is written in.
  XmlNames(this._main);

  final Set<String> _main;
  _Scope? _scope;
  int _depth = 0;

  /// Goes into an element, whose own declarations count for its own name too.
  void enter(Map<String, String> attributes) {
    _depth++;
    Map<String, String>? declared;
    for (final key in attributes.keys) {
      if (!key.startsWith('xmlns')) continue;
      if (key.length == 5) {
        (declared ??= {})[''] = attributes[key]!;
      } else if (key.codeUnitAt(5) == _colon) {
        (declared ??= {})[key.substring(6)] = attributes[key]!;
      }
    }
    if (declared != null) _scope = _Scope(_scope, _depth, declared, _main);
  }

  void leave() {
    if (_scope?.depth == _depth) _scope = _scope!.around;
    _depth--;
  }

  /// The local name of an element of the main namespace, or null for another's.
  String? main(String name) {
    final colon = name.indexOf(':');
    if (colon < 0) return _scope?.defaultIsMain ?? false ? name : null;
    return _main.contains(_scope?.find(name.substring(0, colon))) ? name.substring(colon + 1) : null;
  }

  /// The namespace of an element, or null when its prefix isn't declared.
  String? namespaceOf(String name) {
    final colon = name.indexOf(':');
    return namespaceOfPrefix(colon < 0 ? '' : name.substring(0, colon));
  }

  String? namespaceOfPrefix(String prefix) => _scope?.find(prefix);

  /// The attribute [name] of [namespace], or null. Refuses an element that has
  /// it twice, under two prefixes.
  String? attribute(Map<String, String> attributes, String namespace, String name) {
    String? found;
    for (final key in attributes.keys) {
      final colon = key.indexOf(':');
      if (colon < 0 || key.length - colon - 1 != name.length || !key.endsWith(name)) continue;
      if (namespaceOfPrefix(key.substring(0, colon)) != namespace) continue;
      if (found != null) throw const ImportException('has XML that can’t be read');
      found = attributes[key];
    }
    return found;
  }
}

const int _colon = 0x3A;
