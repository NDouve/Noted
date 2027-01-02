// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'notebook.dart';

// A correction (run 2026-12-27-03, task 3): a steward replaces a note box whose
// text isn't its own last write, where the user allowed it. The old document is
// kept first ([StewardHistory]), then the page file is replaced only if it is
// still exactly the file that text was read from. Nothing of it is ever kept in
// recovery: it is in the file or it didn't happen.

/// The answer when the old text couldn't be kept.
const String stewardCorrectionNotKeptText = "Noted couldn't keep the old text, so nothing was replaced.";

// The kept texts of one notebook, and the timer that deletes old ones.
class _StewardHistoryWatch {
  _StewardHistoryWatch(this.history);

  final StewardHistory history;
  Timer? _daily;

  // What is too old is deleted now and once a day, whatever pages are read.
  void start() {
    if (_daily != null) return;
    _daily = Timer.periodic(const Duration(days: 1), (_) => unawaited(_quiet(history.expire())));
    unawaited(_quiet(history.expire()));
  }

  void stop() => _daily?.cancel();

  // Every page read, written, installed or merged on the screen comes by here:
  // what was kept of a box that is encrypted or sealed now is deleted at once.
  void saw(NotedPage p) {
    for (final n in p.nodes) {
      if (n is BoxRecord && (n.isSealed || isEncryptedBox(n))) {
        unawaited(_quiet(history.forget(p.id, n.id)));
      }
    }
  }

  static Future<void> _quiet(Future<void> job) async {
    try {
      await job;
    } on Object catch (e) {
      debugPrint('Deleting kept texts failed: ${e.runtimeType}');
    }
  }
}

/// One thing the user can switch about a steward replacing text in a box.
typedef ReplaceChoice = ({String key, String steward, bool allow, bool on, Future<void> Function() run});

extension NotebookCorrect on Notebook {
  // The right -------------------------------------------------------------------

  // The note box [boxId] of the open page as the setting needs it, or why not.
  ({CanvasController c, StewardRef ref, String binderId})? _replaceOthersBox(String boxId, String code) {
    final c = _current;
    final box = c?.page.node(boxId);
    if (c == null || c.readOnly || box is! BoxRecord || box.isSealed || blocksAiWrite(box)) return null;
    if (box.typeId != 'noted.note' || !isStewardWritable(box.typeId, box.dataVersion)) return null;
    if (modules.codecs.resolve(box) is! LiveBox) return null;
    final settings = c.boxSettingsOf(boxId);
    if (settings != null && !isKnownBoxSettings(settings)) return null;
    if (!stewardLevelOf(boxId, code).covers(StewardLevel.write)) return null;
    final who = _stewardRefForCode(code);
    return (c: c, ref: who.ref, binderId: who.binderId);
  }

  /// Whether the steward of the Organize code [code] may replace text others
  /// wrote in box [boxId] on the open page; null where it isn't offered (only a
  /// writable note box in which that steward has Write or Organize).
  /// True only once it is confirmed on this machine.
  bool? stewardReplacesOthers(String boxId, String code) {
    final at = _replaceOthersBox(boxId, code);
    if (at == null) return null;
    return (BoxSettings.read(at.c.boxSettingsOf(boxId))?.replacesOthers(at.ref) ?? false) &&
        _replaceConfirmedFor(at.ref, at.binderId, at.c.page.id, boxId);
  }

