// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert' show jsonEncode;
import 'dart:io' show Directory, FileSystemException;

import 'package:noted_core/noted_core.dart';

import 'binder_zip/binder_set.dart' show BinderSetTop, binderSetTop;
import 'device_storage.dart' show resolveStoredPath, storedPath;
import 'recovery_store.dart' show RecoveryEntry;

/// The page a title waits for: the key of its binder or folder, and its id.
typedef TitlePlace = (String at, String page);

/// A title typed for a page that can't take it now. [was] is the title it
/// replaces: a page called something else by then keeps its newer title. [gone]:
/// the binder is back without the page, which was said. [local]: every title of this device the
/// page may have had since [was], the oldest first, also [title] once it was given: a page called
/// one of them was renamed by nobody else.
typedef HeldTitle = ({String title, String was, bool gone, List<String> local});

/// The titles typed for pages whose folder is away or that can't be written,
/// until their pages take them.
///
/// Saved on this device only, in `binders.json` ([field]), from the moment one is
/// held; so is one still in its field when the app hides or the folder goes away
/// ([draft]). Entries this build can't read are kept as they are.
class HeldTitles {
  HeldTitles({required this._write, required this._say});

  /// The field of `binders.json`: a list of entries with `binder` (an id, empty for
  /// the default folder of pages) or `folder` (a stored path), `page`, `title`, `was`
  /// and, when it is so, `gone`, and `since`: the titles it replaced that the page may have
  /// had since `was`.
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

  /// Whether a title waits for a page of the binder or folder [at], other than one that is gone.
  bool waitsIn(String at) => _held.entries.any((h) => h.key.$1 == at && !h.value.gone);

