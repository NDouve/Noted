// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'notebook.dart';

// Tracker proposals in the app (design 2026-12-13-02, revision 2): filing
// through the steward's edit path, reading the binder file with its counting
// copies, the derived states, Approve on the open page, Reject, cleanup, and
// the check every copy deletion makes. Proposals are kept in the binder file's
// `trackerProposals`, written only through [BinderStore.update].

/// One binder's tracker proposals as last derived: the records (the binder
/// file's, merged with its counting copies') and, for each box, their views.
final class TrackerBinderState {
  TrackerBinderState({
    required this.signature,
    required this.entries,
    required this.views,
    required this.appliedAt,
    required this.pending,
  });

  /// What the derivation was made from; the same signature is not derived again.
  final int signature;

  /// The merged records, as listed in the binder file after the merge.
  final List<TrackerProposalEntry> entries;

  /// The views of each box, by `page|box`.
  final Map<String, List<TrackerProposalView>> views;

  /// The approval time of every applied id of the boxes that could be read.
  final Map<String, int> appliedAt;

  /// How many proposals wait for the user: open, or out of date.
  final int pending;
}

extension NotebookTracker on Notebook {
  static String _boxKey(String page, String box) => '$page|$box';

  // The API for the UI ---------------------------------------------------------

  /// The proposals for box [boxId] on page [pageId], each with its derived
  /// state, as last read ([refreshTrackerProposals]); empty when none or not
  /// read yet. Listen to the notebook for changes. No work is done here.
  List<TrackerProposalView> trackerProposalsFor(String pageId, String boxId) {
    final key = _boxKey(pageId, boxId);
    final loc = _loc[pageId];
    if (loc != null) return _trackerBinders[loc]?.views[key] ?? const [];
    // A page that has not arrived: whichever binder holds a record for it.
    for (final b in _trackerBinders.values) {
      final v = b.views[key];
      if (v != null) return v;
    }
    return const [];
  }

  /// The number of proposals of binder [binderPath] that wait for the user
  /// (open or out of date), for the badge; 0 when not read yet.
  int trackerPendingCount(String binderPath) => _trackerBinders[binderPath]?.pending ?? 0;

  /// The proposals of every box of binder [binderPath], with their views, as
  /// last read: for the binder's list ("Open" goes to the box).
  List<({String page, String box, TrackerProposalView view})> trackerProposalsOfBinder(String binderPath) => [
    for (final e in (_trackerBinders[binderPath]?.views ?? const <String, List<TrackerProposalView>>{}).entries)
      for (final v in e.value) (page: e.key.split('|').first, box: e.key.split('|').last, view: v),
  ];

  /// Reads binder [binderPath]'s proposals (the binder file and its counting
  /// copies, by id), lands the merge in the binder file when a copy holds a
  /// record the file lacks or differs in, derives every state from the boxes
  /// as saved, and notifies. A reading of the same files and pages derives
  /// nothing again.
  Future<void> refreshTrackerProposals(String binderPath) => _trackerRefreshNow(binderPath, force: true);

  /// Why Approve is off for box [boxId] on page [pageId], or null when it can
  /// be pressed: the box is in conflict, or the page is locked, read-only or
  /// pull-only, or not open, or the tracker is from a newer version.
  String? trackerApproveOffReason(String pageId, String boxId) {
    final c = _current;
    if (c == null || c.page.id != pageId) return 'Open the page first.';
    final loc = _loc[pageId];
    if (loc == null) return 'That page is not available.';
    if (c.readOnly) return 'This page is read-only.';
    if (_isLocked(loc)) return "This page can't be changed now.";
    if (_pullOnly(loc)) return pullOnlyMessageFor(loc);
    final node = c.page.node(boxId);
    if (node is! BoxRecord || node.typeId != flowTypeId) return 'The box is gone.';
    if (node.isConflicted) return 'This box is in conflict. Resolve it first.';
    // An editor open in the box (a cell, a title, a drag): refused, as for a
    // steward's write, so nothing typed can be lost under the commit.
    if (c.editingId == boxId) return 'Finish editing this box first.';
    if (node.isSealed || isEncryptedBox(node)) return 'This box is locked.';
    final data = _trackerFlowOf(c.page, boxId);
    if (data == null) return "This box can't be read.";
    if (data.isTracker && data.trackerIsNewer) return 'This tracker was made by a newer version of Noted.';
    return null;
  }

