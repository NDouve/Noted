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

/// The settings of a box that are taken back when the page can't be saved
/// (host-only, not the Box API; see [CanvasController.commitBoxSettings]).
extension HostBoxTakeBack on CanvasController {
  /// The settings of box [id], which was deleted here, become [change] of what
  /// they are when an undo brings it back. Not an undo step, and the page stays
  /// as it is. A box of a type the page disallows isn't decoded, and stays as it
  /// is ([changeBoxRecord]).
  void changeRemovedBoxSettings(String id, Object? Function(Object? settings) change) {
    _history.changeRemoved(id, (box) {
      if (box.isSealed || _disallowed.contains(box.typeId)) return null;
      final live = modules.codecs.resolve(box);
      if (live is! LiveBox) return null;
      final data = live.codec.withBoxSettings(live.data, change(live.codec.boxSettings(live.data)));
      return data == null ? null : commitBox(box, live.codec, data, device: deviceName, at: _stampTime);
    });
  }

  /// Box [id] on the page, or what an undo brings back of it when it was deleted
  /// here, becomes the record [change] makes of it (null: as it is). Nothing is
  /// decoded, and it is no undo step. False when the page can't be changed.
  bool changeBoxRecord(String id, BoxRecord? Function(BoxRecord box) change) {
    final box = _page.node(id);
    if (box is! BoxRecord) {
      _history.changeRemoved(id, change);
      return true;
    }
    final next = change(box);
    if (_readOnly || _disposed) return false;
    if (next == null) return true;
    final page = _page.replaceNode(next);
    _history.changedElsewhere(_page, page);
    _noteReplaced(_page, page);
    _set(page);
    return true;
  }

  /// Whether an undo brings back box [id] of a type the page disallows.
  bool hasDisallowedVersions(String id) {
    var any = false;
    _history.changeRemoved(id, (box) {
      any |= _disallowed.contains(box.typeId);
      return null;
    });
    return any;
  }
}

/// The drafts of open editors, when a page from elsewhere replaces theirs.
extension _EditorDrafts on CanvasController {
  // What to run before [page] is taken in, in the order of registration: the
  // drafts in the boxes it deletes or disallows, and those that collide with
  // the version it brings of their box.
  // Those in the boxes [shutting] ([_shutBy]) too, unless the editor is asked:
  // its answer holds.
  List<VoidCallback> _draftsBefore(NotedPage page, {Set<String> shutting = const {}}) {
    if (_readOnly || !hasOpenEditorCommits) return const [];
    final gone = _goneBy(page);
    return [
      for (final MapEntry(key: commit, value: id) in _editorCommits.entries.toList())
        if (gone.contains(id ?? _focusViewId))
          _whenGone(commit)
        else
          ?_whenReplaced(commit, page) ?? (shutting.contains(id ?? _focusViewId) && !_beforeExternal.containsKey(commit) ? commit : null),
    ];
  }

  // The boxes with a draft that [page] deletes or disallows.
  Set<String> _goneBy(NotedPage page) {
    final disallowed = fileDisallowedBoxTypes([page.meta]).difference(fileDisallowedBoxTypes([_page.meta]));
    return {
      for (final id in _draftBoxes)
        if (_page.node(id) != null && page.node(id) == null) id,
      ..._draftBoxesOf(disallowed),
    };
  }

  // The others with a draft whose editor can write nothing once [page] is taken
  // in: [page] has the box sealed, of another type or at a newer data version than
  // its codec reads. Marked encrypted too, when the editor answers that by
  // committing ([BeforeExternal]); any other keeps its text and places it itself.
  Set<String> _shutBy(NotedPage page) {
    final gone = _goneBy(page);
    return {
      for (final id in _draftBoxes)
        if (!gone.contains(id))
          if ((_page.node(id), page.node(id)) case (final BoxRecord box, final BoxRecord next))
            if (!box.isSealed && _isShutBy(box, next)) id,
    };
  }

