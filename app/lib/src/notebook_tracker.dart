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
    required this.member,
    this.words = const {},
  });

  /// What the derivation was made from; the same signature is not derived again.
  final int signature;

  /// The text of the binder file's `trackerProposals` this derivation read (null
  /// when the file had none): a binder file checked later with another text is
  /// read again, whatever the last file check saw.
  final String? member;

  /// The state of each proposal (by id) in the words of the Review panel.
  final Map<String, String> words;

  /// The merged records, as listed in the binder file after the merge.
  final List<TrackerProposalEntry> entries;

  /// The views of each box, by `page|box`.
  final Map<String, List<TrackerProposalView>> views;

  /// The approval time of every applied id of the boxes that could be read.
  final Map<String, int> appliedAt;

  /// How many proposals wait for the user: open, or out of date.
  final int pending;
}

/// The records filed for one flow box, as the box's view listens to them
/// ([FlowProposals.recordsFor]): the list is replaced only when a record in it
/// changed, and keeps the record objects that did not. Updated after each
/// derivation; dropped by the notebook when its last listener has left and it
/// holds nothing (so no box ever opened stays here), and disposed with it.
final class TrackerRecords extends ChangeNotifier implements ValueListenable<List<TrackerProposal>> {
  TrackerRecords(this.boxId, this._idle);

  final String boxId;
  final void Function(TrackerRecords) _idle;
  List<TrackerProposal> _records = const [];

  /// Set by "Open" in Binder settings: the box's view opens its Review panel
  /// and sets it back to false.
  final ValueNotifier<bool> review = ValueNotifier(false);

  @override
  List<TrackerProposal> get value => _records;

  /// Whether nothing needs this holder: no listener, no record, no request.
  bool get unused => !hasListeners && _records.isEmpty && !review.value;

  /// Takes [next] when it holds a record that is not in the list already; a
  /// record equal to one held is kept as that object.
  void replace(List<TrackerProposal> next) {
    final byId = {for (final r in _records) r.id: r};
    final kept = [
      for (final r in next)
        byId[r.id] != null && jsonEncode(byId[r.id]!.json) == jsonEncode(r.json) ? byId[r.id]! : r,
    ];
    var same = kept.length == _records.length;
    for (var i = 0; same && i < kept.length; i++) {
      same = identical(kept[i], _records[i]);
    }
    if (same) return;
    _records = kept;
    notifyListeners();
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (unused) _idle(this);
  }

  @override
  void dispose() {
    review.dispose();
    super.dispose();
  }
}

extension NotebookTracker on Notebook {
  static String _boxKey(String page, String box) => '$page|$box';

  // The flow box's side of the app (FlowProposals) -----------------------------

  /// The holder of the records filed for box [boxId], for its view to listen to.
  /// Made on the first call; the notebook drops it when its last listener has
  /// left and it holds nothing.
  TrackerRecords trackerRecordsFor(String boxId) {
    var h = _trackerHolders[boxId];
    if (h != null) return h;
    h = _trackerHolders[boxId] = TrackerRecords(boxId, (x) {
      if (identical(_trackerHolders[x.boxId], x) && x.unused) {
        _trackerHolders.remove(x.boxId);
        x.dispose();
      }
    });
    _trackerPublish(only: h);
    return h;
  }

  /// How many holders are alive (a test seam: none stays for a box nobody
  /// listens to).
  @visibleForTesting
  int get trackerHoldersForTest => _trackerHolders.length;

  // The records of every holder (or [only]) again from the states last derived.
  void _trackerPublish({TrackerRecords? only}) {
    for (final h in only != null ? [only] : _trackerHolders.values.toList()) {
      h.replace([
        for (final b in _trackerBinders.entries)
          for (final e in b.value.views.entries)
            if (e.key.split('|').last == h.boxId)
              for (final v in e.value)
                // Only the records of a page that is in this binder (or not arrived
                // yet): after a page moved, its old binder's records are not its own.
                if (_loc[v.proposal.page] == null || _loc[v.proposal.page] == b.key) v.proposal,
      ]);
    }
  }

  /// Rejects [p] for the box's view: null when done, else why not.
  Future<String?> trackerRejectFor(TrackerProposal p) async {
    final path = _trackerBinderOf(p.id, p.page);
    if (path == null) return 'That proposal is not there any more.';
    try {
      await rejectTrackerProposal(path, p.id);
      return null;
    } on NotebookException catch (e) {
      return e.message;
    }
  }