  /// What the user can switch about stewards replacing text in box [boxId] on
  /// the open page: see StewardActions.replaceChoices.
  List<ReplaceChoice> stewardReplaceChoices(String boxId) {
    final c = _current;
    final box = c?.page.node(boxId);
    if (c == null || c.readOnly || box is! BoxRecord || box.isSealed) return const [];
    final settings = c.boxSettingsOf(boxId);
    if (settings != null && !isKnownBoxSettings(settings)) return const [];
    final stored = {...?BoxSettings.read(settings)?.replacesOthersKeys};
    // Every steward approved here, then the rights of any other.
    final rows = <({String key, String name, StewardRef ref, String? code})>[];
    final seen = <String>{};
    for (final MapEntry(key: code, value: label) in stewardCodesApprovedHere(all: true).entries) {
      final ref = _stewardRefForCode(code).ref;
      final key = ref.id.isEmpty ? code : ref.id;
      if (!seen.add(key)) continue;
      final name = label.trim().isEmpty || label == code ? 'an unnamed steward' : label.trim();
      rows.add((key: key, name: name, ref: ref, code: code));
    }
    for (final key in stored.difference({for (final r in rows) ...r.ref.keys})) {
      rows.add((key: key, name: 'a steward not approved here', ref: StewardRef(id: key), code: null));
    }
    final names = [for (final r in rows) r.name];
    Future<void> here(Future<void> Function() change) async {
      if (!identical(_current, c)) throw const NotebookException('Open the page with that box first.');
      await change();
    }

    final out = <ReplaceChoice>[];
    for (final r in rows) {
      final code = r.code;
      final now = code == null ? null : stewardReplacesOthers(boxId, code);
      final on = now ?? false;
      // Two of one name are told apart by the id.
      final name = names.where((n) => n == r.name).length > 1 ? '${r.name} (${r.key})' : r.name;
      if (code != null && now == false) {
        out.add((key: r.key, steward: name, allow: true, on: on, run: () => here(() => setStewardReplacesOthers(boxId, code, true))));
      }
      if (r.ref.keys.any(stored.contains)) {
        out.add((key: r.key, steward: name, allow: false, on: on, run: () => here(() => _stopReplacing(boxId, r.ref))));
      }
    }
    return out;
  }

  // Takes the right from the steward [ref] in box [boxId] on the open page,
  // whatever its level is and whether or not it is approved here.
  Future<void> _stopReplacing(String boxId, StewardRef ref) async {
    if (_boxIssuing(boxId)) throw const NotebookException(aiBoxIssuingText);
    final c = _current!;
    final pageId = c.page.id;
    final loc = _loc[pageId];
    final binderId = (loc == null ? null : _binders[loc]?.binder)?.id ?? '';
    await _commitStewardSettings(
      c,
      boxId,
      (s) => boxSettingsWithReplaceOthers(s, ref, on: false),
      withdrawal: true,
      inForce: () => aiAccess?.store.confirmStewardReplaceFor(binder: binderId, steward: ref.id, page: pageId, box: boxId, on: false),
    );
  }

  /// *Allow replacing text I wrote* for the steward of [code] in box [boxId] on
  /// the open page: a box setting, outside undo, confirmed here at the same time.
  Future<void> setStewardReplacesOthers(String boxId, String code, bool on) async {
    if (_boxIssuing(boxId)) throw const NotebookException(aiBoxIssuingText);
    final at = _replaceOthersBox(boxId, code);
    if (at == null) throw const NotebookException('Open the page with that box first.');
    final pageId = at.c.page.id;
    await _commitStewardSettings(
      at.c,
      boxId,
      (s) => boxSettingsWithReplaceOthers(s, at.ref, on: on),
      withdrawal: !on,
      inForce: () => aiAccess?.store.confirmStewardReplaceFor(binder: at.binderId, steward: at.ref.id, page: pageId, box: boxId, on: on),
    );
  }

  bool _replaceConfirmed(StewardHit hit, String pageId, String boxId) => _replaceConfirmedFor(_stewardRef(hit), hit.binderId, pageId, boxId);

  bool _replaceConfirmedFor(StewardRef ref, String binderId, String pageId, String boxId) {
    try {
      return aiAccess?.store.read().confirmedStewardReplace(ref, binderId: binderId, page: pageId, box: boxId) ?? false;
    } on Object {
      return false;
    }
  }

  // An edit_box that doesn't say what to put there, or that carries a label
  // beside a revision: refused before anything is asked or written, as the
  // server refuses it.
  AiLinkResponse? _malformedReplace(Map<String, Object?> args) {
    final why = args['label'] != null && args[stewardExpectRevisionKey] != null
        ? stewardLabelWithRevisionText
        : args['mode'] == 'replace' && args['content'] is! String
        ? stewardReplaceNeedsContentText
        : null;
    return why == null ? null : AiLinkResponse.error(AiLinkCode.badRequest, why);
  }