  bool _isShutBy(BoxRecord box, BoxRecord next) {
    final codec = modules.codecs.codecFor(box.typeId);
    if (codec == null) return false;
    return next.isSealed ||
        staysAsMarked(next) && _editorCommits.entries.any((e) => e.value == box.id && _beforeExternal.containsKey(e.key)) ||
        next.typeId != box.typeId ||
        next.dataVersion > codec.dataVersion;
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

  // Commits the drafts of [_draftsBefore] and those open in the boxes [page] shuts
  // to their editors ([_shutBy]). `kept` is [page] merged with the first, null when
  // there is nothing to keep; `shut` are the others that a draft changed, each
  // before and after it.
  ({NotedPage? kept, List<({BoxRecord base, BoxRecord mine})> shut}) _withDrafts(NotedPage page) {
    if (_readOnly || !hasOpenEditorCommits) return (kept: null, shut: const []);
    final gone = _goneBy(page), shutting = _shutBy(page);
    final drafts = _draftsBefore(page, shutting: shutting);
    if (drafts.isEmpty) return (kept: null, shut: const []);
    final before = _page;
    _holdChanged = true;
    _shutting = shutting;
    _outdated = {
      for (final id in shutting)
        if (page.node(id) case final BoxRecord next when !next.isSealed && !staysAsMarked(next) && next.typeId == (_page.node(id)! as BoxRecord).typeId) id,
    };
    try {
      _runCommits(drafts);
    } finally {
      _holdChanged = false;
      _shutting = const {};
      _outdated = const {};
    }
    final shut = <({BoxRecord base, BoxRecord mine})>[];
    var mine = _page;
    for (final id in shutting) {
      final was = before.node(id)! as BoxRecord, now = mine.node(id);
      if (now is! BoxRecord) continue;
      if (now.data != was.data) shut.add((base: was, mine: now));
      mine = mine.replaceNode(was);
    }
    return (kept: _keepingDrafts(gone, before, mine, page), shut: shut);
  }

  // [page] merged with what the drafts of [mine] changed in [before], the boxes
  // [gone] deleted by [page] among it; null when that is nothing.
  NotedPage? _keepingDrafts(Set<String> gone, NotedPage before, NotedPage mine, NotedPage page) {
    if (mine.nodes.length == before.nodes.length && before.nodes.every((n) => identical(mine.node(n.id), n))) return null;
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
    final merged = mergePage(before, mine, page, codecs, theirsTime: _clock()).page;
    return _withRecordsOf(gone, before, mine, page, merged);
  }

  // [merged], with the boxes [ids] that [mine] edited and [theirs] deleted as
  // they are in [mine] when the merge would drop a recorded version this build
  // can't read (invariant 2): the deletion is added after their records, which
  // stay as written. Records that aren't a list can't take it: the box as it was
  // in [before] is recorded whole, its field in it as written, and the deletion
  // after it. Only where that page couldn't be read back (data nested to the
  // reader's limit) does the edit stay without the deletion.
  NotedPage _withRecordsOf(Set<String> ids, NotedPage before, NotedPage mine, NotedPage theirs, NotedPage merged) {
    if (mergeLosesRecord(base: before, mine: mine, theirs: theirs, merged: merged) == null) return merged;
    for (final id in ids) {
      final box = mine.node(id), flagged = merged.node(id);
      if (box is! BoxRecord || flagged is! BoxRecord || !box.hasRecordedConflicts) continue;
      final deletions = [for (final k in flagged.conflicts) if (k.deleted) k];
      final records = box.rawConflicts;
      if (records == null) {
        // Not deleted, only of a type the page disallows now.
        if (deletions.isEmpty) {
          merged = merged.replaceNode(box);
          continue;
        }
        final was = before.node(id);
        final whole = was is BoxRecord && was.noted['conflicts']?.text == box.noted['conflicts']?.text ? was : box;
        final stored = BoxConflict.other(node: whole.toRaw(), at: deletions.first.at, device: whole.device);
        final next = merged.replaceNode(box.withConflicts([stored, ...deletions]));
        merged = pageReadProblem(next) == null ? next : merged.replaceNode(box);
        continue;
      }
      merged = merged.replaceNode(
        box.conflicts.any((k) => k.deleted && k.node == null) ? box : box.withRawConflicts([...records, for (final k in deletions) k.raw]),
      );
    }
    return merged;
  }
}