  /// Approves [shown], the record the box's view showed, with [exitsMet]: null
  /// when done, else why not.
  Future<String?> trackerApproveFor(String boxId, TrackerProposal shown, Map<String, String> exitsMet, String? Function(FlowData Function() live) commitDraft) async {
    final page = shown.page;
    if (page == null) return 'That proposal is no longer kept.';
    try {
      await approveTrackerProposalOnPage(page, boxId, shown.id, exitsMet: exitsMet, shown: trackerOpsSignature(shown), fromBoxView: true, commitDraft: commitDraft);
      return null;
    } on NotebookException catch (e) {
      return e.message;
    }
  }

  /// Why Approve is off for box [boxId] on the open page, or null.
  String? trackerApproveBlockedFor(String boxId) {
    final c = _current;
    return c == null ? null : trackerApproveOffReason(c.page.id, boxId, fromBoxView: true);
  }

  /// Goes to the page and the box of a proposal and opens its Review panel
  /// ("Open" in Binder settings). The page opens through [open]; the panel
  /// opens when the box's view is on screen.
  Future<void> openTrackerProposal(String pageId, String boxId) async {
    // A page or box that has gone is told in a notice, and no request is left
    // set (H-4).
    if (_loc[pageId] == null || _deleteHolds(pageId)) {
      _notices.add('That page is gone.');
      return;
    }
    try {
      await open(pageId);
    } on Object {
      if (!_disposed) _notices.add("Noted couldn't open that page.");
      return;
    }
    if (currentId != pageId || _disposed) return;
    if (_current?.page.node(boxId) is! BoxRecord) {
      _notices.add('That box is gone from the page.');
      return;
    }
    trackerRecordsFor(boxId).review.value = true;
  }

  // The binder whose records hold proposal [id]: the page's own binder when it
  // lists it, else any that does; null when none does (a page that moved leaves
  // its records in the binder file they were filed in, so that one is chosen).
  String? _trackerBinderOf(String id, String? page) {
    bool holds(String path) => _trackerBinders[path]?.entries.any((x) => x.record?.id == id) ?? false;
    final loc = page == null ? null : _loc[page];
    if (loc != null && holds(loc)) return loc;
    for (final path in _trackerBinders.keys) {
      if (holds(path)) return path;
    }
    return null;
  }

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
  List<({String page, String box, TrackerProposalView view, String words})> trackerProposalsOfBinder(String binderPath) => [
    for (final e in (_trackerBinders[binderPath]?.views ?? const <String, List<TrackerProposalView>>{}).entries)
      for (final v in e.value) (page: e.key.split('|').first, box: e.key.split('|').last, view: v, words: _trackerBinders[binderPath]!.words[v.proposal.id] ?? trackerStateWords(v.state)),
  ];

  /// Reads binder [binderPath]'s proposals (the binder file and its counting
  /// copies, by id), lands the merge in the binder file when a copy holds a
  /// record the file lacks or differs in, derives every state from the boxes
  /// as saved, and notifies. A reading of the same files and pages derives
  /// nothing again.
  Future<void> refreshTrackerProposals(String binderPath) => _trackerRefreshNow(binderPath, force: true);