  /// The phases the proposal [proposalId] would mark Done in the open box:
  /// the question shows each one's exit line with an unticked "Exit line met".
  List<FlowItem> trackerPhasesToConfirm(String pageId, String boxId, String proposalId) {
    final c = _current;
    final p = _trackerRecord(pageId, boxId, proposalId);
    final data = c == null || c.page.id != pageId ? null : _trackerFlowOf(c.page, boxId);
    if (p == null || data == null) return const [];
    return trackerPhasesBecomingDone(data, p);
  }

  /// The signature of what a proposal's ops are: [approveTrackerProposalOnPage]
  /// takes the one of the record that was shown, so a record that changed under
  /// the question is not approved unseen.
  static String trackerOpsSignature(TrackerProposal p) => aiKeyHash(jsonEncode(p.ops));

  /// Approves proposal [proposalId] on the open page: its ops and its id in
  /// `tracker.applied` as one commit and one undo step, saved before this
  /// returns. [exitsMet] maps each phase the ops mark Done to the hash of the
  /// exit text the user was shown ([flowExitHash]). Throws a
  /// [NotebookException] with the reason when nothing was changed. [shown] is
  /// [trackerOpsSignature] of the record the user was shown: when the record is
  /// another now, it is refused ("The proposal changed. Look at it again.").
  Future<void> approveTrackerProposalOnPage(
    String pageId,
    String boxId,
    String proposalId, {
    Map<String, String> exitsMet = const {},
    String? shown,
  }) async {
    final off = trackerApproveOffReason(pageId, boxId);
    if (off != null) throw NotebookException(off);
    final c = _current!;
    final p = _trackerRecord(pageId, boxId, proposalId);
    if (p == null) throw const NotebookException('That proposal is not there any more.');
    if (shown != null && shown != trackerOpsSignature(p)) throw const NotebookException('The proposal changed. Look at it again.');
    final data = _trackerFlowOf(c.page, boxId)!;
    final r = approveTrackerProposal(data, p, at: now().millisecondsSinceEpoch, confirmedExits: exitsMet);
    if (r is! FlowOpsApplied) throw NotebookException((r as FlowOpError).message);
    final box = c.page.node(boxId)! as BoxRecord;
    final codec = modules.codecs.codecFor(box.typeId);
    if (codec == null) throw const NotebookException("This box can't be changed.");
    final failures = _saveFailures[pageId] ?? 0;
    final next = codec.decode(r.data.toJson(), codec.dataVersion);
    if (c.replaceBoxData({boxId: next}) == 0) throw const NotebookException("Noted couldn't change the box, so nothing was changed.");
    await flush();
    if ((_saveFailures[pageId] ?? 0) != failures) {
      throw const NotebookException("Noted couldn't save the page. The change is on screen; Undo takes it back.");
    }
    final loc = _loc[pageId];
    if (loc != null) unawaited(_trackerRefreshNow(loc));
  }

  /// Rejects proposal [proposalId] of binder [binderPath]: a change of the
  /// binder file only. Throws a [NotebookException] with the binder store's
  /// reason when it can't be written.
  Future<void> rejectTrackerProposal(String binderPath, String proposalId) async {
    final s = _stewardWritable(binderPath);
    final state = _trackerBinders[binderPath];
    final known = state?.entries.map((e) => e.record).whereType<TrackerProposal>().where((p) => p.id == proposalId).firstOrNull;
    final at = now().millisecondsSinceEpoch;
    final applied = state?.appliedAt ?? const <String, int>{};
    final res = await _trackerUpdate(s, (onDisk) {
      final entries = onDisk.trackerProposalEntries;
      if (entries == null) return onDisk;
      final out = <TrackerProposalEntry>[];
      var found = false;
      for (final e in entries) {
        final r = e.record;
        if (r != null && r.id == proposalId) {
          found = true;
          out.add(r.isRejected ? e : TrackerProposalEntry.of(r.rejectedAt(at)));
        } else {
          out.add(e);
        }
      }
      // A record only a copy holds (the merge has not landed): rejected here.
      if (!found && known != null && !known.isTombstone) out.add(TrackerProposalEntry.of(known.rejectedAt(at)));
      return onDisk.withTrackerProposals(cleanTrackerProposals(out, now: at, appliedAt: applied));
    }, filed: {proposalId});
    if (res is BinderRefused) throw NotebookException(res.reason.endsWith('.') ? res.reason : '${res.reason}.');
    await _trackerRefreshNow(binderPath);
  }