  // Asks the user here before the first correction of a box whose right was
  // switched on on another computer ([confirm]); null: go on. Asked only for a
  // call that would otherwise be made: the revision is there and is the saved
  // file's, and an open page shows the same box.
  Future<AiLinkResponse?> _confirmReplaceRight(
    Map<String, Object?> args,
    StewardHit hit,
    Future<AiConfirmAnswer> Function(String boxName, StewardLevel level, {String? replaceIn}) confirm,
  ) async {
    final pageId = args['page_id'], boxId = args['box_id'];
    if (args['mode'] != 'replace' || pageId is! String || boxId is! String) return null;
    final loc = _loc[pageId];
    if (loc == null) return null;
    final NotedPage page;
    try {
      final open = _current?.page.id == pageId ? _current!.page : null;
      final known = open == null ? null : _known[Notebook._key(_storeOf(loc).pathFor(pageId))];
      if (open != null && known == null) return null;
      page = known == null ? await _stewardPageRead(() => _loadPage(_storeOf(loc), pageId)) : readPage(known);
      if (open != null && open.node(boxId)?.toRaw() != page.node(boxId)?.toRaw()) return null;
    } on Object {
      return null;
    }
    final v = _correctionVerdict(page, boxId, hit);
    if (v == null || v.refusal != stewardReplaceUnconfirmed) return null;
    if (args[stewardExpectRevisionKey] != _contentRevision(page, boxId)) return null;
    final first = v.live.box.snapshotText.split(RegExp(r'\r?\n')).where((l) => l.trim().isNotEmpty).firstOrNull ?? '';
    final answer = await confirm(first.length > 60 ? '${first.substring(0, 60)}…' : first, StewardLevel.write, replaceIn: boxId);
    if (answer == AiConfirmAnswer.missed) return AiLinkResponse.error(AiLinkCode.timeout);
    if (answer == AiConfirmAnswer.unshown) return AiLinkResponse.error(AiLinkCode.busy);
    if (answer != AiConfirmAnswer.allowed) return AiLinkResponse.error(AiLinkCode.notApproved);
    try {
      aiAccess?.store.confirmStewardReplaceFor(binder: hit.binderId, steward: hit.boundId, page: pageId, box: boxId, on: true);
    } on Object {
      return AiLinkResponse.error(AiLinkCode.busy);
    }
    return null;
  }

  // The correction -------------------------------------------------------------

  // What the rules say of replacing note box [boxId] on [page], and whether that
  // is a correction; null when the box can't be written.
  ({({BoxRecord box, BoxCodec<Object?> codec, Object? data}) live, String? refusal, bool correction})? _correctionVerdict(NotedPage page, String boxId, StewardHit hit) {
    final live = _stewardLive(page, boxId, 'noted.note');
    if (live == null || !isStewardWritable(live.box.typeId, live.box.dataVersion) || !live.codec.hasBoxSettings) return null;
    final json = live.codec.encode(live.data);
    if (json is! Map<String, Object?>) return null;
    final v = stewardReplaceVerdict(
      json,
      hit.code.id,
      confirmedHere: _confirmedLevel(hit, page.id, boxId),
      replaceConfirmed: _replaceConfirmed(hit, page.id, boxId),
      steward: _stewardRef(hit),
    );
    return (live: live, refusal: v.refusal, correction: v.correction);
  }

  // Whether closed page [pageId] of [loc] has an edit waiting in recovery, which
  // may switch the right off or change the text; also while that isn't known yet.
  @visibleForTesting
  bool editWaits(String loc, String pageId) {
    final rec = _recovery;
    if (rec == null) return false;
    if (!rec.indexed) return true;
    final folder = _normalizePath(_storeOf(loc).directory.path);
    return _entriesIn(rec, folder, pageId).any((e) => _waitingEntry(rec, e));
  }