  /// Why Approve is off for box [boxId] on page [pageId], or null when it can
  /// be pressed: the box is in conflict, or the page is locked, read-only or
  /// pull-only, or not open, or the tracker is from a newer version, or an editor
  /// is open in it. [fromBoxView]: asked for the box's own view, which has seen
  /// that none of its editors is open; the box's focus alone (the Approve button
  /// is in the box) is then not editing.
  String? trackerApproveOffReason(String pageId, String boxId, {bool fromBoxView = false}) {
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
    if (c.editingId == boxId && !fromBoxView) return 'Finish editing this box first.';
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
  /// [trackerOpsSignature] of the record the user was shown, always given: when
  /// the record is another now, it is refused ("The proposal changed. Look at
  /// it again."). This is the only way an approval is committed. [fromBoxView]
  /// is as for [trackerApproveOffReason]. [commitDraft] is the box view's own:
  /// it keeps an open draft, then is given [live], the box as the page holds it
  /// now, and returns why the approval must not go on (the box is not as the
  /// question showed it), else null (U-1, V-3). Always given: every caller gets
  /// the check.
  Future<void> approveTrackerProposalOnPage(
    String pageId,
    String boxId,
    String proposalId, {
    Map<String, String> exitsMet = const {},
    required String shown,
    bool fromBoxView = false,
    required String? Function(FlowData Function() live) commitDraft,
  }) => holdingFolderNames(() async {
    // The record as the binder file holds it now, not as the last reading
    // derived it: a rejection saved since (and not read yet) is not approved (H-1).
    // A copy's rejection is merged into the file by a reading; this asks the file.
    final binderPath = _loc[pageId];
    if (binderPath != null) {
      // The binder file says whether the proposal is still open, and only a read
      // of it now can say so (R-1): a binder that is away, or a file that can't be
      // read, is from a newer version, is missing or has proposals that can't be
      // read refuses the approval. A read that hangs (a cloud folder) must not
      // keep every decision off either: it has a time limit (A-3).
      const cantRead = "Noted couldn't read the binder file just now, so nothing was changed. Try again.";
      if (_binders[binderPath]?.available != true) throw const NotebookException(cantRead);
      final BinderRead read;
      try {
        read = await _stewardPageRead(() => _binderStore(Directory(binderPath)).read()).timeout(NotebookTracker.trackerApproveReadLimit);
      } on TimeoutException {
        throw const NotebookException("Noted couldn't read the binder file in time, so nothing was changed. Try again.");
      }
      final entries = read is BinderFound ? read.binder.trackerProposalEntries : null;
      if (entries == null) throw const NotebookException(cantRead);
      final filed = entries.map((e) => e.record).whereType<TrackerProposal>().where((x) => x.id == proposalId).firstOrNull;
      // The proposal's own record must be readable in the file now, never approved
      // from what memory holds (V-1). Two cases, told apart: a copy holds it and the
      // file doesn't yet (the merge lands with the next save), or the file holds it
      // in a form this version can't read.
      if (filed == null) {
        final inFile = entries.any((e) => e.record == null && e.raw.contains('"$proposalId"'));
        throw NotebookException(
          inFile
              ? "This proposal is in the binder file in a form this version of Noted can't read, so nothing was changed. Reject it, or update Noted."
              : "This proposal isn't in the binder file yet (it may still be syncing), so nothing was changed. Wait for the binder to save, then try again, or reject it.",
        );
      }
      if (filed.isRejected || filed.isTombstone) throw const NotebookException('That proposal is no longer waiting.');
    }
    final off = trackerApproveOffReason(pageId, boxId, fromBoxView: fromBoxView);
    if (off != null) throw NotebookException(off);
    final c = _current!;
    final p = _trackerRecord(pageId, boxId, proposalId);
    if (p == null) throw const NotebookException('That proposal is not there any more.');
    // A record a counting copy holds as rejected is not waiting either.
    if (p.isRejected) throw const NotebookException('That proposal is no longer waiting.');
    if (shown != trackerOpsSignature(p)) throw const NotebookException('The proposal changed. Look at it again.');
    // Nothing refuses the approval: an editor may have opened in this box while
    // the file was read, and its draft is the user's own edit, kept first, so no
    // draft is open under the approval (A-2). Only this box's draft (the view's
    // own), and only now that the approval goes on (T-6).
    final changed = commitDraft(() => _trackerFlowOf(c.page, boxId) ?? (throw const NotebookException("This box can't be read.")));
    if (changed != null) throw NotebookException(changed);
    final data = _trackerFlowOf(c.page, boxId)!;
    final r = approveTrackerProposal(data, p, at: now().millisecondsSinceEpoch, confirmedExits: exitsMet);
    if (r is! FlowOpsApplied) throw NotebookException((r as FlowOpError).message);
    final box = c.page.node(boxId)! as BoxRecord;
    final codec = modules.codecs.codecFor(box.typeId);
    if (codec == null) throw const NotebookException("This box can't be changed.");
    final failures = _saveFailures[pageId] ?? 0;
    final next = codec.decode(r.data.toJson(), codec.dataVersion);
    if (c.replaceBoxData({boxId: next}, keepStored: true) == 0) throw const NotebookException("Noted couldn't change the box, so nothing was changed.");
    await _flushSaves();
    if ((_saveFailures[pageId] ?? 0) != failures) {
      throw const NotebookException("Noted couldn't save the page. The change is on screen; Undo takes it back.");
    }
    final loc = _loc[pageId];
    if (loc != null) unawaited(_trackerRefreshNow(loc));
  });

  /// Rejects proposal [proposalId] of binder [binderPath]: a change of the
  /// binder file only. Throws a [NotebookException] with the binder store's
  /// reason when it can't be written.
  Future<void> rejectTrackerProposal(String binderPath, String proposalId) async {
    final s = _stewardWritable(binderPath);
    final state = _trackerBinders[binderPath];
    final known = state?.entries.map((e) => e.record).whereType<TrackerProposal>().where((p) => p.id == proposalId).firstOrNull;
    final at = now().millisecondsSinceEpoch;
    final applied = state?.appliedAt ?? const <String, int>{};
    var hit = false;
    final res = await _binderMemberUpdate(s, (onDisk) {
      hit = false;
      final entries = onDisk.trackerProposalEntries;
      if (entries == null) return onDisk;
      final out = <TrackerProposalEntry>[];
      var found = false;
      for (final e in entries) {
        final r = e.record;
        if (r != null && r.id == proposalId) {
          found = true;
          hit = true;
          out.add(r.isRejected ? e : TrackerProposalEntry.of(r.rejectedAt(at)));
        } else {
          out.add(e);
        }
      }
      // A record only a copy holds (the merge has not landed): rejected here.
      if (!found && known != null && !known.isTombstone) {
        out.add(TrackerProposalEntry.of(known.rejectedAt(at)));
        hit = true;
      }
      return onDisk.withTrackerProposals(cleanTrackerProposals(out, now: at, appliedAt: applied));
    }, filed: {proposalId});
    if (res is BinderRefused) throw NotebookException(res.reason.endsWith('.') ? res.reason : '${res.reason}.');
    // Nothing of that id in this binder's file: not a success (a page that moved
    // to another binder leaves its records in the file they were filed in).
    if (!hit) throw const NotebookException('That proposal is not there any more.');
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
    // back) is gone, not on its way (N-3). After a restart the app has no list
    // of what was deleted (the trash is in memory; a deleted page's file is
    // gone and the binder file lists no pages), so such a page reads as waiting
    // for the page, with Reject (G-3: not told cheaply, left).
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

  /// How long Approve waits for the binder file to be read (a cloud folder can
  /// hang), then tells the user and changes nothing.
  @visibleForTesting
  static Duration trackerApproveReadLimit = const Duration(seconds: 10);

  /// How many readings of binders' proposals are running now (a test seam).
  @visibleForTesting
  static int trackerRefreshesRunningForTest = 0;

  /// Whether a reading of the proposals runs or is about to start (a test seam:
  /// the notebook is quiet when it is false).
  @visibleForTesting
  bool get trackerBusyForTest => trackerRefreshesRunningForTest > 0 || _trackerRefreshTimers.isNotEmpty;

  Future<void> _trackerRefreshNow(String binderPath, {bool force = false}) async {
    NotebookTracker.trackerRefreshesRunningForTest++;
    try {
      await _trackerRefreshRead(binderPath, force: force);
    } finally {
      NotebookTracker.trackerRefreshesRunningForTest--;
    }
  }

  Future<void> _trackerRefreshRead(String binderPath, {bool force = false}) async {
    if (_disposed) return;
    final s = _binders[binderPath];
    if (s == null || !s.available) return;
    // Readings of one binder are ordered by when they started: one that ends
    // after a newer one has read its file drops its result (H-1), so an older
    // reading never overwrites a newer one. A newer reading that can't read the
    // file counts for nothing, so a good older one is kept (A-1).
    final gen = _trackerGenIssued[binderPath] = (_trackerGenIssued[binderPath] ?? 0) + 1;
    bool stale() => _disposed || (_trackerGen[binderPath] ?? 0) > gen;
    final store = _binderStore(Directory(binderPath));
    final read = await _stewardPageRead(() => store.read());
    if (read is! BinderFound || _disposed) return;
    if (gen > (_trackerGen[binderPath] ?? 0)) _trackerGen[binderPath] = gen;
    final binder = read.binder;
    final fileEntries = binder.trackerProposalEntries;
    if (fileEntries == null) {
      // A member that is no array: nothing is shown; listeners hear of it once.
      if (_trackerBinders.remove(binderPath) != null) {
        _trackerPublish();
        notifyListeners();
      }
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
    final member = binder.fields[trackerProposalsKey]?.text;
    final boxes = <String>{
      for (final e in merged.entries)
        if (e.record != null && !e.record!.isTombstone) _boxKey(e.record!.page ?? '', e.record!.box ?? ''),
    };
    final pages = <String>{
      for (final e in merged.entries)
        if (e.record != null && !e.record!.isTombstone) ?e.record!.page,
    };
    // What a derivation is made from, as it is now: the binder file and its
    // merged records, and for each page the binder it is in, its file's known
    // text and (when open) its page object. Taken before the boxes are read, and
    // again after: a change saved during the reads is read again (G-1).
    int signature() {
      final c = _current;
      return Object.hashAll([
        binder.write(),
        for (final e in merged.entries) e.raw,
        for (final id in pages.toList()..sort()) ...[id, _loc[id], _known[Notebook._key(_trackerPagePath(id))], if (c?.page.id == id) identityHashCode(c!.page)],
      ]);
    }

    final have = _trackerBinders[binderPath];
    if (have != null && have.signature == signature()) {
      // The same files and pages as the last derivation: nothing is read. Only a
      // merge the copies owe can still be done, or an applied record that has
      // expired since dropped, judged first by what that derivation read of the
      // boxes (N-5: a record the cleanup drops is owed to nobody).
      final at = now().millisecondsSinceEpoch;
      if (!merged.changed && !_trackerDrops(fileEntries, have.appliedAt, at)) return;
      final cleaned = cleanTrackerProposals(merged.entries, now: at, appliedAt: have.appliedAt);
      if (_sameRaws(cleaned, fileEntries)) return;
      final files = Object.hashAll([binder.write(), for (final l in copyEntries) for (final e in l) e.raw]);
      final records = _trackerOwedMark(cleaned, fileEntries);
      final refused = _trackerLandRefused[binderPath];
      if (!force && (refused == files || refused == records)) return;
      final end = await _trackerLandMerge(s, binderPath, copyEntries, boxes, have.appliedAt);
      if (end.landed == true) {
        _trackerLandRefused.remove(binderPath);
        await _trackerRefreshNow(binderPath);
      } else if (end.landed == false) {
        _trackerLandRefused[binderPath] = end.unsure ? records : files;
      }
      return;
    }

    // The boxes the records are for, as saved: when each applied id was applied
    // is what the cleanup goes by.
    var reads = <String, ({FlowData? data, bool waiting})>{};
    var appliedAt = <String, int>{};
    var sig = signature();
    for (var attempt = 0;; attempt++) {
      reads = {};
      appliedAt = {};
      for (final key in boxes) {
        final parts = key.split('|');
        final box = reads[key] = await _trackerBoxRead(binderPath, parts.first, parts.last);
        if (box.data != null) {
          for (final a in box.data!.trackerApplied) {
            if (a.at != null) appliedAt[a.id] = a.at!;
          }
        }
      }
      if (stale()) return;
      final after = signature();
      if (after == sig || attempt >= 4) break;
      // Something was saved while the boxes were read: what was read may be older
      // than it. Read again; if it keeps changing, the signature kept is the one
      // before these reads, so the next reading derives again.
      sig = after;
    }
    // A write is owed when the copies add something and the cleaned result
    // differs from the file (N-5: a record the cleanup drops is not written
    // back), or an applied record of the file has expired (0262).
    final at = now().millisecondsSinceEpoch;
    final cleaned = cleanTrackerProposals(merged.entries, now: at, appliedAt: appliedAt);
    final owed = (merged.changed || _trackerDrops(fileEntries, appliedAt, at)) && !_sameRaws(cleaned, fileEntries);
    if (owed) {
      // Refused for these very files: not tried again until one changes (F-2),
      // unless the user reads again.
      final files = Object.hashAll([binder.write(), for (final l in copyEntries) for (final e in l) e.raw]);
      final records = _trackerOwedMark(cleaned, fileEntries);
      final refused = _trackerLandRefused[binderPath];
      if (force || (refused != files && refused != records)) {
        final end = await _trackerLandMerge(s, binderPath, copyEntries, boxes, appliedAt);
        if (end.landed == true) {
          _trackerLandRefused.remove(binderPath);
        } else if (end.landed == false) {
          _trackerLandRefused[binderPath] = end.unsure ? records : files;
        }
      }
    }
    if (stale()) return; // a newer reading has started: its result is the one kept
    NotebookTracker.trackerDeriveRunsForTest++;
    final views = <String, List<TrackerProposalView>>{};
    final words = <String, String>{};
    var pending = 0;
    final t = now().millisecondsSinceEpoch;
    for (final key in boxes) {
      final parts = key.split('|');
      final box = reads[key]!;
      final list = trackerProposalViews(merged.entries, pageId: parts.first, boxId: parts.last, box: box.data, now: t, waiting: box.waiting);
      views[key] = list;
      for (final v in list) {
        if (v.state.status == TrackerProposalStatus.pending || v.state.status == TrackerProposalStatus.outOfDate) pending++;
        words[v.proposal.id] = trackerStateWords(v.state, outOfDate: v.state.status == TrackerProposalStatus.outOfDate && box.data != null ? trackerOutOfDateReason(v.proposal, box.data!) : null);
      }
    }
    if (stale()) return;
    if (have == null && merged.entries.isEmpty) return; // nothing to show, nothing to tell
    _trackerBinders[binderPath] = TrackerBinderState(signature: sig, entries: merged.entries, views: views, appliedAt: appliedAt, pending: pending, member: member, words: words);
    _trackerPublish();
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

  // Whether Noted may write binder [s]'s file by itself.
  bool _trackerMayWrite(BinderSection s, String binderPath) => !_disposed && identical(_binders[binderPath], s) && !s.missing && !_isLocked(binderPath);

  // Whether the cleanup at [at] drops a record of [entries]: an applied one past
  // its 30 days (a rejected one is only made small).
  static bool _trackerDrops(List<TrackerProposalEntry> entries, Map<String, int> applied, int at) =>
      cleanTrackerProposals(entries, now: at, appliedAt: applied).length < entries.length;

  // The approval times the boxes [boxes] hold in their page files, read now. None
  // from a box that can't be read, is waiting, sealed, conflicted or disallowed;
  // an open page gives only the marks its file holds too, and none while it has
  // unsaved edits. Each page is read once; [from] takes the box of each date.
  Map<String, int> _trackerSavedDates(String binderPath, Set<String> boxes, [Map<String, String>? from]) {
    final out = <String, int>{};
    final pages = <String, List<String>>{};
    for (final key in boxes) {
      final parts = key.split('|');
      (pages[parts.first] ??= []).add(parts.last);
    }
    for (final MapEntry(key: pageId, value: onPage) in pages.entries) {
      if (_loc[pageId] != binderPath || _deleteHolds(pageId)) continue;
      final c = _current;
      final open = c != null && c.page.id == pageId;
      if (open && (_pendingSave != null || _screenAheadOfFile(pageId))) continue;
      final NotedPage saved;
      try {
        final r = _readSync(_storeOf(binderPath).pathFor(pageId));
        if (r is! StoredBytes) continue;
        saved = readPage(r.pageText);
      } on Object {
        continue;
      }
      if (saved.id != pageId) continue;
      for (final boxId in onPage) {
        final data = _trackerFlowOf(saved, boxId);
        final shown = open ? _trackerFlowOf(c.page, boxId) : data;
        if (data == null || shown == null) continue;
        final held = {for (final a in shown.trackerApplied) a.id: a.at};
        for (final a in data.trackerApplied) {
          if (a.at == null || held[a.id] != a.at) continue;
          out[a.id] = a.at!;
          from?[a.id] = _boxKey(pageId, boxId);
        }
      }
    }
    return out;
  }

  // The merge by id lands in the binder file: records a counting copy holds that
  // the file lacks or holds at an earlier state, and applied records past their
  // 30 days go. The file is written for one of these two only, and then cleanup
  // runs because trackerProposals is written (30-day rules). The dates are read
  // from [boxes] now, and again before the publish from the boxes of the ids
  // dropped. A record only a copy holds is not added when the dates [seen] by the
  // derivation drop it (N-5); one in the file is dropped by the saved dates only.
  // Landed: true when written; false when the store refused it, unsure when it was
  // published and couldn't be confirmed; null when nothing was written for another
  // reason (nothing to do, or Noted may not write here), which is not remembered.
  // The ids of the copies' records are passed as held by their copy (which stays),
  // so a refused landing leaves no temp (F-2).
  Future<({bool? landed, bool unsure})> _trackerLandMerge(BinderSection s, String binderPath, List<List<TrackerProposalEntry>> copies, Set<String> boxes, Map<String, int> seen) async {
    const nothing = (landed: null, unsure: false);
    if (!_trackerMayWrite(s, binderPath)) return nothing;
    final ids = <String>{
      for (final l in copies)
        for (final e in l)
          if (e.record != null) e.record!.id,
    };
    try {
      final from = <String, String>{};
      final applied = await _stewardPageRead(() async => _trackerSavedDates(binderPath, boxes, from));
      final at = now().millisecondsSinceEpoch;
      final dropped = <String>{};
      final res = await _binderMemberUpdate(
        s,
        (onDisk) {
          dropped.clear();
          final entries = onDisk.trackerProposalEntries;
          if (entries == null) return onDisk;
          final m = mergeTrackerProposals(entries, copies);
          if (!m.changed && !_trackerDrops(entries, applied, at)) return onDisk;
          final inFile = {for (final e in entries) ?e.record?.id};
          final cleaned = [
            for (final e in cleanTrackerProposals(m.entries, now: at, appliedAt: applied))
              if (e.record == null || inFile.contains(e.record!.id) || !_trackerDrops([e], seen, at)) e,
          ];
          if (_sameRaws(cleaned, entries)) return onDisk;
          dropped.addAll([
            for (final e in m.entries)
              if (_trackerDrops([e], applied, at)) e.record!.id,
          ]);
          return onDisk.withTrackerProposals(cleaned);
        },
        filed: ids,
        stillAllowed: () {
          if (!_trackerMayWrite(s, binderPath)) return false;
          if (dropped.isEmpty) return true;
          final again = _trackerSavedDates(binderPath, {for (final id in dropped) ?from[id]});
          return dropped.every((id) => again[id] == applied[id]);
        },
      );
      if (res is BinderUpdated) return res.wrote ? (landed: true, unsure: false) : nothing;
      final kind = (res as BinderRefused).kind;
      if (kind == BinderRefusal.unconfirmed) return (landed: false, unsure: true);
      if (kind == BinderRefusal.denied || kind == BinderRefusal.readOnly || !_trackerMayWrite(s, binderPath)) return nothing;
      return (landed: false, unsure: false);
    } on Object catch (e) {
      debugPrint('Merging the tracker proposals of $binderPath failed: $e');
      return (landed: false, unsure: false);
    }
  }

  // The records a merge owes the file, whatever else the files hold: a merge
  // published in doubt is remembered by these, since it leaves a new copy beside
  // the file each time and would otherwise be tried again for it.
  static int _trackerOwedMark(List<TrackerProposalEntry> cleaned, List<TrackerProposalEntry> file) {
    final held = {for (final e in file) e.raw};
    return Object.hashAll([
      BinderRefusal.unconfirmed,
      for (final e in cleaned)
        if (!held.contains(e.raw)) e.raw,
    ]);
  }

  static bool _sameRaws(List<TrackerProposalEntry> a, List<TrackerProposalEntry> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].raw != b[i].raw) return false;
    }
    return true;
  }

  /// A binder became available (added, opened, or its file is back) or its
  /// copies were listed: the proposals are read when its file holds some or a
  /// counting copy does, so a count shows without a click (H-2).
  void _trackerCopiesListed(BinderSection s) {
    if (_disposed || !s.available) return;
    final b = s.saved ?? s.binder;
    final filed = b != null && b.fields[trackerProposalsKey]?.text != null;
    if (!filed && !s.copies.any((c) => isStewardCopyName(c.name) && (c.binder?.hasTrackerProposals ?? false))) return;
    _trackerSpawnRead(s.path);
  }

  // A reading of [path]'s proposals outside the caller's chain; its error is
  // logged, never thrown.
  void _trackerSpawnRead(String path) {
    _spawnOutside(
      () => unawaited(
        _track('tracker reading of $path', () async {
          try {
            await _trackerRefreshNow(path);
          } on Object catch (e) {
            debugPrint('Reading the tracker proposals of $path failed: $e');
          }
        }()),
      ),
    );
  }

  // A binder was removed from the list: what was derived for it, and what is
  // waiting to read it, goes; the boxes' holders and the count are told.
  void _trackerForget(String path) {
    _trackerRefreshTimers.remove(path)?.cancel();
    _trackerFileMember.remove(path);
    _trackerLandRefused.remove(path);
    // The numbers are never reset: a reading still running for this binder is
    // older than anything that comes after, even if the binder is added again (T-7).
    final next = (_trackerGenIssued[path] ?? 0) + 1;
    _trackerGenIssued[path] = next;
    _trackerGen[path] = next;
    if (_trackerBinders.remove(path) != null) {
      _trackerPublish();
      notifyListeners();
    }
  }

  // After a load: each available binder whose file holds proposals is read once
  // (the badge and the boxes show the count after a restart without any click);
  // never awaited by the load.
  void _trackerAfterLoad() {
    for (final s in _binders.values.toList()) {
      _trackerCopiesListed(s);
    }
  }

  // A binder file was read and taken: when its `trackerProposals` differ from
  // what it showed last (or it shows them for the first time), the binder's
  // proposals are read again shortly (N-1).
  void _trackerBinderChecked(String path, Binder binder) {
    if (_disposed) return;
    final raw = binder.fields[trackerProposalsKey]?.text;
    final before = _trackerFileMember[path];
    // An older file that sync puts back after our own write shows what the last
    // file check saw, but not what the last derivation used (G-2).
    final used = _trackerBinders[path];
    final differsFromUsed = used != null && used.member != raw;
    if (raw == null && before == null && !differsFromUsed) return;
    if (raw == before && !differsFromUsed) return;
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
  /// unchanged. [expect] is the caller's coordination check, carried through the
  /// replace and the temp deletes. [stillAllowed] is asked again at the publish.
  /// The result is the store's: [BinderUpdated], or [BinderRefused] with its
  /// reason (a refusal by [stillAllowed] is [BinderRefusal.denied], never tried
  /// again). The temp files of the change are removed whatever the result.
  Future<BinderUpdate> _binderMemberUpdate(
    BinderSection s,
    Binder Function(Binder onDisk) apply, {
    bool Function()? stillAllowed,
    Set<String>? filed,
    CoordinationCheck? expect,
  }) async {
    final path = s.path;
    final id = _binderIds[Notebook._key(path)] ?? s.saved?.id;
    if (id == null || !s.available || _isLocked(path) || _pullOnly(path)) {
      return const BinderRefused(BinderRefusal.inUse, "The binder file can't be written now.");
    }
    final delta = BinderDelta(binderId: id, apply: apply, kind: BinderDeltaKind.setting, expect: expect ?? captureCoordinationCheck([path]));
    late BinderUpdate result;
    var changed = false;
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
      // Only a change is told: a refresh made from a listener must not start
      // itself again with every nothing it does. (The listing tells too.)
      changed = (result is BinderUpdated && (result as BinderUpdated).wrote) || kept.isNotEmpty;
      if (kept.isNotEmpty || changed && s.copies.isNotEmpty) await _listCopiesLocked(s, store);
    });
    if (changed && !_disposed) notifyListeners();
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
    final res = await _binderMemberUpdate(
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
            if (r is StoredBytes) now = readPage(r.pageText);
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
    // Published by an earlier try: never told as not done.
    if (res is BinderRefused && res.kind == BinderRefusal.unconfirmed || staleAuth != null && res is BinderUpdated && res.wrote) {
      return AiLinkResponse.error(AiLinkCode.saveFailed, '$binderUnconfirmedText.');
    }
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
    // The copy's ids are passed as held by the copy, which stays: a refused merge
    // leaves no temp (G-4).
    final ids = <String>{
      for (final e in entries)
        if (e.record != null) e.record!.id,
    };
    final res = await _binderMemberUpdate(s, (onDisk) {
      final mine = onDisk.trackerProposalEntries;
      if (mine == null) return onDisk;
      final m = mergeTrackerProposals(mine, [entries]);
      if (!m.changed) return onDisk;
      return onDisk.withTrackerProposals(cleanTrackerProposals(m.entries, now: at, appliedAt: applied));
    }, filed: ids);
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
