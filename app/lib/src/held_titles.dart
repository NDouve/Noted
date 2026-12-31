// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert' show jsonEncode;

import 'device_storage.dart' show resolveStoredPath, storedPath;

/// The page a title waits for: the key of its binder or folder, and its id.
typedef TitlePlace = (String at, String page);

/// A title typed for a page that can't take it now. [was] is the title it
/// replaces: a page called something else by then keeps its newer title. [gone]:
/// the binder is back without the page, which was said.
typedef HeldTitle = ({String title, String was, bool gone});

/// The titles typed for pages whose folder is away or that can't be written,
/// until their pages take them.
///
/// Saved on this device only, in `binders.json` ([field]), from the moment one is
/// held; so is one still in its field when the app hides or the folder goes away
/// ([draft]). Entries this build can't read are kept as they are.
class HeldTitles {
  HeldTitles({required this._write, required this._say});

  /// The field of `binders.json`: a list of entries with `binder` (an id) or
  /// `folder` (a stored path), `page`, `title`, `was` and, when it is so, `gone`.
  static const String field = 'heldTitles';

  // Saves `binders.json`; ends without an error also when that failed ([unsaved]).
  final Future<void> Function() _write;
  final void Function(String notice) _say;

  final Map<TitlePlace, HeldTitle> _held = {};

  // Still in the title field, which gives or holds them itself. After a restart
  // there is no field any more, and they are held.
  final Map<TitlePlace, HeldTitle> _drafts = {};

  // The entries as they were read, for the fields this build doesn't know.
  final Map<TitlePlace, Map<String, Object?>> _read = {};

  // What this build can't read: entries, or the whole value when it is no list.
  final List<Object?> _unread = [];
  Object? _noList;

  String _onDisk = '';
  String? _said;
  Future<void>? _storing;

  bool get isNotEmpty => _held.isNotEmpty;

  /// The titles held now.
  List<MapEntry<TitlePlace, HeldTitle>> get entries => _held.entries.toList();

  HeldTitle? operator [](TitlePlace place) => _held[place];

  /// Whether a title waits for a page of the binder or folder [at], other than one that
  /// is gone and has none of [files], the names in the folder now.
  bool waitsIn(String at, Iterable<String> files) =>
      _held.entries.any((h) => h.key.$1 == at && (!h.value.gone || hasFileOf(h.key.$2, files)));