  // Reading --------------------------------------------------------------------

  FlowData? _trackerFlowOf(NotedPage page, String boxId) {
    final live = _stewardLive(page, boxId, flowTypeId);
    if (live == null || live.box.dataVersion != flowDataVersion) return null;
    try {
      final json = live.codec.encode(live.data);
      return json is Map<String, Object?> ? FlowData.fromJson(json) : null;
    } on FormatException {
      return null;
    }
  }

  TrackerProposal? _trackerRecord(String pageId, String boxId, String id) {
    final loc = _loc[pageId];
    final s = loc == null ? null : _trackerBinders[loc];
    if (s == null) return null;
    for (final e in s.entries) {
      final r = e.record;
      if (r != null && r.id == id && r.page == pageId && r.box == boxId && !r.isTombstone) return r;
    }
    return null;
  }

  // The flow box as saved (the open page's live page when it is open), whether
  // its page is expected to arrive, and null data when the box is gone.
  Future<({FlowData? data, bool waiting})> _trackerBoxRead(String binderPath, String pageId, String boxId) async {
    // A page the app knows was deleted (it is in the trash, undo may bring it
    // back) is gone, not on its way (N-3).
    if (_deleteHolds(pageId)) return (data: null, waiting: false);
    final loc = _loc[pageId];
    if (loc == null) return (data: null, waiting: true);
    if (loc != binderPath) return (data: null, waiting: false);
    final c = _current;
    final NotedPage page;
    if (c != null && c.page.id == pageId) {
      page = c.page;
    } else {
      try {
        page = await _stewardPageRead(() => _loadPage(_storeOf(loc), pageId));
      } on Object {
        return (data: null, waiting: true);
      }
    }
    return (data: _trackerFlowOf(page, boxId), waiting: false);
  }

  /// How many times the derived states were computed (a test seam: a reading
  /// of unchanged files derives nothing).
  @visibleForTesting
  static int trackerDeriveRunsForTest = 0;

  Future<void> _trackerRefreshNow(String binderPath, {bool force = false}) async {
    if (_disposed) return;
    final s = _binders[binderPath];
    if (s == null || !s.available) return;
    final store = _binderStore(Directory(binderPath));
    final read = await _stewardPageRead(() => store.read());
    if (read is! BinderFound || _disposed) return;
    final binder = read.binder;
    final fileEntries = binder.trackerProposalEntries;
    if (fileEntries == null) {
      // A member that is no array: nothing is shown; listeners hear of it once.
      if (_trackerBinders.remove(binderPath) != null) notifyListeners();
      return;
    }
    // The copies that count (N1): readable, this binder's, not a temporary or a
    // set-aside.
    final copyEntries = <List<TrackerProposalEntry>>[];
    for (final cp in s.copies) {
      if (!isStewardCopyName(cp.name)) continue;
      final b = cp.binder;
      if (b == null || b.id != binder.id) continue;
      final e = b.trackerProposalEntries;
      if (e != null) copyEntries.add(e);
    }
    final merged = mergeTrackerProposals(fileEntries, copyEntries);
    // A merge is owed when the copies add something and the cleaned result
    // differs from the file (N-5): a record the cleanup drops is not written back.
    final have = _trackerBinders[binderPath];
    // The boxes the records are for, as saved: when each applied id was applied
    // is what the cleanup goes by.
    final boxes = <String>{
      for (final e in merged.entries)
        if (e.record != null && !e.record!.isTombstone) _boxKey(e.record!.page ?? '', e.record!.box ?? ''),
    };
    final reads = <String, ({FlowData? data, bool waiting})>{};
    final appliedAt = <String, int>{};
    for (final key in boxes) {
      final parts = key.split('|');
      final box = reads[key] = await _trackerBoxRead(binderPath, parts.first, parts.last);
      if (box.data != null) {
        for (final a in box.data!.trackerApplied) {
          if (a.at != null) appliedAt[a.id] = a.at!;
        }
      }
    }
    final cleaned = cleanTrackerProposals(merged.entries, now: now().millisecondsSinceEpoch, appliedAt: appliedAt);
    final owed = merged.changed && !_sameRaws(cleaned, fileEntries);
    final pages = <String>{
      for (final e in merged.entries)
        if (e.record != null && !e.record!.isTombstone) ?e.record!.page,
    };
    final c = _current;
    final sig = Object.hashAll([
      binder.write(),
      for (final e in merged.entries) e.raw,
      for (final id in pages.toList()..sort()) ...[id, _loc[id], _known[Notebook._key(_trackerPagePath(id))], if (c?.page.id == id) identityHashCode(c!.page)],
    ]);
    var stillOwed = false;
    if (owed) {
      // Refused for these very files: not tried again until one changes (F-2),
      // unless the user reads again.
      final files = Object.hashAll([binder.write(), for (final l in copyEntries) for (final e in l) e.raw]);
      if (force || _trackerLandRefused[binderPath] != files) {
        if (!await _trackerLandMerge(s, binderPath, copyEntries, appliedAt)) {
          _trackerLandRefused[binderPath] = files;
          stillOwed = true;
        } else {
          _trackerLandRefused.remove(binderPath);
        }
      }
    }
    if (have != null && have.signature == sig && !stillOwed && !owed) return;
    if (have != null && have.signature == sig && owed && !force && _trackerLandRefused.containsKey(binderPath)) return;
    NotebookTracker.trackerDeriveRunsForTest++;
    final views = <String, List<TrackerProposalView>>{};
    var pending = 0;
    final t = now().millisecondsSinceEpoch;
    for (final key in boxes) {
      final parts = key.split('|');
      final box = reads[key]!;
      final list = trackerProposalViews(merged.entries, pageId: parts.first, boxId: parts.last, box: box.data, now: t, waiting: box.waiting);
      views[key] = list;
      for (final v in list) {
        if (v.state.status == TrackerProposalStatus.pending || v.state.status == TrackerProposalStatus.outOfDate) pending++;
      }
    }
    if (_disposed) return;
    if (have == null && merged.entries.isEmpty) return; // nothing to show, nothing to tell
    _trackerBinders[binderPath] = TrackerBinderState(signature: sig, entries: merged.entries, views: views, appliedAt: appliedAt, pending: pending);
    notifyListeners();
  }