  // edit_box `replace` inside its job on the save chain, when it is a correction
  // or names a revision for the steward's own text; null: it is neither, and
  // today's path makes or refuses the write.
  Future<AiLinkResponse?> _stewardCorrect(Map<String, Object?> args, StewardHit hit, AiLinkCode? Function() authorize) async {
    final pageId = args['page_id']! as String;
    final boxId = args['box_id'] is String ? args['box_id']! as String : '';
    final content = args['content'] is String ? args['content']! as String : '';
    final want = args[stewardExpectRevisionKey];
    final queuedOn = _chain.generation;
    final loc = _loc[pageId];
    if (loc == null) return null;
    final c = _current?.page.id == pageId ? _current : null;
    final session = _session;
    bool ours(NotedPage p) {
      final v = _correctionVerdict(p, boxId, hit);
      return v != null && (v.correction || (want != null && v.refusal == null));
    }

    if (c != null) {
      // Read-only and unsaved pages are refused as today.
      if (c.readOnly || (_trouble.isTrouble && _trouble.pageId == pageId)) return null;
      if (!ours(c.page)) return null;
    }

    // Why the page is no longer the one this began on; null: it is.
    AiLinkResponse? away() {
      final busy = AiLinkResponse.error(AiLinkCode.busy, Notebook._stewardBusyText);
      if (_disposed || _chain.generation != queuedOn || _loc[pageId] != loc || _isBusy(pageId) || _deleteHolds(pageId)) return busy;
      if (c == null) return _current?.page.id == pageId || _openingId == pageId || _waitingAbsentId == pageId || editWaits(loc, pageId) ? busy : null;
      if (!identical(_current, c) || session == null || !identical(_session, session)) return busy;
      if (c.readOnly) return AiLinkResponse.error(AiLinkCode.locked);
      return _trouble.isTrouble && _trouble.pageId == pageId ? _aiTroubled() : null;
    }

    // Everything that decides the write, in one synchronous step, on the page
    // [saved] as its file holds it and on the screen (0229): the revision
    // before the right and its confirmation here.
    AiLinkResponse? judge(NotedPage saved) {
      if (away() case final a?) return a;
      final denied = authorize();
      if (denied != null) return AiLinkResponse.error(denied);
      if (!stewardReaches(effectiveAiAccess([saved.meta, ..._metaChain(pageId).skip(1)], binder: _aiBinderOf(pageId)).value)) {
        return AiLinkResponse.error(AiLinkCode.noBox, 'No such page, or this steward does not reach it.');
      }
      if (c != null) {
        if (c.editingId == boxId) return AiLinkResponse.error(AiLinkCode.busy);
        // The whole record: a difference is a change the file doesn't have yet.
        if (c.page.node(boxId)?.toRaw() != saved.node(boxId)?.toRaw()) return AiLinkResponse.error(AiLinkCode.stale, aiStaleText(null));
      }
      final v = _correctionVerdict(saved, boxId, hit);
      if (v == null) return AiLinkResponse.error(AiLinkCode.busy);
      // The level, as for any write. Busy, not a denial: a No ended the call
      // before this, so here the question could not be asked yet, or its answer
      // is gone; the next try asks (0260).
      if (v.refusal == stewardAutoCommitUnconfirmed) return AiLinkResponse.error(AiLinkCode.busy);
      if (!v.correction && v.refusal != null) return AiLinkResponse.error(AiLinkCode.notPermitted, v.refusal);
      if (want == null) return AiLinkResponse.error(AiLinkCode.badRequest, stewardCorrectionNeedsRevisionText);
      final now = _contentRevision(saved, boxId);
      if (want != now) return AiLinkResponse.error(AiLinkCode.stale, aiStaleText(now));
      if (v.refusal == stewardReplaceUnconfirmed) return AiLinkResponse.error(AiLinkCode.busy);
      return v.refusal == null ? null : AiLinkResponse.error(AiLinkCode.notPermitted, v.refusal);
    }

    AiLinkResponse failed(String why) => AiLinkResponse.error(AiLinkCode.saveFailed, '$why, so nothing was replaced.');

    // One reading of the file: judged, kept, and replaced only while it stands.
    final String path, text;
    final NotedPage saved;
    try {
      final st = _storeOf(loc);
      path = st.pathFor(pageId);
      if (!await _folderAnswers(File(path).parent.path)) return AiLinkResponse.error(AiLinkCode.busy, Notebook._stewardBusyText);
      if (c != null) {
        if (await _checkFile(path)) return AiLinkResponse.error(AiLinkCode.locked);
        if (away() case final a?) return a;
        if (!_absorbKnown(Notebook._key(path), c)) return failed('The page file changed and could not be merged');
        final known = _known[Notebook._key(path)];
        if (known == null) return failed("The page's file isn't there");
        text = known;
      } else {
        text = await _stewardPageRead(() => st.readText(pageId));
        _noteDiskText(path, text);
      }
      saved = readPage(text);
    } on Object catch (e) {
      // A closed page that can't be read is answered as without the setting.
      if (c == null) return null;
      if (e is NotebookException) return AiLinkResponse.error(AiLinkCode.locked, e.message);
      if (e is PageFormatException) return failed("This page's file can't be read");
      if (e is FileSystemException) return AiLinkResponse.error(AiLinkCode.busy);
      rethrow;
    }
    if (c == null && (saved.id != pageId || !ours(saved))) return null;
    if (saved.id != pageId) return failed("This page's file holds a different page");
    if (judge(saved) case final no?) return no;

    // The page as it will be. A correction is not marked as the steward's own
    // text: its next replace needs the right and the revision again.
    final (:live, refusal: _, :correction) = _correctionVerdict(saved, boxId, hit)!;
    final settings = live.codec.boxSettings(live.data);
    final written = live.codec.stewardWrite(
      live.data,
      StewardWrite(content: content, mode: StewardWriteMode.replace, code: stewardWriteCode(settings, _stewardRef(hit), hit.code.id)),
    );
    final data = written == null || !correction ? written : live.codec.withBoxSettings(written, settingsWithoutStewardText(live.codec.boxSettings(written)));
    final old = live.box.data?.decode();
    final document = old is Map<String, Object?> ? old['document'] : null;
    if (data == null || document is! Map<String, Object?>) return AiLinkResponse.error(AiLinkCode.notWritable);
    final next = commitBox(live.box, live.codec, data, device: deviceName, at: deviceName == null ? null : DateTime.now().millisecondsSinceEpoch);
    final candidate = saved.replaceNode(next);
    final out = pageFileText(candidate, text);
    final after = _contentRevision(candidate, boxId)!;

    final history = _stewardHistory?.history;
    final kept = !correction
        ? null
        : await history?.keep(
            binderId: hit.binderId,
            pageId: pageId,
            boxId: boxId,
            beforeRevision: want! as String,
            afterRevision: after,
            document: document,
            // Empty would mean the user's own restore.
            by: hit.code.label.trim().isEmpty ? 'an unnamed steward' : hit.code.label,
          );
    if (correction && kept == null) return AiLinkResponse.error(AiLinkCode.saveFailed, stewardCorrectionNotKeptText);
    // Nothing was replaced, for certain: the record says something that never happened.
    Future<AiLinkResponse> unused(AiLinkResponse why) async {
      if (kept != null) await history!.forget(pageId, boxId, id: kept);
      return why;
    }

    await syncHook?.call('correction-kept', path);
    AiLinkResponse? no;
    var saidYes = false; // the last check allowed the publish at least once
    _stewardPublishing = pageId;
    try {
      final w = await _writeIfUnchangedFull(
        loc,
        candidate,
        text,
        onlyAtPath: path,
        holdFor: pageId,
        authorize: () {
          no = judge(saved);
          return switch (no) {
            null => null,
            AiLinkError(:final code) => code,
            _ => AiLinkCode.busy,
          };
        },
        onLastCheck: (ok) => saidYes |= ok,
      );
      if (w.unconfirmed || (!w.landed && w.mayBeInstalled)) return AiLinkResponse.error(AiLinkCode.saveFailed, aiPublicationUnsureText);
      if (w.denied != null) return await unused(no ?? AiLinkResponse.error(w.denied!));
      // The file changed, moved or is being deleted.
      if (!w.landed) return await unused(AiLinkResponse.error(AiLinkCode.busy, Notebook._stewardBusyText));
    } on Object catch (e) {
      debugPrint('Writing a correction to page $pageId failed: ${e.runtimeType}');
      if (!saidYes || e is PublishNotInstalled) {
        if (e is _BinderUnreadableNow) return unused(AiLinkResponse.error(AiLinkCode.busy, binderUnreadableNowMessage));
        if (e is NotebookException && e is! FolderUnavailableException) return unused(AiLinkResponse.error(AiLinkCode.locked));
        return unused(failed(e is FolderUnavailableException ? "The page's folder is not available" : "The page couldn't be saved"));
      }
      // It may have landed: only the new text in the file says so. The old may be back.
      String? back;
      try {
        back = Notebook._bytesText(await _read(path));
      } on Object catch (e) {
        debugPrint('Reading page $pageId back failed: ${e.runtimeType}');
      }
      if (back != out) return AiLinkResponse.error(AiLinkCode.saveFailed, aiReplaceUnsureText);
      final key = Notebook._key(path);
      _noteAiBoxes(candidate);
      _known[key] = out;
      _pathId[key] = pageId;
      _recordStamp(key, null);
      _emitPublished(path, null, () => out);
      onPageContent?.call(loc, candidate);
    } finally {
      _stewardPublishing = null;
    }

    // It is in the file. The screen follows with nothing awaited between.
    final rec = _recovery;
    final carried = rec == null || c == null
        ? const <String>[]
        : [
            for (final e in rec.indexEntries)
              if (e.pageId == pageId && _superseded.containsKey(e.key) && !_ofOtherPage(e, loc)) e.key,
          ];
    for (final g in carried) {
      _superseded[g] = out; // the published text moved on by this write alone
    }
    if (c != null) {
      _showReplaced(c, session!, saved, candidate, next, out);
    } else if (_metas[pageId] != candidate.meta) {
      _metas[pageId] = candidate.meta;
      _rebuildTree();
    }
    _touch(loc);
    for (final g in carried) {
      await _persistLanded(rec!, g);
    }
    return AiLinkStewardDone({'page': pageId, 'box': boxId, 'revision': after, if (correction) 'replaced_others': true, if (rolloverDue(next)) 'rollover_due': true});
  }

