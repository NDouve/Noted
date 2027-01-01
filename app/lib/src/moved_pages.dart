// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'device_storage.dart' show resolveStoredPath, storedPath;

/// The pages this device moved to another folder: after a restart, of two files
/// with the id of such a page the moved one is the page.
///
/// Saved on this device only, in `binders.json` ([field]). What this build can't
/// read there is kept as it is.
class MovedPages {
  /// The field of `binders.json`: an object from a page id to `{"from", "to"}`,
  /// two stored paths, the page moved longest ago first.
  static const String field = 'movedPages';

  /// The most pages kept; the oldest go first.
  static const int cap = 1000;

  // By page id, the oldest first, with the fields this build doesn't know.
  final Map<String, ({String from, String to, Map<String, Object?> rest})> _moved = {};

  // What this build can't read: entries, or the whole value when it is no object.
  final Map<String, Object?> _unread = {};
  Object? _noObject;

  /// The pages [ids] were moved from the folder [from] to the folder [to].
  void note(Iterable<String> ids, String from, String to) {
    for (final id in ids) {
      _unread.remove(id);
      _moved[id] = (from: from, to: to, rest: _moved.remove(id)?.rest ?? const {});
    }
    while (_moved.length > cap) {
      _moved.remove(_moved.keys.first);
    }
  }

  /// Each page, with the folders it was last moved from and to.
  List<({String id, String from, String to})> get entries => [for (final MapEntry(:key, :value) in _moved.entries) (id: key, from: value.from, to: value.to)];

  /// Takes the field's value (null: there is none).
  void load(Object? json) {
    _moved.clear();
    _unread.clear();
    _noObject = json is Map ? null : json;
    if (json is! Map) return;
    for (final MapEntry(:key, :value) in json.cast<String, Object?>().entries) {
      if (value case {'from': final String from, 'to': final String to} when from.isNotEmpty && to.isNotEmpty) {
        _moved[key] = (from: resolveStoredPath(from), to: resolveStoredPath(to), rest: value.cast<String, Object?>());
      } else {
        _unread[key] = value;
      }
    }
  }

  /// The field's value, or null for none.
  Object? toJson() {
    if (_moved.isEmpty && _unread.isEmpty) return _noObject;
    return {
      ..._unread,
      for (final MapEntry(:key, :value) in _moved.entries) key: {...value.rest, 'from': storedPath(value.from), 'to': storedPath(value.to)},
    };
  }
}