  String _trackerPagePath(String pageId) {
    final loc = _loc[pageId];
    if (loc == null) return '';
    try {
      return _storeOf(loc).pathFor(pageId);
    } on Object {
      return '';
    }
  }

  // The merge by id lands in the binder file: records a counting copy holds that
  // the file lacks or holds at an earlier state. Nothing else changes, and
  // cleanup runs because trackerProposals is written (30-day rules).
  // Whether it landed (or there was nothing to land): false when the store
  // refused it. The ids of the copies' records are passed as held by their copy
  // (which stays), so a refused landing leaves no temp (F-2).
  Future<bool> _trackerLandMerge(BinderSection s, String binderPath, List<List<TrackerProposalEntry>> copies, Map<String, int> applied) async {
    if (_pullOnly(binderPath) || _isLocked(binderPath)) return false;
    final at = now().millisecondsSinceEpoch;
    final ids = <String>{
      for (final l in copies)
        for (final e in l)
          if (e.record != null) e.record!.id,
    };
    try {
      final res = await _trackerUpdate(s, (onDisk) {
        final entries = onDisk.trackerProposalEntries;
        if (entries == null) return onDisk;
        final m = mergeTrackerProposals(entries, copies);
        if (!m.changed) return onDisk;
        final cleaned = cleanTrackerProposals(m.entries, now: at, appliedAt: applied);
        if (_sameRaws(cleaned, entries)) return onDisk;
        return onDisk.withTrackerProposals(cleaned);
      }, filed: ids);
      return res is! BinderRefused;
    } on Object catch (e) {
      debugPrint('Merging the tracker proposals of $binderPath failed: $e');
      return false;
    }
  }

