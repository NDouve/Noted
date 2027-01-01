// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'canvas_controller.dart';

/// Asked before the page takes in another version of the box an open editor is
/// in ([CanvasController.addEditorCommit]): what to run first, or null.
///
/// `current` is the box as the page has it, and `incoming` the version that
/// would replace it. The editor compares them with what it holds: it answers
/// null when `incoming` leaves that alone, and stays open. When `incoming`
/// collides with it, it answers an action that puts what it holds in the page,
/// in the form the box is saved in; the page that makes is merged with the
/// incoming one, so both versions are kept (0020). `incoming` can be of another
/// type, sealed, or of a newer version than the editor reads.
///
/// `incoming` is null when the editor has to close: the box goes away or won't
/// be read any more, or the host closes it, since the page is left or turns
/// read-only, or the box's type is disallowed. Nobody can correct what it holds
/// after that, so the action also keeps what the ordinary commit would refuse
/// (0322). Null as the answer has the ordinary commit run. Leaving the editor
/// and Undo don't ask: they run the ordinary commit.
///
/// Asking changes nothing: the page may be asked about more than once, and not
/// be taken in after all. Only the action writes, and it isn't run on a page
/// that is read-only.
typedef BeforeExternal = VoidCallback? Function(BoxRecord current, BoxRecord? incoming);

/// The drafts an outside page would have committed, for the notebook that
/// merges it first (host-only, not the Box API).
extension HostEditorDrafts on CanvasController {
  /// [CanvasController.commitOpenEditors] for the drafts in boxes of [types]
  /// only: the notebook calls it before it merges a page that disallows them.
  /// Any other draft stays open, as in [CanvasController.applyExternal].
  void commitOpenEditorsOf(Set<String> types) {
    _commitEditorsOf(_draftBoxesOf(types));
  }

  /// Commits the drafts [CanvasController.applyExternal] with [page] would
  /// commit first, and returns whether the page changed. The notebook calls it
  /// with a merge it made of this page, and merges again when it is true: the
  /// page it checks is then the one that is taken in.
  bool commitEditorsBefore(NotedPage page) {
    if (_disposed) return false;
    final before = _page;
    _runCommits(_draftsBefore(page));
    return !identical(_page, before);
  }
}

/// Which step Undo would take, for a button that takes back one step and no
/// other (Box API 0.34, additive).
extension LastUndoStep on CanvasController {
  /// The step [CanvasController.undo] would take, or null for none: only to be
  /// kept and compared with `identical`. It is another one after any recorded
  /// step, and after that step is undone and redone. A draft in an open editor
  /// is no step yet; [CanvasController.commitOpenEditors] makes it one, as Undo
  /// does first.
  Object? get lastUndoStep => _history.lastUndoStep;
}

/// The drafts of open editors, when a page from elsewhere replaces theirs.
extension _EditorDrafts on CanvasController {
  // What to run before [page] is taken in, in the order of registration: the
  // drafts in the boxes it deletes or disallows, and those that collide with
  // the version it brings of their box.
  List<VoidCallback> _draftsBefore(NotedPage page) {
    if (_readOnly || !hasOpenEditorCommits) return const [];
    final disallowed = fileDisallowedBoxTypes([page.meta]).difference(fileDisallowedBoxTypes([_page.meta]));
    final gone = {
      for (final id in _draftBoxes)
        if (_page.node(id) != null && page.node(id) == null) id,
      ..._draftBoxesOf(disallowed),
    };
    return [
      for (final MapEntry(key: commit, value: id) in _editorCommits.entries.toList())
        if (gone.contains(id ?? _focusViewId)) _whenGone(commit) else ?_whenReplaced(commit, page),
    ];
  }

  // What closes the editor of [commit], whose box goes or won't be read, or
  // that the host closes.
  VoidCallback _whenGone(VoidCallback commit) => _asked(commit, null) ?? commit;

  // Each is asked when its turn comes, about the page the one before it made.
  void _closeEditors(Iterable<VoidCallback> commits) => _runCommits([
    for (final commit in commits.toList()) () => _whenGone(commit)(),
  ]);

  // The editors of [boxes] only. One that didn't say which box it is in may be
  // in the one in Focus view.
  void _commitEditorsOf(Set<String> boxes) => _closeEditors([
    for (final MapEntry(key: commit, value: id) in _editorCommits.entries)
      if (boxes.contains(id ?? _focusViewId)) commit,
  ]);

  VoidCallback? _whenReplaced(VoidCallback commit, NotedPage page) {
    final id = _editorCommits[commit];
    if (id == null || !_beforeExternal.containsKey(commit)) return null;
    final now = _page.node(id), next = page.node(id);
    if (now is! BoxRecord || identical(now, next)) return null;
    if (next is! BoxRecord) return _whenGone(commit);
    final same =
        now.data == next.data &&
        now.dataVersion == next.dataVersion &&
        now.typeId == next.typeId &&
        now.isSealed == next.isSealed &&
        hasEncryptionMark(now) == hasEncryptionMark(next);
    return same ? null : _asked(commit, next);
  }

  VoidCallback? _asked(VoidCallback commit, BoxRecord? incoming) {
    final ask = _beforeExternal[commit];
    final now = _page.node(_editorCommits[commit] ?? '');
    if (ask == null || now is! BoxRecord) return null;
    try {
      return ask(now, incoming);
    } on Object catch (e) {
      // Not known to be safe, so the draft goes in the page.
      debugPrint('Asking an editor failed: ${e.runtimeType}');
      return commit;
    }
  }

  // [page] merged with the drafts of [_draftsBefore]; null when there is
  // nothing to keep.
  NotedPage? _withDrafts(NotedPage page) {
    final drafts = _draftsBefore(page);
    if (drafts.isEmpty) return null;
    final before = _page;
    _holdChanged = true;
    try {
      _runCommits(drafts);
    } finally {
      _holdChanged = false;
    }
    if (identical(_page, before)) return null;
    // A type either page disallows is never decoded (0166).
    final off = {
      ..._blocked,
      ...fileDisallowedBoxTypes([_page.meta]),
      ...fileDisallowedBoxTypes([page.meta]),
    };
    final codecs = CodecRegistry();
    for (final c in modules.codecs.codecs) {
      codecs.register(c, enabled: modules.codecs.isEnabled(c.typeId) && !off.contains(c.typeId));
    }
    return mergePage(before, _page, page, codecs, theirsTime: _clock()).page;
  }
}