  /// Whether one of the names [files] of a folder is a file of the page [page], also one
  /// that waits to be read or merged.
  static bool hasFileOf(String page, Iterable<String> files) =>
      files.any((n) => !n.contains('/') && !n.contains(r'\') && n.contains(page) && !n.endsWith('.assets'));

  /// Whether anything typed waits for the binder or folder [at], also in the title field.
  bool anyIn(String at) => _all.keys.any((k) => k.$1 == at);

  /// Every title that is lost when the binder or folder with one of the keys [ats] goes.
  List<String> titlesIn(Set<String> ats) => [
    for (final MapEntry(:key, :value) in _all.entries)
      if (ats.contains(key.$1)) value.title,
  ];

  /// The titles that are nowhere but in memory, as a question names them, or null for none.
  String? get lost => unsaved && _all.isNotEmpty ? quotedTitles([for (final h in _all.values) h.title]) : null;

  /// Holds [title], typed for [place] while its page was called [was].
  void hold(TitlePlace place, String title, String was) {
    _drafts.remove(place);
    _held[place] = (title: title, was: _held[place]?.was ?? was, gone: false);
    unawaited(store());
  }

  /// Saves [title], which stays in the field of [place]'s page.
  void draft(TitlePlace place, String title, String was) {
    _drafts[place] = (title: title, was: was, gone: false);
    unawaited(store());
  }

  /// The title field of [place]'s page has nothing typed any more.
  void undraft(TitlePlace place) {
    if (_drafts.remove(place) != null) unawaited(store());
  }

  /// The page of [place] isn't in its binder any more.
  void setGone(TitlePlace place, {required bool gone}) {
    final h = _held[place];
    if (h == null || h.gone == gone) return;
    _held[place] = (title: h.title, was: h.was, gone: gone);
    unawaited(store());
  }

  /// [title] is settled for the page of [place]: one held since is given next, over it.
  void settle(TitlePlace place, HeldTitle title) {
    final typed = _held[place];
    if (typed == null) return;
    typed == title ? _held.remove(place) : _held[place] = (title: typed.title, was: title.title, gone: false);
    unawaited(store());
  }

  /// Forgets the title held for [place], and the one in its field.
  void drop(TitlePlace place) {
    final held = _held.remove(place) != null;
    if (_drafts.remove(place) != null || held) unawaited(store());
  }

  /// Forgets every title of [titlesIn]. The caller asked first, and saves.
  void dropIn(Set<String> ats) {
    _held.removeWhere((k, _) => ats.contains(k.$1));
    _drafts.removeWhere((k, _) => ats.contains(k.$1));
  }

  /// The binder in the folder [path] has the id [id]: titles held for the folder are its.
  /// The caller saves.
  void known(String path, String id) {
    for (final titles in [_held, _drafts]) {
      for (final k in titles.keys.where((k) => k.$1 == path).toList()) {
        if (titles.containsKey((id, k.$2))) continue;
        titles[(id, k.$2)] = titles.remove(k)!;
      }
    }
  }

  /// Takes the saved titles out of [json], the field's value (null: there is none).
  /// One held since the last read is newer.
  void load(Object? json) {
    _read.clear();
    _unread.clear();
    _noList = null;
    _onDisk = json == null ? '' : jsonEncode(json);
    if (json is! List) {
      _noList = json;
      return;
    }
    for (final e in json) {
      final place = _placeIn(e);
      if (place == null || _read.containsKey(place)) {
        _unread.add(e);
        continue;
      }
      final entry = _read[place] = (e as Map).cast<String, Object?>();
      _held.putIfAbsent(place, () => (title: entry['title']! as String, was: entry['was']! as String, gone: entry['gone'] == true));
    }
  }

  static TitlePlace? _placeIn(Object? e) {
    if (e is! Map || e['page'] is! String || e['title'] is! String || e['was'] is! String) return null;
    if (e['page'] == '' || e['title'] == '' || (e.containsKey('gone') && e['gone'] is! bool)) return null;
    return switch ((e['binder'], e['folder'])) {
      (final String id, null) when id.isNotEmpty => (id, e['page'] as String),
      (null, final String path) when path.isNotEmpty => (resolveStoredPath(path), e['page'] as String),
      _ => null,
    };
  }

  // What is held, with what is in a field over it.
  Map<TitlePlace, HeldTitle> get _all => {
    ..._held,
    for (final MapEntry(:key, :value) in _drafts.entries) key: (title: value.title, was: _held[key]?.was ?? value.was, gone: false),
  };

  // A binder's id has no separator, and a folder's path always has one.
  static bool _isPath(String at) => at.contains('/') || at.contains(r'\');

  /// The value to save, or null for none.
  Object? toJson() {
    final all = _all;
    if (_noList != null && all.isEmpty) return _noList;
    final list = [for (final MapEntry(:key, :value) in all.entries) _entry(key, value), ..._unread, ?_noList];
    return list.isEmpty ? null : list;
  }

  Map<String, Object?> _entry(TitlePlace place, HeldTitle h) {
    final (at, page) = place;
    final entry = <String, Object?>{
      ...?_read[place],
      if (_isPath(at)) 'folder': storedPath(at) else 'binder': at,
      'page': page,
      'title': h.title,
      'was': h.was,
    };
    h.gone ? entry['gone'] = true : entry.remove('gone');
    return entry;
  }

  /// [json] ([toJson] of then) is on disk now.
  void saved(Object? json) {
    _onDisk = json == null ? '' : jsonEncode(json);
    if (!unsaved) _said = null;
  }

  String get _text => switch (toJson()) {
    null => '',
    final json => jsonEncode(json),
  };

  /// Whether what is held isn't on disk as it is now.
  bool get unsaved => _text != _onDisk;

  /// Saves what isn't on disk yet, and says it when that fails, once for the same titles.
  Future<void> store() {
    if (!unsaved) return _storing ?? Future<void>.value();
    return _storing ??= _store();
  }

  Future<void> _store() async {
    try {
      while (unsaved) {
        final text = _text;
        await _write();
        if (_text != text) continue; // changed meanwhile
        if (lost case final lost? when _said != text) {
          _said = text;
          _say(
            'Noted couldn\'t save on this device what you typed as a page title: $lost. It is lost if Noted closes now. '
            'Keep Noted open until the page\'s folder is back, or free up space on this device.',
          );
        }
        return;
      }
    } finally {
      _storing = null;
    }
  }
}

/// [titles] as a question or notice names them: each in its own quotes.
String quotedTitles(List<String> titles) {
  final quoted = [for (final t in titles) '"$t"'];
  if (quoted.length < 2) return quoted.join();
  return '${quoted.sublist(0, quoted.length - 1).join(', ')} and ${quoted.last}';
}