  static bool _sameRaws(List<TrackerProposalEntry> a, List<TrackerProposalEntry> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].raw != b[i].raw) return false;
    }
    return true;
  }

  /// Copies of binder [s] were listed: a counting copy that holds proposal
  /// records is merged into the binder file, and the states read again.
  void _trackerCopiesListed(BinderSection s) {
    if (_disposed || !s.available) return;
    if (!s.copies.any((c) => isStewardCopyName(c.name) && (c.binder?.hasTrackerProposals ?? false))) return;
    final path = s.path;
    _spawnOutside(
      () => unawaited(
        _track('tracker copies of $path', () async {
          try {
            await _trackerRefreshNow(path);
          } on Object catch (e) {
            debugPrint('Reading the tracker proposals of $path failed: $e');
          }
        }()),
      ),
    );
  }

  // A binder file was read and taken: when its `trackerProposals` differ from
  // what it showed last (or it shows them for the first time), the binder's
  // proposals are read again shortly (N-1).
  void _trackerBinderChecked(String path, Binder binder) {
    if (_disposed) return;
    final raw = binder.fields[trackerProposalsKey]?.text;
    final before = _trackerFileMember[path];
    if (raw == null && before == null) return;
    if (raw == before) return;
    if (raw == null) {
      _trackerFileMember.remove(path);
    } else {
      _trackerFileMember[path] = raw;
    }
    _trackerRefreshTimers.remove(path)?.cancel();
    _trackerRefreshTimers[path] = Timer(const Duration(milliseconds: 150), () {
      _trackerRefreshTimers.remove(path);
      if (_disposed) return;
      _spawnOutside(() => unawaited(_track('tracker reading of $path', _trackerRefreshNow(path))));
    });
  }

  // A page file's text changed: a binder with proposals is read again shortly.
  void _trackerFileChanged(String key) {
    if (_disposed || _trackerBinders.isEmpty) return;
    for (final path in _trackerBinders.keys.toList()) {
      if (key.startsWith('${Notebook._key(path)}/')) {
        _trackerRefreshTimers.remove(path)?.cancel();
        _trackerRefreshTimers[path] = Timer(const Duration(milliseconds: 150), () {
          _trackerRefreshTimers.remove(path);
          if (_disposed) return;
          _spawnOutside(() => unawaited(_track('tracker reading of $path', _trackerRefreshNow(path))));
        });
      }
    }
  }

  // Writing the binder file ---------------------------------------------------

  /// One change of binder [s]'s file under the folder lock, published if
  /// unchanged. [stillAllowed] is asked again at the publish. The result is the
  /// store's: [BinderUpdated], or [BinderRefused] with its reason (a refusal by
  /// [stillAllowed] is [BinderRefusal.denied], never tried again). The temp
  /// files of the change are removed whatever the result.
  Future<BinderUpdate> _trackerUpdate(
    BinderSection s,
    Binder Function(Binder onDisk) apply, {
    bool Function()? stillAllowed,
    Set<String>? filed,
  }) async {
    final path = s.path;
    final id = _binderIds[Notebook._key(path)] ?? s.saved?.id;
    if (id == null || !s.available || _isLocked(path) || _pullOnly(path)) {
      return const BinderRefused(BinderRefusal.inUse, "The binder file can't be written now.");
    }
    final delta = BinderDelta(binderId: id, apply: apply, kind: BinderDeltaKind.setting);
    late BinderUpdate result;
    final binderFile = '$path${Platform.pathSeparator}$binderFileName';
    await _lockRunUngated(Directory(path), () async {
      final store = _binderStore(Directory(path));
      _stewardBinderPublishing = binderFile;
      try {
        result = await store.update(delta, stillAllowed: stillAllowed);
      } finally {
        _stewardBinderPublishing = null;
      }
      if (result is BinderUpdated) {
        final r = result as BinderUpdated;
        _written(store, r);
        if (identical(_binders[path], s) && s.available) {
          s.saved = r.binder;
          if (r.wrote) s.lastEdited = now();
          _recompute(s);
        }
      }
      // The records this change added (known once its apply ran): a refused one
      // never reached the file, and its temp may go.
      if (filed != null) delta.filedProposalIds.addAll(filed);
      final applied = _trackerBinders[path]?.appliedAt ?? const <String, int>{};
      final kept = [...result.kept, ...await _removeTemps(store, Notebook._key(path), delta, appliedAt: applied)];
      if (kept.isNotEmpty || s.copies.isNotEmpty) await _listCopiesLocked(s, store);
    });
    notifyListeners();
    return result;
  }

  // Filing ---------------------------------------------------------------------

  // A steward's `propose` (the only op of its call) for the flow box [boxId] on
  // [pageId], inside its job: the box as the open page or the file holds it, the
  // steward's rights (Write), then the record added to the binder file through
  // [BinderStore.update] with the authorization asked again at the publish.
  Future<AiLinkResponse> _stewardPropose(
    Map<String, Object?> args,
    StewardHit hit,
    AiLinkCode? Function() authorize,
    List<Object?> rawOps,
    String pageId,
    String boxId,
  ) async {
    if (rawOps.length != 1) {
      return AiLinkResponse.error(AiLinkCode.badRequest, 'A proposal is the only op of its call.');
    }
    final loc = _loc[pageId];
    final section = loc == null ? null : _binders[loc];
    final binder = section == null ? null : (section.saved ?? section.binder);
    if (loc == null || section == null || binder == null || !section.available) {
      return AiLinkResponse.error(AiLinkCode.notWritable, 'A proposal belongs to a binder: this page is not in one.');
    }
    final c = _current;
    final NotedPage page;
    if (c != null && c.page.id == pageId && _loc[pageId] == loc) {
      page = c.page;
    } else {
      try {
        page = await _stewardPageRead(() => _loadPage(_storeOf(loc), pageId));
      } on Object {
        return AiLinkResponse.error(AiLinkCode.noBox);
      }
    }
    final code = hit.code.id;
    final write = StewardWrite(content: '', mode: StewardWriteMode.append, code: code, ops: rawOps);
    // The box's state and the steward's level on it, from [p] (the open page, or
    // the file): the answer to refuse with, or null.
    ({AiLinkResponse? refused, FlowData? data}) boxNow(NotedPage p) {
      final node = p.node(boxId);
      if (node is! BoxRecord || node.typeId != flowTypeId) return (refused: AiLinkResponse.error(AiLinkCode.noBox), data: null);
      if (sealRefusal(node) != null) return (refused: AiLinkResponse.error(AiLinkCode.notWritable, sealRefusal(node)), data: null);
      final live = _stewardLive(p, boxId, flowTypeId);
      final d = live == null ? null : _trackerFlowOf(p, boxId);
      if (live == null || d == null) return (refused: AiLinkResponse.error(AiLinkCode.notWritable), data: null);
      final json = live.codec.encode(live.data);
      final why = stewardRefusalFor(flowTypeId, json! as Map<String, Object?>, code, write, confirmedHere: _confirmedLevel(hit, pageId, boxId), steward: _stewardRef(hit));
      if (why == stewardAutoCommitUnconfirmed) return (refused: AiLinkResponse.error(AiLinkCode.notApproved), data: null);
      if (why != null) return (refused: AiLinkResponse.error(AiLinkCode.notPermitted, why), data: null);
      return (refused: null, data: d);
    }

    final first = boxNow(page);
    if (first.refused != null) return first.refused!;
    final data = first.data!;
    final List<FlowWireOp> parsed;
    try {
      parsed = parseFlowOps(rawOps);
    } on FlowOpError catch (e) {
      return AiLinkResponse.error(AiLinkCode.badRequest, e.message);
    }
    final op = parsed.single.args;
    final reason = op['reason'] is String ? op['reason']! as String : '';
    final ops = op['ops'] is List ? List<Object?>.of(op['ops']! as List) : const <Object?>[];
    final by = TrackerProposalBy(steward: hit.boundId, code: code, label: hit.code.label);
    // The proposals' ids that are applied, from the states last derived: they
    // don't count against the 50 open ones.
    final state = _trackerBinders[loc];
    final appliedIds = state?.appliedAt.keys.toSet() ?? const <String>{};
    final at = now().millisecondsSinceEpoch;
    TrackerFiling? outcome;
    final delta = <String>{};
    // The authorization against the bytes this write replaces (F-1): a steward in
    // the binder file whose code is gone or revoked there, or whose settings are
    // another steward's, files nothing, whatever the app held when the job began.
    AiLinkCode? staleAuth;
    Binder apply(Binder onDisk) {
      if (hit.inFile) {
        final st = onDisk.steward;
        if (st == null || st.id != hit.stewardId || st.data.code(code) == null || st.data.revoked.contains(code)) {
          staleAuth = AiLinkCode.badCode;
          return onDisk;
        }
      }
      final entries = onDisk.trackerProposalEntries;
      if (entries == null) {
        outcome = const TrackerFilingRefused('The binder file holds proposals this version can not read, so none can be added.');
        return onDisk;
      }
      final f = fileTrackerProposal(
        box: data,
        pageId: pageId,
        boxId: boxId,
        by: by,
        reason: reason,
        ops: ops,
        existing: entries,
        now: at,
        appliedIds: appliedIds,
      );
      outcome = f;
      if (f is! TrackerFiled) return onDisk;
      delta.add(f.record.id);
      final kept = cleanTrackerProposals(entries, now: at, appliedAt: state?.appliedAt ?? const {});
      return onDisk.withTrackerProposals([...kept, TrackerProposalEntry.of(f.record)]);
    }

    AiLinkCode? denied;
    final res = await _trackerUpdate(
      section,
      apply,
      filed: delta,
      stillAllowed: () {
        denied = authorize();
        if (denied != null) return false;
        // The level on the box as it is now (N-2): lowered during the wait refuses.
        NotedPage? now;
        final cur = _current;
        if (cur != null && cur.page.id == pageId && _loc[pageId] == loc) {
          now = cur.page;
        } else {
          try {
            final r = _readSync(_storeOf(loc).pathFor(pageId));
            if (r is StoredBytes) now = readPage(utf8.decode(r.bytes));
          } on Object {
            now = null;
          }
        }
        if (now == null) {
          denied = AiLinkCode.busy;
          return false;
        }
        final again = boxNow(now);
        if (again.refused is AiLinkError) {
          denied = (again.refused! as AiLinkError).code;
          return false;
        }
        return true;
      },
    );
    if (staleAuth != null) return AiLinkResponse.error(staleAuth!, 'The steward is no longer allowed to do this.');
    if (res is BinderRefused) {
      if (res.kind == BinderRefusal.denied) return AiLinkResponse.error(denied ?? AiLinkCode.busy, 'The steward is no longer allowed to do this.');
      return AiLinkResponse.error(AiLinkCode.saveFailed, res.reason);
    }
    final f = outcome;
    unawaited(_trackerRefreshNow(loc));
    return switch (f) {
      TrackerFiled(:final record) => AiLinkStewardDone({'page': pageId, 'box': boxId, 'proposal': record.id}),
      TrackerFiledAlready(:final id) => AiLinkStewardDone({'page': pageId, 'box': boxId, 'proposal': id}),
      TrackerFilingRefused(:final message) => AiLinkResponse.error(AiLinkCode.badRequest, message),
      null => AiLinkResponse.error(AiLinkCode.busy),
    };
  }

  // Copy deletion --------------------------------------------------------------

  /// Before a copy of binder [binderPath]'s file is deleted: a counting copy's
  /// records are merged into the file first, and the merge must have landed.
  /// Throws a [NotebookException] (the copy is kept) when it could not.
  Future<void> _trackerBeforeCopyDelete(String binderPath, String copyPath, List<int>? bytes) async {
    if (bytes == null) return;
    final s = _binders[binderPath];
    if (s == null) return;
    final Binder copy;
    try {
      copy = Binder.parse(utf8.decode(bytes));
    } on Object {
      return;
    }
    final id = (s.saved ?? s.binder)?.id;
    if (copy.id != id || !copy.hasTrackerProposals) return;
    final entries = copy.trackerProposalEntries;
    if (entries == null) return;
    if (!isStewardCopyName(copyPath.split(RegExp(r'[\\/]')).last)) return;
    final applied = _trackerBinders[binderPath]?.appliedAt ?? const <String, int>{};
    final at = now().millisecondsSinceEpoch;
    final res = await _trackerUpdate(s, (onDisk) {
      final mine = onDisk.trackerProposalEntries;
      if (mine == null) return onDisk;
      final m = mergeTrackerProposals(mine, [entries]);
      if (!m.changed) return onDisk;
      return onDisk.withTrackerProposals(cleanTrackerProposals(m.entries, now: at, appliedAt: applied));
    });
    if (res is BinderRefused) {
      throw NotebookException("The copy's proposals couldn't be merged into the binder file, so it was kept. ${res.reason}");
    }
  }

  /// Whether, right now, the binder file of [store] holds every proposal record
  /// of the copy with [bytes] (the check each copy deletion makes right before
  /// the unlink; it reads the file synchronously).
  bool _trackerCopyHeldNow(BinderStore store, String binderId, List<int> bytes) =>
      store.fileHoldsCopyRecordsSync(
        binderId,
        bytes,
        appliedAt: _trackerBinders[store.directory.path]?.appliedAt ?? const {},
        now: now().millisecondsSinceEpoch,
      );
}
