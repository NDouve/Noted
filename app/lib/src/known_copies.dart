// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert' show jsonEncode;
import 'dart:io';

import 'package:flutter/foundation.dart';
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart' show folderIdentity;

import 'device_storage.dart' show resolveStoredPath, storedPath;

/// What tells a listed binder's own folder from other folders with its id, for
/// what waits for it (kept edits, held titles, cover changes): that follows a
/// renamed folder and never goes into a copy.
///
/// Known in the session, and saved in `binders.json` ([field]) while something
/// waits for the binder. After a restart in which its folder wasn't seen, a folder
/// is taken for it only when the saved record proves it: no record, one that can't
/// be read, or a folder without an identity proves nothing, and it waits.
class KnownCopies {
  KnownCopies(this._key);

  /// The field of `binders.json`: by binder id, `folder` (the identity of the
  /// binder's own folder, or null) and `copies` (each a `path` and a `folder`).
  static const String field = 'keptCopies';

  /// How long after a save that failed the same record is tried again.
  static const Duration retry = Duration(minutes: 1);

  // The app's one way to compare paths.
  final String Function(String path) _key;

  // The folders seen with the id of a listed binder whose own folder was there too.
  final List<_Copy> _copies = [];

  // The copies listed since, as `<id> <path key>`.
  final Set<String> _listedCopies = {};

  // The identity of each binder's own folder as seen in this session, by binder id.
  final Map<String, String?> _seen = {};

  // The same from the saved records, for binders whose folder this session hasn't seen.
  final Map<String, String?> _saved = {};

  String _onDisk = '';
  String? _tried;
  DateTime? _triedAt;

  /// The identity of a folder, or null. Tests replace it.
  @visibleForTesting
  String? Function(String path) identityOf = folderIdentity;

  /// Takes the saved records out of [json], the field's value (null: there is none).
  void load(Object? json) {
    _saved.clear();
    _onDisk = json == null ? '' : jsonEncode(json);
    if (json is! Map) return;
    for (final MapEntry(key: id, :value) in json.entries) {
      if (id is! String || id.isEmpty || value is! Map || !_isIdentity(value, 'folder')) continue;
      final copies = value['copies'];
      if (copies is! List || !copies.every((c) => c is Map && c['path'] is String && c['path'] != '' && _isIdentity(c, 'folder'))) continue;
      _saved[id] = value['folder'] as String?;
      for (final c in copies.cast<Map<Object?, Object?>>()) {
        _add(_Copy(id, resolveStoredPath(c['path']! as String), c['folder'] as String?));
      }
    }
  }

  static bool _isIdentity(Map<Object?, Object?> m, String name) =>
      m.containsKey(name) && (m[name] == null || (m[name] is String && m[name] != ''));

  void _add(_Copy copy) {
    _copies.removeWhere((c) => _key(c.path) == _key(copy.path));
    _copies.add(copy);
  }

  /// The binder [id] is listed in the folder [path], which is there: its own, not a copy.
  void own(String id, String path) {
    final identity = _seen[id] = identityOf(path);
    _copies.removeWhere((c) {
      final isIt = _key(c.path) == _key(path) || (c.id == id && identity != null && c.identity == identity);
      if (isIt && c.id == id) _listedCopies.add('$id ${_key(path)}');
      return isIt;
    });
  }

  /// Whether the folder [path] was a known copy of the binder [id] when it was
  /// listed in this session: what was kept for another folder stays there.
  bool listedCopy(String id, String path) => _listedCopies.contains('$id ${_key(path)}');

  /// [paths] hold the binder [id] too, while its own folder is there.
  void found(String id, Iterable<String> paths) {
    for (final path in paths) {
      _add(_Copy(id, path, identityOf(path)));
    }
  }

  /// Whether the folder [path] is, or may be, a known copy of the binder [id],
  /// also under another name. One without an identity that has left its place may
  /// be any folder.
  bool mayBeCopy(String id, String path) {
    final identity = identityOf(path);
    return _copies.any(
      (c) =>
          c.id == id &&
          (_key(c.path) == _key(path) ||
              (c.identity == null || identity == null ? !Directory(c.path).existsSync() : c.identity == identity)),
    );
  }

  /// Whether edits kept for the binder [id] may follow it to [path], as far as this
  /// session or the saved record can tell. (The copies are asked with [mayBeCopy].)
  bool mayFollow(String id, String path) {
    if (_seen.containsKey(id)) return true;
    final was = _saved[id];
    return was != null && was == identityOf(path);
  }

  /// Whether what waits for the binder [id] may go with it to [path]: no copy, and known to be its own.
  bool mayTake(String id, String path) => !mayBeCopy(id, path) && mayFollow(id, path);

  /// The records to save for the binders [ids], which something waits for. None for one
  /// that nothing is known of: it would read as "no copies".
  Map<String, Object?> records(Iterable<String> ids) => {
    for (final id in ids)
      if (_seen.containsKey(id) || _saved.containsKey(id))
        id: {
          'folder': _seen.containsKey(id) ? _seen[id] : _saved[id],
          'copies': [
            for (final c in _copies)
              if (c.id == id) {'path': storedPath(c.path), 'folder': c.identity},
          ],
        },
  };

  /// Whether [records] are to be saved at [now]: they aren't on disk, and weren't
  /// just tried.
  bool due(Map<String, Object?> records, DateTime now) {
    final text = _text(records);
    if (text == _onDisk) return false;
    if (text == _tried && now.difference(_triedAt!).abs() < retry) return false;
    _tried = text;
    _triedAt = now;
    return true;
  }

  /// [records] are on disk now.
  void saved(Map<String, Object?> records) {
    _onDisk = _text(records);
    _tried = null;
  }

  static String _text(Map<String, Object?> records) => records.isEmpty ? '' : jsonEncode(records);
}

class _Copy {
  const _Copy(this.id, this.path, this.identity);

  final String id;
  final String path;
  final String? identity;
}