  // Previous versions ----------------------------------------------------------

  /// Whether *Previous versions* is offered for box [boxId] on the open page: a
  /// note, or an encrypted box, where it says why there is nothing to restore.
  bool hasPreviousVersions(String boxId) {
    final box = _current?.page.node(boxId);
    return _stewardHistory != null && box is BoxRecord && (box.typeId == 'noted.note' || isEncryptedBox(box));
  }

  /// Why no earlier text can be restored into box [boxId] on the open page now,
  /// fit to show; null: it can.
  String? restoreRefusal(String boxId) {
    final c = _current;
    final box = c?.page.node(boxId);
    if (c == null || box is! BoxRecord) return 'The box is no longer on this page.';
    if (isEncryptedBox(box)) return 'This box is encrypted. Noted keeps no earlier text of it.';
    if (sealRefusal(box) case final why?) return why;
    if (c.readOnly) return 'This page is read-only.';
    if (blocksAiWrite(box)) return 'This box has a sync conflict. Settle it first.';
    if (c.editingId == boxId) return 'Finish editing the box first.';
    final live = modules.codecs.resolve(box);
    if (box.typeId != 'noted.note' || live is! LiveBox || disallowedBoxTypesFor(c.page.id).contains(box.typeId)) return "This box can't be changed here.";
    return null;
  }

