// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'notebook.dart';

// Kept text shown while its folder is away (0317): what the kept-text view
// (kept_page_view.dart) reads of the recovery store's index. Nothing here
// writes, queues a job, starts a replay or changes the notebook's state.

/// Kept pages of a folder that is away, for the kept-text view (0317). With [of], the id
/// of another binder, which had the folder before: what is kept there for that one. It
/// never goes into the one that is listed there, and is never shown as its own.
extension NotebookKeptPages on Notebook {
  // The entries that wait to land in [folder], or are kept there for [of], newest first
  // ([_waitingEntry]).
  List<RecoveryEntry> _waitingIn(String folder, {String? of}) {
    final rec = _recovery;
    if (rec == null) return const [];
    final key = Notebook._key(folder);
    return [
      for (final e in rec.indexEntries)
        if (Notebook._key(e.folder) == key && _waitingEntry(rec, e) && _otherIdOf(e) == of) e,
    ]..sort((a, b) => b.time.compareTo(a.time));
  }

  // The id of the binder [e] is kept for, when it is another's ([_ofAnother]).
  String? _otherIdOf(RecoveryEntry e) => _ofAnother(e) ? _keptBinders.idOf(e) : null;

  /// What is kept in [folder] for other binders than the one listed there.
  List<KeptForOther> keptForOthersIn(String folder) => [
    for (final id in {for (final e in _keptIn(Notebook._key(folder))) ?_otherIdOf(e)})
      if (keptPagesIn(folder, of: id).length case final pages when pages > 0) KeptForOther(binderId: id, title: keptBinderTitle(folder, id), pages: pages),
  ];

  /// What the other binder [id] is called; null when that isn't known, or wouldn't tell
  /// it from the one listed in [folder].
  String? keptBinderTitle(String folder, String id) {
    final title = _binderWithId(id)?.title ?? _keptBinders.goneTitle(id);
    return title == _sectionAt(folder)?.title ? null : title;
  }

  /// The pages with changes kept for [folder], the last changed first.
  List<KeptPage> keptPagesIn(String folder, {String? of}) {
    final byPage = <String, List<RecoveryEntry>>{};
    for (final e in _waitingIn(folder, of: of)) {
      (byPage[e.pageId] ??= []).add(e);
    }
    return [
      for (final MapEntry(key: id, value: entries) in byPage.entries)
        KeptPage(
          id: id,
          title: Notebook._titleOrUntitled(entries.first.page.meta.title),
          gens: {for (final e in entries) e.key},
        ),
    ];
  }

  /// The page [id] as the entries kept for [folder] hold it: the newest one with
  /// the others merged in memory, as a preview with no file does. Null when none
  /// waits.
  NotedPage? keptPageText(String folder, String id, {String? of}) {
    final entries = [for (final e in _waitingIn(folder, of: of)) if (e.pageId == id) e];
    if (entries.isEmpty) return null;
    try {
      return _previewMerge(id, _locOfFolder(folder) ?? folder, null, entries, null).merged;
    } on Object catch (e) {
      debugPrint('Merging the kept changes of page $id for reading failed: ${e.runtimeType}');
      return entries.first.page;
    }
  }

  /// The box types [page], kept for [folder], doesn't allow: as this device knows
  /// it, and under the page's own header (the strictest counts).
  Set<String> keptOffTypes(String folder, NotedPage page, {String? of}) {
    final binder = (of == null ? _sectionAt(folder) : _binderWithId(of))?.binder;
    return {
      if (of == null) ..._typesOffUnder(page.id, [page.meta]), // the page listed with its id
      for (final t in switchableBoxTypes)
        if (!effectiveBoxTypeAllowed(t, [page.meta], binder: binder).allowed) t,
    };
  }

  /// Where the files kept with an entry are, or null for no recovery store.
  Directory? get keptFilesFolder => _recovery?.directory;

  /// What names the place of [folder] for as long as it is listed, also when its
  /// folder is renamed.
  String keptPlaceKey(String folder) => binderKeyOf(_locOfFolder(folder) ?? folder);

  /// The folder of the place [key], last seen at [folder]; null once it is no
  /// longer in the sidebar.
  String? keptFolderNow(String key, String folder) {
    final loc = _placeOfKey(key) ?? _locOfFolder(folder);
    return loc == _standalone ? defaultFolderPath : loc;
  }

  /// Why the changes kept for [folder] wait now.
  KeptWhy keptWhy(String folder, {String? of}) {
    if (of != null) return KeptWhy.otherBinder;
    final loc = _locOfFolder(folder) ?? folder;
    if (_pullOnly(loc)) return KeptWhy.pullOnly;
    return keptFolderAway(folder) ? KeptWhy.away : KeptWhy.held;
  }

  /// Whether [folder] itself isn't there, not only its binder that can't be used.
  bool keptFolderAway(String folder) => _binders[_locOfFolder(folder) ?? folder]?.missing ?? true;

  /// Whether [folder] can be used again and lists page [id].
  bool keptPageIsBack(String folder, String id) {
    final loc = _locOfFolder(folder);
    if (loc == null || _loc[id] != loc || !_mayTouch(loc)) return false;
    if (loc == _standalone) return !_defaultGone;
    if (_folders[loc] case final f?) return f.available;
    final s = _binders[loc];
    return s != null && s.available && !s.missing && s._hold == null;
  }
}
