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
  /// two stored paths, the page moved longest ago first. `also`, where there is one:
  /// the folders it was in before, whose files may be there still.
  static const String field = 'movedPages';

  /// The most pages kept; the oldest go first.
  static const int cap = 1000;

  // By page id, the oldest first, with the fields this build doesn't know.
  final Map<String, ({String from, String to, List<String> also, Map<String, Object?> rest})> _moved = {};

  /// The pages whose file the user chose since (0137): that stays until Noted closes,
  /// so it isn't stored. A later move takes the file along.
  final Set<String> chosen = {};

  // What this build can't read: entries, or the whole value when it is no object.
  final Map<String, Object?> _unread = {};
  Object? _noObject;

  /// The pages [ids] were moved from the folder [from] to the folder [to].
  void note(Iterable<String> ids, String from, String to) {
    for (final id in ids) {
      _unread.remove(id);
      chosen.remove(id);
      final was = _moved.remove(id);
      _moved[id] = (from: from, to: to, also: _but([...?was?.also, ?was?.from, ?was?.to], from, to), rest: was?.rest ?? const {});
    }
    while (_moved.length > cap) {
      _moved.remove(_moved.keys.first);
    }
  }

  static List<String> _but(Iterable<String> paths, String from, String to) => [...{...paths}.difference({from, to})];

  /// The folder that [was] tells has the path [to] now.
  void renamed(bool Function(String path) was, String to) {
    String now(String path) => was(path) ? to : path;
    _moved.updateAll((_, m) => (from: now(m.from), to: now(m.to), also: _but(m.also.map(now), now(m.from), now(m.to)), rest: m.rest));
  }

  /// Each page, with the folder it was last moved to and those it was in before.
  List<({String id, List<String> from, String to})> get entries => [for (final MapEntry(:key, :value) in _moved.entries) (id: key, from: [value.from, ...value.also], to: value.to)];

  /// Takes the field's value (null: there is none).
  void load(Object? json) {
    _moved.clear();
    _unread.clear();
    _noObject = json is Map ? null : json;
    if (json is! Map) return;
    for (final MapEntry(:key, :value) in json.cast<String, Object?>().entries) {
      if (value case {'from': final String from, 'to': final String to} when from.isNotEmpty && to.isNotEmpty) {
        final also = switch (value['also']) { final List<Object?> l when l.every((p) => p is String && p.isNotEmpty) => l.cast<String>(), _ => null };
        final rest = {...value.cast<String, Object?>()};
        if (also != null) rest.remove('also');
        final was = resolveStoredPath(from), now = resolveStoredPath(to);
        _moved[key] = (from: was, to: now, also: _but([for (final p in also ?? const <String>[]) resolveStoredPath(p)], was, now), rest: rest);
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
      for (final MapEntry(:key, :value) in _moved.entries) key: {...value.rest, 'from': storedPath(value.from), 'to': storedPath(value.to), if (value.also.isNotEmpty) 'also': [for (final p in value.also) storedPath(p)]},
    };
  }
}