  /// The earlier texts kept of box [boxId] on the open page, the latest first;
  /// none of an encrypted or sealed box.
  Future<List<StewardHistoryEntry>> previousVersions(String boxId) async {
    final page = _current?.page;
    final box = page?.node(boxId);
    if (page == null || box is! BoxRecord || box.isSealed || isEncryptedBox(box)) return const [];
    return await _stewardHistory?.history.listFor(page.id, boxId) ?? const [];
  }

  /// The document of the earlier text [id] of box [boxId] on the open page; null
  /// when it is gone or belongs to another box.
  Future<Map<String, Object?>?> previousVersion(String boxId, String id) async {
    final history = _stewardHistory?.history;
    if (history == null || !(await previousVersions(boxId)).any((e) => e.id == id)) return null;
    return history.read(id);
  }

  /// Puts the earlier text [id] into box [boxId] on the open page: the user's own
  /// change, one undo step, saved as any edit. The box's settings stay. The text
  /// it replaces is kept first, always as a record of its own.
  Future<void> restorePreviousVersion(String boxId, String id) async {
    final c = _current;
    final history = _stewardHistory?.history;
    if (restoreRefusal(boxId) case final why?) throw NotebookException(why);
    final pageId = c!.page.id;
    final document = await previousVersion(boxId, id);
    if (history == null || document == null) throw const NotebookException("That version can't be read any more.");
    if (!identical(_current, c)) throw const NotebookException('The box is no longer on this page.');
    if (restoreRefusal(boxId) case final why?) throw NotebookException(why);
    final box = c.page.node(boxId)! as BoxRecord;
    final live = modules.codecs.resolve(box) as LiveBox;
    final Object? data;
    final Object? before;
    final String now, after;
    try {
      final json = live.codec.encode(live.data)! as Map<String, Object?>;
      before = json['document'];
      data = live.codec.decode({...json, 'document': document}, live.codec.dataVersion);
      now = boxContentRevision(json);
      after = boxContentRevision(live.codec.encode(data));
    } on Object {
      throw const NotebookException("That version can't be read any more.");
    }
    if (now == after) return;
    final kept = before is! Map<String, Object?>
        ? null
        : await history.keep(
            binderId: _binderOf(pageId)?.id ?? '',
            pageId: pageId,
            boxId: boxId,
            beforeRevision: now,
            afterRevision: after,
            document: before,
          );
    if (kept == null) throw const NotebookException("Noted couldn't keep the text that is there now, so nothing was restored.");
    final same = identical(_current, c) && c.page.node(boxId)?.toRaw() == box.toRaw();
    final why = same ? restoreRefusal(boxId) : 'The box changed meanwhile. Nothing was restored.';
    if (why != null || c.replaceBoxData({boxId: data}) == 0) {
      await history.forget(pageId, boxId, id: kept);
      throw NotebookException(why ?? "This box can't be changed here.");
    }
    await _flushSaves();
  }
}