  /// The pages of the binder or folder [at] a title waits for, also those that are gone.
  Set<String> pagesIn(String at) => {
    for (final k in _held.keys)
      if (k.$1 == at) k.$2,
  };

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
    _held[place] = _over(place, title, was);
    unawaited(store());
  }

  // [title] in place of the one held for [place], if any: until that is settled the page may be
  // called what it was, or any title it was given since.
  HeldTitle _over(TitlePlace place, String title, String was) {
    final held = _held[place];
    return (title: title, was: held?.was ?? was, gone: false, local: held?.local ?? const []);
  }

  // [h], whose title the page has or may get now.
  static HeldTitle _inPage(HeldTitle h) =>
      h.local.lastOrNull == h.title ? h : (title: h.title, was: h.was, gone: h.gone, local: [...h.local, h.title]);

  /// The page of [place] is given [held], what is held for it, now. What is held then.
  HeldTitle giving(TitlePlace place, HeldTitle held) => _held[place] = _inPage(held);

  /// Saves [title], which stays in the field of [place]'s page.
  void draft(TitlePlace place, String title, String was) {
    _drafts[place] = (title: title, was: was, gone: false, local: const []);
    unawaited(store());
  }

  /// The title an open page was given and that isn't settled yet, by its controller.
  final Expando<String> given = Expando();

  /// The open page of [place] ([on], its controller) has [title] now: the one in its field
  /// is held until it is settled. False when none was.
  bool take(TitlePlace place, String title, Object? on) {
    final draft = _drafts.remove(place);
    if (draft == null) return false;
    _held[place] = _inPage(_over(place, title, draft.was));
    if (on != null) given[on] = title;
    unawaited(store());
    return true;
  }

  /// The user renamed the open page of [place] to [title]: a title it was given and that
  /// isn't settled is that one now, so the older one never comes back.
  void retitle(TitlePlace place, String title, Object on) {
    final held = _held[place];
    if (held == null || given[on] == null) return;
    _held[place] = _inPage(_over(place, title, held.was));
    given[on] = title;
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
    _held[place] = (title: h.title, was: h.was, gone: gone, local: h.local);
    unawaited(store());
  }

  /// [title] is settled for the page of [place], open in [on]: one held since is given next, over it.
  void settle(TitlePlace place, HeldTitle title, Object? on) {
    final typed = _held[place];
    if (typed == null) return;
    if (on != null && typed == title) given[on] = null;
    // Those up to [title] are over; those since (a list only gets longer) may be in the page already.
    final local = typed.local.skip(title.local.length).toList();
    typed == title ? _held.remove(place) : _held[place] = (title: typed.title, was: title.title, gone: false, local: local);
    unawaited(store());
  }

  /// Whether the titles kept under the keys [at] may go: [ask] names them, after [take] sent
  /// the one still typed.
  Future<bool> mayLose(Set<String> at, Future<void> Function()? take, Future<bool> Function(String titles) ask) async {
    await take?.call();
    final lost = titlesIn(at);
    return lost.isEmpty || await ask(quotedTitles(lost));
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
      // Nothing says whether its page was given the title before Noted stopped: it may have been.
      final held = (title: entry['title']! as String, was: entry['was']! as String, gone: entry['gone'] == true, local: [...?(entry['since'] as List?)?.cast<String>()]);
      _held.putIfAbsent(place, () => _inPage(held));
    }
  }

  static TitlePlace? _placeIn(Object? e) {
    if (e is! Map || e['page'] is! String || e['title'] is! String || e['was'] is! String) return null;
    if (e['page'] == '' || e['title'] == '' || (e.containsKey('gone') && e['gone'] is! bool)) return null;
    if (e.containsKey('since') && !(e['since'] is List && (e['since'] as List).every((t) => t is String))) return null;
    return switch ((e['binder'], e['folder'])) {
      (final String id, null) => (id, e['page'] as String), // empty: the default folder of pages
      (null, final String path) when path.isNotEmpty => (resolveStoredPath(path), e['page'] as String),
      _ => null,
    };
  }

  // What is held, with what is in a field over it.
  Map<TitlePlace, HeldTitle> get _all => {
    ..._held,
    for (final MapEntry(:key, :value) in _drafts.entries) key: _over(key, value.title, value.was),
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
    final since = {...h.local}..remove(h.title);
    since.isEmpty ? entry.remove('since') : entry['since'] = [...since];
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

/// The id of the page the file at [path] holds, by its header alone: no box is read. Empty when
/// there is no file, null when it can't be told.
Future<String?> pageIdIn(String path) async {
  switch (await readStored(path)) {
    case StoredBytes(:final pageText):
      try {
        final top = RawObject.parse(pageText.startsWith('\uFEFF') ? pageText.substring(1) : pageText);
        final header = RawObject.parse(top.entries.singleWhere((e) => e.$1 == 'noted').$2.text);
        header.entries.singleWhere((e) => e.$1 == 'pageId');
        return PageMeta.tryRead(header)?.id;
      } on FormatException {
        return null;
      } on StateError {
        return null; // one of them isn't there, or is there twice
      }
    case StoredMissing():
      return '';
    case StoredNotDownloaded() || StoredFailed():
      return null;
  }
}

/// Whether every page file in [folder] is another page's than [page]: by the page [idOf] lists
/// its path for, or by what is read from it, never by its name. So no file of [page] waits
/// there to be read or merged either. Null when the folder can't be read now.
Future<bool?> pageGoneFrom(String folder, String page, String? Function(String path) idOf) async {
  try {
    for (final e in await Directory(folder).list(followLinks: false).toList()) {
      final name = e.path.substring(e.parent.path.length + 1);
      if (binderSetTop(name, folder: e is Directory) != BinderSetTop.page) continue;
      final id = idOf(e.path) ?? await pageIdIn(e.path);
      if (id == null || id == page) return false;
    }
    return true;
  } on FileSystemException {
    return null;
  }
}

/// Whether a page has [title] where a restart finds it: in an edit of it that recovery keeps
/// ([kept]), or in its file, which [read] reads now.
Future<bool> titleSaved(String title, Iterable<RecoveryEntry> kept, Future<NotedPage> Function() read) async =>
    kept.any((e) => !e.isDone && e.page.meta.title == title) || (await read()).meta.title == title;

/// [titles] as a question or notice names them: each in its own quotes.
String quotedTitles(List<String> titles) {
  final quoted = [for (final t in titles) '"$t"'];
  if (quoted.length < 2) return quoted.join();
  return '${quoted.sublist(0, quoted.length - 1).join(', ')} and ${quoted.last}';
}

/// How the page of a [TitleNotice] got the title it has.
enum TitleCause {
  /// From a newer version of the page.
  elsewhere,

  /// On this device: the user, or the AI, set it here.
  here,

  /// From edits that recovery had kept, over another title in the page's file.
  /// Whose that one was is not known: the edits can be from before a restart.
  keptEdits,
}

/// A title that gave way to another one ([Notebook.titleNotices]).
class TitleNotice {
  const TitleNotice({required this.pageId, required this.theirs, required this.ours, this.more, this.cause = TitleCause.elsewhere});

  final String pageId;

  /// The title the page has now, and the one that gave way (typed by the user, or
  /// with [TitleCause.keptEdits] the one the page had), both whole.
  final String theirs;
  final String ours;
  final TitleCause cause;

  /// What else gave way, as a sentence.
  final String? more;

  /// Both titles cut to a line or two.
  String get message {
    final now = shortTitle(theirs, 40), was = shortTitle(ours, 80);
    return [
      switch (cause) {
        TitleCause.elsewhere => 'The title of "$now" was changed elsewhere. Yours was "$was".',
        TitleCause.here => 'The page has the title "$now" now. You had also typed "$was".',
        TitleCause.keptEdits => 'The title is "$now" now. Before kept edits were saved, it was "$was".',
      },
      ?more,
    ].join(' ');
  }

  /// The button that gives the page [ours].
  String get action => cause == TitleCause.keptEdits ? 'Change back' : 'Use mine';
}

/// [title], or what an empty one is shown as.
String titleOrUntitled(String title) => title.trim().isEmpty ? 'Untitled' : title.trim();

/// A title for a notice: one line, at most [max] characters of it, and no marks
/// that turn the text around it.
String shortTitle(String title, int max) {
  final one = title.replaceAll(RegExp(r'[\u200e\u200f\u061c]'), '').replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029\u202a-\u202e\u2066-\u2069]+'), ' ');
  final runes = titleOrUntitled(one).runes;
  return runes.length <= max ? String.fromCharCodes(runes) : '${String.fromCharCodes(runes.take(max))}…';
}
